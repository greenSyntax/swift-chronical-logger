import Foundation

// MARK: - HTTPClient protocol

/// Thin abstraction over `URLSession` that lets tests inject a mock transport
/// without subclassing or swizzling.
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

// MARK: - URLSession conformance

extension URLSession: HTTPClient {
    public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await data(for: request)
    }
}

// MARK: - APIClient

/// Builds and fires the POST upload request, then maps the HTTP response to a
/// Swift result. It has no mutable state — all configuration is injected at
/// initialisation time.
public final class APIClient: Sendable {

    private let config: LoggerConfig
    private let session: any HTTPClient

    // ISO-8601 date strings are the standard wire format for timestamps.
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys  // deterministic output, helpful in tests
        return e
    }()

    public init(config: LoggerConfig, session: any HTTPClient = URLSession.shared) {
        self.config = config
        self.session = session
    }

    // MARK: - Public upload method

    /// Encodes `logs` into an `UploadPayload`, signs it with the API key, and
    /// POSTs it to the configured endpoint.
    ///
    /// - Throws: `NetworkError` on encoding failure, transport failure, or a
    ///   non-2xx HTTP response.
    public func upload(logs: [LogEvent], deviceInfo: DeviceInfo) async throws {
        let payload = UploadPayload(
            deviceId: deviceInfo.deviceId,
            appVersion: deviceInfo.appVersion,
            logs: logs
        )

        let body: Data
        do {
            body = try Self.encoder.encode(payload)
        } catch {
            throw NetworkError.encodingFailed(underlying: error)
        }

        var request = config.apiRequest
        request.httpMethod = "POST"
        request.httpBody   = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(config.apiKey,      forHTTPHeaderField: "X-API-Key")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.send(request)
        } catch {
            throw NetworkError.transportFailed(underlying: error)
        }

        try validate(response: response, data: data)
    }

    // MARK: - Response validation

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw NetworkError.invalidResponse
        }

        let statusCode = http.statusCode
        let body = String(data: data, encoding: .utf8)

        switch statusCode {
        case 200...299:
            return  // success
        case 400...499:
            throw NetworkError.clientError(statusCode: statusCode, body: body)
        case 500...599:
            throw NetworkError.serverError(statusCode: statusCode, body: body)
        default:
            throw NetworkError.unexpectedStatusCode(statusCode: statusCode, body: body)
        }
    }
}
