import Foundation

/// Explains a refused connection, recognising Cloudflare Access's login redirect and denials
/// so the app can say what to fix instead of showing an HTTP status.
enum HandshakeFailure {
    static func classify(statusCode: Int, headers: [AnyHashable: Any], url: URL?) -> DockgeError {
        let fields = Dictionary(headers.compactMap { key, value -> (String, String)? in
            guard let key = key as? String else { return nil }
            return (key.lowercased(), String(describing: value))
        }, uniquingKeysWith: { first, _ in first })

        // The request was followed to the login page.
        if let host = url?.host, isAccessHost(host) {
            return .cloudflareAccessLogin(host: host)
        }
        // A redirect to the login page.
        if (300...399).contains(statusCode), let location = fields["location"] {
            let target = URL(string: location, relativeTo: url)?.absoluteURL
            if let target, let host = target.host, isAccessHost(host) || target.path.hasPrefix("/cdn-cgi/access/") {
                return .cloudflareAccessLogin(host: host)
            }
        }
        // Access itself refused the request.
        if statusCode == 401 || statusCode == 403,
           fields.keys.contains(where: { $0.hasPrefix("cf-access") }) {
            return .cloudflareAccessDenied
        }
        return .handshakeRejected(statusCode: statusCode)
    }

    static func isAccessHost(_ host: String) -> Bool {
        host.lowercased().hasSuffix(".cloudflareaccess.com")
    }
}
