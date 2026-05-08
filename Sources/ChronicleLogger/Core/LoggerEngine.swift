import Foundation

/// The heart of the SDK — an actor that accepts log calls from any thread,
/// sanitises metadata, persists events to storage, and swallows all errors
/// so the host app can never crash because of the SDK.
public actor LoggerEngine {

    // MARK: - Constants

    /// Maximum number of metadata key-value pairs per event.
    static let maxMetadataEntries = 20
    /// Maximum byte length of a single metadata key.
    static let maxMetadataKeyLength = 64
    /// Maximum byte length of a single metadata value.
    static let maxMetadataValueLength = 256

    // MARK: - Dependencies

    private let storage: any LogStorage
    public let deviceInfo: DeviceInfo

    // MARK: - Internal logger
    // Full OSLog integration arrives in Phase 10 (Observability & Metrics).
    // For now we write to stderr in DEBUG builds only.

    // MARK: - Init

    public init(
        storage: any LogStorage,
        deviceInfo: DeviceInfo = .current()
    ) {
        self.storage = storage
        self.deviceInfo = deviceInfo
    }

    // MARK: - Public logging API

    /// Persists a log event to local storage.
    ///
    /// - This method never throws — any storage failure is caught and logged
    ///   internally so the host app is never disrupted.
    /// - The call returns as soon as the event has been written to the database.
    public func log(
        event: String,
        level: LogLevel = .info,
        metadata: [String: String] = [:]
    ) async {
        let entry = LogEvent(
            event: event,
            level: level,
            metadata: sanitize(metadata: metadata)
        )
        do {
            try await storage.save(entry)
        } catch {
            internalLog("save failed for event '\(event)': \(error)")
        }
    }

    private func internalLog(_ message: String) {
        #if DEBUG
        print("[ChronicleLogger] \(message)")
        #endif
    }

    // MARK: - Metadata sanitization

    /// Enforces size limits on user-supplied metadata to prevent unbounded
    /// memory and storage growth.
    ///
    /// Rules applied (in order):
    /// 1. Truncate keys longer than `maxMetadataKeyLength` bytes (UTF-8).
    /// 2. Truncate values longer than `maxMetadataValueLength` bytes (UTF-8).
    /// 3. Keep only the first `maxMetadataEntries` entries after truncation.
    func sanitize(metadata: [String: String]) -> [String: String] {
        guard !metadata.isEmpty else { return metadata }

        var result: [String: String] = [:]
        for (key, value) in metadata {
            guard result.count < Self.maxMetadataEntries else { break }
            let safeKey   = String(key.prefix(Self.maxMetadataKeyLength))
            let safeValue = String(value.prefix(Self.maxMetadataValueLength))
            result[safeKey] = safeValue
        }
        return result
    }

    // MARK: - Storage access (for upload layer)

    /// Fetches the next batch of events that are eligible for upload.
    /// Events whose retry count has reached `maxRetries` are excluded.
    public func fetchBatch(size: Int, maxRetries: Int) async throws -> [LogEvent] {
        try await storage.fetch(limit: size, maxRetries: maxRetries)
    }

    /// Deletes successfully uploaded events from storage.
    public func markUploaded(ids: [UUID]) async throws {
        try await storage.delete(ids: ids)
    }

    /// Increments the retry counter for a batch that failed to upload.
    public func markFailed(ids: [UUID]) async throws {
        try await storage.incrementRetryCount(for: ids)
    }

    /// Total number of events currently queued in the database.
    public func queuedCount() async throws -> Int {
        try await storage.count()
    }
}
