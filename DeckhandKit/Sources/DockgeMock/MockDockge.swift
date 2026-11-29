import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import DockgeClient

/// An in-memory Dockge server that speaks the real Socket.IO protocol and mimics
/// Dockge 1.5.0's behaviour (including its quirks: agent calls before login get no ack,
/// per-service actions and `dockerStats` don't exist unless `version` is newer).
///
/// One `MockDockge` is the server; each connection gets its own transport from
/// `makeTransport()`, so state survives reconnects.
public actor MockDockge {
    public struct Stack: Sendable, Hashable {
        public var name: String
        public var status: StackStatus
        public var composeYAML: String
        public var composeENV: String
        public var isManagedByDockge: Bool

        public init(name: String, status: StackStatus, composeYAML: String, composeENV: String = "", isManagedByDockge: Bool = true) {
            self.name = name
            self.status = status
            self.composeYAML = composeYAML
            self.composeENV = composeENV
            self.isManagedByDockge = isManagedByDockge
        }
    }

    public var version: String
    public private(set) var stacks: [String: Stack]
    /// Simulated time a compose action takes (spread over its output lines).
    public var actionDuration: Duration
    /// Stacks whose compose actions fail.
    public var failingStacks: Set<String> = []
    /// When false, new connections fail as if the host were unreachable.
    public var isReachable = true

    private var accounts: [String: String]
    private var twoFactorCode: String?
    private var tokenGeneration = 0
    private var connections: [UUID: MockDockgeTransport] = [:]
    private var authenticated: Set<UUID> = []
    private var terminalBuffers: [String: String] = [:]
    /// Connections subscribed to each stack's combined log terminal, with the ticker feeding them.
    private var logSubscriptions: [String: Set<UUID>] = [:]
    private var logTickers: [String: Task<Void, Never>] = [:]
    /// Interval between simulated log lines.
    public var logInterval: Duration = .seconds(2)
    /// Every `leaveCombinedTerminal` received (stack names), for assertions.
    public private(set) var leftLogs: [String] = []
    public private(set) var connectionCount = 0
    /// Every Socket.IO event name received, in order (for assertions).
    public private(set) var receivedEvents: [String] = []

    public init(
        version: String = Dockge.supportedVersion,
        accounts: [String: String] = ["admin": "password"],
        twoFactorCode: String? = nil,
        stacks: [Stack] = [],
        actionDuration: Duration = .milliseconds(100)
    ) {
        self.version = version
        self.accounts = accounts
        self.twoFactorCode = twoFactorCode
        self.stacks = Dictionary(uniqueKeysWithValues: stacks.map { ($0.name, $0) })
        self.actionDuration = actionDuration
    }

    /// A transport connected to this server. Use one per `DockgeConnection`.
    public nonisolated func makeTransport() -> any DockgeTransport {
        MockDockgeTransport(server: self)
    }

    // MARK: Test controls

    public func setReachable(_ reachable: Bool) { isReachable = reachable }
    public func setFailing(_ stack: String, _ failing: Bool = true) {
        if failing { failingStacks.insert(stack) } else { failingStacks.remove(stack) }
    }
    public func setActionDuration(_ duration: Duration) { actionDuration = duration }
    public func setVersion(_ version: String) { self.version = version }
    /// Invalidates every issued token (like a password change).
    public func revokeTokens() { tokenGeneration += 1 }
    /// Drops every open connection (like a network blip or server restart).
    public func dropAllConnections() async {
        for transport in connections.values { await transport.serverClose() }
        connections = [:]
        authenticated = []
    }
    public var openConnections: Int { connections.count }

    // MARK: Connection lifecycle (called by the transport)

    func accept(_ transport: MockDockgeTransport, id: UUID) throws {
        guard isReachable else { throw DockgeError.disconnected("mock: host unreachable") }
        connections[id] = transport
        connectionCount += 1
    }

    func remove(_ id: UUID) {
        connections[id] = nil
        authenticated.remove(id)
        for stack in logSubscriptions.keys { unsubscribeLogs(stack, id) }
    }

    public func setLogInterval(_ interval: Duration) { logInterval = interval }

    /// Who is currently subscribed to `stack`'s logs.
    public func logSubscribers(_ stack: String) -> Int { logSubscriptions[stack]?.count ?? 0 }

    func receive(_ text: String, from id: UUID) async {
        guard let transport = connections[id] else { return }
        guard case .message(let message)? = try? EngineIOPacket.decode(text),
              let packet = try? SocketIOPacket.decode(message) else { return }
        switch packet.kind {
        case .connect:
            await transport.deliverPacket(SocketIOPacket(kind: .connect, data: ["sid": .string(id.uuidString)]))
            await emit(to: id, "info", [["version": nil, "latestVersion": nil, "isContainer": nil, "primaryHostname": nil]])
            if accounts.isEmpty { await emit(to: id, "setup", []) }
        case .disconnect:
            remove(id)
        case .event:
            guard let array = packet.data?.arrayValue, let name = array.first?.stringValue else { return }
            receivedEvents.append(name)
            let args = Array(array.dropFirst())
            await handle(name, args, ackID: packet.id, from: id)
        default:
            break
        }
    }

    // MARK: Events

    private func handle(_ event: String, _ args: [JSONValue], ackID: Int?, from id: UUID) async {
        let ack: @Sendable (JSONValue) async -> Void = { [weak self] reply in
            guard let ackID else { return }
            await self?.sendAck(reply, id: ackID, to: id)
        }
        switch event {
        case "setup":
            guard accounts.isEmpty, let user = args.first?.stringValue, let password = args.dropFirst().first?.stringValue else {
                return await ack(["ok": false, "msg": "Dockge has been initialized. If you want to run setup again, please delete the database."])
            }
            accounts[user] = password
            await ack(["ok": true, "msg": "successAdded", "msgi18n": true])

        case "login":
            let data = args.first
            guard let user = data?["username"]?.stringValue, let password = data?["password"]?.stringValue,
                  accounts[user] == password else {
                return await ack(["ok": false, "msg": "authIncorrectCreds", "msgi18n": true])
            }
            if let twoFactorCode {
                guard let code = data?["token"]?.stringValue else { return await ack(["tokenRequired": true]) }
                guard code == twoFactorCode else { return await ack(["ok": false, "msg": "authInvalidToken", "msgi18n": true]) }
            }
            authenticated.insert(id)
            await ack(["ok": true, "token": .string(token(for: user))])
            await afterLogin(id)

        case "loginByToken":
            guard let token = args.first?.stringValue, accounts.keys.contains(where: { self.token(for: $0) == token }) else {
                return await ack(["ok": false, "msg": "authInvalidToken", "msgi18n": true])
            }
            authenticated.insert(id)
            await ack(["ok": true])
            await afterLogin(id)

        case "agent":
            // Dockge 1.5.0 drops agent calls from sockets that aren't logged in: no ack.
            guard authenticated.contains(id),
                  let endpoint = args.first?.stringValue,
                  let name = args.dropFirst().first?.stringValue else { return }
            guard endpoint.isEmpty else { return await ack(["ok": false, "msg": "Agent not found"]) }
            await handleAgent(name, Array(args.dropFirst(2)), ack: ack, from: id)

        default:
            break // unknown events get no ack, as in Dockge
        }
    }

    private func handleAgent(_ event: String, _ args: [JSONValue], ack: @escaping @Sendable (JSONValue) async -> Void, from id: UUID) async {
        let name = args.first?.stringValue ?? ""
        let newer = Dockge.Capabilities(version: version)
        switch event {
        case "requestStackList":
            await ack(["ok": true, "msg": "Updated", "msgi18n": true])
            await sendStackList()

        case "getStack":
            guard let stack = stacks[name] else { return await ack(["ok": false, "msg": "Stack not found"]) }
            // Like Dockge: fetching a managed stack joins its combined log terminal.
            if stack.isManagedByDockge { subscribeLogs(name, id) }
            await ack(["ok": true, "stack": Self.json(stack, detail: true)])

        case "saveStack", "deployStack":
            let yaml = args.dropFirst().first?.stringValue ?? ""
            let env = args.dropFirst(2).first?.stringValue ?? ""
            let isAdd = args.dropFirst(3).first?.boolValue ?? false
            if let error = save(name: name, yaml: yaml, env: env, isAdd: isAdd) {
                return await ack(["ok": false, "msg": .string(error)])
            }
            if event == "saveStack" {
                await ack(["ok": true, "msg": "Saved", "msgi18n": true])
                await sendStackList()
            } else {
                runAction(name, verb: "up", lines: ["Network \(name)_default Created", "Container \(name)-web-1 Started"], final: .running, ack: ack, from: id)
            }

        case "startStack": await stackAction(name, "up", ["Container \(name)-web-1 Started"], .running, ack, id)
        case "stopStack": await stackAction(name, "stop", ["Container \(name)-web-1 Stopped"], .exited, ack, id)
        case "restartStack": await stackAction(name, "restart", ["Container \(name)-web-1 Restarted"], .running, ack, id)
        case "updateStack":
            let wasRunning = stacks[name]?.status == .running
            await stackAction(name, "pull", [" web Pulling", " web Pulled"] + (wasRunning ? ["Container \(name)-web-1 Recreated"] : []), wasRunning ? .running : nil, ack, id)
        case "downStack": await stackAction(name, "down", ["Container \(name)-web-1 Removed"], .createdFile, ack, id)
        case "deleteStack":
            guard stacks[name] != nil else { return await ack(["ok": false, "msg": "Stack not found"]) }
            runAction(name, verb: "down", lines: ["Container \(name)-web-1 Removed"], final: nil, delete: true, ack: ack, from: id)

        case "serviceStatusList":
            guard let stack = stacks[name] else { return await ack(["ok": false, "msg": "Stack not found"]) }
            let state = stack.status == .running ? "running" : "exited"
            var list: [String: JSONValue] = [:]
            for service in Self.serviceNames(in: stack.composeYAML) {
                list[service] = newer.perContainerStatus
                    ? [["status": .string(state), "name": .string("\(name)-\(service)-1")]]
                    : .string(state)
            }
            await ack(["ok": true, "serviceStatusList": .object(list)])

        case "startService", "stopService", "restartService":
            guard newer.serviceActions else { return } // not in 1.5.0: no handler, no ack
            guard stacks[name] != nil else { return await ack(["ok": false, "msg": "Stack not found"]) }
            await ack(["ok": true, "msg": "Done"])

        case "dockerStats":
            guard newer.dockerStats else { return }
            var stats: [String: JSONValue] = [:]
            for stack in stacks.values where stack.status == .running {
                for service in Self.serviceNames(in: stack.composeYAML) {
                    let container = "\(stack.name)-\(service)-1"
                    stats[container] = .object(["Name": .string(container), "CPUPerc": "1.25%", "MemUsage": "42MiB / 1GiB", "MemPerc": "4.10%"])
                }
            }
            await ack(["ok": true, "dockerStats": .object(stats)])

        case "terminalJoin":
            await ack(["ok": true, "buffer": .string(terminalBuffers[name] ?? "")])

        case "leaveCombinedTerminal":
            leftLogs.append(name)
            unsubscribeLogs(name, id)
            await ack(["ok": true])

        default:
            break
        }
    }

    // MARK: Actions

    private func save(name: String, yaml: String, env: String, isAdd: Bool) -> String? {
        guard StackRef.isValidName(name) else { return "Stack name can only contain [a-z][0-9] _ - only" }
        if isAdd, stacks[name] != nil { return "Stack name already exists" }
        if !isAdd, stacks[name] == nil { return "Stack not found" }
        let status = stacks[name]?.status ?? .createdFile
        stacks[name] = Stack(name: name, status: status, composeYAML: yaml, composeENV: env)
        return nil
    }

    private func stackAction(_ name: String, _ verb: String, _ lines: [String], _ final: StackStatus?, _ ack: @escaping @Sendable (JSONValue) async -> Void, _ id: UUID) async {
        guard stacks[name] != nil else { return await ack(["ok": false, "msg": "Stack not found"]) }
        runAction(name, verb: verb, lines: lines, final: final, ack: ack, from: id)
    }

    /// Streams compose-style output to the requesting connection, then applies the result and acks.
    private func runAction(_ name: String, verb: String, lines: [String], final: StackStatus?, delete: Bool = false,
                           ack: @escaping @Sendable (JSONValue) async -> Void, from id: UUID) {
        let terminal = TerminalName.compose(.local(name))
        let failing = failingStacks.contains(name)
        let step = actionDuration / max(1, lines.count + 1)
        Task {
            await self.writeTerminal(terminal, "$ docker compose \(verb)\r\n", to: id)
            for line in lines {
                try? await Task.sleep(for: step)
                await self.writeTerminal(terminal, line + "\r\n", to: id)
            }
            try? await Task.sleep(for: step)
            if failing {
                await self.writeTerminal(terminal, "Error response from daemon: simulated failure\r\n", to: id)
                await self.finishTerminal(terminal, exitCode: 1, to: id)
                await ack(["ok": false, "msg": .string("Failed to \(verb), please check the terminal output for more information.")])
                return
            }
            self.apply(name, final: final, delete: delete)
            await self.finishTerminal(terminal, exitCode: 0, to: id)
            await ack(["ok": true, "msg": "Done", "msgi18n": true])
            await self.sendStackList()
        }
    }

    private func apply(_ name: String, final: StackStatus?, delete: Bool) {
        if delete {
            stacks[name] = nil
        } else if let final {
            stacks[name]?.status = final
        }
    }

    private func writeTerminal(_ terminal: String, _ data: String, to id: UUID) async {
        terminalBuffers[terminal, default: ""] += data
        await emitAgent(to: id, "terminalWrite", [.string(terminal), .string(data)])
    }

    private func finishTerminal(_ terminal: String, exitCode: Int, to id: UUID) async {
        await emitAgent(to: id, "terminalExit", [.string(terminal), .number(Double(exitCode))])
    }

    // MARK: Logs

    private func subscribeLogs(_ stack: String, _ id: UUID) {
        let terminal = TerminalName.combined(.local(stack))
        if terminalBuffers[terminal] == nil {
            terminalBuffers[terminal] = (0..<6).map { logLine(stack, index: $0) + "\r\n" }.joined()
        }
        logSubscriptions[stack, default: []].insert(id)
        guard logTickers[stack] == nil else { return }
        logTickers[stack] = Task { [weak self] in
            var index = 6
            while !Task.isCancelled {
                guard let interval = await self?.logInterval else { return }
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                await self.emitLog(stack, index: index)
                index += 1
            }
        }
    }

    private func unsubscribeLogs(_ stack: String, _ id: UUID) {
        logSubscriptions[stack]?.remove(id)
        if logSubscriptions[stack]?.isEmpty == true {
            logSubscriptions[stack] = nil
            logTickers.removeValue(forKey: stack)?.cancel()
        }
    }

    private func emitLog(_ stack: String, index: Int) async {
        guard stacks[stack]?.status == .running else { return }
        let line = logLine(stack, index: index) + "\r\n"
        let terminal = TerminalName.combined(.local(stack))
        terminalBuffers[terminal, default: ""] += line
        for id in logSubscriptions[stack] ?? [] {
            await emitAgent(to: id, "terminalWrite", [.string(terminal), .string(line)])
        }
    }

    private func logLine(_ stack: String, index: Int) -> String {
        let services = stacks[stack].map { Self.serviceNames(in: $0.composeYAML) } ?? []
        let service = services.isEmpty ? "web" : services[index % services.count]
        let messages = ["Listening on port 8080", "GET /api/health 200 3ms", "Cache warmed (128 entries)",
                        "Scheduled job finished in 412ms", "GET / 200 12ms", "Connected to database"]
        return "\(stack)-\(service)-1  | \(messages[index % messages.count])"
    }

    // MARK: Pushes

    private func afterLogin(_ id: UUID) async {
        await emit(to: id, "info", [["version": .string(version), "latestVersion": .string(version), "isContainer": true, "primaryHostname": nil]])
        await emit(to: id, "agentList", [["ok": true, "agentList": ["": ["url": "", "username": "", "endpoint": "", "name": "", "updatedName": ""]]]])
        await sendStackList()
    }

    /// Like Dockge's `sendStackList`: every logged-in connection gets the list.
    public func sendStackList() async {
        var list: [String: JSONValue] = [:]
        for stack in stacks.values { list[stack.name] = Self.json(stack, detail: false) }
        for id in authenticated {
            await emitAgent(to: id, "stackList", [["ok": true, "stackList": .object(list), "endpoint": ""]])
        }
    }

    private func emitAgent(to id: UUID, _ event: String, _ args: [JSONValue]) async {
        await emit(to: id, "agent", [.string(event)] + args)
    }

    private func emit(to id: UUID, _ event: String, _ args: [JSONValue]) async {
        await connections[id]?.deliverPacket(.event(event, args))
    }

    private func sendAck(_ reply: JSONValue, id ackID: Int, to id: UUID) async {
        await connections[id]?.deliverPacket(SocketIOPacket(kind: .ack, id: ackID, data: [reply]))
    }

    private func token(for user: String) -> String { "mock-token:\(user):\(tokenGeneration)" }

    // MARK: Helpers

    static func json(_ stack: Stack, detail: Bool) -> JSONValue {
        var object: [String: JSONValue] = [
            "name": .string(stack.name), "status": .number(Double(stack.status.rawValue)), "tags": [],
            "isManagedByDockge": .bool(stack.isManagedByDockge), "composeFileName": "compose.yaml", "endpoint": "",
        ]
        if detail {
            object["composeYAML"] = .string(stack.composeYAML)
            object["composeENV"] = .string(stack.composeENV)
            object["primaryHostname"] = "localhost"
        }
        return .object(object)
    }

    /// Top-level keys under `services:` (two-space indented), enough for mock purposes.
    static func serviceNames(in yaml: String) -> [String] {
        var inServices = false
        var names: [String] = []
        for line in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("services:") { inServices = true; continue }
            guard inServices else { continue }
            if let first = line.first, first != " ", first != "#" { break }
            let trimmed = line.drop(while: { $0 == " " })
            let indent = line.count - trimmed.count
            if indent == 2, trimmed.hasSuffix(":"), !trimmed.hasPrefix("#") {
                names.append(String(trimmed.dropLast()))
            }
        }
        return names
    }
}

// MARK: - Demo data

extension MockDockge {
    /// A valid token for `demo()`'s `demo` account (until `revokeTokens()`).
    public static let demoToken = "mock-token:demo:0"

    /// A believable home server for previews, screenshots and the app's mock mode.
    /// Log in with `demo` / `demo`.
    public static func demo(actionDuration: Duration = .seconds(2)) -> MockDockge {
        func compose(_ services: [(String, String)]) -> String {
            "services:\n" + services.map { "  \($0.0):\n    image: \($0.1)\n    restart: unless-stopped\n" }.joined()
        }
        return MockDockge(
            accounts: ["demo": "demo"],
            stacks: [
                Stack(name: "immich", status: .running, composeYAML: compose([
                    ("immich-server", "ghcr.io/immich-app/immich-server:release"),
                    ("immich-machine-learning", "ghcr.io/immich-app/immich-machine-learning:release"),
                    ("redis", "redis:7"), ("database", "tensorchord/pgvecto-rs:pg16"),
                ]), composeENV: "UPLOAD_LOCATION=/data/photos\nDB_PASSWORD=change-me\n"),
                Stack(name: "jellyfin", status: .running, composeYAML: compose([("jellyfin", "jellyfin/jellyfin:latest")])),
                Stack(name: "paperless", status: .exited, composeYAML: compose([
                    ("webserver", "ghcr.io/paperless-ngx/paperless-ngx:latest"), ("broker", "redis:7"),
                ])),
                Stack(name: "uptime-kuma", status: .running, composeYAML: compose([("uptime-kuma", "louislam/uptime-kuma:1")])),
                Stack(name: "homepage", status: .createdFile, composeYAML: compose([("homepage", "ghcr.io/gethomepage/homepage:latest")])),
            ],
            actionDuration: actionDuration
        )
    }
}

// MARK: - Transport

/// One client connection to a `MockDockge`.
actor MockDockgeTransport: DockgeTransport {
    private let server: MockDockge
    private let id = UUID()
    private var inbox: [String] = []
    private var waiters: [CheckedContinuation<String, any Error>] = []
    private var isClosed = false

    init(server: MockDockge) {
        self.server = server
    }

    func connect(_ request: URLRequest) async throws {
        try await server.accept(self, id: id)
        deliver(EngineIOPacket.open(EngineIOOpen(sid: id.uuidString, pingInterval: 25_000, pingTimeout: 20_000)).encoded)
    }

    func send(_ text: String) async throws {
        guard !isClosed else { throw DockgeError.disconnected("mock: closed") }
        await server.receive(text, from: id)
    }

    func receive() async throws -> String {
        if !inbox.isEmpty { return inbox.removeFirst() }
        if isClosed { throw DockgeError.disconnected("mock: closed") }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    func close() async {
        guard !isClosed else { return }
        await server.remove(id)
        shutDown()
    }

    /// The server dropped this connection.
    func serverClose() {
        shutDown()
    }

    func deliverPacket(_ packet: SocketIOPacket) {
        deliver(EngineIOPacket.message(packet.encoded).encoded)
    }

    private func deliver(_ text: String) {
        guard !isClosed else { return }
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: text)
        } else {
            inbox.append(text)
        }
    }

    private func shutDown() {
        isClosed = true
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(throwing: DockgeError.disconnected("mock: closed")) }
    }
}
