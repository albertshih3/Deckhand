import Foundation
import Testing
@testable import DeckhandKit

/// A clock tests can jump forward, simulating a trip to the Home Screen while the app is
/// suspended. It keeps following real time plus an offset so a poll loop still progresses
/// after the jump.
final class JumpClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0

    func now() -> Date {
        lock.withLock { Date().addingTimeInterval(offset) }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { offset += seconds }
    }
}

@MainActor
@Suite struct ReconcileMonitorTests {
    @Test(.timeLimit(.minutes(1))) func silentNonEmptyBufferIsNotTreatedAsFinished() async {
        // A large layer can print one line and stay silent for minutes. Empty for 80 ms is
        // not enough: only the 300 ms unchanged fallback ends this watch.
        let configuration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(15),
            emptyDuration: .milliseconds(80),
            unchangedDuration: .milliseconds(300),
            timeout: .seconds(2)
        )
        let result = await ReconcileMonitor.watch(configuration: configuration) {
            "⠿ big-layer Downloading [====>   ] 10MB/40MB"
        }
        #expect(result.output.contains("big-layer"))
        #expect(result.end == .unchanged)
    }

    @Test(.timeLimit(.minutes(1))) func emptyBufferFinishesAfterEmptyDuration() async {
        let configuration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(10),
            emptyDuration: .milliseconds(60),
            unchangedDuration: .seconds(2),
            timeout: .seconds(2)
        )
        let started = ContinuousClock.now
        let result = await ReconcileMonitor.watch(configuration: configuration) { "" }
        let elapsed = ContinuousClock.now - started
        #expect(result.output.isEmpty)
        #expect(result.end == .ended)
        #expect(elapsed >= .milliseconds(50))
        #expect(elapsed < .milliseconds(500))
    }

    @Test(.timeLimit(.minutes(1))) func briefEmptyGapBetweenPullAndUpDoesNotFinish() async {
        let configuration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(15),
            emptyDuration: .milliseconds(90),
            unchangedDuration: .milliseconds(150),
            timeout: .seconds(2)
        )
        let script = ScriptedBuffers(["pull", "", "", "", "up", "up", "up", "up"])
        let result = await ReconcileMonitor.watch(configuration: configuration) {
            await script.next()
        }
        #expect(result.output.contains("pull"))
        #expect(result.end == .unchanged)
    }

    @Test(.timeLimit(.minutes(1))) func clockJumpWithUnchangedBufferDoesNotFinishImmediately() async {
        let clock = JumpClock()
        let configuration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(20),
            emptyDuration: .milliseconds(40),
            unchangedDuration: .milliseconds(300),
            timeout: .seconds(2)
        )
        let started = Date()
        var polls = 0
        let result = await ReconcileMonitor.watch(configuration: configuration, now: { clock.now() }) {
            polls += 1
            if polls == 2 { clock.advance(300) } // 5 minutes on the Home Screen
            return "same silent layer"
        }
        let elapsed = Date().timeIntervalSince(started)
        #expect(result.end == .unchanged)
        #expect(elapsed > 0.25) // not tripped at once by the 5-minute jump
    }

    @Test(.timeLimit(.minutes(1))) func clockJumpBetweenEmptyPollsRestartsTheEmptyStreak() async {
        let clock = JumpClock()
        let configuration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(20),
            emptyDuration: .milliseconds(30),
            unchangedDuration: .milliseconds(120),
            timeout: .seconds(2)
        )
        var polls = 0
        let result = await ReconcileMonitor.watch(configuration: configuration, now: { clock.now() }) {
            polls += 1
            if polls == 1 {
                clock.advance(300) // suspension between two empty polls
                return ""
            }
            if polls == 2 { return "" }
            return "half"
        }
        #expect(result.output == "half")
        #expect(result.end == .unchanged) // the post-jump empty poll started a fresh streak
    }

    @Test(.timeLimit(.minutes(1))) func changingBufferPastTimeoutIsNotCutOff() async {
        let configuration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(10),
            emptyDuration: .milliseconds(40),
            unchangedDuration: .seconds(1),
            timeout: .milliseconds(50)
        )
        var polls = 0
        let result = await ReconcileMonitor.watch(configuration: configuration) {
            polls += 1
            if polls <= 12 { return "change \(polls) " + String(repeating: "x", count: polls) }
            return ""
        }
        #expect(result.end == .ended)
        #expect(result.output.hasPrefix("change 12 "))
        #expect(polls > 12) // the 50 ms timeout counted from the last change, not the start
    }

    @Test(.timeLimit(.minutes(1))) func nonEndingBufferReportsUnchangedAndTimedOut() async {
        let unchangedConfig = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(10),
            emptyDuration: .milliseconds(40),
            unchangedDuration: .milliseconds(60),
            timeout: .seconds(1)
        )
        let unchanged = await ReconcileMonitor.watch(configuration: unchangedConfig) { "still here" }
        #expect(unchanged.output == "still here")
        #expect(unchanged.end == .unchanged)

        let timeoutConfig = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(10),
            emptyDuration: .milliseconds(40),
            unchangedDuration: .seconds(1),
            timeout: .milliseconds(50)
        )
        let timedOut = await ReconcileMonitor.watch(configuration: timeoutConfig) { "never ends" }
        #expect(timedOut.output == "never ends")
        #expect(timedOut.end == .timedOut)
    }
}

private actor ScriptedBuffers {
    private var values: [String]
    private var index = 0

    init(_ values: [String]) { self.values = values }

    func next() -> String {
        defer { index += 1 }
        return values[min(index, values.count - 1)]
    }
}
