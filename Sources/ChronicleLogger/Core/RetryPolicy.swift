import Foundation

/// Pure-value type that encodes the exponential-backoff retry strategy.
///
/// Spec table:
/// | Attempt | Delay |
/// |---------|-------|
/// | 1       | 2s    |
/// | 2       | 4s    |
/// | 3       | 8s    |
/// | 4       | 16s   |
/// | 5       | 32s   |
/// | Max     | 60s   |
///
/// Formula: `delay = min(baseDelay × 2ⁿ, maxDelay)` where `n` is 0-indexed.
public struct RetryPolicy: Sendable {

    /// Maximum number of upload attempts before a batch is permanently abandoned.
    public let maxRetries: Int

    /// Delay before the first retry (attempt index 0). Default: 2 seconds.
    public let baseDelay: TimeInterval

    /// Hard ceiling on any calculated delay. Default: 60 seconds.
    public let maxDelay: TimeInterval

    public init(
        maxRetries: Int = 5,
        baseDelay: TimeInterval = 2.0,
        maxDelay: TimeInterval = 60.0
    ) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    // MARK: - Calculations

    /// Seconds to wait before retry number `attempt` (0-indexed).
    ///
    /// Examples with default settings:
    /// - `delay(for: 0)` → 2s
    /// - `delay(for: 1)` → 4s
    /// - `delay(for: 2)` → 8s
    /// - `delay(for: 4)` → 32s
    /// - `delay(for: 5)` → 60s (capped)
    public func delay(for attempt: Int) -> TimeInterval {
        let exponential = baseDelay * pow(2.0, Double(max(0, attempt)))
        return min(exponential, maxDelay)
    }

    /// Returns `true` when the event's current retry count is still below
    /// `maxRetries` and another attempt is warranted.
    public func shouldRetry(retryCount: Int) -> Bool {
        retryCount < maxRetries
    }

    /// Returns `true` when a batch has exhausted all allowed retries and
    /// should be permanently abandoned.
    public func isExhausted(retryCount: Int) -> Bool {
        retryCount >= maxRetries
    }
}
