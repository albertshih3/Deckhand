import Foundation
import Testing
@testable import DockgeClient

/// Connects and logs in, creating the admin first when `DECKHAND_IT_SETUP=1` and Dockge is fresh.
func loggedInConnection(_ env: IntegrationEnvironment) async throws -> (DockgeConnection, token: String) {
    let connection = env.makeConnection()
    try await connection.connect()
    let username = try #require(env.username)
    let password = try #require(env.password)
    if env.allowSetup {
        // Fails harmlessly with "already initialized" on later runs.
        try? await connection.setup(username: username, password: password)
    }
    guard case .loggedIn(let token) = try await connection.login(username: username, password: password) else {
        throw DockgeError.authenticationFailed("integration account must not use 2FA")
    }
    // The post-login info event carries the version, which decides capabilities.
    let deadline = ContinuousClock.now + .seconds(10)
    while await connection.serverInfo?.version == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
    }
    return (connection, token)
}

/// Read-only: safe against a real instance.
@Suite(.serialized, .enabled(if: IntegrationEnvironment.hasCredentials, "Set DECKHAND_IT_URL, _USERNAME and _PASSWORD to run"))
struct LiveReadOnlyTests {
    let env = IntegrationEnvironment.current!

    @Test func loginPushesInfoAndStackList() async throws {
        let (connection, _) = try await loggedInConnection(env)
        defer { Task { await connection.disconnect() } }

        var version: String?
        var gotStackList = false
        for await event in connection.events {
            switch event {
            case .info(let info) where info.version != nil: version = info.version
            case .stackList: gotStackList = true
            default: break
            }
            if version != nil && gotStackList { break }
        }
        #expect(gotStackList)
        #expect(version == Dockge.supportedVersion, "Dockge \(version ?? "?") isn't the supported version \(Dockge.supportedVersion)")
    }

    @Test func tokenLoginWorksOnANewConnection() async throws {
        let (first, token) = try await loggedInConnection(env)
        await first.disconnect()

        let second = env.makeConnection()
        try await second.connect()
        try await second.loginByToken(token)
        try await second.requestStackList()
        await second.disconnect()
    }

    @Test func badTokenIsRejected() async throws {
        let connection = env.makeConnection()
        try await connection.connect()
        await #expect(throws: DockgeError.self) { try await connection.loginByToken("not-a-jwt") }
        await connection.disconnect()
    }

    @Test func callsNeedLogin() async throws {
        let connection = env.makeConnection()
        try await connection.connect()
        await #expect(throws: DockgeError.notAuthenticated) { try await connection.requestStackList() }
        await connection.disconnect()
    }

    @Test func versionAndCapabilities() async throws {
        let (connection, _) = try await loggedInConnection(env)
        defer { Task { await connection.disconnect() } }
        let capabilities = await connection.capabilities
        if capabilities.dockerStats {
            _ = try await connection.dockerStats()
        } else {
            await #expect(throws: DockgeError.self) { _ = try await connection.dockerStats() }
        }
    }
}

/// Creates, changes and deletes a throwaway `deckhand-it-*` stack.
@Suite(.serialized, .enabled(if: IntegrationEnvironment.isDestructive, "Set DECKHAND_IT_DESTRUCTIVE=1 (plus credentials) to run"))
struct LiveStackLifecycleTests {
    let env = IntegrationEnvironment.current!

    static let compose = """
    services:
      web:
        image: nginx:alpine
        restart: unless-stopped
    """

    @Test func fullLifecycle() async throws {
        let (connection, _) = try await loggedInConnection(env)
        let ref = StackRef.local("deckhand-it-\(UInt32.random(in: 0...UInt32.max))")
        let events = Collector(connection.events)

        // Refuse to run next to leftovers from an earlier run, so cleanup stays obvious.
        try await connection.requestStackList()
        let stacks = try #require(await events.first(timeout: .seconds(10)) { if case .stackList = $0 { true } else { false } })
        if case .stackList(_, let list) = stacks {
            let leftovers = list.map(\.name).filter { $0.hasPrefix("deckhand-it-") }
            try #require(leftovers.isEmpty, "Leftover integration stacks: \(leftovers). Delete them in Dockge and re-run.")
        }

        do {
            // Deploy streams compose output, then acks.
            try await connection.deployStack(ref, composeYAML: Self.compose, composeENV: "IT=1\n", isNew: true)
            #expect(await events.contains { if case .terminalWrite(let name, _) = $0 { name == TerminalName.compose(ref) } else { false } })

            let detail = try await connection.stack(ref)
            #expect(detail.composeYAML.contains("nginx:alpine"))
            #expect(detail.composeENV.contains("IT=1"))

            let services = try await connection.serviceStatus(ref)
            #expect(services["web"]?.isEmpty == false)

            let logs = try await connection.joinLogs(ref)
            _ = logs // may be empty this early; the call itself must succeed
            try await connection.leaveLogs(ref)

            if await connection.capabilities.serviceActions {
                try await connection.restartService(ref, service: "web")
            }
            try await connection.stopStack(ref)
            try await connection.startStack(ref)
            try await connection.restartStack(ref)
            try await connection.updateStack(ref)

            try await connection.saveStack(ref, composeYAML: Self.compose, composeENV: "IT=2\n", isNew: false)
            #expect(try await connection.stack(ref).composeENV.contains("IT=2"))

            await #expect(throws: DockgeError.self) {
                try await connection.saveStack(ref, composeYAML: Self.compose, composeENV: "", isNew: true)
            }

            try await connection.downStack(ref)
        } catch {
            try? await connection.deleteStack(ref)
            await connection.disconnect()
            throw error
        }

        try await connection.deleteStack(ref)
        await connection.disconnect()
    }
}

/// Buffers a connection's events so tests can look back at what arrived.
actor Collector {
    private var received: [DockgeEvent] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<DockgeEvent>) {
        task = nil
        Task { await self.start(stream) }
    }

    private func start(_ stream: AsyncStream<DockgeEvent>) {
        task = Task {
            for await event in stream { self.append(event) }
        }
    }

    private func append(_ event: DockgeEvent) { received.append(event) }

    func contains(_ predicate: @Sendable (DockgeEvent) -> Bool) -> Bool { received.contains(where: predicate) }

    func first(timeout: Duration, where predicate: @Sendable (DockgeEvent) -> Bool) async -> DockgeEvent? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let match = received.first(where: predicate) { return match }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}
