import Foundation
import Testing
import DockgeMock
@testable import DeckhandKit

@MainActor
@Suite struct ServerSessionTests {
    let config = ServerConfig(name: "Home", endpoints: [
        EndpointConfig(kind: .local, url: URL(string: "http://192.168.1.10:5001")!, wifiNames: ["HomeNet"]),
        EndpointConfig(kind: .remote, url: URL(string: "https://dockge.example.com")!),
    ])

    func makeSession(server: MockDockge, secrets: InMemorySecretStore = InMemorySecretStore(), snapshots: InMemorySnapshotStore = InMemorySnapshotStore(), token: String? = nil, now: @escaping @Sendable () -> Date = { Date() }) -> ServerSession {
        if let token { try? secrets.set(token, for: .dockgeToken(server: config.id)) }
        var dependencies = ServerSession.Dependencies.mock(server, secrets: secrets, backoff: Backoff(initial: .milliseconds(20), maximum: .milliseconds(100), jitter: 0))
        dependencies.snapshots = snapshots
        dependencies.now = now
        return ServerSession(config: config, dependencies: dependencies)
    }

    func until(_ condition: @MainActor () -> Bool, timeout: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func untilAsync(_ condition: () async -> Bool, timeout: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    @Test func withoutTokenAsksForLoginThenConnects() async throws {
        let server = MockDockge.demo(actionDuration: .milliseconds(20))
        let secrets = InMemorySecretStore()
        let session = makeSession(server: server, secrets: secrets)
        session.start()
        #expect(await until { session.phase == .needsLogin(nil) })

        #expect(try await session.login(username: "demo", password: "demo") == .loggedIn(token: MockDockge.demoToken))
        #expect(try secrets.string(for: .dockgeToken(server: config.id)) == MockDockge.demoToken)
        #expect(await until { session.isConnected && session.stacks.count == 6 })
        #expect(session.resolution?.reason == .wifiRuleMatched("HomeNet"))
        #expect(session.serverInfo?.version == Dockge.supportedVersion)
        #expect(session.capabilities.serviceActions == false)
    }

    @Test func waitsForASlowStackList() async throws {
        let server = MockDockge.demo(actionDuration: .milliseconds(20))
        await server.setSlowness(.milliseconds(300))
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected })
        #expect(session.hasReceivedStackList == false)
        #expect(session.stacks.isEmpty)
        #expect(await until { session.hasReceivedStackList })
        #expect(session.stacks.count == 6)
    }

    @Test func tellsPartlyRunningStacksApart() async throws {
        let server = MockDockge.demo(actionDuration: .milliseconds(20))
        await server.setStoppedServices(["redis"], in: "immich")
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        let immich = StackRef.local("immich")
        #expect(await until { session.health[immich] != nil })
        #expect(session.health[immich] == StackHealth(running: 3, total: 4))
        #expect(session.health[immich]?.isPartial == true)
        #expect(session.health[.local("jellyfin")]?.isPartial == false)
        #expect(session.health[.local("paperless")] == nil) // not running

        // Restarting brings every service back.
        try await session.withConnection { try await $0.restartStack(immich) }
        #expect(await until { session.health[immich]?.isPartial == false })
    }

    @Test func listsStacksOnAgents() async throws {
        let server = MockDockge.demo(actionDuration: .milliseconds(20))
        await server.addAgent(endpoint: "nas.local:5001", name: "NAS", stacks: [
            .init(name: "plex", status: .running, composeYAML: "services:\n  plex:\n    image: plexinc/pms-docker\n"),
        ])
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.stacksByAgent["nas.local:5001"]?.count == 1 && session.agents.count == 2 })
        let plex = StackRef(agent: "nas.local:5001", name: "plex")
        #expect(session.stacks.contains { $0.ref == plex })
        #expect(try await session.stackDetail(plex).composeYAML.contains("plexinc"))

        // Create on the agent.
        let app = StackRef(agent: "nas.local:5001", name: "app")
        try await session.withConnection { try await $0.saveStack(app, composeYAML: "services:\n  web:\n    image: nginx\n", composeENV: "", isNew: true) }
        #expect(await until { session.stacksByAgent["nas.local:5001"]?.contains { $0.name == "app" } == true })
        #expect(await server.stacks["app"] == nil) // not on the main server
    }

    @Test func wrongPasswordThrowsAndStoresNothing() async throws {
        let secrets = InMemorySecretStore()
        let session = makeSession(server: .demo(), secrets: secrets)
        await #expect(throws: DockgeError.authenticationFailed("authIncorrectCreds")) {
            try await session.login(username: "demo", password: "nope")
        }
        #expect(secrets.count == 0)
    }

    @Test func twoFactorLogin() async throws {
        let server = MockDockge(accounts: ["admin": "pw"], twoFactorCode: "424242")
        let session = makeSession(server: server)
        #expect(try await session.login(username: "admin", password: "pw") == .twoFactorRequired)
        guard case .loggedIn = try await session.login(username: "admin", password: "pw", twoFactorCode: "424242") else {
            Issue.record("expected login")
            return
        }
        #expect(await until { session.isConnected })
    }

    @Test func storedTokenConnectsAndSavesSnapshot() async throws {
        let snapshots = InMemorySnapshotStore()
        let session = makeSession(server: .demo(), snapshots: snapshots, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected && !session.stacks.isEmpty })
        #expect(snapshots.load(server: config.id)?.stacksByAgent[""]?.count == 6)
        #expect(session.isShowingSnapshot == false)
    }

    @Test func showsSnapshotBeforeConnecting() async throws {
        let snapshots = InMemorySnapshotStore()
        snapshots.save(StackSnapshot(savedAt: Date(timeIntervalSince1970: 0), stacksByAgent: ["": [StackSummary(name: "old", status: .running)]]), server: config.id)
        let session = makeSession(server: .demo(), snapshots: snapshots, token: MockDockge.demoToken)
        #expect(session.isShowingSnapshot)
        #expect(session.stacks.map(\.name) == ["old"])

        session.start()
        #expect(await until { !session.isShowingSnapshot })
        #expect(session.stacks.map(\.name).contains("immich"))
    }

    @Test func revokedTokenAsksForLoginAndForgetsToken() async throws {
        let server = MockDockge.demo()
        await server.revokeTokens()
        let secrets = InMemorySecretStore()
        let session = makeSession(server: server, secrets: secrets, token: MockDockge.demoToken)
        session.start()
        #expect(await until { if case .needsLogin(let message) = session.phase { message != nil } else { false } })
        #expect(try secrets.string(for: .dockgeToken(server: config.id)) == nil)
    }

    @Test func reconnectsAfterConnectionDrops() async throws {
        let server = MockDockge.demo()
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected })
        #expect(await server.connectionCount == 1)

        await server.dropAllConnections()
        #expect(await until { !session.isConnected })
        #expect(await until { session.isConnected })
        #expect(await server.connectionCount == 2)
    }

    @Test func retriesWhileUnreachable() async throws {
        let server = MockDockge.demo()
        await server.setReachable(false)
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { if case .waitingToRetry(let attempt, _) = session.phase { attempt >= 2 } else { false } })

        await server.setReachable(true)
        #expect(await until { session.isConnected })
    }

    @Test func actionsUpdateStacksAndStreamOutput() async throws {
        let server = MockDockge.demo(actionDuration: .milliseconds(30))
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected && !session.stacks.isEmpty })

        let ref = StackRef.local("paperless")
        let output = session.terminal(TerminalName.compose(ref))
        let collected = Task {
            var lines: [TerminalEvent] = []
            for await event in output {
                lines.append(event)
                if case .exit = event { break }
            }
            return lines
        }
        try await session.withConnection { try await $0.startStack(ref) }

        let events = await collected.value
        #expect(events.contains(.output("$ docker compose up -d --remove-orphans\r\n")))
        #expect(events.last == .exit(code: 0))
        #expect(await until { session.stacks.first { $0.name == "paperless" }?.status == .running })
    }

    @Test func withConnectionRequiresConnection() async {
        let session = makeSession(server: .demo())
        await #expect(throws: DockgeError.notConnected) { try await session.refresh() }
    }

    @Test func networkChangeReconnects() async throws {
        let server = MockDockge.demo()
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected })
        session.networkDidChange()
        #expect(await until { session.isConnected })
        #expect(await server.connectionCount >= 2)
    }

    @Test func updatingConfigReconnects() async throws {
        let server = MockDockge.demo()
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected })
        var edited = config
        edited.selectionMode = .remote
        session.update(config: edited)
        #expect(await until { session.resolution?.reason == .manualOverride && session.isConnected })
    }

    @Test func logoutForgetsEverything() async throws {
        let secrets = InMemorySecretStore()
        let snapshots = InMemorySnapshotStore()
        let session = makeSession(server: .demo(), secrets: secrets, snapshots: snapshots, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected && !session.stacks.isEmpty })

        await session.logout()
        #expect(session.phase == .needsLogin(nil))
        #expect(session.stacks.isEmpty)
        #expect(secrets.count == 0)
        #expect(snapshots.load(server: config.id) == nil)
    }

    @Test func stopDisconnects() async throws {
        let server = MockDockge.demo()
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected })
        await session.stop()
        #expect(session.phase == .stopped)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await server.openConnections == 0)
    }

    @Test func stackDetailDoesNotLeaveLogsStreaming() async throws {
        let server = MockDockge.demo()
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected })

        let detail = try await session.stackDetail(.local("immich"))
        #expect(detail.composeYAML.contains("immich-server"))
        #expect(await untilAsync { await server.logSubscribers("immich") == 0 })
        #expect(await server.leftLogs == ["immich"])
    }

    @Test func logsAreReferenceCounted() async throws {
        let server = MockDockge.demo()
        await server.setLogInterval(.milliseconds(30))
        let session = makeSession(server: server, token: MockDockge.demoToken)
        session.start()
        #expect(await until { session.isConnected })
        let ref = StackRef.local("jellyfin")

        let lines = session.terminal(TerminalName.combined(ref))
        let buffer = try await session.openLogs(ref)
        #expect(buffer.contains("jellyfin-jellyfin-1  |"))

        // A detail refresh while logs are open must not unsubscribe them.
        _ = try await session.stackDetail(ref)
        #expect(session.isHoldingLogs(ref))
        #expect(await server.leftLogs.isEmpty)

        var iterator = lines.makeAsyncIterator()
        guard case .output(let line)? = await iterator.next() else { Issue.record("no live log line"); return }
        #expect(line.hasPrefix("jellyfin-"))

        _ = try await session.openLogs(ref)
        await session.closeLogs(ref)
        #expect(await server.leftLogs.isEmpty)
        await session.closeLogs(ref)
        #expect(await server.leftLogs == ["jellyfin"])
        #expect(!session.isHoldingLogs(ref))
    }

    @Test func waitUntilConnectedCountsAwakeTimeOnly() async throws {
        let server = MockDockge.demo()
        await server.setReachable(false)
        let clock = JumpClock()
        let session = makeSession(server: server, token: MockDockge.demoToken, now: { clock.now() })
        session.start()
        #expect(await untilAsync { if case .waitingToRetry = session.phase { true } else { false } })
        await server.setReachable(true)
        clock.advance(300) // simulated 5-minute suspension
        #expect(await session.waitUntilConnected(timeout: .seconds(2), poll: .milliseconds(20)))
    }

    @Test func mockRuntimeSessionConnects() async throws {
        let session = DeckhandRuntime.makeMockSession(loggedIn: true, server: .demo(actionDuration: .milliseconds(10)))
        session.start()
        #expect(await until { session.isConnected && session.stacks.count == 6 })
    }
}
