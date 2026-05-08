import Testing
import Foundation
@testable import ChronicleLogger

// MARK: - MockHTTPClient

/// Configurable mock that returns a predetermined response or throws an error.
private final class MockHTTPClient: HTTPClient, @unchecked Sendable {

    struct Response {
        let statusCode: Int
        let body: Data
        init(statusCode: Int, body: String = "") {
            self.statusCode = statusCode
            self.body = body.data(using: .utf8) ?? Data()
        }
    }

    private let url: URL
    var response: Response = Response(statusCode: 200)
    var errorToThrow: Error?
    private(set) var capturedRequests: [URLRequest] = []

    init(url: URL = URL(string: "https://logs.example.com/ingest")!) {
        self.url = url
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        capturedRequests.append(request)
        if let error = errorToThrow { throw error }
        let http = HTTPURLResponse(
            url: url,
            statusCode: response.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response.body, http)
    }
}

// MARK: - Helpers

private func makeConfig(
    url: String = "https://logs.example.com/ingest"
) -> LoggerConfig {
    var req = URLRequest(url: URL(string: url)!)
    req.timeoutInterval = 10
    return LoggerConfig(apiKey: "test-key-abc", apiRequest: req)
}

private let testDeviceInfo = DeviceInfo(
    deviceId: "device-xyz",
    appVersion: "1.0.0",
    osVersion: "18.0"
)

private func makeLogs(count: Int = 3) -> [LogEvent] {
    (0..<count).map { LogEvent(event: "event_\($0)", level: .info) }
}

// MARK: - Request construction tests

@Suite("APIClient — request construction")
struct APIClientRequestTests {

    @Test("Uses POST method")
    func usesPostMethod() async throws {
        let mock   = MockHTTPClient()
        let client = APIClient(config: makeConfig(), session: mock)

        try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)

        #expect(mock.capturedRequests.first?.httpMethod == "POST")
    }

    @Test("Sets Content-Type header to application/json")
    func setsContentTypeHeader() async throws {
        let mock   = MockHTTPClient()
        let client = APIClient(config: makeConfig(), session: mock)

        try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)

        let headers = mock.capturedRequests.first?.allHTTPHeaderFields
        #expect(headers?["Content-Type"] == "application/json")
    }

    @Test("Injects API key in X-API-Key header")
    func injectsApiKey() async throws {
        let mock   = MockHTTPClient()
        let client = APIClient(config: makeConfig(), session: mock)

        try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)

        let headers = mock.capturedRequests.first?.allHTTPHeaderFields
        #expect(headers?["X-API-Key"] == "test-key-abc")
    }

    @Test("Request body is valid JSON containing UploadPayload fields")
    func requestBodyIsValidJSON() async throws {
        let mock   = MockHTTPClient()
        let client = APIClient(config: makeConfig(), session: mock)
        let logs   = makeLogs(count: 2)

        try await client.upload(logs: logs, deviceInfo: testDeviceInfo)

        let body = mock.capturedRequests.first?.httpBody
        #expect(body != nil)

        let json = try JSONSerialization.jsonObject(with: body!) as? [String: Any]
        #expect(json?["deviceId"] as? String == "device-xyz")
        #expect(json?["appVersion"] as? String == "1.0.0")
        let logsArray = json?["logs"] as? [[String: Any]]
        #expect(logsArray?.count == 2)
    }

    @Test("Payload encodes all log fields")
    func payloadEncodesAllLogFields() async throws {
        let mock = MockHTTPClient()
        let client = APIClient(config: makeConfig(), session: mock)
        let event  = LogEvent(event: "checkout", level: .warning, metadata: ["item": "shoes"])

        try await client.upload(logs: [event], deviceInfo: testDeviceInfo)

        let body = mock.capturedRequests.first!.httpBody!
        let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        let firstLog = (json?["logs"] as? [[String: Any]])?.first

        #expect(firstLog?["event"] as? String == "checkout")
        #expect(firstLog?["level"] as? String == "warning")
        let meta = firstLog?["metadata"] as? [String: String]
        #expect(meta?["item"] == "shoes")
    }
}

// MARK: - Success response tests

@Suite("APIClient — success responses")
struct APIClientSuccessTests {

    @Test("200 OK does not throw")
    func status200DoesNotThrow() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 200)
        let client = APIClient(config: makeConfig(), session: mock)
        try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
    }

    @Test("201 Created does not throw")
    func status201DoesNotThrow() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 201)
        let client = APIClient(config: makeConfig(), session: mock)
        try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
    }

    @Test("299 boundary does not throw")
    func status299DoesNotThrow() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 299)
        let client = APIClient(config: makeConfig(), session: mock)
        try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
    }
}

// MARK: - Client error (4xx) tests

@Suite("APIClient — client errors (4xx)")
struct APIClientClientErrorTests {

    @Test("400 throws clientError")
    func status400ThrowsClientError() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 400, body: "bad request")
        let client = APIClient(config: makeConfig(), session: mock)

        await #expect(throws: NetworkError.self) {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
        }
    }

    @Test("401 throws clientError with correct status code")
    func status401ThrowsWithCorrectCode() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 401)
        let client = APIClient(config: makeConfig(), session: mock)

        do {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
            Issue.record("Expected throw")
        } catch let error as NetworkError {
            if case .clientError(let code, _) = error {
                #expect(code == 401)
            } else {
                Issue.record("Wrong error case: \(error)")
            }
        }
    }

    @Test("4xx errors are not retryable")
    func clientErrorNotRetryable() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 403)
        let client = APIClient(config: makeConfig(), session: mock)

        do {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
        } catch let error as NetworkError {
            #expect(!error.isRetryable)
        }
    }
}

// MARK: - Server error (5xx) tests

@Suite("APIClient — server errors (5xx)")
struct APIClientServerErrorTests {

    @Test("500 throws serverError")
    func status500ThrowsServerError() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 500, body: "internal error")
        let client = APIClient(config: makeConfig(), session: mock)

        do {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
            Issue.record("Expected throw")
        } catch let error as NetworkError {
            if case .serverError(let code, _) = error {
                #expect(code == 500)
            } else {
                Issue.record("Wrong error case: \(error)")
            }
        }
    }

    @Test("503 throws serverError")
    func status503ThrowsServerError() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 503)
        let client = APIClient(config: makeConfig(), session: mock)

        await #expect(throws: NetworkError.self) {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
        }
    }

    @Test("5xx errors are retryable")
    func serverErrorIsRetryable() async throws {
        let mock   = MockHTTPClient()
        mock.response = .init(statusCode: 503)
        let client = APIClient(config: makeConfig(), session: mock)

        do {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
        } catch let error as NetworkError {
            #expect(error.isRetryable)
        }
    }
}

// MARK: - Transport failure tests

@Suite("APIClient — transport failures")
struct APIClientTransportTests {

    @Test("URLSession error is wrapped in transportFailed")
    func urlSessionErrorWrapped() async throws {
        let mock   = MockHTTPClient()
        mock.errorToThrow = URLError(.notConnectedToInternet)
        let client = APIClient(config: makeConfig(), session: mock)

        do {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
            Issue.record("Expected throw")
        } catch let error as NetworkError {
            if case .transportFailed = error {
                #expect(true)
            } else {
                Issue.record("Wrong error case: \(error)")
            }
        }
    }

    @Test("Timeout error is retryable")
    func timeoutIsRetryable() async throws {
        let mock   = MockHTTPClient()
        mock.errorToThrow = URLError(.timedOut)
        let client = APIClient(config: makeConfig(), session: mock)

        do {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
        } catch let error as NetworkError {
            #expect(error.isRetryable)
        }
    }

    @Test("No-connection error is retryable")
    func noConnectionIsRetryable() async throws {
        let mock   = MockHTTPClient()
        mock.errorToThrow = URLError(.notConnectedToInternet)
        let client = APIClient(config: makeConfig(), session: mock)

        do {
            try await client.upload(logs: makeLogs(), deviceInfo: testDeviceInfo)
        } catch let error as NetworkError {
            #expect(error.isRetryable)
        }
    }
}

// MARK: - Empty payload test

@Suite("APIClient — edge cases")
struct APIClientEdgeCaseTests {

    @Test("Empty logs array still sends a valid payload")
    func emptyLogsPayload() async throws {
        let mock   = MockHTTPClient()
        let client = APIClient(config: makeConfig(), session: mock)

        try await client.upload(logs: [], deviceInfo: testDeviceInfo)

        let body = mock.capturedRequests.first?.httpBody
        let json = try JSONSerialization.jsonObject(with: body!) as? [String: Any]
        let logsArray = json?["logs"] as? [Any]
        #expect(logsArray?.isEmpty == true)
    }

    @Test("Large batch (1000 logs) encodes without error")
    func largeBatchEncodes() async throws {
        let mock   = MockHTTPClient()
        let client = APIClient(config: makeConfig(), session: mock)
        let logs   = (0..<1000).map { LogEvent(event: "e\($0)") }

        try await client.upload(logs: logs, deviceInfo: testDeviceInfo)

        #expect(mock.capturedRequests.count == 1)
    }
}
