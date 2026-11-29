import Foundation

/// How a running stack's services are doing, from Dockge's service status list.
public struct StackHealth: Sendable, Hashable {
    public var running: Int
    public var total: Int
    /// Services whose health check fails.
    public var unhealthy: Int

    public init(running: Int, total: Int, unhealthy: Int = 0) {
        self.running = running
        self.total = total
        self.unhealthy = unhealthy
    }

    public init(statuses: [String: [ServiceContainerStatus]]) {
        let all = statuses.values.compactMap(\.first?.status).map { $0.lowercased() }
        total = statuses.count
        running = all.filter { Self.upStates.contains($0) }.count
        unhealthy = all.filter { $0 == "unhealthy" }.count
    }

    /// Some services run and others don't.
    public var isPartial: Bool { running > 0 && running < total }
    public var hasProblems: Bool { isPartial || unhealthy > 0 }

    static let upStates: Set<String> = ["running", "healthy", "unhealthy", "starting", "restarting"]
}
