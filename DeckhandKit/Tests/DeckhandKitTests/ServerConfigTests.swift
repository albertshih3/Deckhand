import Foundation
import Testing
@testable import DeckhandKit

@Suite struct ServerConfigTests {
    @Test(arguments: [
        ("http://192.168.1.10:5001", true), ("http://10.0.0.2", true), ("http://172.20.1.1", true),
        ("http://172.32.0.1", false), ("http://100.101.102.103", true), ("http://nas.local:5001", true),
        ("http://localhost:5001", true), ("http://box.tail1234.ts.net", true), ("http://8.8.8.8", false),
        ("https://dockge.example.com", false), ("http://[fd00::1]:5001", true),
    ])
    func privateNetworkHosts(url: String, isPrivate: Bool) {
        #expect(URL(string: url)!.isPrivateNetworkHost == isPrivate)
    }

    @Test func insecureOverInternet() {
        #expect(EndpointConfig(kind: .remote, url: URL(string: "http://dockge.example.com")!).isInsecureOverInternet)
        #expect(!EndpointConfig(kind: .remote, url: URL(string: "https://dockge.example.com")!).isInsecureOverInternet)
        #expect(!EndpointConfig(kind: .local, url: URL(string: "http://192.168.1.10:5001")!).isInsecureOverInternet)
    }

    @Test func cloudflareHeadersComeFromSecrets() throws {
        let endpoint = EndpointConfig(kind: .remote, url: URL(string: "https://dockge.example.com")!, headerPreset: .cloudflareAccess)
        let secrets = InMemorySecretStore([
            .header(endpoint: endpoint.id, name: "CF-Access-Client-Id"): "id.access",
            .header(endpoint: endpoint.id, name: "CF-Access-Client-Secret"): "s3cret",
        ])
        #expect(try endpoint.headers(from: secrets) == ["CF-Access-Client-Id": "id.access", "CF-Access-Client-Secret": "s3cret"])
    }

    @Test func customHeadersSkipMissingValues() throws {
        let endpoint = EndpointConfig(kind: .remote, url: URL(string: "https://x.example")!, headerPreset: .custom, customHeaderNames: ["X-Auth", "X-Other"])
        let secrets = InMemorySecretStore([.header(endpoint: endpoint.id, name: "X-Auth"): "token"])
        #expect(try endpoint.headers(from: secrets) == ["X-Auth": "token"])
    }

    @Test func noneSendsNoHeaders() throws {
        let endpoint = EndpointConfig(kind: .local, url: URL(string: "http://10.0.0.2")!)
        #expect(try endpoint.headers(from: InMemorySecretStore()).isEmpty)
    }
}
