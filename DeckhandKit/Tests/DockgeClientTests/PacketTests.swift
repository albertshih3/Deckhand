import Testing
@testable import DockgeClient

@Suite struct EngineIOPacketTests {
    @Test func decodesOpen() throws {
        let packet = try EngineIOPacket.decode(#"0{"sid":"abc","upgrades":[],"pingInterval":25000,"pingTimeout":20000,"maxPayload":1000000}"#)
        #expect(packet == .open(EngineIOOpen(sid: "abc", pingInterval: 25000, pingTimeout: 20000, maxPayload: 1_000_000)))
    }

    @Test(arguments: [
        ("1", EngineIOPacket.close), ("2", .ping("")), ("3", .pong("")), ("2probe", .ping("probe")),
        ("4hello", .message("hello")), ("5", .upgrade), ("6", .noop),
    ])
    func decodesAndEncodesSimplePackets(text: String, packet: EngineIOPacket) throws {
        #expect(try EngineIOPacket.decode(text) == packet)
        #expect(packet.encoded == text)
    }

    @Test func rejectsGarbage() {
        #expect(throws: DockgeError.self) { try EngineIOPacket.decode("") }
        #expect(throws: DockgeError.self) { try EngineIOPacket.decode("9") }
        #expect(throws: DockgeError.self) { try EngineIOPacket.decode("0{not json") }
    }
}

@Suite struct SocketIOPacketTests {
    @Test func encodesConnect() {
        #expect(SocketIOPacket(kind: .connect).encoded == "0")
    }

    @Test func encodesEventWithAckID() {
        let packet = SocketIOPacket.event("agent", ["", "updateStack", "web"], id: 12)
        #expect(packet.encoded == #"212["agent","","updateStack","web"]"#)
    }

    @Test func decodesConnectWithSid() throws {
        let packet = try SocketIOPacket.decode(#"0{"sid":"xyz"}"#)
        #expect(packet.kind == .connect)
        #expect(packet.data?["sid"]?.stringValue == "xyz")
    }

    @Test func decodesAck() throws {
        let packet = try SocketIOPacket.decode(#"37[{"ok":true}]"#)
        #expect(packet.kind == .ack)
        #expect(packet.id == 7)
        #expect(packet.data?[0]?["ok"]?.boolValue == true)
    }

    @Test func decodesEventWithoutID() throws {
        let packet = try SocketIOPacket.decode(#"2["info",{"version":"1.5.0"}]"#)
        #expect(packet.kind == .event)
        #expect(packet.id == nil)
        #expect(packet.data?[0]?.stringValue == "info")
    }

    @Test func decodesNamespace() throws {
        let packet = try SocketIOPacket.decode(#"2/admin,3["x"]"#)
        #expect(packet.namespace == "/admin")
        #expect(packet.id == 3)
        #expect(packet.encoded == #"2/admin,3["x"]"#)
    }

    @Test func decodesConnectError() throws {
        let packet = try SocketIOPacket.decode(#"4{"message":"Not authorized"}"#)
        #expect(packet.kind == .connectError)
        #expect(packet.data?["message"]?.stringValue == "Not authorized")
    }

    @Test func rejectsBinaryAndGarbage() {
        #expect(throws: DockgeError.self) { try SocketIOPacket.decode(#"51-["x",{"_placeholder":true,"num":0}]"#) }
        #expect(throws: DockgeError.self) { try SocketIOPacket.decode("x") }
        #expect(throws: DockgeError.self) { try SocketIOPacket.decode("2[broken") }
    }
}
