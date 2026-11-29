import Foundation
import Testing
@testable import DockgeClient

/// A malicious or compromised server must not be able to crash Deckhand, exhaust its
/// memory, or make it leak credentials.
@Suite struct HardeningTests {
    // MARK: ANSI rendering

    @Test(arguments: ["B", "C", "E", "G", "H", "A", "D", "F"])
    func hugeCursorMovesDontCrashOrAllocate(final: String) {
        var screen = ANSIScreen(maxLines: 100)
        screen.feed("start\n\u{1B}[9223372036854775807\(final)x\n")
        screen.feed("\u{1B}[9223372036854775807;9223372036854775807Hy\n")
        #expect(screen.lines.count <= 100)
        #expect(screen.lines.allSatisfy { $0.unicodeScalars.count <= ANSIScreen.maxColumns })
    }

    @Test func longLineIsCappedAtMaxColumns() {
        var screen = ANSIScreen()
        screen.feed(String(repeating: "a", count: ANSIScreen.maxColumns + 500) + "\n")
        #expect(screen.lines.first?.unicodeScalars.count == ANSIScreen.maxColumns)
    }

    @Test func unterminatedEscapeIsBounded() {
        var screen = ANSIScreen()
        // An escape sequence that never ends must not be buffered forever.
        screen.feed("\u{1B}]" + String(repeating: "x", count: 100_000))
        screen.feed("ok\n")
        #expect(screen.lines.last == "ok")
    }

    // MARK: Engine.IO handshake

    @Test func hugeHeartbeatSettingsDontOverflow() async throws {
        let open = #"0{"sid":"s","upgrades":[],"pingInterval":9223372036854775807,"pingTimeout":9223372036854775807}"#
        let transport = FakeTransport(open: open)
        let client = SocketIOClient(url: URL(string: "https://dockge.example.com")!, transport: transport)
        try await client.connect()
        #expect(await client.state == .connected(sid: "sio-sid"))
        await client.disconnect()
    }

    @Test func heartbeatWindowIsClamped() {
        #expect(SocketIOClient.heartbeatWindow(EngineIOOpen(sid: "s", pingInterval: 0, pingTimeout: -5)) == .milliseconds(50))
        #expect(SocketIOClient.heartbeatWindow(EngineIOOpen(sid: "s", pingInterval: .max, pingTimeout: .max)) == .seconds(600))
        #expect(SocketIOClient.heartbeatWindow(EngineIOOpen(sid: "s", pingInterval: 25_000, pingTimeout: 20_000)) == .seconds(45))
    }

    // MARK: Headers

    @Test(arguments: ["CF-Access-Client-Id", "X-Api-Key", "x_custom.1"])
    func validHeaderNames(name: String) {
        #expect(HTTPHeader.isValidName(name))
    }

    @Test(arguments: ["", "Bad Name", "Bad:Name", "Bad\r\nInjected: 1", "Ünicode"])
    func invalidHeaderNames(name: String) {
        #expect(!HTTPHeader.isValidName(name))
    }

    @Test func headerValuesRejectControlCharacters() {
        #expect(HTTPHeader.isValidValue("abc.def-123"))
        #expect(!HTTPHeader.isValidValue("secret\r\nX-Injected: 1"))
        #expect(!HTTPHeader.isValidValue("a\u{0}b"))
        #expect(!HTTPHeader.isValidValue("a\nb"))
    }

    @Test func connectDropsHeadersThatCouldInject() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(
            url: URL(string: "https://dockge.example.com")!,
            headers: ["CF-Access-Client-Id": "id", "X-Evil": "v\r\nHost: attacker", "Bad Name": "v"],
            transport: transport
        )
        try await client.connect()
        let request = try #require(await transport.request)
        #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == "id")
        #expect(request.value(forHTTPHeaderField: "X-Evil") == nil)
        #expect(request.allHTTPHeaderFields?.keys.contains("Bad Name") != true)
        await client.disconnect()
    }

    // MARK: Redirects

    @Test(arguments: [
        ("wss://dockge.example.com/socket.io/", "https://dockge.example.com/socket.io/?x=1", true),
        ("ws://dockge.example.com/socket.io/", "https://dockge.example.com/socket.io/", true),
        ("ws://10.0.0.2:5001/socket.io/", "http://10.0.0.2:5001/other", true),
        ("wss://dockge.example.com/", "http://dockge.example.com/", false),
        ("wss://dockge.example.com/", "https://evil.example.net/", false),
        ("wss://dockge.example.com/", "https://team.cloudflareaccess.com/cdn-cgi/access/login", false),
        ("ws://10.0.0.2:5001/", "http://10.0.0.2:5002/", false),
        ("wss://dockge.example.com/", "ftp://dockge.example.com/", false),
    ])
    func redirectPolicy(from: String, to: String, allowed: Bool) {
        #expect(RedirectPolicy.allows(from: URL(string: from)!, to: URL(string: to)!) == allowed)
    }
}
