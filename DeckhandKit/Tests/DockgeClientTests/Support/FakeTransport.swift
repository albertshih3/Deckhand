import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DockgeClient

/// A scripted in-memory server. Replies to what the client sends via `responder`,
/// and can push unsolicited messages with `deliver`.
actor FakeTransport: DockgeTransport {
    typealias Responder = @Sendable (String) -> [String]

    static let defaultOpen = #"0{"sid":"eio-sid","upgrades":[],"pingInterval":25000,"pingTimeout":20000,"maxPayload":1000000}"#

    private(set) var sent: [String] = []
    private(set) var request: URLRequest?
    private(set) var isClosed = false
    private var inbox: [String] = []
    private var waiters: [CheckedContinuation<String, any Error>] = []
    private let openPacket: String?
    private var responder: Responder

    /// - Parameters:
    ///   - open: first packet delivered on connect (`nil` = never complete the handshake).
    ///   - responder: maps each sent message to replies. Default: accept the namespace connect.
    init(open: String? = FakeTransport.defaultOpen, responder: @escaping Responder = FakeTransport.acceptConnect) {
        self.openPacket = open
        self.responder = responder
    }

    static let acceptConnect: Responder = { text in
        text == "40" ? [#"40{"sid":"sio-sid"}"#] : []
    }

    /// Accepts the namespace connect and answers Socket.IO acks with `handler(event, args)`.
    static func ackResponder(_ handler: @escaping @Sendable (_ event: String, _ args: [JSONValue]) -> [JSONValue]?) -> Responder {
        { text in
            if text == "40" { return [#"40{"sid":"sio-sid"}"#] }
            guard text.hasPrefix("4"),
                  let packet = try? SocketIOPacket.decode(String(text.dropFirst())),
                  packet.kind == .event, let id = packet.id,
                  let array = packet.data?.arrayValue, let name = array.first?.stringValue,
                  let reply = handler(name, Array(array.dropFirst()))
            else { return [] }
            return ["4" + SocketIOPacket(kind: .ack, id: id, data: .array(reply)).encoded]
        }
    }

    func setResponder(_ responder: @escaping Responder) { self.responder = responder }

    func connect(_ request: URLRequest) async throws {
        self.request = request
        if let openPacket { deliver(openPacket) }
    }

    func send(_ text: String) async throws {
        guard !isClosed else { throw DockgeError.disconnected("fake closed") }
        sent.append(text)
        for reply in responder(text) { deliver(reply) }
    }

    func receive() async throws -> String {
        if !inbox.isEmpty { return inbox.removeFirst() }
        if isClosed { throw DockgeError.disconnected("fake closed") }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    func close() async {
        isClosed = true
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(throwing: DockgeError.disconnected("fake closed")) }
    }

    /// Pushes a raw Engine.IO message to the client.
    func deliver(_ text: String) {
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: text)
        } else {
            inbox.append(text)
        }
    }

    /// Pushes a Socket.IO event to the client.
    func emit(_ name: String, _ args: [JSONValue]) {
        deliver("4" + SocketIOPacket.event(name, args).encoded)
    }

    /// Simulates the server dropping the connection.
    func drop() async { await close() }
}

/// Polls `condition` until it holds or `timeout` passes.
func eventually(timeout: Duration = .seconds(2), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// First element of a stream matching `predicate`, or nil if the stream ends or times out.
func firstEvent<T: Sendable>(in stream: AsyncStream<T>, timeout: Duration = .seconds(2), where predicate: @escaping @Sendable (T) -> Bool) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask {
            for await element in stream where predicate(element) { return element }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}
