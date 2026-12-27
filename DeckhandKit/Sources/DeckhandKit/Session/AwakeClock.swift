import Foundation

/// Counts awake time for waits and polling loops. While the app is suspended the wall
/// clock keeps moving, so each loop step is capped at about two poll intervals: a 5-minute
/// trip to the Home Screen can't use up a 2-minute deadline or end a streak.
public struct AwakeClock: Sendable {
    private let maxStep: TimeInterval
    private let now: @Sendable () -> Date
    private var last: Date
    private var total: TimeInterval = 0

    public init(
        pollInterval: Duration,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.maxStep = Self.seconds(pollInterval) * 2
        self.now = now
        self.last = now()
    }

    /// Awake time elapsed so far, in seconds.
    public var elapsed: TimeInterval { total }

    /// Advances to now and returns the accumulated awake time and whether the jump looked
    /// like a suspension (much longer than one poll).
    @discardableResult
    public mutating func tick() -> (elapsed: TimeInterval, jumped: Bool) {
        let current = now()
        let raw = current.timeIntervalSince(last)
        last = current
        let jumped = raw > maxStep || raw < 0
        let step = min(max(0, raw), maxStep)
        total += step
        return (total, jumped)
    }

    /// Converts a `Duration` to seconds for comparisons with ``elapsed``.
    public static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
