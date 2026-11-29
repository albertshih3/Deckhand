import Foundation
@testable import DockgeClient
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Configuration for tests that talk to a real Dockge.
///
/// - CI: the `dockge-integration` job sets `DECKHAND_IT_URL` to a throwaway Dockge container.
/// - Local (opt-in): put the variables in `.env.integration` (git-ignored) at the repo root
///   and run `scripts/dev/integration-test.sh`.
///
/// Tests that log in need `DECKHAND_IT_USERNAME` / `DECKHAND_IT_PASSWORD` (an account without 2FA).
/// Destructive tests additionally require `DECKHAND_IT_DESTRUCTIVE=1` and must only touch
/// stacks named `deckhand-it-*` that they created themselves.
struct IntegrationEnvironment: Sendable {
    let baseURL: URL
    let username: String?
    let password: String?
    /// Extra headers for every request, e.g. Cloudflare Access service-token headers.
    let headers: [String: String]
    let destructive: Bool
    /// Create the admin account first if Dockge is fresh (CI only).
    let allowSetup: Bool

    static let current: IntegrationEnvironment? = {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["DECKHAND_IT_URL"], let url = URL(string: raw) else { return nil }
        var headers: [String: String] = [:]
        if let id = env["DECKHAND_IT_CF_CLIENT_ID"], let secret = env["DECKHAND_IT_CF_CLIENT_SECRET"] {
            headers["CF-Access-Client-Id"] = id
            headers["CF-Access-Client-Secret"] = secret
        }
        return IntegrationEnvironment(
            baseURL: url,
            username: env["DECKHAND_IT_USERNAME"],
            password: env["DECKHAND_IT_PASSWORD"],
            headers: headers,
            destructive: env["DECKHAND_IT_DESTRUCTIVE"] == "1",
            allowSetup: env["DECKHAND_IT_SETUP"] == "1"
        )
    }()

    static var isConfigured: Bool { current != nil }

    /// `DECKHAND_IT_TRANSPORT=polling|websocket` forces a transport; default is the platform's.
    func makeTransport() -> any DockgeTransport {
        switch ProcessInfo.processInfo.environment["DECKHAND_IT_TRANSPORT"] {
        case "polling": PollingTransport()
        case "websocket": WebSocketTransport()
        default: makeDefaultTransport()
        }
    }

    func makeConnection() -> DockgeConnection {
        DockgeConnection(endpoint: DockgeEndpoint(url: baseURL, headers: headers), transport: makeTransport())
    }
    static var hasCredentials: Bool { current?.username != nil && current?.password != nil }
    static var isDestructive: Bool { hasCredentials && current?.destructive == true }

    func request(path: String, query: [URLQueryItem] = []) -> URLRequest {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }
}
