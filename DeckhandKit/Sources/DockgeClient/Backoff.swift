/// Exponential backoff with jitter for reconnect attempts.
public struct Backoff: Sendable, Hashable {
    public var initial: Duration
    public var maximum: Duration
    public var multiplier: Double
    /// Fraction of the delay randomised either way (0.2 = ±20%).
    public var jitter: Double

    public init(initial: Duration = .milliseconds(500), maximum: Duration = .seconds(30), multiplier: Double = 2, jitter: Double = 0.2) {
        self.initial = initial
        self.maximum = maximum
        self.multiplier = multiplier
        self.jitter = jitter
    }

    /// Delay before retry number `attempt` (0-based). `random` returns a value in 0...1.
    public func delay(forAttempt attempt: Int, random: () -> Double = { Double.random(in: 0...1) }) -> Duration {
        let base = seconds(initial) * pow(multiplier, Double(max(0, attempt)))
        let capped = min(base, seconds(maximum))
        let factor = 1 + jitter * (random() * 2 - 1)
        return .milliseconds(Int((capped * factor * 1000).rounded()))
    }

    private func seconds(_ duration: Duration) -> Double {
        let (s, attoseconds) = duration.components
        return Double(s) + Double(attoseconds) / 1e18
    }

    private func pow(_ base: Double, _ exponent: Double) -> Double {
        var result = 1.0
        for _ in 0..<Int(exponent) { result *= base }
        return result
    }
}
