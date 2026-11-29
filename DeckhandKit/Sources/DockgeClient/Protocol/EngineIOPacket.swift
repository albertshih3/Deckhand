import Foundation

/// Engine.IO protocol v4 text packets (WebSocket transport).
/// https://socket.io/docs/v4/engine-io-protocol/
public enum EngineIOPacket: Sendable, Hashable {
    case open(EngineIOOpen)
    case close
    case ping(String)
    case pong(String)
    case message(String)
    case upgrade
    case noop

    public static func decode(_ text: String) throws -> EngineIOPacket {
        guard let first = text.first else { throw DockgeError.protocolViolation("empty Engine.IO packet") }
        let payload = String(text.dropFirst())
        switch first {
        case "0":
            do {
                return .open(try JSONDecoder().decode(EngineIOOpen.self, from: Data(payload.utf8)))
            } catch {
                throw DockgeError.protocolViolation("bad Engine.IO open packet: \(payload.prefix(200))")
            }
        case "1": return .close
        case "2": return .ping(payload)
        case "3": return .pong(payload)
        case "4": return .message(payload)
        case "5": return .upgrade
        case "6": return .noop
        default: throw DockgeError.protocolViolation("unknown Engine.IO packet type '\(first)'")
        }
    }

    public var encoded: String {
        switch self {
        case .open(let open):
            let data = (try? JSONEncoder().encode(open)) ?? Data()
            return "0" + String(decoding: data, as: UTF8.self)
        case .close: return "1"
        case .ping(let payload): return "2" + payload
        case .pong(let payload): return "3" + payload
        case .message(let payload): return "4" + payload
        case .upgrade: return "5"
        case .noop: return "6"
        }
    }
}

/// The handshake sent by the server as the first packet.
public struct EngineIOOpen: Codable, Sendable, Hashable {
    public var sid: String
    public var upgrades: [String]
    /// Milliseconds between server pings.
    public var pingInterval: Int
    /// Milliseconds the server waits for a pong (and we allow on top of `pingInterval`).
    public var pingTimeout: Int
    public var maxPayload: Int?

    public init(sid: String, upgrades: [String] = [], pingInterval: Int, pingTimeout: Int, maxPayload: Int? = nil) {
        self.sid = sid
        self.upgrades = upgrades
        self.pingInterval = pingInterval
        self.pingTimeout = pingTimeout
        self.maxPayload = maxPayload
    }
}
