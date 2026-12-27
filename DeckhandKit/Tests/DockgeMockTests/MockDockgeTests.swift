import Foundation
import Testing
import DockgeClient
@testable import DockgeMock

@Suite struct MockDockgeTests {
    let endpoint = DockgeEndpoint(url: URL(string: "http://mock.local:5001")!)

    func connection(to server: MockDockge) -> DockgeConnection {
        DockgeConnection(endpoint: endpoint, transport: server.makeTransport())
    }

    @Test func loginThenStackListArrives() async throws {
        let server = MockDockge.demo(actionDuration: .milliseconds(20))
        let connection = connection(to: server)
        try await connection.connect()
        #expect(try await connection.login(username: "demo", password: "demo") == .loggedIn(token: "mock-token:demo:0"))

        for await event in connection.events {
            if case .stackList(_, let stacks) = event {
                #expect(stacks.map(\.name) == ["homepage", "immich", "ix-plex", "jellyfin", "paperless", "uptime-kuma"])
                break
            }
        }
        #expect(await connection.serverInfo?.version == Dockge.supportedVersion)
    }

    @Test func agentCallsBeforeLoginGetNoAck() async throws {
        let server = MockDockge()
        let connection = connection(to: server)
        try await connection.connect()
        // The client fails fast locally; the mock never sees the call.
        await #expect(throws: DockgeError.notAuthenticated) { try await connection.requestStackList() }
        #expect(await server.receivedEvents.isEmpty)
    }

    @Test func twoFactorFlow() async throws {
        let server = MockDockge(twoFactorCode: "123456")
        let connection = connection(to: server)
        try await connection.connect()
        #expect(try await connection.login(username: "admin", password: "password") == .twoFactorRequired)
        await #expect(throws: DockgeError.authenticationFailed("authInvalidToken")) {
            try await connection.login(username: "admin", password: "password", twoFactorCode: "000000")
        }
        guard case .loggedIn = try await connection.login(username: "admin", password: "password", twoFactorCode: "123456") else {
            Issue.record("expected login")
            return
        }
    }

    @Test func revokedTokensAreRejected() async throws {
        let server = MockDockge()
        let first = connection(to: server)
        try await first.connect()
        guard case .loggedIn(let token) = try await first.login(username: "admin", password: "password") else { return }
        await server.revokeTokens()

        let second = connection(to: server)
        try await second.connect()
        await #expect(throws: DockgeError.self) { try await second.loginByToken(token) }
    }

    @Test func saveRejectsWhatDockgeRejects() async throws {
        let server = MockDockge(actionDuration: .milliseconds(20))
        let connection = connection(to: server)
        try await connection.connect()
        _ = try await connection.login(username: "admin", password: "password")
        let ref = StackRef.local("app")
        await #expect(throws: DockgeError.server("Tabs are not allowed as indentation at line 2, column 1")) {
            try await connection.saveStack(ref, composeYAML: "services:\n\tweb:\n", composeENV: "", isNew: true)
        }
        await #expect(throws: DockgeError.server("Invalid .env format")) {
            try await connection.saveStack(ref, composeYAML: "services:\n  web:\n    image: x\n", composeENV: "JUSTTEXT", isNew: true)
        }
        await #expect(throws: DockgeError.server("Stack name can only contain [a-z][0-9] _ - only")) {
            try await connection.saveStack(.local("Bad Name"), composeYAML: "services: {}\n", composeENV: "", isNew: true)
        }
        #expect(await server.stacks.isEmpty)
    }

    @Test func stackLifecycle() async throws {
        let server = MockDockge(actionDuration: .milliseconds(20))
        let connection = connection(to: server)
        try await connection.connect()
        _ = try await connection.login(username: "admin", password: "password")
        let ref = StackRef.local("web")
        let terminal = TerminalName.compose(ref)
        let output = TerminalOutputBox()
        let collector = Task {
            for await event in connection.events {
                if case .terminalWrite(let name, let data) = event { await output.append(data, for: name) }
            }
        }
        defer { collector.cancel() }
        let yaml = "services:\n  web:\n    image: nginx:alpine\n  cache:\n    image: redis\n"

        try await connection.deployStack(ref, composeYAML: yaml, composeENV: "A=1", isNew: true)
        #expect(await server.stacks["web"]?.status == .running)
        #expect(try await connection.serviceStatus(ref) == ["web": [ServiceContainerStatus(status: "running")], "cache": [ServiceContainerStatus(status: "running")]])
        // Like Dockge, the terminal is deleted when its compose process exits.
        #expect(try await connection.terminalBuffer(terminal).isEmpty)
        #expect(await eventually { await output.text(for: terminal).contains("docker compose up") })
        let deployOutput = await output.text(for: terminal)
        #expect(deployOutput.contains("docker compose up"))
        // A first deploy pulls, then creates and starts: realistic enough for the progress parser.
        var tracker = ComposeProgressTracker(plan: .apply)
        tracker.feed(deployOutput)
        #expect(tracker.progress.phase == .starting)
        #expect(tracker.progress.containers == 2)
        #expect(tracker.progress.fraction == 1)

        try await connection.stopStack(ref)
        #expect(await server.stacks["web"]?.status == .exited)
        try await connection.updateStack(ref) // pulls only: stays exited
        #expect(await server.stacks["web"]?.status == .exited)
        try await connection.startStack(ref)
        let beforeUpdate = await output.text(for: terminal).count
        try await connection.updateStack(ref)
        #expect(await server.stacks["web"]?.status == .running)
        // Update of a running stack: compose pull, then up (recreating the containers).
        #expect(await eventually { await output.text(for: terminal).count > beforeUpdate })
        var update = ComposeProgressTracker(plan: .pullThenApply)
        let updateOutput = await output.text(for: terminal)
        let start = updateOutput.range(of: "$ docker compose pull", options: .backwards)?.lowerBound ?? updateOutput.startIndex
        update.feed(String(updateOutput[start...]))
        #expect(update.progress.fraction == 1)
        #expect(update.text.contains("[+] Pulling 2/2"))
        #expect(try await connection.terminalBuffer(terminal).isEmpty)

        await #expect(throws: DockgeError.server("Stack name already exists")) {
            try await connection.saveStack(ref, composeYAML: yaml, composeENV: "", isNew: true)
        }
        try await connection.saveStack(ref, composeYAML: yaml, composeENV: "A=2", isNew: false)
        #expect(try await connection.stack(ref).composeENV == "A=2")

        try await connection.downStack(ref)
        #expect(await server.stacks["web"]?.status == .createdFile)
        try await connection.deleteStack(ref)
        #expect(await server.stacks["web"] == nil)
    }

    @Test func failingActionReportsErrorAndOutput() async throws {
        let server = MockDockge.demo(actionDuration: .milliseconds(20))
        await server.setFailing("jellyfin")
        let connection = connection(to: server)
        try await connection.connect()
        _ = try await connection.login(username: "demo", password: "demo")
        let terminal = TerminalName.compose(.local("jellyfin"))
        let output = TerminalOutputBox()
        let collector = Task {
            for await event in connection.events {
                if case .terminalWrite(let name, let data) = event { await output.append(data, for: name) }
            }
        }
        defer { collector.cancel() }
        await #expect(throws: DockgeError.self) { try await connection.updateStack(.local("jellyfin")) }
        #expect(await eventually { await output.text(for: terminal).contains("simulated failure") })
        #expect(await output.text(for: terminal).contains("simulated failure"))
        // The failed process exited, so its terminal is gone.
        #expect(try await connection.terminalBuffer(terminal).isEmpty)
    }

    @Test func newerVersionEnablesServiceActionsAndStats() async throws {
        let server = MockDockge.demo(actionDuration: .milliseconds(20))
        await server.setVersion("1.6.0")
        let connection = connection(to: server)
        try await connection.connect()
        _ = try await connection.login(username: "demo", password: "demo")
        #expect(await eventually { await connection.capabilities.serviceActions })
        try await connection.restartService(.local("jellyfin"), service: "jellyfin")
        #expect(try await connection.dockerStats()["jellyfin-jellyfin-1"]?.cpuPercent == 1.25)
        #expect(try await connection.serviceStatus(.local("jellyfin"))["jellyfin"]?.first?.name == "jellyfin-jellyfin-1")
    }

    @Test func droppingConnectionsEndsEventStreams() async throws {
        let server = MockDockge()
        let connection = connection(to: server)
        try await connection.connect()
        await server.dropAllConnections()
        var iterator = connection.events.makeAsyncIterator()
        while let _ = await iterator.next() {}
        #expect(await connection.state == .closed)
    }

    @Test func unreachableServerFailsToConnect() async {
        let server = MockDockge()
        await server.setReachable(false)
        await #expect(throws: DockgeError.self) { try await connection(to: server).connect() }
    }

    @Test func parsesServiceNames() {
        let yaml = "version: '3'\nservices:\n  web:\n    image: x\n    ports:\n      - 80:80\n  # comment\n  db:\n    image: y\nvolumes:\n  data:\n"
        #expect(MockDockge.serviceNames(in: yaml) == ["web", "db"])
    }
}

func eventually(timeout: Duration = .seconds(2), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}


/// Records the terminal writes a connection receives, per terminal name.
actor TerminalOutputBox {
    private var outputs: [String: String] = [:]

    func append(_ text: String, for terminal: String) {
        outputs[terminal, default: ""] += text
    }

    func text(for terminal: String) -> String {
        outputs[terminal] ?? ""
    }
}
