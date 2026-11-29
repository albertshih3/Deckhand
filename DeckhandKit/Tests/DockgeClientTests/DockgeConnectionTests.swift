import Foundation
import Testing
@testable import DockgeClient

@Suite struct DockgeConnectionTests {
    let endpoint = DockgeEndpoint(url: URL(string: "http://10.0.0.2:5001")!)

    /// A connected client. `loggedIn` performs a login first (answered by the fake), and
    /// `version` is pushed as the post-login `info` event.
    func connected(
        loggedIn: Bool = true,
        version: String? = Dockge.supportedVersion,
        _ handler: @escaping @Sendable (String, [JSONValue]) -> [JSONValue]?
    ) async throws -> (DockgeConnection, FakeTransport) {
        let transport = FakeTransport(responder: FakeTransport.ackResponder { event, args in
            if event == "login" && args.first?["username"] == "__fixture__" { return [["ok": true, "token": "fixture"]] }
            return handler(event, args)
        })
        let connection = DockgeConnection(endpoint: endpoint, transport: transport)
        try await connection.connect()
        if loggedIn {
            _ = try await connection.login(username: "__fixture__", password: "x")
            if let version { await transport.emit("info", [["version": .string(version)]]) }
            if version != nil { #expect(await eventually { await connection.serverInfo?.version == version }) }
        }
        return (connection, transport)
    }

    // MARK: Auth

    @Test func loginReturnsToken() async throws {
        let (connection, _) = try await connected(loggedIn: false) { event, _ in event == "login" ? [["ok": true, "token": "jwt"]] : nil }
        #expect(try await connection.login(username: "admin", password: "pw") == .loggedIn(token: "jwt"))
    }

    @Test func loginReportsTwoFactorRequired() async throws {
        let (connection, _) = try await connected(loggedIn: false) { event, args in
            guard event == "login" else { return nil }
            return args.first?["token"] == nil ? [["tokenRequired": true]] : [["ok": true, "token": "jwt2"]]
        }
        #expect(try await connection.login(username: "admin", password: "pw") == .twoFactorRequired)
        #expect(try await connection.login(username: "admin", password: "pw", twoFactorCode: "123456") == .loggedIn(token: "jwt2"))
    }

    @Test func loginFailureThrows() async throws {
        let (connection, _) = try await connected(loggedIn: false) { _, _ in [["ok": false, "msg": "authIncorrectCreds"]] }
        await #expect(throws: DockgeError.authenticationFailed("authIncorrectCreds")) {
            try await connection.login(username: "admin", password: "bad")
        }
    }

    @Test func loginByTokenFailureThrows() async throws {
        let (connection, _) = try await connected(loggedIn: false) { _, _ in [["ok": false, "msg": "authInvalidToken"]] }
        await #expect(throws: DockgeError.authenticationFailed("authInvalidToken")) { try await connection.loginByToken("old") }
    }

    // MARK: Agent wrapping

    @Test func stackActionsGoThroughAgentProxy() async throws {
        let (connection, transport) = try await connected(version: "1.6.0") { event, _ in event == "agent" ? [["ok": true, "msg": "Updated"]] : nil }
        try await connection.updateStack(StackRef(agent: "nas:5001", name: "immich"))
        #expect(await transport.sent.last == #"421["agent","nas:5001","updateStack","immich"]"#)

        try await connection.restartService(.local("immich"), service: "server")
        #expect(await transport.sent.last == #"422["agent","","restartService","immich","server"]"#)
    }

    @Test func deployPassesComposeAndEnv() async throws {
        let (connection, transport) = try await connected { _, _ in [["ok": true]] }
        try await connection.deployStack(.local("web"), composeYAML: "services: {}", composeENV: "A=1", isNew: true)
        #expect(await transport.sent.last == #"421["agent","","deployStack","web","services: {}","A=1",true]"#)
    }

    @Test func serverErrorsThrowWithMessage() async throws {
        let (connection, _) = try await connected { _, _ in [["ok": false, "msg": "Stack not found"]] }
        await #expect(throws: DockgeError.server("Stack not found")) { try await connection.stopStack(.local("ghost")) }
    }

    // MARK: Decoding

    @Test func decodesStackDetail() async throws {
        let (connection, _) = try await connected { _, args in
            guard args.dropFirst().first == "getStack" else { return nil }
            return [[
                "ok": true,
                "stack": [
                    "name": "web", "status": 3, "tags": [], "isManagedByDockge": true,
                    "composeFileName": "compose.yaml", "endpoint": "",
                    "composeYAML": "services:\n  web:\n    image: nginx\n", "composeENV": "PORT=80",
                    "primaryHostname": "localhost",
                ],
            ]]
        }
        let detail = try await connection.stack(.local("web"))
        #expect(detail.name == "web")
        #expect(detail.status == .running)
        #expect(detail.composeYAML.contains("image: nginx"))
        #expect(detail.composeENV == "PORT=80")
    }

    @Test func decodesServiceStatusPerService() async throws {
        // Dockge 1.5.0: one status string per service.
        let (connection, _) = try await connected { _, _ in
            [["ok": true, "serviceStatusList": ["web": "running", "db": "healthy"]]]
        }
        let status = try await connection.serviceStatus(.local("web"))
        #expect(status == ["web": [ServiceContainerStatus(status: "running")], "db": [ServiceContainerStatus(status: "healthy")]])
    }

    @Test func decodesServiceStatus() async throws {
        let (connection, _) = try await connected(version: "1.6.0") { _, _ in
            [["ok": true, "serviceStatusList": ["web": [["status": "healthy", "name": "web-web-1"]]]]]
        }
        let status = try await connection.serviceStatus(.local("web"))
        #expect(status == ["web": [ServiceContainerStatus(status: "healthy", name: "web-web-1")]])
    }

    @Test func decodesDockerStats() async throws {
        let (connection, _) = try await connected(version: "1.6.0") { _, _ in
            [["ok": true, "dockerStats": ["web-web-1": [
                "Name": "web-web-1", "ID": "abc", "CPUPerc": "12.50%", "MemUsage": "10MiB / 1GiB",
                "MemPerc": "0.98%", "NetIO": "1kB / 2kB", "BlockIO": "0B / 0B", "PIDs": "3",
            ]]]]
        }
        let stats = try #require(try await connection.dockerStats()["web-web-1"])
        #expect(stats.cpuPercent == 12.5)
        #expect(stats.memoryPercent == 0.98)
        #expect(stats.memoryUsage == "10MiB / 1GiB")
    }

    @Test func joinLogsReturnsBuffer() async throws {
        let (connection, transport) = try await connected { _, args in
            switch args.dropFirst().first?.stringValue {
            case "getStack": [["ok": true, "stack": ["name": "web", "status": 3]]]
            case "terminalJoin": [["ok": true, "buffer": "hello\r\n"]]
            default: nil
            }
        }
        #expect(try await connection.joinLogs(.local("web")) == "hello\r\n")
        #expect(await transport.sent.last == #"422["agent","","terminalJoin","combined--web"]"#)
    }

    @Test func agentCallsNeedLoginAndFailFast() async throws {
        let (connection, transport) = try await connected(loggedIn: false) { _, _ in nil }
        await #expect(throws: DockgeError.notAuthenticated) { try await connection.requestStackList() }
        #expect(await transport.sent == ["40"])
    }

    @Test func autoLoginCountsAsAuthenticated() async throws {
        let (connection, transport) = try await connected(loggedIn: false) { _, _ in [["ok": true]] }
        await transport.emit("autoLogin", [])
        #expect(await eventually { await connection.isAuthenticated })
        try await connection.requestStackList()
    }

    @Test func newerFeaturesAreGatedOn150() async throws {
        let (connection, transport) = try await connected { _, _ in [["ok": true]] }
        #expect(await connection.capabilities == Dockge.Capabilities(version: "1.5.0"))
        let sent = await transport.sent.count
        await #expect(throws: DockgeError.self) { try await connection.restartService(.local("web"), service: "web") }
        await #expect(throws: DockgeError.self) { _ = try await connection.dockerStats() }
        #expect(await transport.sent.count == sent)
    }

    @Test func preLoginInfoDoesNotEraseVersion() async throws {
        let (connection, transport) = try await connected { _, _ in nil }
        await transport.emit("info", [["primaryHostname": nil]])
        try await Task.sleep(for: .milliseconds(50))
        #expect(await connection.serverInfo?.version == Dockge.supportedVersion)
    }

    // MARK: Events

    @Test func parsesStackListEvent() async throws {
        let (connection, transport) = try await connected(loggedIn: false) { _, _ in nil }
        await transport.emit("agent", ["stackList", [
            "ok": true, "endpoint": "",
            "stackList": [
                "b-app": ["name": "b-app", "status": 4, "isManagedByDockge": true, "composeFileName": "compose.yaml", "endpoint": ""],
                "a-app": ["name": "a-app", "status": 3, "isManagedByDockge": false, "composeFileName": "docker-compose.yml", "endpoint": ""],
            ],
        ]])
        let event = await firstEvent(in: connection.events) { if case .stackList = $0 { true } else { false } }
        guard case .stackList(let agent, let stacks) = event else { Issue.record("no stackList event"); return }
        #expect(agent == "")
        #expect(stacks.map(\.name) == ["a-app", "b-app"])
        #expect(stacks.map(\.status) == [.running, .exited])
        #expect(stacks[0].isManagedByDockge == false)
    }

    @Test func parsesTerminalEvents() async throws {
        let (connection, transport) = try await connected(loggedIn: false) { _, _ in nil }
        await transport.emit("agent", ["terminalWrite", "compose--web", "Pulling\r\n"])
        await transport.emit("agent", ["terminalExit", "compose--web", 0])
        let write = await firstEvent(in: connection.events) { if case .terminalWrite = $0 { true } else { false } }
        #expect(write == .terminalWrite(terminal: "compose--web", data: "Pulling\r\n"))
        let exit = await firstEvent(in: connection.events) { if case .terminalExit = $0 { true } else { false } }
        #expect(exit == .terminalExit(terminal: "compose--web", exitCode: 0))
    }

    @Test func parsesInfoSetupAndAgents() async throws {
        let (connection, transport) = try await connected(loggedIn: false) { _, _ in nil }
        await transport.emit("info", [["version": "1.5.0", "latestVersion": "1.5.0", "isContainer": true, "primaryHostname": nil]])
        await transport.emit("setup", [])
        await transport.emit("agentList", [["ok": true, "agentList": [
            "": ["url": "", "username": "", "endpoint": "", "name": "", "updatedName": ""],
            "nas:5001": ["url": "http://nas:5001", "username": "admin", "endpoint": "nas:5001", "name": "", "updatedName": "NAS"],
        ]]])
        await transport.emit("agentStatus", [["endpoint": "nas:5001", "status": "online"]])

        var received: [DockgeEvent] = []
        for await event in connection.events {
            received.append(event)
            if received.count == 4 { break }
        }
        guard case .info(let info) = received[0] else { Issue.record("expected info"); return }
        #expect(info.version == "1.5.0")
        #expect(info.isContainer == true)
        #expect(received[1] == .needsSetup)
        #expect(received[2] == .agentList([AgentInfo(endpoint: ""), AgentInfo(endpoint: "nas:5001", url: "http://nas:5001", name: "NAS")]))
        #expect(received[3] == .agentStatus(agent: "nas:5001", status: .online))
    }

    @Test func unknownEventsArePassedThrough() async throws {
        let (connection, transport) = try await connected(loggedIn: false) { _, _ in nil }
        await transport.emit("somethingNew", [1])
        let event = await firstEvent(in: connection.events) { _ in true }
        #expect(event == .other(name: "somethingNew", args: [1]))
    }

    @Test func eventsFinishWhenConnectionDrops() async throws {
        let (connection, transport) = try await connected(loggedIn: false) { _, _ in nil }
        await transport.drop()
        var iterator = connection.events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    // MARK: Helpers

    @Test func validatesStackNames() {
        #expect(StackRef.isValidName("my-app_2"))
        #expect(!StackRef.isValidName("My-App"))
        #expect(!StackRef.isValidName("a b"))
        #expect(!StackRef.isValidName(""))
    }

    @Test func terminalNames() {
        #expect(TerminalName.compose(.local("web")) == "compose--web")
        #expect(TerminalName.combined(StackRef(agent: "nas:5001", name: "web")) == "combined-nas:5001-web")
    }

    @Test func cloudflareHeaders() {
        #expect(DockgeEndpoint.cloudflareAccessHeaders(clientID: "id", clientSecret: "s") == ["CF-Access-Client-Id": "id", "CF-Access-Client-Secret": "s"])
    }
}
