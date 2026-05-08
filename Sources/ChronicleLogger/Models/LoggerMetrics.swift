/// A point-in-time snapshot of SDK health counters.
public struct LoggerMetrics: Sendable {
    /// Number of log events currently queued in the local database.
    public let queuedLogs: Int

    /// Cumulative count of successfully uploaded log events since SDK init.
    public let uploadedLogs: Int

    /// Cumulative count of upload batches that failed after all retries.
    public let failedUploads: Int

    /// Cumulative count of individual retry attempts across all batches.
    public let retryCount: Int

    public init(
        queuedLogs: Int = 0,
        uploadedLogs: Int = 0,
        failedUploads: Int = 0,
        retryCount: Int = 0
    ) {
        self.queuedLogs = queuedLogs
        self.uploadedLogs = uploadedLogs
        self.failedUploads = failedUploads
        self.retryCount = retryCount
    }
}
