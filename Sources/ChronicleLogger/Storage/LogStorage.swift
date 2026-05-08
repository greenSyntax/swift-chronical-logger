import Foundation

/// Contract every storage backend must satisfy.
/// All methods are `async throws` so implementations can freely use actors,
/// background queues, or any async I/O without coupling callers to a specific
/// threading model.
public protocol LogStorage: Sendable {
    /// Persist a single log event to the store.
    func save(_ event: LogEvent) async throws

    /// Fetch the next `limit` events ordered oldest-first (FIFO upload order).
    func fetch(limit: Int) async throws -> [LogEvent]

    /// Permanently remove the events with the given IDs.
    func delete(ids: [UUID]) async throws

    /// Total number of events currently in the store.
    func count() async throws -> Int

    /// Remove the `count` oldest events — used for FIFO overflow eviction.
    func deleteOldest(count: Int) async throws

    /// Fetches up to `limit` events whose retry count is below `maxRetries`,
    /// ordered oldest-first.
    func fetch(limit: Int, maxRetries: Int) async throws -> [LogEvent]

    /// Atomically increments the retry counter for the given event IDs.
    func incrementRetryCount(for ids: [UUID]) async throws
}

// MARK: - Errors

public enum StorageError: Error, Sendable {
    /// Database file could not be opened or initialised.
    case initializationFailed(underlying: Error)
    /// A write operation failed.
    case saveFailed(underlying: Error)
    /// A read operation failed.
    case fetchFailed(underlying: Error)
    /// A delete operation failed.
    case deleteFailed(underlying: Error)
    /// A row could not be converted to/from its Swift model.
    case serializationFailed
    /// The on-disk database appears to be corrupted.
    case databaseCorrupted
}
