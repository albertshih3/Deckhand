import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// Smoke tests that need only plain HTTP. They prove the Dockge instance (and any
/// proxy in front of it, such as Cloudflare Access) is reachable and speaking
/// Engine.IO v4, before the real client exists. Read-only.
@Suite(.enabled(if: IntegrationEnvironment.isConfigured, "Set DECKHAND_IT_URL to run"))
struct HandshakeSmokeTests {
    let env = IntegrationEnvironment.current!

    @Test func servesWebUI() async throws {
        let (_, response) = try await URLSession.shared.data(for: env.request(path: "/"))
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200, "Got HTTP \(http.statusCode). Behind Cloudflare Access? Check the service-token headers and the Service Auth policy.")
    }

    @Test func engineIOHandshake() async throws {
        // Engine.IO v4 polling handshake: the body starts with the "open" packet type "0".
        let request = env.request(
            path: "/socket.io/",
            query: [URLQueryItem(name: "EIO", value: "4"), URLQueryItem(name: "transport", value: "polling")]
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)

        let body = try #require(String(data: data, encoding: .utf8))
        #expect(body.hasPrefix("0{"), "Unexpected handshake body: \(body.prefix(120))")

        struct Open: Decodable { let sid: String; let pingInterval: Int; let pingTimeout: Int }
        let open = try JSONDecoder().decode(Open.self, from: Data(body.dropFirst().utf8))
        #expect(!open.sid.isEmpty)
        #expect(open.pingInterval > 0)
    }
}
