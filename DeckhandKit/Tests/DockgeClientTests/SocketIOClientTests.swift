import Foundation
import Testing
@testable import DockgeClient

@Suite struct SocketIOClientTests {
    let base = URL(string: "https://dockge.example.com")!

    @Test(arguments: [
        ("http://10.0.0.2:5001", "ws://10.0.0.2:5001/socket.io/?EIO=4&transport=websocket"),
        ("https://dockge.example.com", "wss://dockge.example.com/socket.io/?EIO=4&transport=websocket"),
        ("https://example.com/dockge/", "wss://example.com/dockge/socket.io/?EIO=4&transport=websocket"),
    ])
    func buildsWebSocketURL(input: String, expected: String) throws {
        #expect(try SocketIOClient.webSocketURL(for: URL(string: input)!).absoluteString == expected)
    }

    @Test func rejectsNonHTTPURLs() {
        #expect(throws: DockgeError.self) { try SocketIOClient.webSocketURL(for: URL(string: "ftp://x")!) }
    }

    @Test func connectSendsHeadersAndJoinsNamespace() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, headers: ["CF-Access-Client-Id": "id", "CF-Access-Client-Secret": "secret"], transport: transport)
        try await client.connect()

        #expect(await client.state == .connected(sid: "sio-sid"))
        let request = try #require(await transport.request)
        #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == "id")
        #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret")
        #expect(request.url?.scheme == "wss")
        #expect(await transport.sent == ["40"])
    }

    @Test func connectErrorIsReported() async {
        let transport = FakeTransport(responder: { $0 == "40" ? [#"44{"message":"nope"}"#] : [] })
        let client = SocketIOClient(url: base, transport: transport)
        await #expect(throws: DockgeError.connectionRefused("nope")) { try await client.connect() }
        #expect(await client.state == .closed)
    }

    @Test func handshakeTimesOut() async {
        let transport = FakeTransport(open: nil)
        let client = SocketIOClient(url: base, transport: transport)
        await #expect(throws: DockgeError.timeout) { try await client.connect(timeout: .milliseconds(100)) }
        #expect(await transport.isClosed)
    }

    @Test func answersPingWithPong() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        await transport.deliver("2")
        #expect(await eventually { await transport.sent.contains("3") })
    }

    @Test func emitWithAckResolvesWithReply() async throws {
        let transport = FakeTransport(responder: FakeTransport.ackResponder { event, args in
            event == "login" && args.first?["username"] == "admin" ? [["ok": true, "token": "jwt"]] : nil
        })
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()

        let reply = try await client.emitWithAck("login", [["username": "admin", "password": "pw"]])
        #expect(reply == [["ok": true, "token": "jwt"]])
        #expect(await transport.sent.last == #"420["login",{"password":"pw","username":"admin"}]"#)
    }

    @Test func concurrentAcksAreMatchedByID() async throws {
        // Reply to "slow" only after "fast" has been answered, so acks arrive out of order.
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()

        async let slow = client.emitWithAck("slow")
        #expect(await eventually { await transport.sent.count == 2 })
        async let fast = client.emitWithAck("fast")
        #expect(await eventually { await transport.sent.count == 3 })

        await transport.deliver(#"431["fast-reply"]"#)
        await transport.deliver(#"430["slow-reply"]"#)
        #expect(try await fast == ["fast-reply"])
        #expect(try await slow == ["slow-reply"])
    }

    @Test func ackTimesOut() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        await #expect(throws: DockgeError.timeout) { try await client.emitWithAck("never", timeout: .milliseconds(50)) }
    }

    @Test func cancellingAnAckThrowsCancellation() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        let task = Task { try await client.emitWithAck("never", timeout: nil) }
        #expect(await eventually { await transport.sent.count == 2 })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func emitWithoutConnectionThrows() async {
        let client = SocketIOClient(url: base, transport: FakeTransport())
        await #expect(throws: DockgeError.notConnected) { try await client.emit("x") }
    }

    @Test func yieldsServerEvents() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        await transport.emit("info", [["version": "1.5.0"]])
        let event = await firstEvent(in: client.events) { $0.name == "info" }
        #expect(event?.args == [["version": "1.5.0"]])
    }

    @Test func droppedConnectionFailsPendingAcksAndEndsEvents() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        let pending = Task { try await client.emitWithAck("updateStack", timeout: nil) }
        #expect(await eventually { await transport.sent.count == 2 })

        await transport.drop()

        await #expect(throws: DockgeError.self) { try await pending.value }
        #expect(await eventually { await client.state == .closed })
        #expect(await client.closeReason != nil)
        var iterator = client.events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    @Test func missingHeartbeatClosesConnection() async throws {
        let transport = FakeTransport(open: #"0{"sid":"s","upgrades":[],"pingInterval":40,"pingTimeout":40}"#)
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        #expect(await eventually(timeout: .seconds(2)) { await client.state == .closed })
        #expect(await client.closeReason == .heartbeatTimeout)
    }

    @Test func pingsKeepConnectionAlive() async throws {
        let transport = FakeTransport(open: #"0{"sid":"s","upgrades":[],"pingInterval":250,"pingTimeout":250}"#)
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(50))
            await transport.deliver("2")
        }
        #expect(await client.state == .connected(sid: "sio-sid"))
    }

    @Test func serverDisconnectPacketCloses() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        await transport.deliver("41")
        #expect(await eventually { await client.state == .closed })
    }

    @Test func disconnectSendsLeavePacket() async throws {
        let transport = FakeTransport()
        let client = SocketIOClient(url: base, transport: transport)
        try await client.connect()
        await client.disconnect()
        #expect(await transport.sent.last == "41")
        #expect(await client.closeReason == nil)
    }
}
