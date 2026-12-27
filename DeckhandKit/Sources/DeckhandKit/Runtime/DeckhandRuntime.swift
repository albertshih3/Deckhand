import Foundation
import DockgeMock

/// Process-wide switches.
public enum DeckhandRuntime {
    /// Launch with `-DeckhandMock` (or `DECKHAND_MOCK=1`) to run against an in-memory Dockge:
    /// UI tests, screenshots and demos with no server.
    public static var isMockMode: Bool {
        ProcessInfo.processInfo.arguments.contains("-DeckhandMock")
            || ProcessInfo.processInfo.environment["DECKHAND_MOCK"] == "1"
    }

    /// Launch with `-DeckhandMockLoggedOut` to start mock mode at the login screen.
    public static var mockStartsLoggedOut: Bool {
        ProcessInfo.processInfo.arguments.contains("-DeckhandMockLoggedOut")
    }

    /// Launch with `-DeckhandMockVersion 1.6.0` to simulate a newer Dockge (per-service
    /// controls, CPU and memory). Defaults to the supported release.
    public static var mockVersion: String {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-DeckhandMockVersion"), index + 1 < arguments.count else {
            return Dockge.supportedVersion
        }
        return arguments[index + 1]
    }

    /// Launch with `-DeckhandMockAgents` to add a remote Dockge agent to the demo.
    public static var mockHasAgents: Bool { ProcessInfo.processInfo.arguments.contains("-DeckhandMockAgents") }

    /// Launch with `-DeckhandMockSlow` to make the demo server answer slowly (3 s).
    public static var mockIsSlow: Bool { ProcessInfo.processInfo.arguments.contains("-DeckhandMockSlow") }

    /// Launch with `-DeckhandMockSlowActions` to make demo compose actions take three times
    /// longer (for capture UI tests that need to observe a running Update All).
    public static var mockSlowActions: Bool { ProcessInfo.processInfo.arguments.contains("-DeckhandMockSlowActions") }

    public static func makeDemoServer() -> MockDockge {
        let server = MockDockge.demo(actionDuration: mockSlowActions ? .seconds(6) : .seconds(2), version: mockVersion)
        if mockIsSlow {
            Task { await server.setSlowness(.seconds(3)) }
        }
        // Launch with `-DeckhandMockDropStackReply` to lose the first stack detail reply.
        if ProcessInfo.processInfo.arguments.contains("-DeckhandMockDropStackReply") {
            Task { await server.setDropsNextStackReply() }
        }
        if mockHasAgents {
            Task {
                await server.addAgent(endpoint: "nas.local:5001", name: "NAS", stacks: [
                    .init(name: "plex", status: .running, composeYAML: "services:\n  plex:\n    image: plexinc/pms-docker:latest\n    ports:\n      - \"32400:32400\"\n"),
                    .init(name: "backups", status: .exited, composeYAML: "services:\n  restic:\n    image: restic/restic:latest\n"),
                ])
            }
        }
        return server
    }

    /// A connection to `endpoint`; in mock mode it reaches a demo server instead, so flows
    /// like Add Server can be exercised without a network (UI tests).
    public static func makeConnection(to endpoint: DockgeEndpoint) -> DockgeConnection {
        isMockMode
            ? DockgeConnection(endpoint: endpoint, transport: makeDemoServer().makeTransport())
            : DockgeConnection(endpoint: endpoint)
    }

    /// The demo server shown in mock mode.
    public static let mockServer = ServerConfig(
        id: UUID(uuidString: "00000000-0000-4000-8000-00000000D0C6")!,
        name: "Home Server",
        endpoints: [
            EndpointConfig(kind: .local, url: URL(string: "http://192.168.1.10:5001")!, wifiNames: ["HomeNet"]),
            EndpointConfig(kind: .remote, url: URL(string: "https://dockge.example.com")!, headerPreset: .cloudflareAccess),
        ]
    )

    /// Dependencies backed by a fresh demo server (previews, and servers added while in mock mode).
    public static func demoDependencies(secrets: any SecretStore = InMemorySecretStore()) -> ServerSession.Dependencies {
        .mock(makeDemoServer(), secrets: secrets)
    }

    /// The update checker: live registries and GitHub, or the demo registry in mock mode.
    @MainActor
    public static func makeUpdateChecker() -> UpdateChecker {
        isMockMode ? makeDemoUpdateChecker() : UpdateChecker(source: LiveImageUpdateSource(), baselines: FileUpdateBaselineStore.standard())
    }

    /// The demo registry, with immich and jellyfin outdated.
    @MainActor
    public static func makeDemoUpdateChecker() -> UpdateChecker {
        UpdateChecker(source: MockImageRegistry.demo(), baselines: InMemoryUpdateBaselineStore(demoBaselines(server: mockServer.id)))
    }

    /// Baselines that make the demo's immich and jellyfin images look outdated.
    public static func demoBaselines(server: UUID) -> [String: String] {
        let stacks = ["ghcr.io/immich-app/immich-server:release": "immich", "ghcr.io/immich-app/immich-machine-learning:release": "immich", "jellyfin/jellyfin:latest": "jellyfin"]
        var baselines: [String: String] = [:]
        for image in MockImageRegistry.demoOutdatedImages {
            guard let reference = ImageReference(image), let stack = stacks[image] else { continue }
            baselines[UpdateChecker.baselineKey(server: server, ref: .local(stack), image: reference)] = MockImageRegistry.digest("old " + image)
        }
        return baselines
    }

    /// A session for `mockServer` backed by `MockDockge.demo()` (log in with demo / demo).
    @MainActor
    public static func makeMockSession(loggedIn: Bool = !mockStartsLoggedOut, server: MockDockge = makeDemoServer()) -> ServerSession {
        let secrets = InMemorySecretStore()
        if loggedIn {
            try? secrets.set(MockDockge.demoToken, for: .dockgeToken(server: mockServer.id))
        }
        return ServerSession(config: mockServer, dependencies: .mock(server, secrets: secrets))
    }
}
