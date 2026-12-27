import Foundation

/// Polls Dockge's terminal buffer to find out how an interrupted compose action ended.
///
/// Dockge 1.5.0 deletes a terminal when its compose process exits, so an empty buffer means
/// the action finished. Compose actions run several processes under the same terminal name
/// (`updateStack` runs `pull`, then `up`), so the buffer can be briefly empty between them:
/// only `emptyDuration` of consecutive empty polls counts as finished. A buffer that never
/// empties finishes after `unchangedDuration` without changing (a silent but non-empty
/// buffer is still working — a large layer can take minutes). The overall `timeout` counts
/// from the last change, so an active pull is never cut off. All durations count awake time
/// only (see ``AwakeClock``).
public enum ReconcileMonitor {
    public struct Configuration: Sendable, Equatable {
        public var pollInterval: Duration
        public var emptyDuration: Duration
        public var unchangedDuration: Duration
        public var timeout: Duration

        public init(
            pollInterval: Duration = .seconds(2),
            emptyDuration: Duration = .seconds(8),
            unchangedDuration: Duration = .seconds(120),
            timeout: Duration = .seconds(600)
        ) {
            self.pollInterval = pollInterval
            self.emptyDuration = emptyDuration
            self.unchangedDuration = unchangedDuration
            self.timeout = timeout
        }
    }

    /// How the watch stopped.
    public enum EndReason: Equatable, Sendable {
        /// The buffer was empty for `emptyDuration`: Dockge deleted the terminal, the process ended.
        case ended
        /// The buffer stayed unchanged for `unchangedDuration` (or the timeout hit first).
        case unchanged
        /// The overall timeout since the last change passed without the terminal ending.
        case timedOut
    }

    public struct Result: Equatable, Sendable {
        /// The longest buffer seen (most complete output).
        public let output: String
        public let end: EndReason

        public init(output: String, end: EndReason) {
            self.output = output
            self.end = end
        }
    }

    /// Polls until the buffer ended, stopped changing, or timed out, returning the longest
    /// output seen and how it stopped.
    @MainActor
    public static func watch(
        configuration: Configuration = Configuration(),
        now: @escaping @Sendable () -> Date = { Date() },
        fetch: @escaping @MainActor () async -> String?,
        onBuffer: @escaping @MainActor (String) -> Void = { _ in }
    ) async -> Result {
        let emptyDuration = AwakeClock.seconds(configuration.emptyDuration)
        let unchangedDuration = AwakeClock.seconds(configuration.unchangedDuration)
        let timeout = AwakeClock.seconds(configuration.timeout)
        var clock = AwakeClock(pollInterval: configuration.pollInterval, now: now)
        var lastBuffer: String?
        var emptySince: TimeInterval?
        var lastChange: TimeInterval = 0
        var longest = ""

        while !Task.isCancelled {
            let elapsed = clock.elapsed
            if let buffer = await fetch() {
                if buffer.isEmpty {
                    if emptySince == nil { emptySince = elapsed }
                    if let emptySince, elapsed - emptySince >= emptyDuration {
                        return Result(output: longest, end: .ended)
                    }
                } else {
                    emptySince = nil
                    if buffer != lastBuffer {
                        lastBuffer = buffer
                        lastChange = elapsed
                        if buffer.count > longest.count { longest = buffer }
                        onBuffer(buffer)
                    } else if elapsed - lastChange >= unchangedDuration {
                        return Result(output: longest, end: .unchanged)
                    }
                    if elapsed - lastChange >= timeout {
                        return Result(output: longest, end: .timedOut)
                    }
                }
            }
            if clock.elapsed - lastChange >= timeout {
                return Result(output: longest, end: .timedOut)
            }
            try? await Task.sleep(for: configuration.pollInterval)
            let tick = clock.tick()
            // A jump (suspension) must not join the empty poll before it to the poll after it.
            if tick.jumped { emptySince = nil }
        }
        return Result(output: longest, end: .timedOut)
    }
}
