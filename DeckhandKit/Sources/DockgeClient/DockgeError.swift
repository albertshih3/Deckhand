import Foundation

/// Every error DockgeClient throws.
public enum DockgeError: Error, Sendable, Hashable {
    /// The server URL can't be turned into a Socket.IO endpoint.
    case invalidURL(String)
    /// The WebSocket upgrade was refused, typically by a proxy such as Cloudflare Access.
    /// `statusCode` is the HTTP status when known (e.g. 302 to a login page, 403).
    case handshakeRejected(statusCode: Int?)
    /// Cloudflare Access answered with its login page (no valid service token was sent).
    /// `host` is where the login page lives (e.g. `team.cloudflareaccess.com`).
    case cloudflareAccessLogin(host: String)
    /// Cloudflare Access refused the request although it reached Access (e.g. a token that
    /// isn't allowed by a Service Auth policy).
    case cloudflareAccessDenied
    /// The server sent something that isn't valid Engine.IO / Socket.IO.
    case protocolViolation(String)
    /// The Socket.IO namespace connection was refused (`CONNECT_ERROR`).
    case connectionRefused(String)
    /// An operation needs a connected socket.
    case notConnected
    /// The connection closed. The associated text describes why, when known.
    case disconnected(String?)
    /// The server stopped sending heartbeats.
    case heartbeatTimeout
    /// No reply arrived in time.
    case timeout
    /// Login was rejected (bad credentials, invalid/expired token, wrong 2FA code, rate limit).
    case authenticationFailed(String)
    /// The call needs a logged-in connection.
    case notAuthenticated
    /// The connected Dockge version doesn't have this feature.
    case unsupported(String)
    /// Dockge replied `{ ok: false, msg }`.
    case server(String)
    /// Dockge replied with a shape this client doesn't understand.
    case unexpectedResponse(String)
}

extension DockgeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): "Invalid server URL: \(url)"
        case .handshakeRejected(let status?):
            "The server refused the connection (HTTP \(status)). If Dockge is behind Cloudflare Access, check the service token and that the Access policy has a Service Auth rule."
        case .handshakeRejected(nil): "The server refused the WebSocket connection."
        case .cloudflareAccessLogin:
            "Cloudflare Access sent Deckhand to its login page, which apps can't use. In Cloudflare Zero Trust, create a service token, add a policy with the Service Auth action to your Dockge application, then enter the token's Client ID and Client Secret in Deckhand."
        case .cloudflareAccessDenied:
            "Cloudflare Access blocked the connection. Check that the service token is correct and that your Dockge application has a policy with the Service Auth action that includes it."
        case .protocolViolation(let detail): "Unexpected data from the server: \(detail)"
        case .connectionRefused(let message): "Connection refused: \(message)"
        case .notConnected: "Not connected to Dockge."
        case .disconnected(let reason?): "Disconnected: \(reason)"
        case .disconnected(nil): "Disconnected from Dockge."
        case .heartbeatTimeout: "Lost contact with Dockge (no heartbeat)."
        case .timeout: "Dockge didn't respond in time."
        case .authenticationFailed(let message): "Login failed: \(message)"
        case .notAuthenticated: "Log in to Dockge first."
        case .unsupported(let detail): "Not supported by this Dockge version: \(detail)"
        case .server(let message): message
        case .unexpectedResponse(let detail): "Unexpected response from Dockge: \(detail)"
        }
    }
}
