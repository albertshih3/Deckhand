import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Checks for user-entered header names and values (e.g. custom proxy headers), so a value
/// pasted with a line break can't inject extra headers into the request.
public enum HTTPHeader {
    /// RFC 9110 `token`: visible ASCII except separators.
    public static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 256 else { return false }
        let separators = Set("()<>@,;:\\\"/[]?={} \t".unicodeScalars)
        return name.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F && !separators.contains($0) }
    }

    /// No control characters (CR, LF, NUL…) other than tab, and a sane length.
    public static func isValidValue(_ value: String) -> Bool {
        guard value.utf8.count <= 8_192 else { return false }
        return value.unicodeScalars.allSatisfy { $0 == "\t" || ($0.value >= 0x20 && $0.value != 0x7F) }
    }

    /// `headers` without the entries that fail either check.
    public static func sanitized(_ headers: [String: String]) -> [String: String] {
        headers.filter { isValidName($0.key) && isValidValue($0.value) }
    }
}

/// Which HTTP redirects a connection to Dockge may follow. Deckhand sends proxy credentials
/// (e.g. a Cloudflare Access client secret) as headers, and URLSession copies them onto the
/// redirected request, so only same-origin redirects (or an http → https upgrade on the same
/// host) are followed. Anything else, such as Cloudflare Access's login page, is reported from
/// the redirect response instead.
public enum RedirectPolicy {
    public static func allows(from original: URL, to target: URL) -> Bool {
        guard let fromScheme = httpScheme(original), let toScheme = httpScheme(target) else { return false }
        guard fromScheme == toScheme || (fromScheme == "http" && toScheme == "https") else { return false }
        guard let fromHost = original.host()?.lowercased(), let toHost = target.host()?.lowercased(),
              fromHost == toHost else { return false }
        return original.port == target.port
    }

    private static func httpScheme(_ url: URL) -> String? {
        switch url.scheme?.lowercased() {
        case "http", "ws": "http"
        case "https", "wss": "https"
        default: nil
        }
    }
}

#if !canImport(FoundationNetworking)
/// Applies `RedirectPolicy` to every task of a session.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let from = task.originalRequest?.url, let to = request.url, RedirectPolicy.allows(from: from, to: to) else {
            return nil
        }
        return request
    }
}
#endif
