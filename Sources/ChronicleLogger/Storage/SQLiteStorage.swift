import Foundation
import GRDB

// MARK: - Database record

/// Internal GRDB row mapping — never exposed outside the Storage layer.
///
/// Uses `PersistableRecord` (not `MutablePersistableRecord`) because our
/// primary key is a TEXT UUID — there is no auto-increment rowID to write
/// back, so `insert` can be non-mutating. This also lets us use the record
/// inside `@Sendable` closures required by GRDB's async `write` overload.
private struct LogRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "logs"

    let id: String          // UUID stored as TEXT
    let timestamp: Int64    // Unix seconds
    let level: String
    let event: String
    let metadata: String?   // JSON-encoded [String:String], NULL when empty
    let retryCount: Int
    let createdAt: Int64    // Unix seconds, used for FIFO ordering

    enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case level
        case event
        case metadata
        case retryCount = "retry_count"
        case createdAt  = "created_at"
    }

    // MARK: Conversion helpers

    static func from(_ event: LogEvent) throws -> LogRecord {
        let metadataString: String?
        if event.metadata.isEmpty {
            metadataString = nil
        } else {
            let data = try JSONEncoder().encode(event.metadata)
            metadataString = String(data: data, encoding: .utf8)
        }

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return LogRecord(
            id: event.id.uuidString,
            timestamp: Int64(event.timestamp.timeIntervalSince1970 * 1000),
            level: event.level.rawValue,
            event: event.event,
            metadata: metadataString,
            retryCount: 0,
            createdAt: now
        )
    }

    func toLogEvent() throws -> LogEvent {
        guard let uuid = UUID(uuidString: id) else {
            throw StorageError.serializationFailed
        }

        var decodedMetadata: [String: String] = [:]
        if let metadataJSON = metadata,
           let data = metadataJSON.data(using: .utf8) {
            decodedMetadata = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        }

        return LogEvent(
            id: uuid,
            timestamp: Date(timeIntervalSince1970: Double(timestamp) / 1000),
            event: event,
            level: LogLevel(rawValue: level) ?? .info,
            metadata: decodedMetadata
        )
    }
}

// MARK: - SQLiteStorage

/// Actor-isolated SQLite storage backed by GRDB.
///
/// - WAL journal mode for better concurrent read throughput.
/// - Full auto-vacuum to reclaim space automatically.
/// - Schema versioned via `DatabaseMigrator` for safe future migrations.
/// - FIFO eviction when the database exceeds `maxDatabaseSize`.
public actor SQLiteStorage: LogStorage {

    private let dbQueue: DatabaseQueue
    private let maxDatabaseSize: Int

    // MARK: Init

    /// Opens (or creates) a SQLite database at `path`.
    /// Pass `nil` for an **in-memory** database (useful in tests).
    public init(path: String? = nil, maxDatabaseSize: Int = 50 * 1024 * 1024) throws {
        var config = Configuration()
        config.prepareDatabase { db in
            // WAL mode: readers don't block writers and vice-versa.
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            // Reclaim deleted pages automatically after each transaction.
            try db.execute(sql: "PRAGMA auto_vacuum = FULL")
            // Enforce foreign-key constraints.
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }

        let queue: DatabaseQueue
        if let path {
            queue = try DatabaseQueue(path: path, configuration: config)
        } else {
            queue = try DatabaseQueue(configuration: config)
        }

        do {
            try SQLiteStorage.migrate(queue)
        } catch {
            throw StorageError.initializationFailed(underlying: error)
        }

        self.dbQueue = queue
        self.maxDatabaseSize = maxDatabaseSize
    }

    // MARK: Schema migrations

    private static func migrate(_ writer: some DatabaseWriter) throws {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_create_logs") { db in
            try db.create(table: "logs", ifNotExists: true) { t in
                t.column("id", .text).primaryKey()
                t.column("timestamp", .integer).notNull()
                t.column("level", .text).notNull()
                t.column("event", .text).notNull()
                t.column("metadata", .text)
                t.column("retry_count", .integer).notNull().defaults(to: 0)
                t.column("created_at", .integer).notNull()
            }
            try db.create(
                index: "idx_timestamp",
                on: "logs",
                columns: ["timestamp"],
                ifNotExists: true
            )
            try db.create(
                index: "idx_created_at",
                on: "logs",
                columns: ["created_at"],
                ifNotExists: true
            )
        }

        try migrator.migrate(writer)
    }

    // MARK: LogStorage — save

    public func save(_ event: LogEvent) async throws {
        do {
            let record = try LogRecord.from(event)
            try await dbQueue.write { @Sendable db in
                try record.insert(db)
            }
            try await enforceSizeLimit()
        } catch let error as StorageError {
            throw error
        } catch {
            throw StorageError.saveFailed(underlying: error)
        }
    }

    // MARK: LogStorage — fetch

    public func fetch(limit: Int) async throws -> [LogEvent] {
        do {
            let records = try await dbQueue.read { @Sendable db in
                try LogRecord
                    .order(Column("created_at").asc)
                    .limit(limit)
                    .fetchAll(db)
            }
            return try records.map { try $0.toLogEvent() }
        } catch let error as StorageError {
            throw error
        } catch {
            throw StorageError.fetchFailed(underlying: error)
        }
    }

    // MARK: LogStorage — delete

    public func delete(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        do {
            let idStrings = ids.map(\.uuidString)
            _ = try await dbQueue.write { @Sendable db in
                try LogRecord
                    .filter(idStrings.contains(Column("id")))
                    .deleteAll(db)
            }
        } catch {
            throw StorageError.deleteFailed(underlying: error)
        }
    }

    // MARK: LogStorage — count

    public func count() async throws -> Int {
        do {
            return try await dbQueue.read { @Sendable db in
                try LogRecord.fetchCount(db)
            }
        } catch {
            throw StorageError.fetchFailed(underlying: error)
        }
    }

    // MARK: LogStorage — deleteOldest

    public func deleteOldest(count: Int) async throws {
        guard count > 0 else { return }
        do {
            try await dbQueue.write { @Sendable db in
                let ids = try String.fetchAll(
                    db,
                    sql: "SELECT id FROM logs ORDER BY created_at ASC LIMIT ?",
                    arguments: [count]
                )
                guard !ids.isEmpty else { return }
                _ = try LogRecord
                    .filter(ids.contains(Column("id")))
                    .deleteAll(db)
            }
        } catch {
            throw StorageError.deleteFailed(underlying: error)
        }
    }

    // MARK: Extras

    /// Increments the `retry_count` for the given log IDs.
    /// Called by the upload layer after a failed batch attempt.
    public func incrementRetryCount(for ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        do {
            let idStrings = ids.map(\.uuidString)
            try await dbQueue.write { @Sendable db in
                try db.execute(
                    sql: """
                        UPDATE logs
                        SET retry_count = retry_count + 1
                        WHERE id IN (\(idStrings.map { _ in "?" }.joined(separator: ",")))
                        """,
                    arguments: StatementArguments(idStrings)
                )
            }
        } catch {
            throw StorageError.saveFailed(underlying: error)
        }
    }

    /// Fetches logs whose retry count is strictly below `maxRetries`.
    /// Used by the upload manager to skip permanently-failed events.
    public func fetch(limit: Int, maxRetries: Int) async throws -> [LogEvent] {
        do {
            let records = try await dbQueue.read { @Sendable db in
                try LogRecord
                    .filter(Column("retry_count") < maxRetries)
                    .order(Column("created_at").asc)
                    .limit(limit)
                    .fetchAll(db)
            }
            return try records.map { try $0.toLogEvent() }
        } catch let error as StorageError {
            throw error
        } catch {
            throw StorageError.fetchFailed(underlying: error)
        }
    }

    // MARK: Size management

    /// Returns the approximate on-disk database size in bytes.
    public func databaseSize() async throws -> Int {
        try await dbQueue.read { @Sendable db in
            let pageCount = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
            let pageSize  = try Int.fetchOne(db, sql: "PRAGMA page_size")  ?? 4096
            return pageCount * pageSize
        }
    }

    private func enforceSizeLimit() async throws {
        let size = try await databaseSize()
        guard size > maxDatabaseSize else { return }

        let total = try await dbQueue.read { @Sendable db in try LogRecord.fetchCount(db) }
        let evictCount = max(1, total / 10)

        _ = try await dbQueue.write { @Sendable db in
            let ids = try String.fetchAll(
                db,
                sql: "SELECT id FROM logs ORDER BY created_at ASC LIMIT ?",
                arguments: [evictCount]
            )
            guard !ids.isEmpty else { return 0 }
            return try LogRecord
                .filter(ids.contains(Column("id")))
                .deleteAll(db)
        }
    }
}
