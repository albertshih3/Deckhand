import Foundation

/// Namespace for facts about the Dockge server this module talks to.
///
/// `DockgeClient` is Foundation-only: keep Apple-only frameworks out so it builds on Linux.
public enum Dockge {
    /// The Dockge release this client is developed and integration-tested against.
    /// Deckhand supports the latest Dockge release only.
    public static let supportedVersion = "1.5.0"

    /// Features that depend on the server's Dockge version.
    public struct Capabilities: Sendable, Hashable {
        /// Per-service start/stop/restart (`startService` …). Not in 1.5.0; on Dockge's main branch.
        public var serviceActions: Bool
        /// `docker stats` per container (`dockerStats`). Not in 1.5.0; on Dockge's main branch.
        public var dockerStats: Bool
        /// `serviceStatusList` lists each container (name + status), not one status per service.
        public var perContainerStatus: Bool

        public init(version: String?) {
            let newerThan150 = version.map { Dockge.compare($0, "1.5.0") == .orderedDescending } ?? false
            serviceActions = newerThan150
            dockerStats = newerThan150
            perContainerStatus = newerThan150
        }
    }

    /// Compares dotted numeric versions (`"1.10.0" > "1.9.2"`). Pre-release suffixes are ignored.
    /// How a server's version relates to the one Deckhand is tested with. Patch releases of
    /// the supported minor version count as supported.
    public enum VersionSupport: Sendable, Hashable {
        case supported
        /// Newer than tested: things may have changed.
        case newer(String)
        /// Older than supported: Deckhand may use calls it doesn't have.
        case older(String)
        case unknown

        public init(version: String?) {
            guard let version, !version.isEmpty else { self = .unknown; return }
            func minor(_ version: String) -> String {
                let core = version.split(separator: "-").first.map(String.init) ?? version
                return core.split(separator: ".").prefix(2).joined(separator: ".")
            }
            if minor(version) == minor(Dockge.supportedVersion) {
                self = .supported
            } else {
                self = Dockge.compare(version, Dockge.supportedVersion) == .orderedDescending ? .newer(version) : .older(version)
            }
        }
    }

    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ version: String) -> [Int] {
            let core = version.split(separator: "-").first.map(String.init) ?? version
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(lhs), b = parts(rhs)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
