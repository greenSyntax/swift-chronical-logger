import Testing
import Foundation
@testable import ChronicleLogger

// MARK: - Test doubles

/// Counts how many times uploadBatch() was called — used to verify
/// the scheduler fires at the right cadence without real network calls.
private actor CountingUploadClient: Uploadable {
    private(set) var callCount: Int = 0

    func upload(logs: [LogEvent], deviceInfo: DeviceInfo) async throws {
        callCount += 1
    }
}

/// Stub that satisfies `UploadSchedulable` and counts every scheduler tick.
/// Unlike `CountingUploadClient`, this counts calls even when the queue is empty.
private actor CountingSchedulable: UploadSchedulable {
    private(set) var uploadBatchCallCount: Int = 0
    private(set) var drainQueueCallCount: Int = 0

    @discardableResult
    func uploadBatch() async -> Bool {
        uploadBatchCallCount += 1
        return true
    }

    func drainQueue() async {
        drainQueueCallCount += 1
    }
}

// MARK: - Helpers

private let testDeviceInfo = DeviceInfo(
    deviceId: "sched-device",
    appVersion: "1.0.0",
    osVersion: "18.0"
)

private func makeSchedulerStack(
    interval: TimeInterval = 5.0,
    batchSize: Int = 50
) throws -> (
    storage: SQLiteStorage,
    engine: LoggerEngine,
    client: CountingUploadClient,
    manager: UploadManager,
    scheduler: BatchScheduler
) {
    let storage   = try SQLiteStorage()
    let engine    = LoggerEngine(storage: storage, deviceInfo: testDeviceInfo)
    let client    = CountingUploadClient()
    var req       = URLRequest(url: URL(string: "https://example.com")!)
    let config    = LoggerConfig(
        apiKey: "k",
        apiRequest: req,
        batchSize: batchSize,
        uploadInterval: interval
    )
    let manager   = UploadManager(engine: engine, apiClient: client, config: config)
    let scheduler = BatchScheduler(uploadManager: manager, interval: interval)
    return (storage, engine, client, manager, scheduler)
}

// MARK: - Lifecycle tests

@Suite("BatchScheduler — lifecycle")
struct BatchSchedulerLifecycleTests {

    @Test("isRunning starts as false")
    func isRunningInitiallyFalse() async throws {
        let (_, _, _, _, scheduler) = try makeSchedulerStack()
        let running = await scheduler.isRunning
        #expect(!running)
    }

    @Test("isRunning becomes true after start()")
    func isRunningAfterStart() async throws {
        let (_, _, _, _, scheduler) = try makeSchedulerStack()
        await scheduler.start()
        let running = await scheduler.isRunning
        #expect(running)
        await scheduler.stop()
    }

    @Test("isRunning becomes false after stop()")
    func isRunningAfterStop() async throws {
        let (_, _, _, _, scheduler) = try makeSchedulerStack()
        await scheduler.start()
        await scheduler.stop()
        let running = await scheduler.isRunning
        #expect(!running)
    }

    @Test("Calling start() twice is idempotent")
    func startTwiceIdempotent() async throws {
        let (_, _, _, _, scheduler) = try makeSchedulerStack()
        await scheduler.start()
        await scheduler.start()   // second call must not create a second task
        let running = await scheduler.isRunning
        #expect(running)
        await scheduler.stop()
    }

    @Test("stop() on an already-stopped scheduler does not crash")
    func stopIdempotent() async throws {
        let (_, _, _, _, scheduler) = try makeSchedulerStack()
        await scheduler.stop()    // called without prior start
        await scheduler.stop()    // called again
        let running = await scheduler.isRunning
        #expect(!running)
    }

    @Test("Can restart scheduler after stop")
    func restartAfterStop() async throws {
        let (_, _, _, _, scheduler) = try makeSchedulerStack()
        await scheduler.start()
        await scheduler.stop()
        await scheduler.start()
        let running = await scheduler.isRunning
        #expect(running)
        await scheduler.stop()
    }
}

// MARK: - Flush tests

@Suite("BatchScheduler — manual flush")
struct BatchSchedulerFlushTests {

    @Test("flush() uploads all queued logs immediately")
    func flushUploadsAll() async throws {
        let (storage, engine, _, _, scheduler) = try makeSchedulerStack()

        for i in 0..<5 { await engine.log(event: "e\(i)") }

        await scheduler.flush()

        let remaining = try await storage.count()
        #expect(remaining == 0)
    }

    @Test("flush() on empty queue completes without error")
    func flushEmptyQueue() async throws {
        let (_, _, _, _, scheduler) = try makeSchedulerStack()
        await scheduler.flush()   // must not hang or throw
    }

    @Test("flush() drains all batches when logs exceed batchSize")
    func flushDrainsMultipleBatches() async throws {
        let (storage, engine, _, _, scheduler) = try makeSchedulerStack(batchSize: 3)

        for i in 0..<9 { await engine.log(event: "e\(i)") }

        await scheduler.flush()

        let remaining = try await storage.count()
        #expect(remaining == 0)
    }

    @Test("flush() works while scheduler is running")
    func flushWhileRunning() async throws {
        let (storage, engine, _, _, scheduler) = try makeSchedulerStack(interval: 60)

        for i in 0..<4 { await engine.log(event: "e\(i)") }

        await scheduler.start()
        await scheduler.flush()
        await scheduler.stop()

        let remaining = try await storage.count()
        #expect(remaining == 0)
    }

    @Test("flush() works while scheduler is stopped")
    func flushWhileStopped() async throws {
        let (storage, engine, _, _, scheduler) = try makeSchedulerStack()

        await engine.log(event: "offline_log")

        await scheduler.flush()

        let remaining = try await storage.count()
        #expect(remaining == 0)
    }
}

// MARK: - Periodic upload tests

@Suite("BatchScheduler — periodic firing")
struct BatchSchedulerPeriodicTests {

    @Test("Scheduler fires uploadBatch after the interval elapses", .timeLimit(.minutes(1)))
    func schedulerFiresAfterInterval() async throws {
        let stub      = CountingSchedulable()
        let scheduler = BatchScheduler(uploadManager: stub, interval: 0.05)

        await scheduler.start()
        // Wait for 2+ intervals.
        try await Task.sleep(for: .milliseconds(200))
        await scheduler.stop()

        let calls = await stub.uploadBatchCallCount
        #expect(calls >= 1)
    }

    @Test("Scheduler does NOT fire before interval elapses")
    func schedulerDoesNotFireEarly() async throws {
        let stub      = CountingSchedulable()
        let scheduler = BatchScheduler(uploadManager: stub, interval: 60)

        await scheduler.start()
        // Wait well below the 60-second interval.
        try await Task.sleep(for: .milliseconds(50))
        await scheduler.stop()

        let calls = await stub.uploadBatchCallCount
        #expect(calls == 0)
    }

    @Test("Scheduler fires multiple times over multiple intervals", .timeLimit(.minutes(1)))
    func schedulerFiresMultipleTimes() async throws {
        let stub      = CountingSchedulable()
        let scheduler = BatchScheduler(uploadManager: stub, interval: 0.05)

        await scheduler.start()
        // 300ms / 50ms interval = ~6 ticks; require at least 3.
        try await Task.sleep(for: .milliseconds(300))
        await scheduler.stop()

        let calls = await stub.uploadBatchCallCount
        #expect(calls >= 3)
    }

    @Test("After stop, scheduler makes no further upload calls")
    func noCallsAfterStop() async throws {
        let stub      = CountingSchedulable()
        let scheduler = BatchScheduler(uploadManager: stub, interval: 0.05)

        await scheduler.start()
        try await Task.sleep(for: .milliseconds(150))
        await scheduler.stop()

        let callsAtStop = await stub.uploadBatchCallCount

        // Sleep another 200ms — no new ticks should occur.
        try await Task.sleep(for: .milliseconds(200))

        let callsAfterStop = await stub.uploadBatchCallCount
        #expect(callsAfterStop == callsAtStop)
    }
}
