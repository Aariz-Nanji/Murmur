import Foundation

/// How long to wait before retrying a failed sync, and when to stop.
///
/// The shape matters more than the numbers: fast enough that a brief tunnel costs seconds, slow
/// enough that a phone with no signal for an hour isn't burning battery on doomed requests.
public struct BackoffPolicy: Equatable, Sendable {
    /// Delay before the first retry, in seconds.
    public let base: TimeInterval
    /// Growth factor per attempt.
    public let multiplier: Double
    /// Ceiling, so late retries stay reachable rather than receding past usefulness.
    public let maximum: TimeInterval
    /// After this many failures the item is parked for a manual retry rather than looping forever.
    public let maximumAttempts: Int
    /// Random spread, 0...1, applied as a fraction of the computed delay.
    public let jitter: Double

    public init(
        base: TimeInterval,
        multiplier: Double,
        maximum: TimeInterval,
        maximumAttempts: Int,
        jitter: Double
    ) {
        self.base = base
        self.multiplier = multiplier
        self.maximum = maximum
        self.maximumAttempts = maximumAttempts
        self.jitter = jitter
    }

    /// 5 s, doubling, capped at 10 minutes, giving up after 12 tries — roughly an hour of
    /// trying, which covers a flight or a basement lecture hall.
    public static let standard = BackoffPolicy(
        base: 5, multiplier: 2, maximum: 600, maximumAttempts: 12, jitter: 0.2
    )

    public func delay(forAttempt attempt: Int) -> TimeInterval {
        let n = max(1, attempt)
        let raw = base * pow(multiplier, Double(n - 1))
        let capped = min(raw, maximum)
        guard jitter > 0 else { return capped }

        let spread = capped * jitter
        let jittered = capped + Double.random(in: -spread...spread)
        // Clamped *after* jitter, not before. Jittering a value already at the ceiling would
        // otherwise push it above `maximum` — with the standard policy, up to 12 minutes against
        // a stated ceiling of 10 — which makes the field a suggestion rather than a bound.
        return min(maximum, max(0, jittered))
    }

    public func shouldRetry(after failures: Int) -> Bool {
        failures < maximumAttempts
    }
}
