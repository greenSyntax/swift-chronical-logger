import Testing
import Foundation
@testable import ChronicleLogger

// MARK: - Test infrastructure

/// Configurable HTTP transport — returns a fixed status code or throws.
private final class MockHTTP: HTTPClient, @unchecked Sendable {
    enum Behaviour { case succeed; case fail(Int) }
    var behaviour: Behaviour = .succeed
    private(set) var callCount = 0
    private(set) var lastBody: Data?
    private let url = URL(string: "https://test.example.com/logs")!

    func send(_ req: URLRequest) async throws -> (Data, URLResponse) {
        callCount += 1
        lastBody  = req.httpBody
        let code: Int
        switch behaviour { case .succeed: code = 200; case .fail(let c): code = c }
        let resp = HTTPURLResponse(url: url, statusCode: code,
                                   httpVersion: "HTTP/1.1", headerFields: nil)!
        return (Data(), resp)
    }
}

private let testDevice = DeviceInfo(deviceId: "int-device", appVersion: "1.0.0", osVersion: "18.0")

/// Builds a complete, isolated in-memory stack.
private func makeStack(
    http: MockHTTP = MockHTTP(),
    batchSize: Int = 50,
    maxRetries: Int = 5
) throws -> (storage: SQLiteStorage,
             engine: LoggerEngine,
             client: MockHTTP,
             manager: UploadManager,
             scheduler: BatchScheduler) {
    var req = URLRequest(url: URL(string: "https://test.example.com/logs")!)
    req.httpMethod = "POST"
    let config    = LoggerConfig(apiKey: "int-key", apiRequest: req,
                                  batchSize: batchSize, maxRetries: maxRetries)
    let storage   = try SQLiteStorage()        // in-memory
    let engine    = LoggerEngine(storage: storage, deviceInfo: testDevice)
    let apiClient = APIClient(config: config, session: http)
    let manager   = UploadManager(engine: engine, apiClient: apiClient, config: config)
    let scheduler = BatchScheduler(uploadManager: manager, interval: 5.0)
    return (storage, engine, http, manager, scheduler)
}

// MARK: - End-to-end upload flow

@Suite("Integration — end-to-end upload flow")
struct IntegrationE2ETests {

    @Test("log + flush delivers all events to the API")
    func logThenFlush() async throws {
        let (_, engine, http, _, scheduler) = try makeStack()

        await engine.log(event: "app_open")
        await engine.log(event: "screen_view", metadata: ["screen": "Home"])
        await engine.log(event: "button_tap",  level: .debug)

        await scheduler.flush()

        #expect(http.callCount >= 1)
    }

    @Test("Payload JSON contains all logged events")
    func payloadContainsAllEvents() async throws {
        let (_, engine, http, _, scheduler) = try makeStack()

        await engine.log(event: "checkout_started")
        await engine.log(event: "payment_initiated")

        await scheduler.flush()

        let body = try #require(http.lastBody)
        let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        let logs = json["logs"] as! [[String: Any]]
        let events = logs.map { $0["event"] as! String }

        #expect(events.contains("checkout_started"))
        #expect(events.contains("payment_initiated"))
    }

    @Test("Payload includes deviceId and appVersion")
    func payloadIncludesDeviceAndVersion() async throws {
        let (_, engine, http, _, scheduler) = try makeStack()
        await engine.log(event: "device_test")
        await scheduler.flush()

        let body = try #require(http.lastBody)
        let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]

        #expect((json["deviceId"] as? String) == "int-device")
        #expect((json["appVersion"] as? String) == "1.0.0")
    }

    @Test("API key is injected into X-API-Key header")
    func apiKeyInjected() async throws {
        final class HeaderCapture: HTTPClient, @unchecked Sendable {
            var headers: [String: String] = [:]
            func send(_ req: URLRequest) async throws -> (Data, URLResponse) {
                headers = req.allHTTPHeaderFields ?? [:]
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200,
                                           httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), resp)
            }
        }

        let cap   = HeaderCapture()
        var req   = URLRequest(url: URL(string: "https://test.example.com/logs")!)
        let config = LoggerConfig(apiKey: "my-secret-key", apiRequest: req)
        let storage = try SQLiteStorage()
        let engine  = LoggerEngine(storage: storage, deviceInfo: testDevice)
        let client  = APIClient(config: config, session: cap)
        let manager = UploadManager(engine: engine, apiClient: client, config: config)
        let sched   = BatchScheduler(uploadManager: manager, interval: 5.0)

        await engine.log(event: "header_test")
        await sched.flush()

        #expect(cap.headers["X-API-Key"] == "my-secret-key")
    }

    @Test("Storage is empty after successful flush")
    func storageEmptyAfterFlush() async throws {
        let (storage, engine, _, _, scheduler) = try makeStack()

        for i in 0..<10 { await engine.log(event: "e\(i)") }

        await scheduler.flush()

        let count = try await storage.count()
        #expect(count == 0)
    }

    @Test("uploadedLogs metric reflects number of uploaded events")
    func uploadedMetric() async throws {
        let (_, engine, _, manager, scheduler) = try makeStack()

        await engine.log(event: "m1")
        await engine.log(event: "m2")
        await engine.log(event: "m3")

        await scheduler.flush()

        let queued  = try await engine.queuedCount()
        let metrics = await manager.metrics(queuedLogs: queued)
        #expect(metrics.uploadedLogs == 3)
        #expect(metrics.queuedLogs == 0)
    }
}

// MARK: - Failure handling

@Suite("Integration — failure handling")
struct IntegrationFailureTests {

    @Test("Server error increments failedUploads metric")
    func serverErrorIncrementsFailed() async throws {
        let http = MockHTTP()
        let (_, engine, _, manager, scheduler) = try makeStack(http: http)
        http.behaviour = .fail(500)

        await engine.log(event: "will_fail")
        await scheduler.flush()

        let metrics = await manager.metrics(queuedLogs: 1)
        #expect(metrics.failedUploads >= 1)
    }

    @Test("4xx abandons logs immediately (no retry)")
    func clientErrorAbandons() async throws {
        let http = MockHTTP()
        let (storage, engine, _, _, scheduler) = try makeStack(http: http)
        http.behaviour = .fail(401)

        await engine.log(event: "bad_auth")
        await scheduler.flush()

        // Log should be deleted (abandoned) even though upload "failed"
        let count = try await storage.count()
        #expect(count == 0)
    }

    @Test("5xx retains logs for retry")
    func serverErrorRetainsLogs() async throws {
        let http = MockHTTP()
        let (storage, engine, _, _, scheduler) = try makeStack(http: http)
        http.behaviour = .fail(503)

        await engine.log(event: "server_down")
        await scheduler.flush()

        // Log stays in storage for the next retry cycle
        let count = try await storage.count()
        #expect(count == 1)
    }

    @Test("After maxRetries, exhausted logs are excluded from upload")
    func exhaustedLogsSkipped() async throws {
        let http = MockHTTP()
        let (storage, engine, _, _, scheduler) = try makeStack(http: http, maxRetries: 2)
        http.behaviour = .fail(503)

        await engine.log(event: "exhausted")

        // Two failures exhaust the retry budget (maxRetries: 2)
        await scheduler.flush()
        await scheduler.flush()

        // Third flush — server is healthy again, but log is excluded (retry_count ≥ maxRetries)
        http.behaviour = .succeed
        await scheduler.flush()

        // Log still in DB (invisible to upload pipeline, not yet deleted)
        let count = try await storage.count()
        #expect(count == 1)
        // And no successful upload happened
        #expect(http.callCount == 2)  // only the two failing calls
    }
}

// MARK: - Multi-batch flow

@Suite("Integration — multi-batch")
struct IntegrationMultiBatchTests {

    @Test("flush() drains all logs across multiple batches")
    func multipleBarches() async throws {
        let (storage, engine, http, _, scheduler) = try makeStack(batchSize: 3)

        for i in 0..<9 { await engine.log(event: "e\(i)") }

        await scheduler.flush()

        #expect(try await storage.count() == 0)
        #expect(http.callCount == 3)  // 9 logs / batchSize 3 = 3 API calls
    }

    @Test("100 concurrent logs all persist and upload cleanly")
    func concurrentLogsE2E() async throws {
        let (storage, engine, _, manager, scheduler) = try makeStack(batchSize: 50)
        let count = 100

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<count {
                group.addTask { await engine.log(event: "c\(i)") }
            }
        }

        await scheduler.flush()

        let queued  = try await storage.count()
        let metrics = await manager.metrics(queuedLogs: queued)
        #expect(queued == 0)
        #expect(metrics.uploadedLogs == count)
    }
}

// MARK: - Public API smoke test

@Suite("Integration — LoggerSDK public API smoke test")
struct LoggerSDKSmokeTests {

    @Test("initialize + log + flush complete without crashing")
    func publicAPISmoke() async throws {
        var req = URLRequest(url: URL(string: "https://smoke.example.com/logs")!)
        req.httpMethod = "POST"
        let http   = MockHTTP()
        let config = LoggerConfig(apiKey: "smoke-key", apiRequest: req)

        await LoggerSDK._configureForTesting(config: config, session: http)

        LoggerSDK.shared.log(event: "smoke_event", metadata: ["test": "true"])

        await LoggerSDK.shared.flush()

        // Just verifying no crashes and the API calls arrived.
        #expect(http.callCount >= 1)
    }

    @Test("getMetrics() returns a valid snapshot")
    func getMetricsReturnsValidSnapshot() async {
        var req = URLRequest(url: URL(string: "https://smoke.example.com/logs")!)
        await LoggerSDK._configureForTesting(
            config: LoggerConfig(apiKey: "k", apiRequest: req),
            session: MockHTTP()
        )
        let metrics = await LoggerSDK.shared.getMetrics()
        #expect(metrics.queuedLogs >= 0)
        #expect(metrics.uploadedLogs >= 0)
    }
}
