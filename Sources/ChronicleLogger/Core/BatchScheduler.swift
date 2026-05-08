import Foundation

// MARK: - UploadSchedulable

/// Abstraction over ``UploadManager`` used by ``BatchScheduler``.
/// Keeping this as a separate protocol lets tests inject a lightweight stub
/// that counts scheduler ticks without needing real storage or networking.
public protocol UploadSchedulable: Actor {
    @discardableResult func uploadBatch() async -> Bool
    func drainQueue() async
}

extension UploadManager: UploadSchedulable {}

// MARK: - BatchScheduler

/// Drives periodic batch uploads by calling ``UploadManager/uploadBatch()``
/// on a configurable interval.
///
/// The scheduler uses a cooperative `Task` loop so it naturally participates
/// in Swift structured concurrency — cancellation propagates cleanly and no
/// platform RunLoop or timer threads are needed.
///
/// ```
/// scheduler.start()   // begins ticking every `interval` seconds
/// await scheduler.flush()  // upload everything right now
/// scheduler.stop()    // cancels the background loop
/// ```
public actor BatchScheduler {

    // MARK: Dependencies

    private let uploadManager: any UploadSchedulable
    private let interval: TimeInterval

    // MARK: State

    /// `true` while the background timer loop is running.
    public private(set) var isRunning: Bool = false
    private var schedulerTask: Task<Void, Never>?

    // MARK: Init

    public init(uploadManager: some UploadSchedulable, interval: TimeInterval = 5.0) {
        self.uploadManager = uploadManager
        self.interval      = interval
    }

    // MARK: - Lifecycle

    /// Starts the periodic upload loop.
    ///
    /// The first upload fires after one full `interval` has elapsed — this
    /// gives the host app time to queue several events before the first batch.
    /// Calling `start()` while already running is a no-op.
    public func start() {
        guard !isRunning else { return }
        isRunning    = true
        schedulerTask = Task { [uploadManager, interval] in
            while !Task.isCancelled {
                // Sleep first so we don't fire immediately on app launch.
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    break   // sleep throws on cancellation
                }
                guard !Task.isCancelled else { break }
                await uploadManager.uploadBatch()
            }
        }
    }

    /// Stops the periodic upload loop.
    ///
    /// Any in-flight upload cycle completes before the task exits. Safe to
    /// call from any context, including from within an upload completion handler.
    public func stop() {
        isRunning = false
        schedulerTask?.cancel()
        schedulerTask = nil
    }

    // MARK: - Manual flush

    /// Uploads **all** queued logs immediately, bypassing the timer.
    ///
    /// Calls ``UploadManager/drainQueue()`` which loops until the storage
    /// queue is empty. `await`-ing `flush()` guarantees that every log
    /// persisted before the call has been uploaded (or exhausted its retries)
    /// before the method returns.
    public func flush() async {
        await uploadManager.drainQueue()
    }
}
