import Foundation

/// Socket.IO protocol v5 packets, carried inside Engine.IO `message` packets.
/// Binary packets are not supported (Dockge doesn't use them).
/// https://socket.io/docs/v4/socket-io-protocol/
public struct SocketIOPacket: Sendable, Hashable {
    public enum Kind: Int, Sendable {
        case connect = 0
        case disconnect = 1
        case event = 2
        case ack = 3
        case connectError = 4
        case binaryEvent = 5
        case binaryAck = 6
    }

    public var kind: Kind
    public var namespace: String
    public var id: Int?
    public var data: JSONValue?

    public init(kind: Kind, namespace: String = "/", id: Int? = nil, data: JSONValue? = nil) {
        self.kind = kind
        self.namespace = namespace
        self.id = id
        self.data = data
    }

    public static func event(_ name: String, _ args: [JSONValue] = [], id: Int? = nil) -> SocketIOPacket {
        SocketIOPacket(kind: .event, id: id, data: .array([.string(name)] + args))
    }

    public var encoded: String {
        var text = String(kind.rawValue)
        if namespace != "/" { text += namespace + "," }
        if let id { text += String(id) }
        if let data { text += data.serialized() }
        return text
    }

    public static func decode(_ text: String) throws -> SocketIOPacket {
        var rest = Substring(text)
        guard let typeChar = rest.first, let raw = Int(String(typeChar)), let kind = Kind(rawValue: raw) else {
            throw DockgeError.protocolViolation("bad Socket.IO packet: \(text.prefix(200))")
        }
        rest = rest.dropFirst()
        if kind == .binaryEvent || kind == .binaryAck {
            throw DockgeError.protocolViolation("binary Socket.IO packets are not supported")
        }

        var namespace = "/"
        if rest.first == "/" {
            guard let comma = rest.firstIndex(of: ",") else {
                namespace = String(rest)
                return SocketIOPacket(kind: kind, namespace: namespace)
            }
            namespace = String(rest[..<comma])
            rest = rest[rest.index(after: comma)...]
        }

        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        let id = digits.isEmpty ? nil : Int(digits)
        rest = rest.dropFirst(digits.count)

        var data: JSONValue?
        if !rest.isEmpty {
            do {
                data = try JSONValue.parse(rest)
            } catch {
                throw DockgeError.protocolViolation("bad Socket.IO payload: \(rest.prefix(200))")
            }
        }
        return SocketIOPacket(kind: kind, namespace: namespace, id: id, data: data)
    }
}
