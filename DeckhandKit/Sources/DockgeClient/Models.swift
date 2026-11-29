import Foundation

/// Addresses a stack: which Dockge agent it lives on, and its name.
/// `agent == ""` is the Dockge instance you're connected to.
public struct StackRef: Sendable, Hashable, Codable {
    public var agent: String
    public var name: String

    public init(agent: String = "", name: String) {
        self.agent = agent
        self.name = name
    }

    public static func local(_ name: String) -> StackRef { StackRef(agent: "", name: name) }

    /// Dockge's rule for stack names: lowercase letters, digits, `_` and `-`.
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { scalar in
            ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_" || scalar == "-"
        }
    }
}

/// Dockge's stack status codes (`common/util-common.ts`).
public enum StackStatus: Int, Sendable, Hashable, Codable {
    case unknown = 0
    /// A compose file exists but nothing has been created.
    case createdFile = 1
    /// Containers exist but none are running.
    case createdStack = 2
    case running = 3
    case exited = 4

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(Int.self)
        self = StackStatus(rawValue: raw) ?? .unknown
    }
}

/// An entry in Dockge's stack list.
public struct StackSummary: Sendable, Hashable, Codable, Identifiable {
    public var id: StackRef { ref }

    public var name: String
    public var status: StackStatus
    public var isManagedByDockge: Bool
    public var composeFileName: String
    /// The agent endpoint this stack belongs to (`""` = this Dockge).
    public var agent: String

    public var ref: StackRef { StackRef(agent: agent, name: name) }

    public init(name: String, status: StackStatus, isManagedByDockge: Bool = true, composeFileName: String = "compose.yaml", agent: String = "") {
        self.name = name
        self.status = status
        self.isManagedByDockge = isManagedByDockge
        self.composeFileName = composeFileName
        self.agent = agent
    }

    enum CodingKeys: String, CodingKey { case name, status, isManagedByDockge, composeFileName, endpoint }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        status = (try? c.decode(StackStatus.self, forKey: .status)) ?? .unknown
        isManagedByDockge = (try? c.decode(Bool.self, forKey: .isManagedByDockge)) ?? true
        composeFileName = (try? c.decode(String.self, forKey: .composeFileName)) ?? "compose.yaml"
        agent = (try? c.decode(String.self, forKey: .endpoint)) ?? ""
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(status, forKey: .status)
        try c.encode(isManagedByDockge, forKey: .isManagedByDockge)
        try c.encode(composeFileName, forKey: .composeFileName)
        try c.encode(agent, forKey: .endpoint)
    }
}

/// A stack with its compose file and `.env`.
public struct StackDetail: Sendable, Hashable, Decodable {
    public var summary: StackSummary
    public var composeYAML: String
    public var composeENV: String
    public var primaryHostname: String?

    public var name: String { summary.name }
    public var status: StackStatus { summary.status }

    enum CodingKeys: String, CodingKey { case composeYAML, composeENV, primaryHostname }

    public init(summary: StackSummary, composeYAML: String, composeENV: String = "", primaryHostname: String? = nil) {
        self.summary = summary
        self.composeYAML = composeYAML
        self.composeENV = composeENV
        self.primaryHostname = primaryHostname
    }

    public init(from decoder: any Decoder) throws {
        summary = try StackSummary(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        composeYAML = (try? c.decode(String.self, forKey: .composeYAML)) ?? ""
        composeENV = (try? c.decode(String.self, forKey: .composeENV)) ?? ""
        primaryHostname = try? c.decode(String.self, forKey: .primaryHostname)
    }
}

/// One container of a compose service, from `docker compose ps`.
public struct ServiceContainerStatus: Sendable, Hashable, Codable {
    /// Health when the container has a health check (`healthy`, `unhealthy`, `starting`), else its state (`running`, `exited`, …).
    public var status: String
    /// Container name. `nil` on Dockge 1.5.0, which reports one status per service.
    public var name: String?

    public init(status: String, name: String? = nil) {
        self.status = status
        self.name = name
    }

    /// Decodes `serviceStatusList`: `{service: "running"}` (1.5.0) or `{service: [{status, name}]}` (newer).
    static func decodeList(_ value: JSONValue) throws -> [String: [ServiceContainerStatus]] {
        guard let object = value.objectValue else { throw DockgeError.unexpectedResponse("serviceStatusList: not an object") }
        return try object.mapValues { entry in
            if let status = entry.stringValue { return [ServiceContainerStatus(status: status)] }
            return try entry.decode([ServiceContainerStatus].self)
        }
    }
}

/// A row of `docker stats --no-stream --format json`. Values are Docker's display strings.
public struct ContainerStats: Sendable, Hashable, Decodable {
    public var name: String
    public var containerID: String?
    public var cpu: String?
    public var memoryUsage: String?
    public var memory: String?
    public var networkIO: String?
    public var blockIO: String?
    public var pids: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name", containerID = "ID", cpu = "CPUPerc", memoryUsage = "MemUsage", memory = "MemPerc"
        case networkIO = "NetIO", blockIO = "BlockIO", pids = "PIDs"
    }

    /// CPU usage as a number (`"12.5%"` → 12.5).
    public var cpuPercent: Double? { Self.percent(cpu) }
    /// Memory usage as a percentage of the limit.
    public var memoryPercent: Double? { Self.percent(memory) }

    static func percent(_ text: String?) -> Double? {
        guard let text else { return nil }
        return Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: ""))
    }
}

/// The `info` event. Version fields are only sent after login.
public struct ServerInfo: Sendable, Hashable, Decodable {
    public var version: String?
    public var latestVersion: String?
    public var isContainer: Bool?
    public var primaryHostname: String?
}

/// A Dockge agent (another Docker host managed through this Dockge).
public struct AgentInfo: Sendable, Hashable, Decodable {
    /// `""` is the Dockge instance you're connected to.
    public var endpoint: String
    public var url: String?
    public var name: String?

    public var isLocal: Bool { endpoint.isEmpty }

    enum CodingKeys: String, CodingKey { case endpoint, url, name, updatedName }

    public init(endpoint: String, url: String? = nil, name: String? = nil) {
        self.endpoint = endpoint
        self.url = url
        self.name = name
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        endpoint = (try? c.decode(String.self, forKey: .endpoint)) ?? ""
        url = (try? c.decode(String.self, forKey: .url)).flatMap { $0.isEmpty ? nil : $0 }
        let updated = (try? c.decode(String.self, forKey: .updatedName)).flatMap { $0.isEmpty ? nil : $0 }
        let name = (try? c.decode(String.self, forKey: .name)).flatMap { $0.isEmpty ? nil : $0 }
        self.name = updated ?? name
    }
}

public enum AgentStatus: String, Sendable, Hashable {
    case connecting, online, offline
}

/// Names of Dockge's server-side terminals.
public enum TerminalName {
    /// Output of compose actions (deploy, update, stop…) for a stack.
    public static func compose(_ ref: StackRef) -> String { "compose-\(ref.agent)-\(ref.name)" }
    /// `docker compose logs -f` for a stack.
    public static func combined(_ ref: StackRef) -> String { "combined-\(ref.agent)-\(ref.name)" }
}
