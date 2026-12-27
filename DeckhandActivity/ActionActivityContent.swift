import Foundation

/// The compose action a Live Activity is showing. Raw values match `StackAction`.
public nonisolated enum ActivityAction: String, CaseIterable, Codable, Hashable, Sendable {
    case start, stop, restart, update, down, delete, deploy

    /// SF Symbol shown inside the progress ring.
    public var symbolName: String {
        switch self {
        case .start: "play.fill"
        case .stop: "stop.fill"
        case .restart: "arrow.clockwise"
        case .update: "arrow.down.circle"
        case .down: "xmark.circle"
        case .delete: "trash"
        case .deploy: "paperplane"
        }
    }

    /// Short label for the single stage of a non-update action.
    public var stageLabel: String {
        switch self {
        case .start: String(localized: "Start")
        case .stop: String(localized: "Stop")
        case .restart: String(localized: "Restart")
        case .update: String(localized: "Update")
        case .down: String(localized: "Remove")
        case .delete: String(localized: "Delete")
        case .deploy: String(localized: "Deploy")
        }
    }
}

public nonisolated enum ActivityStageKind: String, Codable, Hashable, Sendable {
    case download, unpack, restart, apply
}

public nonisolated struct ActivityStageState: Codable, Hashable, Sendable {
    public var kind: ActivityStageKind
    /// Progress within this stage, 0...1.
    public var fraction: Double

    public init(kind: ActivityStageKind, fraction: Double) {
        self.kind = kind
        self.fraction = fraction
    }
}

/// How an action's overall progress maps onto its stages, from the tracker's real weights.
public nonisolated enum ActivityStageMath {
    public nonisolated struct Segment: Equatable, Sendable {
        public let kind: ActivityStageKind
        public let start: Double
        public let end: Double
    }

    /// Updating a running stack: pull (80% of the action: 85% download, 15% unpack), then
    /// `up` (recreate/start, 20%). Pull only (stopped stack): 85% download, 15% unpack.
    /// Every other action is one segment.
    public static func segments(action: String, wasRunning: Bool) -> [Segment] {
        if action == ActivityAction.update.rawValue {
            return wasRunning
                ? [Segment(kind: .download, start: 0, end: 0.68),
                   Segment(kind: .unpack, start: 0.68, end: 0.80),
                   Segment(kind: .restart, start: 0.80, end: 1)]
                : [Segment(kind: .download, start: 0, end: 0.85),
                   Segment(kind: .unpack, start: 0.85, end: 1)]
        }
        return [Segment(kind: .apply, start: 0, end: 1)]
    }

    public static func stages(action: String, wasRunning: Bool, fraction: Double) -> [ActivityStageState] {
        let overall = min(1, max(0, fraction))
        return segments(action: action, wasRunning: wasRunning).map { segment in
            let span = segment.end - segment.start
            let value = span > 0 ? (overall - segment.start) / span : 0
            return ActivityStageState(kind: segment.kind, fraction: min(1, max(0, value)))
        }
    }

    /// Overall fraction at which a stage starts.
    public static func start(of kind: ActivityStageKind, action: String, wasRunning: Bool) -> Double? {
        segments(action: action, wasRunning: wasRunning).first { $0.kind == kind }?.start
    }
}

public nonisolated enum ActivityQueueStatus: String, Codable, Hashable, Sendable {
    case waiting, running, done, failed, unknown
}

public nonisolated struct ActivityQueueItem: Codable, Hashable, Sendable {
    public var name: String
    public var status: ActivityQueueStatus

    public init(name: String, status: ActivityQueueStatus) {
        self.name = Self.truncated(name, 32)
        self.status = status
    }

    static func truncated(_ string: String, _ limit: Int) -> String {
        guard string.count > limit else { return string }
        return String(string.prefix(max(0, limit - 1))) + "…"
    }
}

/// The Live Activity's `ContentState`. Kept small: ActivityKit rejects payloads over 4 KB,
/// so names and the queue are capped here.
public nonisolated struct ActionActivityContent: Codable, Hashable, Sendable {
    public nonisolated enum Phase: Codable, Hashable, Sendable {
        case running
        case reconnecting
        case succeeded
        case failed(String)
        case unknown
    }

    public var stack: String
    public var action: String
    public var title: String
    public var status: String
    /// Overall progress of the run, 0...1.
    public var fraction: Double
    public var stages: [ActivityStageState]
    public var imagesDone: Int
    public var imagesTotal: Int
    public var containers: Int
    public var queue: [ActivityQueueItem]
    public var queueTotal: Int
    public var queueDone: Int
    public var queueFailed: Int
    public var queueUnknown: Int
    public var queueWaiting: Int
    public var startedAt: Date
    public var finishedAt: Date?
    public var phase: Phase

    public init(
        stack: String,
        action: String,
        title: String,
        status: String,
        fraction: Double,
        stages: [ActivityStageState] = [],
        imagesDone: Int = 0,
        imagesTotal: Int = 0,
        containers: Int = 0,
        queue: [ActivityQueueItem] = [],
        queueTotal: Int? = nil,
        queueDone: Int = 0,
        queueFailed: Int = 0,
        queueUnknown: Int = 0,
        queueWaiting: Int = 0,
        startedAt: Date,
        finishedAt: Date? = nil,
        phase: Phase = .running
    ) {
        self.stack = ActivityQueueItem.truncated(stack, 40)
        self.action = action
        self.title = ActivityQueueItem.truncated(title, 80)
        self.status = ActivityQueueItem.truncated(status, 80)
        self.fraction = min(1, max(0, fraction))
        self.stages = Array(stages.prefix(3)).map {
            ActivityStageState(kind: $0.kind, fraction: min(1, max(0, $0.fraction)))
        }
        self.imagesDone = max(0, imagesDone)
        self.imagesTotal = max(0, imagesTotal)
        self.containers = max(0, containers)
        self.queue = Array(queue.prefix(5)).map { ActivityQueueItem(name: $0.name, status: $0.status) }
        self.queueTotal = queueTotal ?? queue.count
        self.queueDone = queueDone
        self.queueFailed = max(0, queueFailed)
        self.queueUnknown = max(0, queueUnknown)
        self.queueWaiting = max(0, queueWaiting)
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        if case .failed(let message) = phase {
            self.phase = .failed(ActivityQueueItem.truncated(message, 160))
        } else {
            self.phase = phase
        }
    }

    /// True once the run has a terminal state (not running or reconnecting).
    public var isFinished: Bool {
        switch phase {
        case .running, .reconnecting: false
        case .succeeded, .failed, .unknown: true
        }
    }

    /// "2 of 4 images", used by the detail line.
    public func imagesLabel() -> String? {
        guard imagesTotal > 0 else { return nil }
        return imagesTotal == 1
            ? String(localized: "\(imagesDone) of \(imagesTotal) image")
            : String(localized: "\(imagesDone) of \(imagesTotal) images")
    }

    public func containersLabel() -> String? {
        guard containers > 0 else { return nil }
        return containers == 1
            ? String(localized: "\(containers) container")
            : String(localized: "\(containers) containers")
    }
}

/// Strict parser for the URL a Live Activity opens. Only `deckhand://activity/<uuid>` is valid.
public nonisolated enum ActivityDeepLink {
    public static let scheme = "deckhand"
    public static let host = "activity"

    public static func url(for id: UUID) -> URL {
        URL(string: "\(scheme)://\(host)/\(id.uuidString)")!
    }

    public static func activityID(from url: URL) -> UUID? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == host,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.hasPrefix("/") else { return nil }
        let raw = String(components.path.dropFirst())
        guard raw.count == 36, let id = UUID(uuidString: raw) else { return nil }
        // Reject extra components or percent-encoding tricks.
        guard url.pathComponents.count == 2 else { return nil }
        guard id.uuidString.lowercased() == raw.lowercased() else { return nil }
        return id
    }
}

#if os(iOS)
import ActivityKit

/// Attributes fixed for the whole run: one Live Activity per background run.
public nonisolated struct ActionActivityAttributes: ActivityAttributes {
    public typealias ContentState = ActionActivityContent

    public var runID: UUID
    public var serverName: String
    public var accent: String

    public init(runID: UUID, serverName: String, accent: String) {
        self.runID = runID
        self.serverName = ActivityQueueItem.truncated(serverName, 40)
        self.accent = accent
    }
}
#endif
