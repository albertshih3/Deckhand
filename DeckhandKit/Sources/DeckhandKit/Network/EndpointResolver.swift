import Foundation

/// What the device's network looks like right now.
public struct NetworkContext: Sendable, Hashable {
    public var isConnected: Bool
    public var isOnWiFi: Bool
    /// Current Wi-Fi network name; `nil` when not on Wi-Fi or not permitted to read it.
    public var wifiName: String?

    public init(isConnected: Bool = true, isOnWiFi: Bool = false, wifiName: String? = nil) {
        self.isConnected = isConnected
        self.isOnWiFi = isOnWiFi
        self.wifiName = wifiName
    }
}

/// Which endpoint to use, and why (shown as the connection badge).
public struct EndpointResolution: Sendable, Hashable {
    public enum Reason: Sendable, Hashable {
        /// The user forced Local or Remote.
        case manualOverride
        /// The server has a single endpoint.
        case onlyEndpoint
        /// On a Wi-Fi network listed for the local endpoint.
        case wifiRuleMatched(String)
        /// Wi-Fi rules exist and the current network (or cellular) isn't one of them.
        case wifiRuleNotMatched(String?)
        /// No usable rule; the local endpoint answered a probe.
        case localReachable
        /// No usable rule; the local endpoint didn't answer.
        case localUnreachable
    }

    public var endpoint: EndpointConfig
    public var reason: Reason

    public init(endpoint: EndpointConfig, reason: Reason) {
        self.endpoint = endpoint
        self.reason = reason
    }
}

public enum EndpointResolverError: Error, Hashable {
    case noEndpoints
    case noEndpoint(EndpointConfig.Kind)
}

/// Chooses an endpoint: manual override → Wi-Fi rules → reachability probe → remote.
public struct EndpointResolver: Sendable {
    /// Returns true when an endpoint answers quickly (any HTTP response counts).
    public var probe: @Sendable (EndpointConfig) async -> Bool

    public init(probe: @escaping @Sendable (EndpointConfig) async -> Bool) {
        self.probe = probe
    }

    /// Probes with a short HTTP request. Cloudflare redirects etc. count as reachable.
    public static func http(timeout: Duration = .milliseconds(1500)) -> EndpointResolver {
        EndpointResolver { endpoint in
            let configuration = URLSessionConfiguration.ephemeral
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            configuration.timeoutIntervalForRequest = seconds
            configuration.timeoutIntervalForResource = seconds
            configuration.waitsForConnectivity = false
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            var request = URLRequest(url: endpoint.url)
            request.httpMethod = "HEAD"
            do {
                let (_, response) = try await session.data(for: request)
                return response is HTTPURLResponse
            } catch {
                return false
            }
        }
    }

    public func resolve(_ server: ServerConfig, context: NetworkContext) async throws -> EndpointResolution {
        guard !server.endpoints.isEmpty else { throw EndpointResolverError.noEndpoints }
        let locals = server.localEndpoints
        let remotes = server.remoteEndpoints

        switch server.selectionMode {
        case .local:
            guard let local = locals.first else { throw EndpointResolverError.noEndpoint(.local) }
            return EndpointResolution(endpoint: local, reason: .manualOverride)
        case .remote:
            guard let remote = remotes.first else { throw EndpointResolverError.noEndpoint(.remote) }
            return EndpointResolution(endpoint: remote, reason: .manualOverride)
        case .automatic:
            break
        }

        if server.endpoints.count == 1 { return EndpointResolution(endpoint: server.endpoints[0], reason: .onlyEndpoint) }
        guard let remote = remotes.first else {
            // Only local endpoints: use the first that answers, else the first.
            for local in locals where await probe(local) { return EndpointResolution(endpoint: local, reason: .localReachable) }
            return EndpointResolution(endpoint: locals[0], reason: .localUnreachable)
        }
        guard !locals.isEmpty else { return EndpointResolution(endpoint: remote, reason: .onlyEndpoint) }

        // 1. Wi-Fi rules (when we know the network name).
        let ruled = locals.filter { !$0.wifiNames.isEmpty }
        if let name = context.wifiName {
            if let match = ruled.first(where: { $0.wifiNames.contains(name) }) {
                return EndpointResolution(endpoint: match, reason: .wifiRuleMatched(name))
            }
            if !ruled.isEmpty && ruled.count == locals.count {
                return EndpointResolution(endpoint: remote, reason: .wifiRuleNotMatched(name))
            }
        } else if !ruled.isEmpty && ruled.count == locals.count && !context.isOnWiFi {
            // Cellular / wired-off: rules say local only applies on specific Wi-Fi.
            return EndpointResolution(endpoint: remote, reason: .wifiRuleNotMatched(nil))
        }

        // 2. No decisive rule (permission denied, or unruled locals): probe.
        for local in locals where await probe(local) {
            return EndpointResolution(endpoint: local, reason: .localReachable)
        }
        return EndpointResolution(endpoint: remote, reason: .localUnreachable)
    }
}
