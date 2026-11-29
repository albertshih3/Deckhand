import Foundation
import DockgeClient

/// A Dockge server the user has added, as plain values (what the rest of the kit uses).
/// Persisted as `ServerRecord` (SwiftData); secrets live in the `SecretStore`.
public struct ServerConfig: Sendable, Hashable, Identifiable, Codable {
    public var id: UUID
    public var name: String
    /// In the user's preferred order. Order matters within each kind (first local is tried first).
    public var endpoints: [EndpointConfig]
    public var selectionMode: EndpointSelectionMode
    public var sortOrder: Int

    public init(id: UUID = UUID(), name: String, endpoints: [EndpointConfig], selectionMode: EndpointSelectionMode = .automatic, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.endpoints = endpoints
        self.selectionMode = selectionMode
        self.sortOrder = sortOrder
    }

    public var localEndpoints: [EndpointConfig] { endpoints.filter { $0.kind == .local } }
    public var remoteEndpoints: [EndpointConfig] { endpoints.filter { $0.kind == .remote } }
}

/// How a server picks which endpoint to use.
public enum EndpointSelectionMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// Wi-Fi rules, then a reachability probe, then the remote endpoint.
    case automatic
    /// Always the local endpoint.
    case local
    /// Always the remote endpoint.
    case remote
}

/// One way to reach a server.
public struct EndpointConfig: Sendable, Hashable, Identifiable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable { case local, remote }

    public enum HeaderPreset: String, Sendable, Hashable, Codable, CaseIterable {
        case none
        /// `CF-Access-Client-Id` / `CF-Access-Client-Secret` from a service token.
        case cloudflareAccess
        /// User-defined header names (values are secrets).
        case custom
    }

    public static let cloudflareHeaderNames = ["CF-Access-Client-Id", "CF-Access-Client-Secret"]

    public var id: UUID
    public var kind: Kind
    public var url: URL
    /// Wi-Fi network names on which this (local) endpoint should be used.
    public var wifiNames: [String]
    public var headerPreset: HeaderPreset
    /// Header names for `.custom`; values are stored as secrets.
    public var customHeaderNames: [String]

    public init(id: UUID = UUID(), kind: Kind, url: URL, wifiNames: [String] = [], headerPreset: HeaderPreset = .none, customHeaderNames: [String] = []) {
        self.id = id
        self.kind = kind
        self.url = url
        self.wifiNames = wifiNames
        self.headerPreset = headerPreset
        self.customHeaderNames = customHeaderNames
    }

    /// Names of the headers this endpoint sends.
    public var headerNames: [String] {
        switch headerPreset {
        case .none: []
        case .cloudflareAccess: Self.cloudflareHeaderNames
        case .custom: customHeaderNames
        }
    }

    /// Header names → values, read from `secrets`. Headers without a stored value are omitted.
    public func headers(from secrets: any SecretStore) throws -> [String: String] {
        var headers: [String: String] = [:]
        for name in headerNames {
            if let value = try secrets.string(for: .header(endpoint: id, name: name)) { headers[name] = value }
        }
        // A value that could inject headers is never sent.
        return HTTPHeader.sanitized(headers)
    }

    /// Plain `http` to a host that isn't on a private network: credentials would cross the internet unencrypted.
    public var isInsecureOverInternet: Bool {
        url.scheme?.lowercased() == "http" && !url.isPrivateNetworkHost
    }
}

extension URL {
    /// `localhost`, `.local`/`.lan`/`.home.arpa` names, RFC 1918, link-local, and the
    /// 100.64.0.0/10 range Tailscale uses. Hostnames that aren't IPs are assumed public.
    public var isPrivateNetworkHost: Bool {
        guard let host = host()?.lowercased() else { return false }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") || host.hasSuffix(".ts.net") {
            return true
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, host.split(separator: ".").count == 4, octets.allSatisfy({ (0...255).contains($0) }) else {
            // IPv6 unique-local (fc00::/7) and link-local (fe80::/10)
            let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return bare.hasPrefix("fc") || bare.hasPrefix("fd") || bare.hasPrefix("fe80") || bare == "::1"
        }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }
}
