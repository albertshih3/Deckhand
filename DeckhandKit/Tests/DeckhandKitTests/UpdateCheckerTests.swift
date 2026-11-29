import Foundation
import Testing
import DockgeMock
@testable import DeckhandKit

@Suite struct ComposeInterpolationTests {
    let env = ["TAG": "1.2", "EMPTY": "", "REG": "ghcr.io"]

    @Test(arguments: [
        ("nginx:${TAG}", "nginx:1.2"),
        ("nginx:$TAG", "nginx:1.2"),
        ("${REG}/a/b:${MISSING:-release}", "ghcr.io/a/b:release"),
        ("x:${EMPTY:-d}", "x:d"),
        ("x:${EMPTY-d}", "x:"),
        ("x:${MISSING-d}", "x:d"),
        ("x:${TAG:?required}", "x:1.2"),
        ("cost $$5", "cost $5"),
        ("x:${MISSING}", "x:"),
        ("plain", "plain"),
    ])
    func resolves(input: String, expected: String) {
        #expect(ComposeInterpolation.resolve(input, environment: env) == expected)
    }
}

@MainActor
@Suite struct UpdateCheckerTests {
    let config = ServerConfig(name: "Home", endpoints: [EndpointConfig(kind: .local, url: URL(string: "http://10.0.0.2:5001")!)])

    func connectedSession() async -> ServerSession {
        let secrets = InMemorySecretStore()
        try? secrets.set(MockDockge.demoToken, for: .dockgeToken(server: config.id))
        let session = ServerSession(config: config, dependencies: .mock(MockDockge.demo(actionDuration: .milliseconds(20)), secrets: secrets))
        session.start()
        let deadline = ContinuousClock.now + .seconds(3)
        while !(session.isConnected && session.stacks.count == 5), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return session
    }

    @Test func firstCheckRecordsBaselinesThenFlagsChangedDigests() async throws {
        let session = await connectedSession()
        let registry = MockImageRegistry.demo()
        let store = InMemoryUpdateBaselineStore()
        let checker = UpdateChecker(source: registry, baselines: store)

        await checker.check(session)
        #expect(checker.stacksWithUpdates(server: session.id).isEmpty)
        #expect(store.load().count >= 7)
        #expect(checker.lastChecked[session.id] != nil)

        await registry.setDigest(MockImageRegistry.digest("new jellyfin"), for: "jellyfin/jellyfin:latest")
        await checker.check(session)
        #expect(checker.stacksWithUpdates(server: session.id) == [.local("jellyfin")])
        let update = try #require(checker.updates(for: .local("jellyfin"), server: session.id).first)
        #expect(update.service == "jellyfin")
        #expect(update.digest == MockImageRegistry.digest("new jellyfin"))
        let note = try #require(checker.releaseNotes(for: .local("jellyfin"), server: session.id).first)
        #expect(note.repository.description == "jellyfin/jellyfin")
        #expect(note.release.tagName == "v10.11.3")

        await checker.markUpdated(.local("jellyfin"), server: session.id)
        #expect(checker.stacksWithUpdates(server: session.id).isEmpty)
        await checker.check(session)
        #expect(checker.stacksWithUpdates(server: session.id).isEmpty)
        await session.stop()
    }

    @Test func seededBaselinesShowUpdatesOnFirstCheck() async {
        let session = await connectedSession()
        let baselines = DeckhandRuntime.demoBaselines(server: session.id)
        let checker = UpdateChecker(source: MockImageRegistry.demo(), baselines: InMemoryUpdateBaselineStore(baselines))
        await checker.check(session)
        #expect(checker.stacksWithUpdates(server: session.id) == [.local("immich"), .local("jellyfin")])
        #expect(checker.updates(for: .local("immich"), server: session.id).map(\.service).sorted() == ["immich-machine-learning", "immich-server"])
        // One note per repository, even with two immich images.
        #expect(checker.releaseNotes(for: .local("immich"), server: session.id).count == 1)
        await session.stop()
    }

    @Test func checkIfDueRespectsTheInterval() async {
        let session = await connectedSession()
        nonisolated(unsafe) var clock = Date(timeIntervalSince1970: 1_000_000)
        let checker = UpdateChecker(source: MockImageRegistry.demo(), baselines: InMemoryUpdateBaselineStore(), now: { clock })
        await checker.checkIfDue(session)
        let first = checker.lastChecked[session.id]
        clock += 3600
        await checker.checkIfDue(session)
        #expect(checker.lastChecked[session.id] == first)
        clock += 6 * 3600
        await checker.checkIfDue(session)
        #expect(checker.lastChecked[session.id] != first)
        await session.stop()
    }

    @Test func skipsPinnedAndUnresolvedImages() {
        let yaml = "services:\n  a:\n    image: redis@sha256:\(String(repeating: "a", count: 64))\n  b:\n    image: app:${TAG}\n  c:\n    image: ${IMAGE}\n  d:\n    build: .\n"
        let detail = StackDetail(summary: StackSummary(name: "x", status: .running), composeYAML: yaml, composeENV: "TAG=2\n")
        let images = UpdateChecker.images(in: detail)
        #expect(images.map(\.service) == ["b"])
        #expect(images.first?.image.tag == "2")
    }
}
