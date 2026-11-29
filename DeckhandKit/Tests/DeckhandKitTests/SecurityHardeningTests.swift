import Foundation
import Testing
@testable import DeckhandKit

@Suite struct ServerAddressTests {
    @Test(arguments: [
        ("192.168.1.10:5001", "http", "http://192.168.1.10:5001"),
        ("dockge.example.com", "https", "https://dockge.example.com"),
        ("  https://dockge.example.com/  ", "https", "https://dockge.example.com"),
        ("https://example.com/dockge?x=1#frag", "https", "https://example.com/dockge"),
        ("HTTP://10.0.0.2", "https", "http://10.0.0.2"),
    ])
    func normalizes(input: String, scheme: String, expected: String) {
        #expect(ServerAddress.normalize(input, defaultScheme: scheme)?.absoluteString == expected)
    }

    @Test(arguments: [
        "", "   ", "ftp://x", "javascript:alert(1)", "https://user:pass@dockge.example.com",
        "https://user@dockge.example.com", "https://exa mple.com", "file:///etc/passwd", "https://",
    ])
    func rejects(input: String) {
        #expect(ServerAddress.normalize(input, defaultScheme: "https") == nil)
    }
}

@Suite struct LogBufferLimitTests {
    @Test func endlessLineIsFlushedInsteadOfGrowing() {
        var buffer = LogBuffer()
        let chunk = String(repeating: "x", count: 10_000)
        for _ in 0..<(LogBuffer.maxPartialLength / chunk.count + 5) { buffer.append(chunk) }
        #expect(buffer.pendingLength <= LogBuffer.maxPartialLength)
        #expect(!buffer.lines.isEmpty)
    }
}

@MainActor
@Suite struct ServerStoreSecretCleanupTests {
    @Test func removingAnEndpointDeletesItsSecrets() throws {
        let secrets = InMemorySecretStore()
        let store = ServerStore(container: try DeckhandStorage.makeContainer(iCloudSync: false, inMemory: true), secrets: secrets)
        let local = EndpointConfig(kind: .local, url: URL(string: "http://192.168.1.10:5001")!)
        let remote = EndpointConfig(kind: .remote, url: URL(string: "https://dockge.example.com")!, headerPreset: .cloudflareAccess)
        var config = ServerConfig(name: "Home", endpoints: [local, remote])
        try store.save(config, headerValues: [remote.id: ["CF-Access-Client-Id": "id", "CF-Access-Client-Secret": "secret"]])
        #expect(secrets.count == 2)

        config.endpoints = [local]
        try store.save(config)
        #expect(secrets.count == 0)
    }

    @Test func turningOffAHeaderPresetDeletesItsSecrets() throws {
        let secrets = InMemorySecretStore()
        let store = ServerStore(container: try DeckhandStorage.makeContainer(iCloudSync: false, inMemory: true), secrets: secrets)
        var remote = EndpointConfig(kind: .remote, url: URL(string: "https://dockge.example.com")!, headerPreset: .cloudflareAccess)
        var config = ServerConfig(name: "Home", endpoints: [remote])
        try store.save(config, headerValues: [remote.id: ["CF-Access-Client-Id": "id", "CF-Access-Client-Secret": "secret"]])
        remote.headerPreset = .none
        config.endpoints = [remote]
        try store.save(config)
        #expect(secrets.count == 0)
    }

    @Test func invalidHeaderValuesAreNotSent() throws {
        let secrets = InMemorySecretStore()
        let endpoint = EndpointConfig(kind: .remote, url: URL(string: "https://dockge.example.com")!, headerPreset: .cloudflareAccess)
        try secrets.set("id", for: .header(endpoint: endpoint.id, name: "CF-Access-Client-Id"))
        try secrets.set("bad\r\nX-Injected: 1", for: .header(endpoint: endpoint.id, name: "CF-Access-Client-Secret"))
        #expect(try endpoint.headers(from: secrets) == ["CF-Access-Client-Id": "id"])
    }
}
