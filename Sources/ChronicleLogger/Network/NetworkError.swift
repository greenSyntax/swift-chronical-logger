import Foundation

/// Errors that the network layer can surface to the upload manager.
public enum NetworkError: Error, Sendable {
    /// The HTTP response indicated a client error (4xx).
    case clientError(statusCode: Int, body: String?)
    /// The HTTP response indicated a server error (5xx).
    case serverError(statusCode: Int, body: String?)
    /// An unexpected non-2xx status code was received.
    case unexpectedStatusCode(statusCode: Int, body: String?)
    /// The request payload could not be JSON-encoded.
    case encodingFailed(underlying: Error)
    /// The URLSession threw an error (no connectivity, DNS failure, etc.).
    case transportFailed(underlying: Error)
    /// The response object was not an `HTTPURLResponse`.
    case invalidResponse
}

extension NetworkError {
    /// Returns `true` for transient failures that are worth retrying.
    public var isRetryable: Bool {
        switch self {
        case .serverError:       return true   // 5xx — server-side transient
        case .transportFailed:   return true   // network blip
        case .clientError:       return false  // 4xx — won't succeed on retry
        case .encodingFailed:    return false  // payload is broken
        case .unexpectedStatusCode, .invalidResponse: return false
        }
    }
}
