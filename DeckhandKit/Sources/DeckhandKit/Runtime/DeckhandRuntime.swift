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
        .mock(.demo(version: mockVersion), secrets: secrets)
    }

    /// A session for `mockServer` backed by `MockDockge.demo()` (log in with demo / demo).
    @MainActor
    public static func makeMockSession(loggedIn: Bool = !mockStartsLoggedOut, server: MockDockge = .demo(version: mockVersion)) -> ServerSession {
        let secrets = InMemorySecretStore()
        if loggedIn {
            try? secrets.set(MockDockge.demoToken, for: .dockgeToken(server: mockServer.id))
        }
        return ServerSession(config: mockServer, dependencies: .mock(server, secrets: secrets))
    }
}
