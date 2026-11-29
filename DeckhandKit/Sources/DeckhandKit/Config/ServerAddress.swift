import Foundation

/// Turns what the user typed as a server address into a URL Deckhand will connect to.
public enum ServerAddress {
    /// `192.168.1.10:5001` → `http://192.168.1.10:5001`. Returns nil unless it's an http(s) URL
    /// with a host. Credentials in the URL (`user:pass@`) are refused: they'd be stored in plain
    /// text (and synced) with the server's settings. Query and fragment are dropped.
    public static func normalize(_ text: String, defaultScheme: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "\(defaultScheme)://\(text)" }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty, !host.contains(" "),
              components.user == nil, components.password == nil
        else { return nil }
        components.scheme = scheme
        components.query = nil
        components.fragment = nil
        if components.path == "/" { components.path = "" }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        return components.url
    }
}
