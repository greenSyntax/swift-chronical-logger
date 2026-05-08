import Foundation

// MARK: - LoggerSDK

/// The single entry point for the ChronicleLogger SDK.
///
/// ## Quick start
/// ```swift
/// // AppDelegate / @main
/// var request = URLRequest(url: URL(string: "https://api.example.com/logs")!)
/// request.httpMethod = "POST"
///
/// LoggerSDK.initialize(
///     apiKey: "your-api-key",
///     apiRequest: request
/// )
///
/// // Anywhere in your app
/// LoggerSDK.shared.log(event: "screen_open", metadata: ["screen": "Home"])
/// LoggerSDK.shared.log(event: "purchase", level: .info, metadata: ["sku": "abc"])
///
/// // Manual flush (e.g. before app termination)
/// await LoggerSDK.shared.flush()
/// ```
public final class LoggerSDK: Sendable {

    // MARK: - Singleton

    public static let shared = LoggerSDK()

    // MARK: - Internal stack
    // Stored properties are set exactly once during `initialize()` and are
    // read-only thereafter.  `nonisolated(unsafe)` opts out of Swift 6's
    // static isolation checks for these properties; the one-time-write /
    // many-reads pattern is safe in practice.

    nonisolated(unsafe) private var engine:        LoggerEngine?
    nonisolated(unsafe) private var uploadManager: UploadManager?
    nonisolated(unsafe) private var scheduler:     BatchScheduler?

    private init() {}

    // MARK: - Initialization

    /// Initialises the SDK with an API key and a pre-built URLRequest.
    ///
    /// Call this **once**, as early as possible in the app lifecycle
    /// (e.g. `application(_:didFinishLaunchingWithOptions:)` or the
    /// `init()` of your `@main` struct).  Calling it more than once is a
    /// no-op — the first call wins.
    ///
    /// All errors during setup are caught internally so the host app can
    /// never crash because of the SDK.
    ///
    /// - Parameters:
    ///   - apiKey:     Your server-side API key, injected as the
    ///                 `X-API-Key` HTTP header on every upload request.
    ///   - apiRequest: A fully-configured `URLRequest` pointing at your
    ///                 logging ingestion endpoint.  Must use HTTPS.
    public static func initialize(apiKey: String, apiRequest: URLRequest) {
        var req       = apiRequest
        let config    = LoggerConfig(apiKey: apiKey, apiRequest: req)
        shared.configure(config: config, session: URLSession.shared)
    }

    /// Full-config variant — use when you need non-default batch size,
    /// upload interval, or retry count.
    public static func initialize(config: LoggerConfig) {
        shared.configure(config: config, session: URLSession.shared)
    }

    // MARK: - Logging

    /// Persists a log event.  Fire-and-forget — never throws, never blocks
    /// the calling thread.
    ///
    /// - Parameters:
    ///   - event:    A short, dot-namespaced event identifier, e.g. `"payment.initiated"`.
    ///   - level:    Severity. Defaults to `.info`.
    ///   - metadata: Arbitrary key-value context.  Keys > 64 chars and values
    ///               > 256 chars are automatically truncated.
    public func log(
        event: String,
        level: LogLevel = .info,
        metadata: [String: String] = [:]
    ) {
        guard let engine else {
            print("[ChronicleLogger] SDK not initialized — call LoggerSDK.initialize() first.")
            return
        }
        Task { await engine.log(event: event, level: level, metadata: metadata) }
    }

    // MARK: - Flush

    /// Uploads all queued log events immediately, bypassing the automatic
    /// timer.  `await`-ing this method guarantees every event persisted
    /// before the call has been delivered (or exhausted its retry budget).
    ///
    /// Useful before app termination or after a critical event you need
    /// delivered as soon as possible.
    public func flush() async {
        // A brief sleep lets any in-flight `Task { await engine.log(...) }`
        // calls spawned by the fire-and-forget `log()` method finish persisting
        // to storage before we start draining the upload queue.
        try? await Task.sleep(for: .milliseconds(50))
        await scheduler?.flush()
    }

    // MARK: - Metrics

    /// Returns a point-in-time snapshot of SDK health counters.
    public func getMetrics() async -> LoggerMetrics {
        guard let engine, let uploadManager else { return LoggerMetrics() }
        let queued = (try? await engine.queuedCount()) ?? 0
        return await uploadManager.metrics(queuedLogs: queued)
    }

    // MARK: - Private setup

    private func configure(
        config: LoggerConfig,
        session: any HTTPClient,
        storagePath: String? = nil    // nil → resolve from Application Support
    ) {
        // Idempotent — skip if already initialised.
        guard engine == nil else { return }

        do {
            let path    = storagePath ?? Self.databasePath()
            let storage = try SQLiteStorage(path: path)
            let deviceInfo = DeviceInfo.current()
            let eng        = LoggerEngine(storage: storage, deviceInfo: deviceInfo)
            let apiClient  = APIClient(config: config, session: session)
            let manager    = UploadManager(engine: eng, apiClient: apiClient, config: config)
            let sched      = BatchScheduler(
                uploadManager: manager,
                interval: config.uploadInterval
            )

            self.engine        = eng
            self.uploadManager = manager
            self.scheduler     = sched

            Task { await sched.start() }

        } catch {
            print("[ChronicleLogger] Initialization failed: \(error). Logs will not be persisted.")
        }
    }

    // MARK: - Database path

    /// Returns the on-disk path for the SQLite database, creating the
    /// containing directory if needed.  Returns `nil` to fall back to an
    /// in-memory database if the file system is unavailable.
    private static func databasePath() -> String? {
        let fm = FileManager.default
        guard let support = fm.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }

        let dir = support.appendingPathComponent("ChronicleLogger", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("chronicle.db").path
    }
}

// MARK: - Internal test hook

extension LoggerSDK {
    /// Resets and re-configures the shared instance with an **in-memory**
    /// SQLite database.  **For testing only** — not part of the public API.
    ///
    /// This is `async` so the previous scheduler is **properly stopped**
    /// before the new stack is installed — preventing runaway upload tasks
    /// from a prior test contaminating the next one.
    static func _configureForTesting(
        config: LoggerConfig,
        session: any HTTPClient
    ) async {
        // Await stop so the old scheduler's loop fully exits before we reset.
        if let sched = shared.scheduler {
            await sched.stop()
        }
        shared.engine        = nil
        shared.uploadManager = nil
        shared.scheduler     = nil
        // storagePath: nil → in-memory SQLite, no shared on-disk state between tests.
        shared.configure(config: config, session: session, storagePath: nil)
    }
}
