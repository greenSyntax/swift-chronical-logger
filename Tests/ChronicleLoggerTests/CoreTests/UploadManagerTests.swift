import Testing
import Foundation
@testable import ChronicleLogger

// MARK: - Test doubles

/// Configurable mock upload backend.
private actor MockUploadClient: Uploadable {
    enum Behaviour {
        case succeed
        case failWithServerError(code: Int = 500)
        case failWithClientError(code: Int = 400)
        case failWithTransport
    }

    var behaviour: Behaviour = .succeed
    private(set) var callCount: Int = 0
    private(set) var lastLogs: [LogEvent] = []

    func upload(logs: [LogEvent], deviceInfo: DeviceInfo) async throws {
        callCount += 1
        lastLogs = logs
        switch behaviour {
        case .succeed:
            return
        case .failWithServerError(let code):
            throw NetworkError.serverError(statusCode: code, body: nil)
        case .failWithClientError(let code):
            throw NetworkError.clientError(statusCode: code, body: nil)
        case .failWithTransport:
            throw NetworkError.transportFailed(underlying: URLError(.notConnectedToInternet))
        }
    }
}

// MARK: - Helpers

private let testDeviceInfo = DeviceInfo(
    deviceId: "test-device",
    appVersion: "1.0.0",
    osVersion: "18.0"
)

private func makeConfig(batchSize: Int = 50, maxRetries: Int = 5) -> LoggerConfig {
    var req = URLRequest(url: URL(string: "https://logs.example.com")!)
    return LoggerConfig(apiKey: "key", apiRequest: req, batchSize: batchSize, maxRetries: maxRetries)
}

private func makeStack(
    batchSize: Int = 50,
    maxRetries: Int = 5
) throws -> (storage: SQLiteStorage, engine: LoggerEngine, client: MockUploadClient, manager: UploadManager) {
    let storage = try SQLiteStorage()
    let engine  = LoggerEngine(storage: storage, deviceInfo: testDeviceInfo)
    let client  = MockUploadClient()
    let config  = makeConfig(batchSize: batchSize, maxRetries: maxRetries)
    let manager = UploadManager(engine: engine, apiClient: client, config: config)
    return (storage, engine, client, manager)
}

// MARK: - Success path

@Suite("UploadManager — success path")
struct UploadManagerSuccessTests {

    @Test("Uploaded logs are deleted from storage")
    func uploadedLogsDeleted() async throws {
        let (storage, engine, _, manager) = try makeStack()

        await engine.log(event: "e1")
        await engine.log(event: "e2")

        await manager.uploadBatch()

        let remaining = try await storage.count()
        #expect(remaining == 0)
    }

    @Test("uploadedCount increments by the batch size")
    func uploadedCountIncrements() async throws {
        let (_, engine, _, manager) = try makeStack()

        await engine.log(event: "a")
        await engine.log(event: "b")
        await engine.log(event: "c")

        await manager.uploadBatch()

        let uploaded = await manager.uploadedCount
        #expect(uploaded == 3)
    }

    @Test("Empty queue returns false and makes no API call")
    func emptyQueueSkipsUpload() async throws {
        let (_, _, client, manager) = try makeStack()

        let processed = await manager.uploadBatch()

        #expect(!processed)
        let calls = await client.callCount
        #expect(calls == 0)
    }

    @Test("uploadBatch returns true when logs are present")
    func returnsTrueWhenLogsPresent() async throws {
        let (_, engine, _, manager) = try makeStack()
        await engine.log(event: "x")

        let processed = await manager.uploadBatch()
        #expect(processed)
    }

    @Test("drainQueue uploads all logs across multiple batches")
    func drainQueueAllBatches() async throws {
        let (storage, engine, _, manager) = try makeStack(batchSize: 3)

        for i in 0..<9 {
            await engine.log(event: "e\(i)")
        }

        await manager.drainQueue()

        let remaining = try await storage.count()
        #expect(remaining == 0)
        let uploaded = await manager.uploadedCount
        #expect(uploaded == 9)
    }

    @Test("Correct logs are sent in the API call")
    func correctLogsSent() async throws {
        let (_, engine, client, manager) = try makeStack()
        await engine.log(event: "order_placed", level: .info)

        await manager.uploadBatch()

        let sentLogs = await client.lastLogs
        #expect(sentLogs.count == 1)
        #expect(sentLogs[0].event == "order_placed")
    }
}

// MARK: - Retryable failure (5xx)

@Suite("UploadManager — retryable failures (5xx)")
struct UploadManagerRetryableFailureTests {

    @Test("Logs remain in storage after a retryable failure")
    func logsRemainAfterRetryableFailure() async throws {
        let (storage, engine, client, manager) = try makeStack()
        await client.setBehaviour(.failWithServerError())

        await engine.log(event: "keep_me")
        await manager.uploadBatch()

        let remaining = try await storage.count()
        #expect(remaining == 1)
    }

    @Test("failedBatchCount increments on server error")
    func failedBatchCountIncrements() async throws {
        let (_, engine, client, manager) = try makeStack()
        await client.setBehaviour(.failWithServerError())

        await engine.log(event: "fail")
        await manager.uploadBatch()

        let failed = await manager.failedBatchCount
        #expect(failed == 1)
    }

    @Test("retryCount increments on retryable error")
    func retryCountIncrements() async throws {
        let (_, engine, client, manager) = try makeStack()
        await client.setBehaviour(.failWithTransport)

        await engine.log(event: "retry_me")
        await manager.uploadBatch()

        let retries = await manager.retryCount
        #expect(retries == 1)
    }

    @Test("Logs are excluded from fetch once retry_count reaches maxRetries")
    func logsExcludedAfterMaxRetries() async throws {
        let (storage, engine, client, manager) = try makeStack(maxRetries: 3)
        await client.setBehaviour(.failWithServerError())

        await engine.log(event: "will_exhaust")

        // Fail 3 times — exhausts the retry budget
        await manager.uploadBatch()
        await manager.uploadBatch()
        await manager.uploadBatch()

        // On the 4th call the log is excluded by fetch(limit:maxRetries:3)
        await client.setBehaviour(.succeed)
        await manager.uploadBatch()

        // Log is still in storage (we never deleted it — it's just invisible)
        let count = try await storage.count()
        #expect(count == 1)
        // But uploadedCount hasn't changed
        let uploaded = await manager.uploadedCount
        #expect(uploaded == 0)
    }
}

// MARK: - Non-retryable failure (4xx)

@Suite("UploadManager — non-retryable failures (4xx)")
struct UploadManagerNonRetryableTests {

    @Test("Logs are abandoned (deleted) on 4xx error")
    func logsAbandonedOn4xx() async throws {
        let (storage, engine, client, manager) = try makeStack()
        await client.setBehaviour(.failWithClientError(code: 401))

        await engine.log(event: "bad_payload")
        await manager.uploadBatch()

        let remaining = try await storage.count()
        #expect(remaining == 0)
    }

    @Test("retryCount does NOT increment on non-retryable error")
    func retryCountUnchangedOn4xx() async throws {
        let (_, engine, client, manager) = try makeStack()
        await client.setBehaviour(.failWithClientError())

        await engine.log(event: "bad")
        await manager.uploadBatch()

        let retries = await manager.retryCount
        #expect(retries == 0)
    }

    @Test("failedBatchCount still increments on 4xx")
    func failedBatchCountIncrements4xx() async throws {
        let (_, engine, client, manager) = try makeStack()
        await client.setBehaviour(.failWithClientError())

        await engine.log(event: "bad")
        await manager.uploadBatch()

        let failed = await manager.failedBatchCount
        #expect(failed == 1)
    }
}

// MARK: - Batch size

@Suite("UploadManager — batch size")
struct UploadManagerBatchSizeTests {

    @Test("Only batchSize logs are sent per cycle")
    func batchSizeRespected() async throws {
        let (_, engine, client, manager) = try makeStack(batchSize: 3)

        for i in 0..<10 { await engine.log(event: "e\(i)") }

        await manager.uploadBatch()

        let sent = await client.lastLogs.count
        #expect(sent == 3)
    }

    @Test("Metrics reflect correct queued count")
    func metricsQueuedCount() async throws {
        let (storage, engine, _, manager) = try makeStack()

        for i in 0..<5 { await engine.log(event: "e\(i)") }

        let queued   = try await storage.count()
        let snapshot = await manager.metrics(queuedLogs: queued)
        #expect(snapshot.queuedLogs == 5)
    }
}

// MARK: - MockUploadClient helper

private extension MockUploadClient {
    func setBehaviour(_ b: Behaviour) {
        behaviour = b
    }
}
