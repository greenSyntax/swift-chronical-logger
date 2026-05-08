import Testing
@testable import ChronicleLogger

@Suite("RetryPolicy — backoff calculation")
struct RetryPolicyBackoffTests {

    @Test("Attempt 0 returns baseDelay (2s)")
    func attempt0() {
        let policy = RetryPolicy()
        #expect(policy.delay(for: 0) == 2.0)
    }

    @Test("Attempt 1 returns 4s")
    func attempt1() {
        #expect(RetryPolicy().delay(for: 1) == 4.0)
    }

    @Test("Attempt 2 returns 8s")
    func attempt2() {
        #expect(RetryPolicy().delay(for: 2) == 8.0)
    }

    @Test("Attempt 3 returns 16s")
    func attempt3() {
        #expect(RetryPolicy().delay(for: 3) == 16.0)
    }

    @Test("Attempt 4 returns 32s")
    func attempt4() {
        #expect(RetryPolicy().delay(for: 4) == 32.0)
    }

    @Test("Attempt 5 is capped at 60s (2×2⁵=64 > 60)")
    func attempt5Capped() {
        #expect(RetryPolicy().delay(for: 5) == 60.0)
    }

    @Test("Very large attempt index is always capped at maxDelay")
    func largeAttemptCapped() {
        let policy = RetryPolicy()
        #expect(policy.delay(for: 100) == 60.0)
        #expect(policy.delay(for: 1000) == 60.0)
    }

    @Test("Delay doubles on each attempt up to cap")
    func delayDoubles() {
        let policy = RetryPolicy(baseDelay: 2.0, maxDelay: 60.0)
        var previous = policy.delay(for: 0)
        for attempt in 1...4 {
            let current = policy.delay(for: attempt)
            #expect(current == previous * 2)
            previous = current
        }
    }

    @Test("Custom baseDelay is respected")
    func customBaseDelay() {
        let policy = RetryPolicy(baseDelay: 1.0, maxDelay: 60.0)
        #expect(policy.delay(for: 0) == 1.0)
        #expect(policy.delay(for: 1) == 2.0)
        #expect(policy.delay(for: 2) == 4.0)
    }

    @Test("Custom maxDelay caps correctly")
    func customMaxDelay() {
        let policy = RetryPolicy(baseDelay: 2.0, maxDelay: 10.0)
        #expect(policy.delay(for: 0) == 2.0)
        #expect(policy.delay(for: 1) == 4.0)
        #expect(policy.delay(for: 2) == 8.0)
        #expect(policy.delay(for: 3) == 10.0)  // 16 > 10, capped
        #expect(policy.delay(for: 4) == 10.0)
    }

    @Test("Negative attempt index is treated as 0")
    func negativeAttemptTreatedAsZero() {
        let policy = RetryPolicy()
        #expect(policy.delay(for: -1) == policy.delay(for: 0))
    }
}

@Suite("RetryPolicy — shouldRetry / isExhausted")
struct RetryPolicyShouldRetryTests {

    @Test("shouldRetry is true for counts below maxRetries")
    func shouldRetryBelowMax() {
        let policy = RetryPolicy(maxRetries: 5)
        for count in 0..<5 {
            #expect(policy.shouldRetry(retryCount: count))
        }
    }

    @Test("shouldRetry is false at maxRetries")
    func shouldRetryAtMax() {
        let policy = RetryPolicy(maxRetries: 5)
        #expect(!policy.shouldRetry(retryCount: 5))
    }

    @Test("shouldRetry is false above maxRetries")
    func shouldRetryAboveMax() {
        let policy = RetryPolicy(maxRetries: 5)
        #expect(!policy.shouldRetry(retryCount: 6))
        #expect(!policy.shouldRetry(retryCount: 100))
    }

    @Test("isExhausted is the inverse of shouldRetry")
    func isExhaustedIsInverse() {
        let policy = RetryPolicy(maxRetries: 3)
        for count in 0...5 {
            #expect(policy.isExhausted(retryCount: count) == !policy.shouldRetry(retryCount: count))
        }
    }

    @Test("maxRetries of 0 means never retry")
    func zeroMaxRetries() {
        let policy = RetryPolicy(maxRetries: 0)
        #expect(!policy.shouldRetry(retryCount: 0))
        #expect(policy.isExhausted(retryCount: 0))
    }
}
