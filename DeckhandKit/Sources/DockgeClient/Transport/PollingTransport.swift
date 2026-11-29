import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Engine.IO v4 HTTP long-polling transport.
///
/// Used where `URLSessionWebSocketTask` isn't available: swift-corelibs-foundation on
/// Linux needs a libcurl built with WebSocket support, which common distros lack.
/// Same message semantics as the WebSocket transport, so the client above can't tell.
public actor PollingTransport: DockgeTransport {
    /// Engine.IO v4 separates packets in a polling payload with the record separator.
    static let separator: Character = "\u{1E}"

    private let session: URLSession
    private var baseURL: URL?
    private var headers: [String: String] = [:]
    private var sid: String?
    private var inbox: [String] = []
    private var waiters: [CheckedContinuation<String, any Error>] = []
    private var failure: DockgeError?
    private var pollTask: Task<Void, Never>?
    private var sendTail: Task<Void, any Error>?

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        // Long polls are held up to pingInterval (25 s by default); allow well beyond that.
        configuration.timeoutIntervalForRequest = 90
        session = URLSession(configuration: configuration)
    }

    /// Accepts the WebSocket request `SocketIOClient` builds and derives the polling URL from it.
    public func connect(_ request: URLRequest) async throws {
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw DockgeError.invalidURL(request.url?.absoluteString ?? "")
        }
        components.scheme = components.scheme == "wss" ? "https" : (components.scheme == "ws" ? "http" : components.scheme)
        components.queryItems = (components.queryItems ?? []).filter { $0.name != "transport" } + [URLQueryItem(name: "transport", value: "polling")]
        guard let base = components.url else { throw DockgeError.invalidURL(url.absoluteString) }
        baseURL = base
        headers = request.allHTTPHeaderFields ?? [:]

        let packets = try await get()
        guard let open = packets.first, case .open(let handshake) = try EngineIOPacket.decode(open) else {
            throw DockgeError.protocolViolation("expected Engine.IO open packet")
        }
        sid = handshake.sid
        packets.forEach(enqueue)
        pollTask = Task { [weak self] in await self?.pollLoop() }
    }

    public func send(_ text: String) async throws {
        if let failure { throw failure }
        // Engine.IO rejects overlapping POSTs from one client: serialise them.
        let previous = sendTail
        let task = Task { [weak self] in
            _ = await previous?.result
            guard let self else { throw DockgeError.notConnected }
            try await self.post(text)
        }
        sendTail = task
        try await task.value
    }

    public func receive() async throws -> String {
        if !inbox.isEmpty { return inbox.removeFirst() }
        if let failure { throw failure }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    public func close() async {
        guard failure == nil else { return }
        if sid != nil { try? await post(EngineIOPacket.close.encoded) }
        fail(.disconnected("closed"))
    }

    // MARK: Payload framing

    static func split(_ payload: String) -> [String] {
        payload.split(separator: separator, omittingEmptySubsequences: true).map(String.init)
    }

    // MARK: Internals

    private func pollLoop() async {
        while failure == nil, !Task.isCancelled {
            do {
                let packets = try await get()
                packets.forEach(enqueue)
                if packets.contains(EngineIOPacket.close.encoded) {
                    fail(.disconnected("server closed the connection"))
                }
            } catch {
                fail(error as? DockgeError ?? .disconnected(error.localizedDescription))
            }
        }
    }

    private func url() throws -> URL {
        guard let baseURL, var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw DockgeError.notConnected
        }
        var items = components.queryItems ?? []
        if let sid { items.append(URLQueryItem(name: "sid", value: sid)) }
        items.append(URLQueryItem(name: "t", value: String(UInt64.random(in: 0...UInt64.max), radix: 36)))
        components.queryItems = items
        guard let url = components.url else { throw DockgeError.notConnected }
        return url
    }

    private func request(method: String, body: String? = nil) throws -> URLRequest {
        var request = URLRequest(url: try url())
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.httpBody = Data(body.utf8)
            request.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func get() async throws -> [String] {
        let (data, response) = try await session.data(for: request(method: "GET"))
        try check(response)
        return Self.split(String(decoding: data, as: UTF8.self))
    }

    private func post(_ text: String) async throws {
        let (_, response) = try await session.data(for: request(method: "POST", body: text))
        try check(response)
    }

    private func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw DockgeError.protocolViolation("not an HTTP response") }
        // A redirect followed to Cloudflare Access's login page answers 200 with HTML.
        if sid == nil, let host = http.url?.host, HandshakeFailure.isAccessHost(host) {
            throw HandshakeFailure.classify(statusCode: http.statusCode, headers: http.allHeaderFields, url: http.url)
        }
        guard http.statusCode == 200 else {
            throw sid == nil
                ? HandshakeFailure.classify(statusCode: http.statusCode, headers: http.allHeaderFields, url: http.url)
                : DockgeError.disconnected("HTTP \(http.statusCode)")
        }
    }

    private func enqueue(_ text: String) {
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: text)
        } else {
            inbox.append(text)
        }
    }

    private func fail(_ error: DockgeError) {
        guard failure == nil else { return }
        failure = error
        pollTask?.cancel()
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(throwing: error) }
    }
}
