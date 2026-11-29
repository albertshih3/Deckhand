import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A bidirectional text-message channel (a WebSocket). Abstracted so tests can
/// script a fake server and the rest of the client never touches URLSession.
public protocol DockgeTransport: Sendable {
    /// Opens the channel. Headers on `request` (e.g. Cloudflare Access) are sent on the upgrade.
    func connect(_ request: URLRequest) async throws
    func send(_ text: String) async throws
    /// The next message. Throws once the channel is closed.
    func receive() async throws -> String
    func close() async
}

/// The best transport for this platform: WebSocket on Apple platforms, HTTP long-polling
/// where Foundation comes from swift-corelibs (Linux), whose WebSocket support depends on libcurl.
public func makeDefaultTransport() -> any DockgeTransport {
    #if canImport(FoundationNetworking)
    PollingTransport()
    #else
    WebSocketTransport()
    #endif
}

/// `URLSessionWebSocketTask`-backed transport.
public actor WebSocketTransport: DockgeTransport {
    private let session: URLSession
    private var task: URLSessionWebSocketTask?

    public init(configuration: URLSessionConfiguration = .default) {
        #if canImport(FoundationNetworking)
        session = URLSession(configuration: configuration)
        #else
        session = URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
        #endif
    }

    public func connect(_ request: URLRequest) async throws {
        let task = session.webSocketTask(with: request)
        #if !canImport(FoundationNetworking)
        // Stack files, log buffers and stack lists can exceed the 1 MiB default.
        task.maximumMessageSize = 16 * 1024 * 1024
        #endif
        self.task = task
        task.resume()
    }

    public func send(_ text: String) async throws {
        guard let task else { throw DockgeError.notConnected }
        try await task.send(.string(text))
    }

    public func receive() async throws -> String {
        guard let task else { throw DockgeError.notConnected }
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await task.receive()
        } catch {
            throw mapError(error, task: task)
        }
        switch message {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: throw DockgeError.protocolViolation("unknown WebSocket message")
        }
    }

    public func close() async {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        // The session retains its delegate; one transport is one connection.
        session.finishTasksAndInvalidate()
    }

    private func mapError(_ error: any Error, task: URLSessionWebSocketTask) -> DockgeError {
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            return HandshakeFailure.classify(statusCode: http.statusCode, headers: http.allHeaderFields, url: http.url)
        }
        return .disconnected(error.localizedDescription)
    }
}
