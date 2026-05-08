import Testing
import Foundation
@testable import ChronicleLogger

// MARK: - Test doubles

/// A storage backend that throws on every write — used to verify
/// the engine swallows errors and never re-throws them.
private actor FailingStorage: LogStorage {
    func save(_ event: LogEvent) async throws {
        throw StorageError.saveFailed(underlying: NSError(domain: "test", code: -1))
    }
    func fetch(limit: Int) async throws -> [LogEvent] { [] }
    func fetch(limit: Int, maxRetries: Int) async throws -> [LogEvent] { [] }
    func delete(ids: [UUID]) async throws {}
    func count() async throws -> Int { 0 }
    func deleteOldest(count: Int) async throws {}
    func incrementRetryCount(for ids: [UUID]) async throws {}
}

/// A storage backend that records every save call — used to inspect
/// what the engine actually persisted.
private actor SpyStorage: LogStorage {
    private(set) var saved: [LogEvent] = []

    func save(_ event: LogEvent) async throws {
        saved.append(event)
    }
    func fetch(limit: Int) async throws -> [LogEvent] {
        Array(saved.prefix(limit))
    }
    func fetch(limit: Int, maxRetries: Int) async throws -> [LogEvent] {
        Array(saved.prefix(limit))
    }
    func delete(ids: [UUID]) async throws {
        let set = Set(ids)
        saved.removeAll { set.contains($0.id) }
    }
    func count() async throws -> Int { saved.count }
    func deleteOldest(count: Int) async throws {
        saved.removeFirst(min(count, saved.count))
    }
    func incrementRetryCount(for ids: [UUID]) async throws {}
}

// MARK: - Helpers

private func makeEngine(storage: any LogStorage = SpyStorage()) -> LoggerEngine {
    LoggerEngine(
        storage: storage,
        deviceInfo: DeviceInfo(deviceId: "test-device", appVersion: "1.0.0", osVersion: "18.0")
    )
}

// MARK: - Logging tests

@Suite("LoggerEngine — logging")
struct LoggerEngineLoggingTests {

    @Test("Logged event is persisted to storage")
    func logPersistsEvent() async throws {
        let storage = try SQLiteStorage()
        let engine  = makeEngine(storage: storage)

        await engine.log(event: "app_launch")

        let stored = try await storage.fetch(limit: 10)
        #expect(stored.count == 1)
        #expect(stored[0].event == "app_launch")
    }

    @Test("Log level is forwarded correctly")
    func logLevelForwarded() async throws {
        let storage = try SQLiteStorage()
        let engine  = makeEngine(storage: storage)

        await engine.log(event: "crash", level: .critical)

        let stored = try await storage.fetch(limit: 10)
        #expect(stored[0].level == .critical)
    }

    @Test("Metadata is forwarded to storage")
    func logMetadataForwarded() async throws {
        let storage = try SQLiteStorage()
        let engine  = makeEngine(storage: storage)
        let meta: [String: String] = ["screen": "Checkout", "userId": "u_99"]

        await engine.log(event: "purchase", metadata: meta)

        let stored = try await storage.fetch(limit: 10)
        #expect(stored[0].metadata == meta)
    }

    @Test("Each log call generates a unique event ID")
    func uniqueEventIds() async throws {
        let storage = try SQLiteStorage()
        let engine  = makeEngine(storage: storage)

        await engine.log(event: "e1")
        await engine.log(event: "e2")

        let stored = try await storage.fetch(limit: 10)
        #expect(stored[0].id != stored[1].id)
    }

    @Test("Timestamp is set at call time")
    func timestampSetAtCallTime() async throws {
        // Capture bounds with a 1ms buffer to absorb sub-millisecond
        // rounding from Unix-seconds → milliseconds storage conversion.
        let before  = Date().addingTimeInterval(-0.001)
        let storage = try SQLiteStorage()
        let engine  = makeEngine(storage: storage)

        await engine.log(event: "ts_test")

        let after  = Date().addingTimeInterval(0.001)
        let stored = try await storage.fetch(limit: 10)
        #expect(stored[0].timestamp >= before)
        #expect(stored[0].timestamp <= after)
    }
}

// MARK: - Error handling tests

@Suite("LoggerEngine — error handling")
struct LoggerEngineErrorTests {

    @Test("Storage failure does not propagate to caller")
    func storageFailureSwallowed() async {
        let engine = makeEngine(storage: FailingStorage())
        // Must complete without throwing — no `throws` on the test func
        await engine.log(event: "silent_fail")
    }

    @Test("Multiple storage failures are each swallowed")
    func multipleFailuresSwallowed() async {
        let engine = makeEngine(storage: FailingStorage())
        for i in 0..<10 {
            await engine.log(event: "fail_\(i)")
        }
    }
}

// MARK: - Metadata sanitization tests

@Suite("LoggerEngine — metadata sanitization")
struct LoggerEngineMetadataTests {

    @Test("Oversized keys are truncated to maxMetadataKeyLength")
    func oversizedKeyTruncated() async {
        let engine = makeEngine()
        let longKey = String(repeating: "k", count: 200)
        let result  = await engine.sanitize(metadata: [longKey: "value"])

        let truncated = String(repeating: "k", count: LoggerEngine.maxMetadataKeyLength)
        #expect(result[truncated] == "value")
    }

    @Test("Oversized values are truncated to maxMetadataValueLength")
    func oversizedValueTruncated() async {
        let engine     = makeEngine()
        let longValue  = String(repeating: "v", count: 500)
        let result     = await engine.sanitize(metadata: ["key": longValue])
        let expected   = String(repeating: "v", count: LoggerEngine.maxMetadataValueLength)

        #expect(result["key"] == expected)
    }

    @Test("Excess entries are dropped — only first maxMetadataEntries kept")
    func excessEntriesDropped() async {
        let engine = makeEngine()
        var bigMeta: [String: String] = [:]
        for i in 0..<(LoggerEngine.maxMetadataEntries + 5) {
            bigMeta["key_\(i)"] = "value_\(i)"
        }
        let result = await engine.sanitize(metadata: bigMeta)
        #expect(result.count == LoggerEngine.maxMetadataEntries)
    }

    @Test("Empty metadata passes through unchanged")
    func emptyMetadataPassThrough() async {
        let engine = makeEngine()
        let result = await engine.sanitize(metadata: [:])
        #expect(result.isEmpty)
    }

    @Test("Valid metadata is not modified")
    func validMetadataUnchanged() async {
        let engine = makeEngine()
        let meta: [String: String] = ["screen": "Home", "action": "tap"]
        let result = await engine.sanitize(metadata: meta)
        #expect(result == meta)
    }

    @Test("Sanitized metadata is what gets stored")
    func sanitizedMetadataStored() async throws {
        let storage = try SQLiteStorage()
        let engine  = makeEngine(storage: storage)

        let oversizeKey = String(repeating: "x", count: 200)
        await engine.log(event: "test", metadata: [oversizeKey: "val"])

        let stored = try await storage.fetch(limit: 1)
        let storedKey = stored[0].metadata.keys.first ?? ""
        #expect(storedKey.count == LoggerEngine.maxMetadataKeyLength)
    }
}

// MARK: - Concurrency tests

@Suite("LoggerEngine — concurrency")
struct LoggerEngineConcurrencyTests {

    @Test("100 concurrent log calls all persist without loss")
    func concurrentLogsNoDataloss() async throws {
        let storage = try SQLiteStorage()
        let engine  = makeEngine(storage: storage)
        let count   = 100

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<count {
                group.addTask { await engine.log(event: "concurrent_\(i)") }
            }
        }

        let total = try await storage.count()
        #expect(total == count)
    }

    @Test("Concurrent logs from multiple actors don't interleave incorrectly")
    func concurrentLogsFromMultipleActors() async throws {
        let storage = try SQLiteStorage()
        let engine  = makeEngine(storage: storage)

        async let task1: Void = withTaskGroup(of: Void.self) { group in
            for i in 0..<50 { group.addTask { await engine.log(event: "a_\(i)") } }
        }
        async let task2: Void = withTaskGroup(of: Void.self) { group in
            for i in 0..<50 { group.addTask { await engine.log(event: "b_\(i)") } }
        }
        _ = await (task1, task2)

        let total = try await storage.count()
        #expect(total == 100)
    }
}

// MARK: - DeviceInfo tests

@Suite("DeviceInfo")
struct DeviceInfoTests {

    @Test("Custom DeviceInfo stores provided values")
    func customDeviceInfo() {
        let info = DeviceInfo(deviceId: "dev-abc", appVersion: "2.3.1", osVersion: "17.0")
        #expect(info.deviceId == "dev-abc")
        #expect(info.appVersion == "2.3.1")
        #expect(info.osVersion == "17.0")
    }

    @Test("current() returns a non-empty deviceId")
    func currentDeviceIdNonEmpty() {
        let info = DeviceInfo.current()
        #expect(!info.deviceId.isEmpty)
    }

    @Test("current() returns a stable deviceId across calls")
    func currentDeviceIdIsStable() {
        let first  = DeviceInfo.current().deviceId
        let second = DeviceInfo.current().deviceId
        #expect(first == second)
    }

    @Test("current() returns a non-empty osVersion")
    func currentOsVersionNonEmpty() {
        #expect(!DeviceInfo.current().osVersion.isEmpty)
    }
}
