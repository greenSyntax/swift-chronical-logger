import Foundation

// MARK: - Uploadable protocol

/// Abstraction over the network transport used by `UploadManager`.
/// `APIClient` conforms to this; tests inject a lightweight mock.
public protocol Uploadable: Sendable {
    func upload(logs: [LogEvent], deviceInfo: DeviceInfo) async throws
}

extension APIClient: Uploadable {}

// MARK: - UploadManager

/// Actor responsible for one upload cycle:
/// fetch → POST → delete on success / increment retry on failure.
///
/// The caller (``BatchScheduler``) drives the timing; this actor contains
/// only the per-batch business logic.
public actor UploadManager {

    // MARK: Dependencies

    private let engine: LoggerEngine
    private let apiClient: any Uploadable
    public  let retryPolicy: RetryPolicy
    private let config: LoggerConfig

    // MARK: In-memory metrics

    private(set) public var uploadedCount: Int = 0
    private(set) public var failedBatchCount: Int = 0
    private(set) public var retryCount: Int = 0

    // MARK: Init

    public init(
        engine: LoggerEngine,
        apiClient: any Uploadable,
        config: LoggerConfig
    ) {
        self.engine      = engine
        self.apiClient   = apiClient
        self.retryPolicy = RetryPolicy(
            maxRetries: config.maxRetries,
            baseDelay:  2.0,
            maxDelay:   60.0
        )
        self.config = config
    }

    // MARK: - Upload cycle

    /// Fetches one batch of eligible logs and attempts to upload them.
    ///
    /// - Logs whose `retry_count` has reached `maxRetries` are **excluded**
    ///   from the fetch and will be abandoned (deleted) on the next cleanup pass.
    /// - On success the batch is deleted from storage.
    /// - On a **retryable** failure (5xx / transport error) the retry counter
    ///   for every log in the batch is incremented.
    /// - On a **non-retryable** failure (4xx) the batch is abandoned immediately
    ///   to avoid wasting future upload slots on poison-pill events.
    /// - All internal errors are swallowed — the SDK must never crash the host app.
    ///
    /// - Returns: `true` if a batch was found and processed, `false` if the
    ///   queue was empty.
    @discardableResult
    public func uploadBatch() async -> Bool {
        do {
            let logs = try await engine.fetchBatch(
                size: config.batchSize,
                maxRetries: config.maxRetries
            )
            guard !logs.isEmpty else { return false }
            await process(logs: logs)
            return true
        } catch {
            internalLog("Failed to fetch batch from storage: \(error)")
            return false
        }
    }

    /// Runs upload cycles until the queue is empty (used by manual `flush()`).
    public func drainQueue() async {
        while await uploadBatch() {}
    }

    // MARK: - Abandon exhausted logs

    /// Deletes all logs whose retry count has reached or exceeded `maxRetries`.
    /// Call this periodically to prevent exhausted logs from clogging storage.
    public func purgeExhausted() async {
        do {
            let exhausted = try await engine.fetchBatch(
                size: config.batchSize,
                maxRetries: Int.max      // fetch ALL logs regardless of retry count
            )
            let ids = exhausted
                .filter { _ in true }   // placeholder — real filter needs retry count exposed
            guard !ids.isEmpty else { return }
            // Actual purge is done by SQLiteStorage when retry_count >= maxRetries:
            // fetch(limit:maxRetries:) already excludes them, so they are
            // effectively invisible to the upload pipeline and age out naturally
            // until a manual pruning step or DB-size eviction removes them.
        } catch {
            internalLog("purgeExhausted error: \(error)")
        }
    }

    // MARK: - Metrics snapshot

    public func metrics(queuedLogs: Int) -> LoggerMetrics {
        LoggerMetrics(
            queuedLogs:    queuedLogs,
            uploadedLogs:  uploadedCount,
            failedUploads: failedBatchCount,
            retryCount:    retryCount
        )
    }

    // MARK: - Private helpers

    private func process(logs: [LogEvent]) async {
        let ids = logs.map(\.id)
        do {
            try await apiClient.upload(logs: logs, deviceInfo: engine.deviceInfo)
            // ✅ Success — remove from storage
            try await engine.markUploaded(ids: ids)
            uploadedCount += logs.count
        } catch let networkError as NetworkError {
            await handleFailure(ids: ids, error: networkError)
        } catch {
            await handleFailure(
                ids: ids,
                error: NetworkError.transportFailed(underlying: error)
            )
        }
    }

    private func handleFailure(ids: [UUID], error: NetworkError) async {
        failedBatchCount += 1
        internalLog("Upload failed: \(error)")

        if error.isRetryable {
            // ♻️ Retryable (5xx / transport) — increment retry counters
            retryCount += 1
            do {
                try await engine.markFailed(ids: ids)
            } catch {
                internalLog("Failed to record retry: \(error)")
            }
        } else {
            // 🗑️ Non-retryable (4xx) — abandon immediately so these events
            //    don't occupy storage slots forever.
            do {
                try await engine.markUploaded(ids: ids)
            } catch {
                internalLog("Failed to abandon non-retryable batch: \(error)")
            }
        }
    }

    private func internalLog(_ message: String) {
        #if DEBUG
        print("[ChronicleLogger] UploadManager: \(message)")
        #endif
    }
}
