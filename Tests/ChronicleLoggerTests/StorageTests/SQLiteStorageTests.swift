import Testing
import Foundation
@testable import ChronicleLogger

// MARK: - Helpers

private func makeStorage() throws -> SQLiteStorage {
    try SQLiteStorage()  // in-memory
}

private func makeEvent(
    event: String = "test_event",
    level: LogLevel = .info,
    metadata: [String: String] = [:]
) -> LogEvent {
    LogEvent(event: event, level: level, metadata: metadata)
}

// MARK: - Save Tests

@Suite("SQLiteStorage — save")
struct SQLiteStorageSaveTests {

    @Test("Saved event is retrievable")
    func savedEventIsRetrievable() async throws {
        let storage = try makeStorage()
        let event = makeEvent(event: "login")

        try await storage.save(event)

        let fetched = try await storage.fetch(limit: 10)
        #expect(fetched.count == 1)
        #expect(fetched[0].id == event.id)
        #expect(fetched[0].event == "login")
    }

    @Test("Count increments after save")
    func countIncrementsAfterSave() async throws {
        let storage = try makeStorage()

        #expect(try await storage.count() == 0)
        try await storage.save(makeEvent(event: "e1"))
        #expect(try await storage.count() == 1)
        try await storage.save(makeEvent(event: "e2"))
        #expect(try await storage.count() == 2)
    }

    @Test("Metadata round-trips through SQLite")
    func metadataRoundTrip() async throws {
        let storage = try makeStorage()
        let meta: [String: String] = ["screen": "Home", "userId": "u_42"]
        let event = makeEvent(event: "page_view", metadata: meta)

        try await storage.save(event)

        let fetched = try await storage.fetch(limit: 1)
        #expect(fetched[0].metadata == meta)
    }

    @Test("Empty metadata saves and loads correctly")
    func emptyMetadata() async throws {
        let storage = try makeStorage()
        try await storage.save(makeEvent())
        let fetched = try await storage.fetch(limit: 1)
        #expect(fetched[0].metadata.isEmpty)
    }

    @Test("Log level is preserved")
    func logLevelPreserved() async throws {
        let storage = try makeStorage()
        try await storage.save(makeEvent(event: "crash", level: .critical))
        let fetched = try await storage.fetch(limit: 1)
        #expect(fetched[0].level == .critical)
    }

    @Test("Multiple saves each generate distinct rows")
    func multipleSaves() async throws {
        let storage = try makeStorage()
        for i in 0..<5 {
            try await storage.save(makeEvent(event: "event_\(i)"))
        }
        #expect(try await storage.count() == 5)
    }
}

// MARK: - Fetch Tests

@Suite("SQLiteStorage — fetch")
struct SQLiteStorageFetchTests {

    @Test("Fetch respects the limit")
    func fetchRespectsLimit() async throws {
        let storage = try makeStorage()
        for i in 0..<10 {
            try await storage.save(makeEvent(event: "e\(i)"))
        }
        let batch = try await storage.fetch(limit: 3)
        #expect(batch.count == 3)
    }

    @Test("Fetch returns events in oldest-first order")
    func fetchOldestFirst() async throws {
        let storage = try makeStorage()
        // Insert with distinct timestamps spaced 1 second apart
        let events = (0..<5).map { i in
            LogEvent(
                timestamp: Date(timeIntervalSince1970: Double(1_000_000 + i)),
                event: "event_\(i)"
            )
        }
        // Note: timestamps are stored as milliseconds, so 1-second spacing
        // is well above the millisecond precision floor.
        for event in events {
            try await storage.save(event)
        }

        let fetched = try await storage.fetch(limit: 5)
        for i in 0..<fetched.count - 1 {
            #expect(fetched[i].timestamp <= fetched[i + 1].timestamp)
        }
    }

    @Test("Fetch on empty store returns empty array")
    func fetchOnEmptyStore() async throws {
        let storage = try makeStorage()
        let result = try await storage.fetch(limit: 50)
        #expect(result.isEmpty)
    }

    @Test("Fetch with limit larger than count returns all rows")
    func fetchWithOversizedLimit() async throws {
        let storage = try makeStorage()
        try await storage.save(makeEvent(event: "only_one"))
        let result = try await storage.fetch(limit: 100)
        #expect(result.count == 1)
    }

    @Test("fetch(limit:maxRetries:) excludes exhausted events")
    func fetchExcludesExhaustedRetries() async throws {
        let storage = try makeStorage()
        let good = makeEvent(event: "good")
        let bad  = makeEvent(event: "bad")

        try await storage.save(good)
        try await storage.save(bad)

        // Exhaust retries on `bad`
        try await storage.incrementRetryCount(for: [bad.id])
        try await storage.incrementRetryCount(for: [bad.id])
        try await storage.incrementRetryCount(for: [bad.id])

        let result = try await storage.fetch(limit: 10, maxRetries: 3)
        #expect(result.count == 1)
        #expect(result[0].id == good.id)
    }
}

// MARK: - Delete Tests

@Suite("SQLiteStorage — delete")
struct SQLiteStorageDeleteTests {

    @Test("Deleted event is no longer fetchable")
    func deletedEventGone() async throws {
        let storage = try makeStorage()
        let event = makeEvent(event: "to_delete")

        try await storage.save(event)
        #expect(try await storage.count() == 1)

        try await storage.delete(ids: [event.id])
        #expect(try await storage.count() == 0)
    }

    @Test("Delete only removes targeted IDs")
    func deleteOnlyTargeted() async throws {
        let storage = try makeStorage()
        let keep   = makeEvent(event: "keep")
        let remove = makeEvent(event: "remove")

        try await storage.save(keep)
        try await storage.save(remove)

        try await storage.delete(ids: [remove.id])

        let remaining = try await storage.fetch(limit: 10)
        #expect(remaining.count == 1)
        #expect(remaining[0].id == keep.id)
    }

    @Test("Delete with empty array is a no-op")
    func deleteEmpty() async throws {
        let storage = try makeStorage()
        try await storage.save(makeEvent())
        try await storage.delete(ids: [])
        #expect(try await storage.count() == 1)
    }

    @Test("Delete non-existent ID does not throw")
    func deleteNonExistent() async throws {
        let storage = try makeStorage()
        await #expect(throws: Never.self) {
            try await storage.delete(ids: [UUID()])
        }
    }
}

// MARK: - FIFO Eviction Tests

@Suite("SQLiteStorage — deleteOldest (FIFO)")
struct SQLiteStorageFIFOTests {

    @Test("deleteOldest removes the N oldest rows")
    func deleteOldestRemovesOldest() async throws {
        let storage = try makeStorage()

        // Insert 5 events with distinct timestamps so ordering is deterministic
        var ids: [UUID] = []
        for i in 0..<5 {
            let e = LogEvent(
                timestamp: Date(timeIntervalSince1970: Double(1_000 + i)),
                event: "event_\(i)"
            )
            ids.append(e.id)
            try await storage.save(e)
        }

        try await storage.deleteOldest(count: 2)

        let remaining = try await storage.fetch(limit: 10)
        #expect(remaining.count == 3)
        // The two oldest events should be gone
        let remainingIds = Set(remaining.map(\.id))
        #expect(!remainingIds.contains(ids[0]))
        #expect(!remainingIds.contains(ids[1]))
    }

    @Test("deleteOldest(count: 0) is a no-op")
    func deleteOldestZero() async throws {
        let storage = try makeStorage()
        try await storage.save(makeEvent())
        try await storage.deleteOldest(count: 0)
        #expect(try await storage.count() == 1)
    }

    @Test("deleteOldest on empty store does not throw")
    func deleteOldestEmpty() async throws {
        let storage = try makeStorage()
        await #expect(throws: Never.self) {
            try await storage.deleteOldest(count: 5)
        }
    }
}

// MARK: - Retry Count Tests

@Suite("SQLiteStorage — retry count")
struct SQLiteStorageRetryTests {

    @Test("incrementRetryCount increases count for targeted IDs")
    func incrementRetryCount() async throws {
        let storage = try makeStorage()
        let event = makeEvent(event: "failing_upload")
        try await storage.save(event)

        try await storage.incrementRetryCount(for: [event.id])
        try await storage.incrementRetryCount(for: [event.id])

        // After 2 increments, fetch with maxRetries: 2 should exclude this event
        let result = try await storage.fetch(limit: 10, maxRetries: 2)
        #expect(result.isEmpty)
    }

    @Test("incrementRetryCount with empty array is a no-op")
    func incrementRetryCountEmpty() async throws {
        let storage = try makeStorage()
        try await storage.save(makeEvent())
        await #expect(throws: Never.self) {
            try await storage.incrementRetryCount(for: [])
        }
        #expect(try await storage.count() == 1)
    }
}

// MARK: - Concurrent Operations Tests

@Suite("SQLiteStorage — concurrency")
struct SQLiteStorageConcurrencyTests {

    @Test("Concurrent saves all persist without data loss")
    func concurrentSaves() async throws {
        let storage = try makeStorage()
        let count = 100

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<count {
                group.addTask {
                    try? await storage.save(makeEvent(event: "concurrent_\(i)"))
                }
            }
        }

        #expect(try await storage.count() == count)
    }
}
