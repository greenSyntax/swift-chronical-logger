import Testing
import Foundation
@testable import ChronicleLogger

// MARK: - LogLevel Tests

@Suite("LogLevel")
struct LogLevelTests {

    @Test("Raw values match spec strings")
    func rawValues() {
        #expect(LogLevel.debug.rawValue == "debug")
        #expect(LogLevel.info.rawValue == "info")
        #expect(LogLevel.warning.rawValue == "warning")
        #expect(LogLevel.error.rawValue == "error")
        #expect(LogLevel.critical.rawValue == "critical")
    }

    @Test("All cases round-trip through Codable")
    func codableRoundTrip() throws {
        for level in LogLevel.allCases {
            let data = try JSONEncoder().encode(level)
            let decoded = try JSONDecoder().decode(LogLevel.self, from: data)
            #expect(decoded == level)
        }
    }

    @Test("Decodes from raw string value")
    func decodesFromRawString() throws {
        let json = "\"critical\"".data(using: .utf8)!
        let level = try JSONDecoder().decode(LogLevel.self, from: json)
        #expect(level == .critical)
    }
}

// MARK: - LogEvent Tests

@Suite("LogEvent")
struct LogEventTests {

    @Test("Default initializer sets sensible defaults")
    func defaultInitialization() {
        let before = Date()
        let event = LogEvent(event: "app_launch")
        let after = Date()

        #expect(event.event == "app_launch")
        #expect(event.level == .info)
        #expect(event.metadata.isEmpty)
        #expect(event.timestamp >= before)
        #expect(event.timestamp <= after)
    }

    @Test("Custom initializer preserves all fields")
    func customInitialization() {
        let id = UUID()
        let ts = Date(timeIntervalSince1970: 1_000_000)
        let event = LogEvent(
            id: id,
            timestamp: ts,
            event: "payment_failed",
            level: .error,
            metadata: ["code": "402", "reason": "insufficient_funds"]
        )

        #expect(event.id == id)
        #expect(event.timestamp == ts)
        #expect(event.level == .error)
        #expect(event.event == "payment_failed")
        #expect(event.metadata["code"] == "402")
        #expect(event.metadata["reason"] == "insufficient_funds")
    }

    @Test("Each new LogEvent gets a unique UUID by default")
    func uniqueDefaultIds() {
        let a = LogEvent(event: "e")
        let b = LogEvent(event: "e")
        #expect(a.id != b.id)
    }

    @Test("JSON encoding includes all expected keys")
    func jsonEncodingKeys() throws {
        let event = LogEvent(
            id: UUID(),
            timestamp: Date(timeIntervalSince1970: 0),
            event: "screen_open",
            level: .warning,
            metadata: ["screen": "Home"]
        )

        let data = try JSONEncoder().encode(event)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        #expect(json["id"] != nil)
        #expect(json["timestamp"] != nil)
        #expect(json["level"] as? String == "warning")
        #expect(json["event"] as? String == "screen_open")
        #expect((json["metadata"] as? [String: String])?["screen"] == "Home")
    }

    @Test("Full Codable round-trip preserves every field")
    func codableRoundTrip() throws {
        let original = LogEvent(
            id: UUID(),
            timestamp: Date(timeIntervalSince1970: 1_746_700_000),
            event: "db_corruption_detected",
            level: .critical,
            metadata: ["table": "logs", "rows_affected": "5000"]
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(LogEvent.self, from: try encoder.encode(original))

        #expect(decoded.id == original.id)
        #expect(decoded.timestamp == original.timestamp)
        #expect(decoded.level == original.level)
        #expect(decoded.event == original.event)
        #expect(decoded.metadata == original.metadata)
    }

    @Test("Metadata serialization preserves all key-value pairs")
    func metadataSerialization() throws {
        let metadata: [String: String] = [
            "screen": "Checkout",
            "userId": "usr_42",
            "action": "tap_pay",
            "currency": "USD"
        ]
        let event = LogEvent(event: "purchase_attempt", metadata: metadata)
        let decoded = try JSONDecoder().decode(
            LogEvent.self,
            from: try JSONEncoder().encode(event)
        )

        #expect(decoded.metadata == metadata)
        #expect(decoded.metadata.count == 4)
    }

    @Test("Empty metadata round-trips correctly")
    func emptyMetadata() throws {
        let event = LogEvent(event: "no_meta")
        let decoded = try JSONDecoder().decode(
            LogEvent.self,
            from: try JSONEncoder().encode(event)
        )
        #expect(decoded.metadata.isEmpty)
    }
}

// MARK: - UploadPayload Tests

@Suite("UploadPayload")
struct UploadPayloadTests {

    @Test("Stores provided device and version info")
    func structure() {
        let payload = UploadPayload(deviceId: "dev-001", appVersion: "3.2.1", logs: [])
        #expect(payload.deviceId == "dev-001")
        #expect(payload.appVersion == "3.2.1")
        #expect(payload.logs.isEmpty)
    }

    @Test("Codable round-trip preserves all logs")
    func codableRoundTrip() throws {
        let logs = [
            LogEvent(event: "login", metadata: ["method": "biometric"]),
            LogEvent(event: "logout", level: .info)
        ]
        let payload = UploadPayload(deviceId: "dev-999", appVersion: "1.0.0", logs: logs)

        let decoded = try JSONDecoder().decode(
            UploadPayload.self,
            from: try JSONEncoder().encode(payload)
        )

        #expect(decoded.deviceId == payload.deviceId)
        #expect(decoded.appVersion == payload.appVersion)
        #expect(decoded.logs.count == 2)
        #expect(decoded.logs[0].event == "login")
        #expect(decoded.logs[1].event == "logout")
    }

    @Test("JSON keys use camelCase")
    func jsonKeys() throws {
        let payload = UploadPayload(deviceId: "d", appVersion: "1.0", logs: [])
        let data = try JSONEncoder().encode(payload)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        #expect(json["deviceId"] != nil)
        #expect(json["appVersion"] != nil)
        #expect(json["logs"] != nil)
    }
}

// MARK: - LoggerConfig Tests

@Suite("LoggerConfig")
struct LoggerConfigTests {

    @Test("Default values match spec")
    func defaults() {
        var req = URLRequest(url: URL(string: "https://logs.example.com/ingest")!)
        req.httpMethod = "POST"
        let config = LoggerConfig(apiKey: "key-abc", apiRequest: req)

        #expect(config.batchSize == 50)
        #expect(config.uploadInterval == 5.0)
        #expect(config.maxRetries == 5)
        #expect(config.maxDatabaseSize == 50 * 1024 * 1024)
    }

    @Test("Custom values are stored correctly")
    func customValues() {
        var req = URLRequest(url: URL(string: "https://logs.example.com/ingest")!)
        req.httpMethod = "POST"
        let config = LoggerConfig(
            apiKey: "my-key",
            apiRequest: req,
            batchSize: 100,
            uploadInterval: 10.0,
            maxRetries: 3,
            maxDatabaseSize: 10 * 1024 * 1024
        )

        #expect(config.apiKey == "my-key")
        #expect(config.batchSize == 100)
        #expect(config.uploadInterval == 10.0)
        #expect(config.maxRetries == 3)
        #expect(config.maxDatabaseSize == 10 * 1024 * 1024)
    }
}

// MARK: - LoggerMetrics Tests

@Suite("LoggerMetrics")
struct LoggerMetricsTests {

    @Test("Default values are all zero")
    func defaults() {
        let metrics = LoggerMetrics()
        #expect(metrics.queuedLogs == 0)
        #expect(metrics.uploadedLogs == 0)
        #expect(metrics.failedUploads == 0)
        #expect(metrics.retryCount == 0)
    }

    @Test("Custom values are stored correctly")
    func customValues() {
        let metrics = LoggerMetrics(
            queuedLogs: 42,
            uploadedLogs: 1000,
            failedUploads: 3,
            retryCount: 9
        )

        #expect(metrics.queuedLogs == 42)
        #expect(metrics.uploadedLogs == 1000)
        #expect(metrics.failedUploads == 3)
        #expect(metrics.retryCount == 9)
    }
}
