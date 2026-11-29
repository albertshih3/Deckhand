import Foundation
import Observation
import DeckhandKit

/// A server being added or edited. Turns user input into a `ServerConfig` plus secrets.
@MainActor
@Observable
final class ServerDraft {
    var id = UUID()
    var name = ""
    var localAddress = ""
    var remoteAddress = ""
    var usesCloudflareAccess = false
    var cloudflareClientID = ""
    var cloudflareClientSecret = ""
    var wifiNames: [String] = []
    var selectionMode: EndpointSelectionMode = .automatic

    private var localEndpointID = UUID()
    private var remoteEndpointID = UUID()
    private var sortOrder = 0

    init() {}

    /// Loads an existing server (header values come from `secrets`).
    init(config: ServerConfig, secrets: any SecretStore) {
        id = config.id
        name = config.name
        selectionMode = config.selectionMode
        sortOrder = config.sortOrder
        if let local = config.localEndpoints.first {
            localEndpointID = local.id
            localAddress = local.url.absoluteString
            wifiNames = local.wifiNames
        }
        if let remote = config.remoteEndpoints.first {
            remoteEndpointID = remote.id
            remoteAddress = remote.url.absoluteString
            usesCloudflareAccess = remote.headerPreset == .cloudflareAccess
            cloudflareClientID = (try? secrets.string(for: .header(endpoint: remote.id, name: "CF-Access-Client-Id"))) ?? ""
            cloudflareClientSecret = (try? secrets.string(for: .header(endpoint: remote.id, name: "CF-Access-Client-Secret"))) ?? ""
        }
    }

    var localURL: URL? { Self.normalize(localAddress, defaultScheme: "http") }
    var remoteURL: URL? { Self.normalize(remoteAddress, defaultScheme: "https") }

    var hasLocal: Bool { !localAddress.trimmingCharacters(in: .whitespaces).isEmpty }
    var hasRemote: Bool { !remoteAddress.trimmingCharacters(in: .whitespaces).isEmpty }

    var isLocalValid: Bool { !hasLocal || localURL != nil }
    var isRemoteValid: Bool {
        guard hasRemote else { return true }
        guard remoteURL != nil else { return false }
        return !usesCloudflareAccess || (!cloudflareClientID.isEmpty && !cloudflareClientSecret.isEmpty)
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        return (localURL ?? remoteURL)?.host() ?? String(localized: "My Server")
    }

    var canSave: Bool { (hasLocal || hasRemote) && isLocalValid && isRemoteValid }

    var remoteIsInsecure: Bool {
        guard let remoteURL else { return false }
        return EndpointConfig(kind: .remote, url: remoteURL).isInsecureOverInternet
    }

    func makeConfig() -> (ServerConfig, headerValues: [UUID: [String: String?]]) {
        var endpoints: [EndpointConfig] = []
        if hasLocal, let localURL {
            endpoints.append(EndpointConfig(id: localEndpointID, kind: .local, url: localURL, wifiNames: hasRemote ? wifiNames : []))
        }
        var headers: [UUID: [String: String?]] = [:]
        if hasRemote, let remoteURL {
            endpoints.append(EndpointConfig(id: remoteEndpointID, kind: .remote, url: remoteURL, headerPreset: usesCloudflareAccess ? .cloudflareAccess : .none))
            headers[remoteEndpointID] = [
                "CF-Access-Client-Id": usesCloudflareAccess ? cloudflareClientID.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                "CF-Access-Client-Secret": usesCloudflareAccess ? cloudflareClientSecret.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            ]
        }
        let mode: EndpointSelectionMode = endpoints.count > 1 ? selectionMode : .automatic
        let config = ServerConfig(id: id, name: displayName, endpoints: endpoints, selectionMode: mode, sortOrder: sortOrder)
        return (config, headers)
    }

    /// Endpoints with their headers, for testing before anything is saved.
    func endpointsForTesting() -> [(EndpointConfig, [String: String])] {
        let (config, values) = makeConfig()
        return config.endpoints.map { endpoint in
            let headers = (values[endpoint.id] ?? [:]).compactMapValues { $0 }
            return (endpoint, headers)
        }
    }

    /// `192.168.1.10:5001` → `http://192.168.1.10:5001`. Returns nil when there's no usable host.
    static func normalize(_ text: String, defaultScheme: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "\(defaultScheme)://\(text)" }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty, !host.contains(" ")
        else { return nil }
        var normalized = components
        if normalized.path == "/" { normalized.path = "" }
        return normalized.url
    }
}

/// Tries each endpoint's Socket.IO handshake so problems show up before signing in.
@MainActor
@Observable
final class ConnectionTest {
    enum State: Equatable {
        case pending
        case running
        case passed
        case failed(String)
    }

    struct Check: Identifiable {
        let id: UUID
        let kind: EndpointConfig.Kind
        let url: URL
        var state: State = .pending
    }

    private(set) var checks: [Check] = []
    private(set) var isRunning = false

    var anyPassed: Bool { checks.contains { $0.state == .passed } }
    var isFinished: Bool { !checks.isEmpty && !isRunning }

    func run(_ endpoints: [(EndpointConfig, [String: String])]) async {
        isRunning = true
        checks = endpoints.map { Check(id: $0.0.id, kind: $0.0.kind, url: $0.0.url, state: .running) }
        await withTaskGroup(of: (UUID, State).self) { group in
            for (endpoint, headers) in endpoints {
                group.addTask { (endpoint.id, await Self.check(endpoint.url, headers: headers)) }
            }
            for await (id, state) in group {
                if let index = checks.firstIndex(where: { $0.id == id }) { checks[index].state = state }
            }
        }
        isRunning = false
    }

    nonisolated static func check(_ url: URL, headers: [String: String]) async -> State {
        let connection = DeckhandRuntime.makeConnection(to: DockgeEndpoint(url: url, headers: headers))
        do {
            try await connection.connect(timeout: .seconds(8))
            await connection.disconnect()
            return .passed
        } catch DockgeError.handshakeRejected(let status) {
            if status == 302 || status == 401 || status == 403 {
                return .failed(String(localized: "Blocked by an access policy (HTTP \(status ?? 0)). Check your Cloudflare Access service token and that the application has a Service Auth rule."))
            }
            return .failed(String(localized: "The server refused the connection (HTTP \(status ?? 0)). Is this your Dockge address?"))
        } catch DockgeError.timeout {
            return .failed(String(localized: "No response. Check the address and that you're on a network that can reach it."))
        } catch {
            return .failed((error as? any LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}
