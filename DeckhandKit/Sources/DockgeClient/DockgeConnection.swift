import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where and how to reach a Dockge server.
public struct DockgeEndpoint: Sendable, Hashable {
    /// The Dockge web UI URL, e.g. `http://192.168.1.10:5001` or `https://dockge.example.com`.
    public var url: URL
    /// Extra headers on the WebSocket upgrade, e.g. Cloudflare Access service-token headers.
    public var headers: [String: String]

    public init(url: URL, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }

    /// Headers for a Cloudflare Access service token.
    public static func cloudflareAccessHeaders(clientID: String, clientSecret: String) -> [String: String] {
        ["CF-Access-Client-Id": clientID, "CF-Access-Client-Secret": clientSecret]
    }
}

public enum LoginOutcome: Sendable, Hashable {
    /// Logged in. Keep the token for `loginByToken`.
    case loggedIn(token: String)
    /// The account has 2FA: call `login` again with the current TOTP code.
    case twoFactorRequired
}

/// Typed access to Dockge's Socket.IO API over one connection.
///
/// A connection doesn't reconnect by itself: when `events` finishes, create a new
/// `DockgeConnection` and log in again (`loginByToken`).
public actor DockgeConnection {
    /// Timeout for quick request/response calls.
    public static let defaultTimeout: Duration = .seconds(20)

    public nonisolated let endpoint: DockgeEndpoint
    /// Server pushes. Finishes when the connection closes. Single consumer.
    public nonisolated let events: AsyncStream<DockgeEvent>

    private let socket: SocketIOClient
    private let eventSink: AsyncStream<DockgeEvent>.Continuation
    private var pumpTask: Task<Void, Never>?

    /// Whether this connection has logged in. Dockge silently drops agent calls from
    /// sockets that haven't, so those calls fail fast locally instead of timing out.
    public private(set) var isAuthenticated = false
    /// The latest `info` Dockge sent. `version` is only filled in after login.
    public private(set) var serverInfo: ServerInfo?
    /// What the connected Dockge supports, from `serverInfo.version`.
    public var capabilities: Dockge.Capabilities { Dockge.Capabilities(version: serverInfo?.version) }

    public init(endpoint: DockgeEndpoint, transport: any DockgeTransport = makeDefaultTransport()) {
        self.endpoint = endpoint
        self.socket = SocketIOClient(url: endpoint.url, headers: endpoint.headers, transport: transport)
        (events, eventSink) = AsyncStream.makeStream(of: DockgeEvent.self, bufferingPolicy: .unbounded)
    }

    // MARK: Connection

    public func connect(timeout: Duration = .seconds(15)) async throws {
        let socketEvents = socket.events
        let sink = eventSink
        pumpTask = Task { [weak self] in
            for await raw in socketEvents {
                let event = DockgeEvent(raw)
                await self?.observe(event)
                sink.yield(event)
            }
            sink.finish()
        }
        do {
            try await socket.connect(timeout: timeout)
        } catch {
            sink.finish()
            throw error
        }
    }

    public func disconnect() async {
        await socket.disconnect()
    }

    public var state: SocketIOClient.State {
        get async { await socket.state }
    }

    /// Why the connection closed, if it closed unexpectedly.
    public var closeReason: DockgeError? {
        get async { await socket.closeReason }
    }

    // MARK: Auth

    /// Creates the first admin account on a fresh Dockge (`needsSetup`).
    public func setup(username: String, password: String) async throws {
        let reply = try await request("setup", [.string(username), .string(password)])
        try Self.requireOK(reply)
    }

    public func login(username: String, password: String, twoFactorCode: String? = nil) async throws -> LoginOutcome {
        var data: [String: JSONValue] = ["username": .string(username), "password": .string(password)]
        if let twoFactorCode { data["token"] = .string(twoFactorCode) }
        let reply = try await request("login", [.object(data)])
        if reply["tokenRequired"]?.boolValue == true { return .twoFactorRequired }
        if reply["ok"]?.boolValue == true, let token = reply["token"]?.stringValue {
            isAuthenticated = true
            return .loggedIn(token: token)
        }
        throw DockgeError.authenticationFailed(reply["msg"]?.stringValue ?? "Login failed")
    }

    /// Logs in with a token from `login`. Fails once the password has changed.
    public func loginByToken(_ token: String) async throws {
        let reply = try await request("loginByToken", [.string(token)])
        guard reply["ok"]?.boolValue == true else {
            throw DockgeError.authenticationFailed(reply["msg"]?.stringValue ?? "Invalid token")
        }
        isAuthenticated = true
    }

    // MARK: Stacks

    /// Asks Dockge to push a fresh `.stackList` event.
    public func requestStackList(agent: String = "") async throws {
        _ = try await agentRequest(agent, "requestStackList")
    }

    /// The stack with its compose file and `.env`.
    ///
    /// Side effect (Dockge behaviour): this also subscribes the connection to the stack's
    /// log terminal; call `leaveLogs(_:)` when you no longer need logs.
    public func stack(_ ref: StackRef) async throws -> StackDetail {
        let reply = try await agentRequest(ref.agent, "getStack", [.string(ref.name)])
        guard let stack = reply["stack"] else { throw DockgeError.unexpectedResponse("getStack: missing stack") }
        var detail = try stack.decode(StackDetail.self)
        detail.summary.agent = ref.agent
        return detail
    }

    /// Saves the compose file and `.env` without deploying.
    public func saveStack(_ ref: StackRef, composeYAML: String, composeENV: String, isNew: Bool) async throws {
        _ = try await agentRequest(ref.agent, "saveStack", [.string(ref.name), .string(composeYAML), .string(composeENV), .bool(isNew)])
    }

    /// Saves and runs `docker compose up -d`. Waits for the action to finish.
    public func deployStack(_ ref: StackRef, composeYAML: String, composeENV: String, isNew: Bool) async throws {
        _ = try await agentRequest(ref.agent, "deployStack", [.string(ref.name), .string(composeYAML), .string(composeENV), .bool(isNew)], timeout: nil)
    }

    public func startStack(_ ref: StackRef) async throws { try await stackAction("startStack", ref) }
    public func stopStack(_ ref: StackRef) async throws { try await stackAction("stopStack", ref) }
    public func restartStack(_ ref: StackRef) async throws { try await stackAction("restartStack", ref) }
    /// `docker compose pull`, then `up -d --remove-orphans` if the stack is running.
    public func updateStack(_ ref: StackRef) async throws { try await stackAction("updateStack", ref) }
    /// `docker compose down`.
    public func downStack(_ ref: StackRef) async throws { try await stackAction("downStack", ref) }
    /// `docker compose down` and deletes the stack directory.
    public func deleteStack(_ ref: StackRef) async throws { try await stackAction("deleteStack", ref) }

    // MARK: Services & stats
    //
    // Per-service actions and dockerStats need a Dockge newer than 1.5.0; check `capabilities`.
    // On 1.5.0 they throw `.unsupported` without contacting the server.

    /// Containers per service name.
    public func serviceStatus(_ ref: StackRef) async throws -> [String: [ServiceContainerStatus]] {
        let reply = try await agentRequest(ref.agent, "serviceStatusList", [.string(ref.name)])
        return try ServiceContainerStatus.decodeList(reply["serviceStatusList"] ?? .object([:]))
    }

    public func startService(_ ref: StackRef, service: String) async throws { try await serviceAction("startService", ref, service) }
    public func stopService(_ ref: StackRef, service: String) async throws { try await serviceAction("stopService", ref, service) }
    public func restartService(_ ref: StackRef, service: String) async throws { try await serviceAction("restartService", ref, service) }

    /// `docker stats` for every container on the agent, keyed by container name.
    public func dockerStats(agent: String = "") async throws -> [String: ContainerStats] {
        try require(capabilities.dockerStats, "dockerStats")
        let reply = try await agentRequest(agent, "dockerStats", [], timeout: .seconds(60))
        return try (reply["dockerStats"] ?? .object([:])).decode([String: ContainerStats].self)
    }

    // MARK: Terminals

    /// The current buffer of a server-side terminal (e.g. `TerminalName.compose(ref)`).
    /// Live output arrives as `.terminalWrite` events.
    public func terminalBuffer(_ terminal: String, agent: String = "") async throws -> String {
        let reply = try await agentRequest(agent, "terminalJoin", [.string(terminal)])
        return reply["buffer"]?.stringValue ?? ""
    }

    /// Subscribes to a stack's logs (`docker compose logs -f --tail 100`) and returns the
    /// current buffer. Further output arrives as `.terminalWrite` for `TerminalName.combined(ref)`.
    public func joinLogs(_ ref: StackRef) async throws -> String {
        _ = try await stack(ref)
        return try await terminalBuffer(TerminalName.combined(ref), agent: ref.agent)
    }

    /// Stops receiving a stack's logs.
    public func leaveLogs(_ ref: StackRef) async throws {
        _ = try await agentRequest(ref.agent, "leaveCombinedTerminal", [.string(ref.name)])
    }

    // MARK: Plumbing

    private func stackAction(_ event: String, _ ref: StackRef) async throws {
        // Compose actions ack only when they finish (image pulls can take minutes).
        _ = try await agentRequest(ref.agent, event, [.string(ref.name)], timeout: nil)
    }

    private func serviceAction(_ event: String, _ ref: StackRef, _ service: String) async throws {
        try require(capabilities.serviceActions, event)
        _ = try await agentRequest(ref.agent, event, [.string(ref.name), .string(service)], timeout: nil)
    }

    private func observe(_ event: DockgeEvent) {
        switch event {
        case .info(let info):
            // Pre-login info omits the version; don't let it erase a known one.
            if info.version != nil || serverInfo == nil { serverInfo = info }
        case .autoLogin:
            isAuthenticated = true
        default:
            break
        }
    }

    private func require(_ supported: Bool, _ feature: String) throws {
        guard supported else { throw DockgeError.unsupported("\(feature) needs a newer Dockge than \(serverInfo?.version ?? "this server")") }
    }

    private func request(_ event: String, _ args: [JSONValue], timeout: Duration? = defaultTimeout) async throws -> JSONValue {
        let reply = try await socket.emitWithAck(event, args, timeout: timeout)
        guard let first = reply.first else { throw DockgeError.unexpectedResponse("\(event): empty acknowledgement") }
        return first
    }

    /// Every stack/terminal call goes through Dockge's agent proxy: `("agent", endpoint, event, ...args)`.
    private func agentRequest(_ agent: String, _ event: String, _ args: [JSONValue] = [], timeout: Duration? = defaultTimeout) async throws -> JSONValue {
        guard isAuthenticated else { throw DockgeError.notAuthenticated }
        let reply = try await request("agent", [.string(agent), .string(event)] + args, timeout: timeout)
        try Self.requireOK(reply)
        return reply
    }

    private static func requireOK(_ reply: JSONValue) throws {
        guard reply["ok"]?.boolValue == true else {
            throw DockgeError.server(reply["msg"]?.stringValue ?? "Dockge reported an error")
        }
    }
}
