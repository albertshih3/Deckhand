import Testing
@testable import DockgeClient

@Suite struct BackoffTests {
    let backoff = Backoff(initial: .milliseconds(500), maximum: .seconds(30), multiplier: 2, jitter: 0.2)

    @Test func growsExponentially() {
        let noJitter = { 0.5 }
        #expect(backoff.delay(forAttempt: 0, random: noJitter) == .milliseconds(500))
        #expect(backoff.delay(forAttempt: 1, random: noJitter) == .seconds(1))
        #expect(backoff.delay(forAttempt: 3, random: noJitter) == .seconds(4))
    }

    @Test func capsAtMaximum() {
        #expect(backoff.delay(forAttempt: 20, random: { 0.5 }) == .seconds(30))
    }

    @Test func appliesJitterBothWays() {
        #expect(backoff.delay(forAttempt: 1, random: { 0 }) == .milliseconds(800))
        #expect(backoff.delay(forAttempt: 1, random: { 1 }) == .milliseconds(1200))
    }

    @Test func supportedVersionIsPinned() {
        #expect(Dockge.supportedVersion == "1.5.0")
    }
}
