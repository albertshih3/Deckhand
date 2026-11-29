import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An event the server emitted: `socket.emit(name, ...args)`.
public struct SocketIOEvent: Sendable, Hashable {
    public var name: String
    public var args: [JSONValue]

    public init(name: String, args: [JSONValue]) {
        self.name = name
        self.args = args
    }
}

/// Minimal Socket.IO v4 client (Engine.IO v4, WebSocket transport only, default
/// namespace, text packets). One instance is one connection: it doesn't reconnect.
/// The owner creates a new client to reconnect (and must log in again).
public actor SocketIOClient {
    public enum State: Sendable, Hashable {
        case idle
        case connecting
        case connected(sid: String)
        case closed
    }

    public private(set) var state: State = .idle
    /// Why the connection closed; `nil` while open or after a deliberate `disconnect()`.
    public private(set) var closeReason: DockgeError?

    /// Server-emitted events. Finishes when the connection closes. Single consumer.
    public nonisolated let events: AsyncStream<SocketIOEvent>
    private let eventSink: AsyncStream<SocketIOEvent>.Continuation

    private let baseURL: URL
    private let headers: [String: String]
    private let path: String
    private let transport: any DockgeTransport

    private var nextAckID = 0
    private var pendingAcks: [Int: CheckedContinuation<[JSONValue], any Error>] = [:]
    private var heartbeatWindow: Duration = .seconds(45)
    private var lastHeartbeat = ContinuousClock.now
    private var handshakeTimedOut = false
    private var readTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?

    public init(
        url: URL,
        headers: [String: String] = [:],
        path: String = "/socket.io/",
        transport: any DockgeTransport = makeDefaultTransport()
    ) {
        self.baseURL = url
        self.headers = headers
        self.path = path
        self.transport = transport
        (events, eventSink) = AsyncStream.makeStream(of: SocketIOEvent.self, bufferingPolicy: .unbounded)
    }

    /// `http(s)://host[/prefix]` → `ws(s)://host[/prefix]/socket.io/?EIO=4&transport=websocket`.
    public static func webSocketURL(for base: URL, path: String = "/socket.io/") throws -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw DockgeError.invalidURL(base.absoluteString)
        }
        switch components.scheme?.lowercased() {
        case "http", "ws": components.scheme = "ws"
        case "https", "wss": components.scheme = "wss"
        default: throw DockgeError.invalidURL(base.absoluteString)
        }
        guard components.host?.isEmpty == false else { throw DockgeError.invalidURL(base.absoluteString) }
        var prefix = components.path
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components.path = prefix + path
        components.queryItems = [URLQueryItem(name: "EIO", value: "4"), URLQueryItem(name: "transport", value: "websocket")]
        components.fragment = nil
        guard let url = components.url else { throw DockgeError.invalidURL(base.absoluteString) }
        return url
    }

    // MARK: Connect / disconnect

    /// Opens the WebSocket, completes the Engine.IO handshake and joins the default namespace.
    public func connect(timeout: Duration = .seconds(15)) async throws {
        guard state == .idle else { throw DockgeError.protocolViolation("connect() called twice") }
        state = .connecting

        let timeoutTask = Task { [weak self, transport] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            if await self.markHandshakeTimedOutIfConnecting() { await transport.close() }
        }
        defer { timeoutTask.cancel() }

        do {
            try await performHandshake()
        } catch {
            let reason: DockgeError = handshakeTimedOut ? .timeout : (error as? DockgeError ?? .disconnected(String(describing: error)))
            await close(reason: reason)
            throw reason
        }

        lastHeartbeat = .now
        readTask = Task { [weak self] in await self?.runReadLoop() }
        watchdogTask = Task { [weak self] in await self?.runWatchdog() }
    }

    /// Leaves the namespace and closes the connection. Pending acks fail with `.disconnected`.
    public func disconnect() async {
        guard state != .closed else { return }
        if case .connected = state {
            try? await transport.send(EngineIOPacket.message(SocketIOPacket(kind: .disconnect).encoded).encoded)
        }
        await close(reason: nil)
    }

    // MARK: Emit

    /// Emits an event without waiting for an acknowledgement.
    public func emit(_ event: String, _ args: [JSONValue] = []) async throws {
        guard case .connected = state else { throw DockgeError.notConnected }
        try await sendPacket(.event(event, args))
    }

    /// Emits an event and waits for the server's acknowledgement (the callback arguments).
    /// - Parameter timeout: `nil` waits until the ack arrives, the connection closes, or the task is cancelled.
    public func emitWithAck(_ event: String, _ args: [JSONValue] = [], timeout: Duration? = .seconds(15)) async throws -> [JSONValue] {
        guard case .connected = state else { throw DockgeError.notConnected }
        let id = nextAckID
        nextAckID += 1
        let packet = SocketIOPacket.event(event, args, id: id)

        let timeoutTask = timeout.map { timeout in
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                await self?.failAck(id, with: DockgeError.timeout)
            }
        }
        defer { timeoutTask?.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Register before sending so a fast ack can't arrive unmatched.
                pendingAcks[id] = continuation
                Task { await self.send(packet, failingAck: id) }
            }
        } onCancel: {
            Task { await self.failAck(id, with: CancellationError()) }
        }
    }

    // MARK: Internals

    private func performHandshake() async throws {
        var request = URLRequest(url: try Self.webSocketURL(for: baseURL, path: path))
        // Never let a value with a line break inject extra headers.
        for (name, value) in HTTPHeader.sanitized(headers) { request.setValue(value, forHTTPHeaderField: name) }
        try await transport.connect(request)

        guard case .open(let open) = try EngineIOPacket.decode(try await transport.receive()) else {
            throw DockgeError.protocolViolation("expected Engine.IO open packet")
        }
        heartbeatWindow = Self.heartbeatWindow(open)

        try await transport.send(EngineIOPacket.message(SocketIOPacket(kind: .connect).encoded).encoded)

        while true {
            switch try EngineIOPacket.decode(try await transport.receive()) {
            case .ping(let payload):
                try await transport.send(EngineIOPacket.pong(payload).encoded)
            case .message(let text):
                let packet = try SocketIOPacket.decode(text)
                switch packet.kind {
                case .connect:
                    state = .connected(sid: packet.data?["sid"]?.stringValue ?? open.sid)
                    return
                case .connectError:
                    let message = packet.data?["message"]?.stringValue ?? packet.data?.serialized() ?? "unknown"
                    throw DockgeError.connectionRefused(message)
                default:
                    handle(packet)
                }
            case .close:
                throw DockgeError.disconnected("server closed the connection during handshake")
            default:
                continue
            }
        }
    }

    /// The server's ping interval + timeout, clamped to 25 ms…5 min each: zero would close the
    /// connection at once, and huge values would overflow or disable the watchdog.
    static func heartbeatWindow(_ open: EngineIOOpen) -> Duration {
        let clamp = { (value: Int) in min(max(value, 25), 300_000) }
        return .milliseconds(clamp(open.pingInterval) + clamp(open.pingTimeout))
    }

    private func markHandshakeTimedOutIfConnecting() -> Bool {
        guard state == .connecting else { return false }
        handshakeTimedOut = true
        return true
    }

    private func runReadLoop() async {
        while state != .closed {
            let text: String
            do {
                text = try await transport.receive()
            } catch {
                await close(reason: error as? DockgeError ?? .disconnected(String(describing: error)))
                return
            }
            await handle(rawMessage: text)
        }
    }

    private func handle(rawMessage text: String) async {
        guard let packet = try? EngineIOPacket.decode(text) else { return }
        switch packet {
        case .ping(let payload):
            lastHeartbeat = .now
            try? await transport.send(EngineIOPacket.pong(payload).encoded)
        case .message(let text):
            guard let packet = try? SocketIOPacket.decode(text) else { return }
            handle(packet)
            if packet.kind == .disconnect {
                await close(reason: .disconnected("server closed the session"))
            }
        case .close:
            await close(reason: .disconnected("server closed the connection"))
        default:
            break
        }
    }

    private func handle(_ packet: SocketIOPacket) {
        guard packet.namespace == "/" else { return }
        switch packet.kind {
        case .event:
            guard let array = packet.data?.arrayValue, let name = array.first?.stringValue else { return }
            eventSink.yield(SocketIOEvent(name: name, args: Array(array.dropFirst())))
        case .ack:
            guard let id = packet.id else { return }
            pendingAcks.removeValue(forKey: id)?.resume(returning: packet.data?.arrayValue ?? [])
        default:
            break
        }
    }

    private func runWatchdog() async {
        while state != .closed {
            try? await Task.sleep(for: heartbeatWindow / 4)
            if Task.isCancelled { return }
            if ContinuousClock.now - lastHeartbeat > heartbeatWindow {
                await close(reason: .heartbeatTimeout)
                return
            }
        }
    }

    private func send(_ packet: SocketIOPacket, failingAck id: Int) async {
        do {
            try await sendPacket(packet)
        } catch {
            failAck(id, with: error)
        }
    }

    private func sendPacket(_ packet: SocketIOPacket) async throws {
        try await transport.send(EngineIOPacket.message(packet.encoded).encoded)
    }

    private func failAck(_ id: Int, with error: any Error) {
        pendingAcks.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func close(reason: DockgeError?) async {
        guard state != .closed else { return }
        state = .closed
        closeReason = reason
        let pending = pendingAcks
        pendingAcks = [:]
        for continuation in pending.values {
            continuation.resume(throwing: reason ?? DockgeError.disconnected(nil))
        }
        eventSink.finish()
        watchdogTask?.cancel()
        await transport.close()
    }
}
