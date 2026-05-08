import Foundation

/// Configuration object passed to ``LoggerSDK/initialize(config:)``.
public struct LoggerConfig: Sendable {
    /// API key used to authenticate with the remote logging endpoint.
    public let apiKey: String

    /// Pre-configured URLRequest pointing to the remote POST endpoint.
    /// Must use HTTPS.
    public let apiRequest: URLRequest

    /// Maximum number of log events sent in a single upload batch.
    /// Default: `50`
    public let batchSize: Int

    /// Seconds between automatic batch upload attempts.
    /// Default: `5.0`
    public let uploadInterval: TimeInterval

    /// Maximum number of retry attempts before a batch is abandoned.
    /// Default: `5`
    public let maxRetries: Int

    /// Maximum SQLite database size in bytes before FIFO eviction kicks in.
    /// Default: `50 MB`
    public let maxDatabaseSize: Int

    public init(
        apiKey: String,
        apiRequest: URLRequest,
        batchSize: Int = 50,
        uploadInterval: TimeInterval = 5.0,
        maxRetries: Int = 5,
        maxDatabaseSize: Int = 50 * 1024 * 1024
    ) {
        self.apiKey = apiKey
        self.apiRequest = apiRequest
        self.batchSize = batchSize
        self.uploadInterval = uploadInterval
        self.maxRetries = maxRetries
        self.maxDatabaseSize = maxDatabaseSize
    }
}
