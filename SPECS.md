# SPEC.md
# iOS Offline Logging SDK (SPM Framework)

## 1. Overview

This project is an iOS Swift Package Manager (SPM) framework designed for:

- Collecting logs/events from SwiftUI applications
- Persisting logs locally
- Periodically batching logs
- Uploading logs to a remote POST API
- Removing successfully uploaded logs
- Supporting offline-first architecture
- Being production-safe and scalable

The SDK should work similarly to lightweight analytics/logging SDKs such as:
- Firebase Analytics
- Datadog SDK
- Sentry SDK

---

## 2. Goals

### Primary Goals

- Easy integration into SwiftUI applications
- Reliable local persistence
- Background-safe uploads
- Thread-safe logging
- Low battery/network impact
- Batch-based uploads
- Retry support
- Extensible architecture

### Non Goals

- Real-time streaming
- Live websocket uploads
- UI dashboard
- Server-side analytics
- Log visualization

---

## 3. High Level Architecture

```text
SwiftUI App
    ↓
Public SDK API
    ↓
Logger Engine (Actor)
    ↓
Storage Layer
    ↓
Batch Processor
    ↓
Network Client
    ↓
POST API
```

---

## 4. Technology Decisions

| Component | Technology |
|-----------|------------|
| Package | Swift Package Manager |
| Concurrency | Swift Actors + async/await |
| Storage | SQLite + GRDB |
| Networking | URLSession |
| Retry | Exponential Backoff |
| Serialization | Codable |
| Background Tasks | BGTaskScheduler |
| Reachability | NWPathMonitor |

---

## 5. SDK Requirements

### Functional Requirements

**Logging**
- App can push logs/events
- Support metadata payloads
- Support log levels

**Local Persistence**
- Persist logs immediately
- Survive app crashes
- Survive app restarts

**Batch Upload**
- Upload every 5 seconds
- Upload configurable batch size
- Support manual flush

**Cleanup**
- Delete logs after successful upload

**Retry**
- Retry failed uploads
- Exponential backoff

**Offline Support**
- Queue logs while offline
- Upload automatically when online

---

## 6. Non Functional Requirements

**Performance**
- Logging must be non-blocking
- Avoid main-thread database work

**Reliability**
- No log loss after persistence
- Upload failures must not crash app

**Scalability**
- Support thousands of queued logs

**Thread Safety**
- Fully actor-based concurrency

**Extensibility**
- Storage abstraction
- Transport abstraction

---

## 7. SDK Initialization

```swift
LoggerSDK.initialize(
    apiKey: String,
    apiRequest: URLRequest
)
```

---

## 8. SDK Usage

```swift
LoggerSDK.shared.log(
    event: "screen_open",
    metadata: [
        "screen": "Home"
    ]
)

await LoggerSDK.shared.flush()
```

---

## 9. LogEvent Model

```swift
struct UploadPayload: Codable {
    let deviceId: String
    let appVersion: String
    let logs: [LogEvent]
}

struct LogEvent: Codable, Sendable {
    let id: UUID
    let timestamp: Date
    let level: LogLevel
    let event: String
    let metadata: [String: String]
}
```

---

## 10. Upload Flow

```text
Receive Event
    ↓
Persist to DB
    ↓
Wait for scheduler
    ↓
Fetch batch
    ↓
Build payload
    ↓
POST API
    ↓
Success?
    YES → Delete logs
    NO  → Retry later
```

---

## 11. Log Levels

```swift
enum LogLevel: String, Codable {
    case debug
    case info
    case warning
    case error
    case critical
}
```

---

## 12. Retry Policy

**Exponential Backoff**

| Attempt | Delay |
|---------|-------|
| 1 | 2s |
| 2 | 4s |
| 3 | 8s |
| 4 | 16s |
| 5 | 32s |
| Max | 60s |

---

## 13. Background Support

**Requirements**
- Upload while app is backgrounded
- Resume pending uploads

**APIs**
- BGTaskScheduler
- Background URLSession

---

## 14. Network Monitoring

```swift
import Network

actor NetworkMonitor {
    private let monitor = NWPathMonitor()
    var isConnected: Bool = false
    
    func startMonitoring() { }
}
```

---

## 15. Storage Layer

**Protocol:**

```swift
protocol LogStorage {
    func save(_ event: LogEvent) async throws
    func fetch(limit: Int) async throws -> [LogEvent]
    func delete(ids: [UUID]) async throws
}
```

**Implementation:**
- SQLite with GRDB
- Single table schema
- Indexed on timestamp
- Auto-vacuum enabled

---

## 16. Project Structure

```text
Sources/
 ├── Public/
 │    ├── LoggerSDK.swift
 │
 ├── Core/
 │    ├── LoggerEngine.swift
 │    ├── UploadManager.swift
 │    ├── RetryPolicy.swift
 │
 ├── Storage/
 │    ├── LogStorage.swift
 │    ├── SQLiteStorage.swift
 │
 ├── Models/
 │    ├── LogEvent.swift
 │    ├── UploadPayload.swift
 │
 ├── Network/
 │    ├── APIClient.swift
 │
 ├── Background/
 │    ├── BackgroundTaskManager.swift
```

---

## 17. Database Schema

```sql
CREATE TABLE IF NOT EXISTS logs (
    id TEXT PRIMARY KEY,
    timestamp INTEGER NOT NULL,
    level TEXT NOT NULL,
    event TEXT NOT NULL,
    metadata TEXT,
    retry_count INTEGER DEFAULT 0,
    created_at INTEGER NOT NULL
);

CREATE INDEX idx_timestamp ON logs(timestamp);
CREATE INDEX idx_created_at ON logs(created_at);
```

---

## 18. Error Handling

**SDK Must Never Crash Host App**

Errors should:
- be logged internally
- not propagate to app layer

**Error Categories**
- DB errors
- Serialization errors
- Network errors
- Retry exhaustion

---

## 19. Configuration

```swift
struct LoggerConfig {
    let apiKey: String
    let apiRequest: URLRequest
    let batchSize: Int = 50
    let uploadInterval: TimeInterval = 5.0
    let maxRetries: Int = 5
    let maxDatabaseSize: Int = 50 * 1024 * 1024 // 50 MB
}
```

---

## 20. Memory Management

**Requirements**
- Avoid unbounded memory growth
- Stream batches
- Limit in-memory queue

**Max Database Size**
- Configurable
- Default: 50 MB

**Overflow Strategy**
- FIFO deletion of oldest logs

---

## 21. Testing Strategy

**Unit Tests**
- LogEvent serialization
- Storage operations
- Retry logic
- Batch building

**Integration Tests**
- End-to-end upload flow
- Offline → Online transition
- Background task scheduling

**Performance Tests**
- 10,000 logs insertion
- Batch fetch performance
- Memory footprint

---

## 22. Dependencies

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.0.0")
]
```

---

## 23. Observability

**SDK internal metrics:**
- queued log count
- upload success count
- upload failure count
- retry count

**Exposure:**
```swift
extension LoggerSDK {
    func getMetrics() -> LoggerMetrics { }
}

struct LoggerMetrics {
    let queuedLogs: Int
    let uploadedLogs: Int
    let failedUploads: Int
    let retryCount: Int
}
```

---

## 24. Security Considerations

- API key stored securely (Keychain)
- HTTPS-only uploads
- No sensitive data in logs by default
- Opt-in PII logging

---

## 25. Privacy

- No automatic device tracking
- Explicit deviceId generation
- GDPR-compliant deletion API
- Local-only until upload

---

# PHASE-BY-PHASE IMPLEMENTATION PLAN

---

## Phase 1: Foundation & Models (Week 1)

### Objectives
- Set up SPM package structure
- Define core models
- Implement basic serialization

### Deliverables

#### 1.1 Package Setup
- [ ] Create `Package.swift` with GRDB dependency
- [ ] Set up folder structure (Sources/, Tests/)
- [ ] Configure Swift 6 language mode
- [ ] Add `.gitignore` for SPM

#### 1.2 Core Models
- [ ] `LogEvent.swift` with Codable conformance
- [ ] `LogLevel` enum
- [ ] `UploadPayload.swift`
- [ ] `LoggerConfig.swift`
- [ ] `LoggerMetrics.swift`

#### 1.3 Unit Tests
- [ ] Test LogEvent encoding/decoding
- [ ] Test metadata serialization
- [ ] Test LogLevel raw values
- [ ] Test UploadPayload structure

### Success Criteria
- All models compile without warnings
- 100% test coverage on models
- JSON serialization round-trip works

### Code Artifacts
```
Sources/
  ├── Models/
  │     ├── LogEvent.swift
  │     ├── LogLevel.swift
  │     ├── UploadPayload.swift
  │     ├── LoggerConfig.swift
  │     └── LoggerMetrics.swift
Tests/
  └── ModelsTests/
        └── LogEventTests.swift
```

---

## Phase 2: Storage Layer (Week 2)

### Objectives
- Implement SQLite storage with GRDB
- Thread-safe database operations
- CRUD operations for logs

### Deliverables

#### 2.1 Storage Protocol
- [ ] Define `LogStorage` protocol
- [ ] Define storage errors enum
- [ ] Create storage configuration

#### 2.2 SQLite Implementation
- [ ] `SQLiteStorage.swift` implementing `LogStorage`
- [ ] Database initialization
- [ ] Table creation with indexes
- [ ] Auto-vacuum configuration
- [ ] Database migration support

#### 2.3 CRUD Operations
- [ ] `save(_ event:)` - Insert single log
- [ ] `fetch(limit:)` - Fetch batch of logs
- [ ] `delete(ids:)` - Delete by UUIDs
- [ ] `count()` - Get total log count
- [ ] `deleteOldest(count:)` - FIFO overflow handling

#### 2.4 Database Size Management
- [ ] Calculate current DB size
- [ ] Implement overflow prevention
- [ ] Auto-cleanup of oldest logs

#### 2.5 Unit Tests
- [ ] Test save operation
- [ ] Test fetch with limits
- [ ] Test delete operation
- [ ] Test FIFO deletion
- [ ] Test database size limits
- [ ] Test concurrent operations

### Success Criteria
- All CRUD operations work correctly
- Database survives app restart
- 10,000 logs can be inserted in <1 second
- Concurrent operations are thread-safe

### Code Artifacts
```
Sources/
  └── Storage/
        ├── LogStorage.swift
        ├── SQLiteStorage.swift
        └── StorageError.swift
Tests/
  └── StorageTests/
        └── SQLiteStorageTests.swift
```

---

## Phase 3: Logger Engine (Week 3)

### Objectives
- Build actor-based logger engine
- Non-blocking log ingestion
- Integration with storage layer

### Deliverables

#### 3.1 Logger Engine Actor
- [ ] `LoggerEngine.swift` actor
- [ ] Isolated state management
- [ ] Async log method
- [ ] Storage dependency injection

#### 3.2 Logging API
- [ ] `log(event:metadata:level:)` method
- [ ] Automatic timestamp generation
- [ ] UUID generation
- [ ] Metadata validation

#### 3.3 Device Info
- [ ] Device ID generation (UUID)
- [ ] App version extraction
- [ ] OS version tracking

#### 3.4 Internal Error Handling
- [ ] Silent error catching
- [ ] Internal error logging
- [ ] No crashes propagated to host app

#### 3.5 Unit Tests
- [ ] Test log method
- [ ] Test concurrent logging
- [ ] Test error handling
- [ ] Test metadata sanitization

### Success Criteria
- 1000 logs can be created without blocking
- Errors don't crash host app
- Device info correctly captured

### Code Artifacts
```
Sources/
  └── Core/
        ├── LoggerEngine.swift
        └── DeviceInfo.swift
Tests/
  └── CoreTests/
        └── LoggerEngineTests.swift
```

---

## Phase 4: Network Layer (Week 4)

### Objectives
- Implement HTTP client
- Build upload payload
- Handle API responses

### Deliverables

#### 4.1 API Client
- [ ] `APIClient.swift` with URLSession
- [ ] POST request builder
- [ ] Response parsing
- [ ] Error mapping

#### 4.2 Upload Payload Builder
- [ ] Build `UploadPayload` from logs
- [ ] JSON encoding
- [ ] API key injection

#### 4.3 Response Handling
- [ ] Success (200-299) detection
- [ ] Failure handling (4xx, 5xx)
- [ ] Network error handling
- [ ] Timeout configuration

#### 4.4 Unit Tests
- [ ] Mock URLSession
- [ ] Test successful upload
- [ ] Test network failures
- [ ] Test timeout handling

### Success Criteria
- Can POST to mock server
- Handles all HTTP status codes
- Network errors don't crash

### Code Artifacts
```
Sources/
  └── Network/
        ├── APIClient.swift
        └── NetworkError.swift
Tests/
  └── NetworkTests/
        └── APIClientTests.swift
```

---

## Phase 5: Retry Logic (Week 5)

### Objectives
- Implement exponential backoff
- Track retry attempts
- Abandon after max retries

### Deliverables

#### 5.1 Retry Policy
- [ ] `RetryPolicy.swift` with backoff calculation
- [ ] Configurable max retries
- [ ] Delay calculation (2^n seconds)
- [ ] Max delay cap (60s)

#### 5.2 Retry State Tracking
- [ ] Add `retry_count` to database schema
- [ ] Increment on failure
- [ ] Reset on success

#### 5.3 Upload Manager
- [ ] `UploadManager.swift` actor
- [ ] Fetch logs with retry count < max
- [ ] Apply retry delays
- [ ] Update retry count in DB

#### 5.4 Unit Tests
- [ ] Test backoff calculation
- [ ] Test retry count increment
- [ ] Test max retry abandonment

### Success Criteria
- Retry delays follow exponential curve
- Logs abandoned after max retries
- State persists across app restarts

### Code Artifacts
```
Sources/
  └── Core/
        ├── UploadManager.swift
        └── RetryPolicy.swift
Tests/
  └── CoreTests/
        ├── UploadManagerTests.swift
        └── RetryPolicyTests.swift
```

---

## Phase 6: Batch Scheduler (Week 6)

### Objectives
- Periodic batch uploads
- Configurable interval
- Manual flush support

### Deliverables

#### 6.1 Batch Scheduler
- [ ] Timer-based scheduler
- [ ] Configurable interval (default 5s)
- [ ] Start/stop methods
- [ ] Integration with UploadManager

#### 6.2 Batch Processing
- [ ] Fetch batch from storage
- [ ] Build upload payload
- [ ] POST to API
- [ ] Delete on success
- [ ] Update retry count on failure

#### 6.3 Manual Flush
- [ ] `flush()` method
- [ ] Upload all pending logs immediately
- [ ] Async completion

#### 6.4 Unit Tests
- [ ] Test periodic uploads
- [ ] Test manual flush
- [ ] Test scheduler lifecycle

### Success Criteria
- Uploads triggered every 5 seconds
- Manual flush works immediately
- No duplicate uploads

### Code Artifacts
```
Sources/
  └── Core/
        └── BatchScheduler.swift
Tests/
  └── CoreTests/
        └── BatchSchedulerTests.swift
```

---

## Phase 7: Network Monitoring (Week 7)

### Objectives
- Detect online/offline transitions
- Pause uploads when offline
- Resume when online

### Deliverables

#### 7.1 Network Monitor
- [ ] `NetworkMonitor.swift` actor
- [ ] NWPathMonitor integration
- [ ] Connection state tracking
- [ ] Notification on state change

#### 7.2 Upload Pause/Resume
- [ ] Pause scheduler when offline
- [ ] Resume when online
- [ ] Queue logs while offline

#### 7.3 Integration
- [ ] Connect NetworkMonitor to UploadManager
- [ ] Trigger flush on online transition

#### 7.4 Unit Tests
- [ ] Mock network state changes
- [ ] Test upload pause
- [ ] Test upload resume

### Success Criteria
- No upload attempts when offline
- Automatic upload on reconnection
- Queued logs preserved

### Code Artifacts
```
Sources/
  └── Core/
        └── NetworkMonitor.swift
Tests/
  └── CoreTests/
        └── NetworkMonitorTests.swift
```

---

## Phase 8: Background Tasks (Week 8)

### Objectives
- Upload while app is backgrounded
- BGTaskScheduler integration
- Background URLSession

### Deliverables

#### 8.1 Background Task Manager
- [ ] `BackgroundTaskManager.swift`
- [ ] Register background task identifier
- [ ] Schedule periodic background refresh
- [ ] Handle task expiration

#### 8.2 Background Upload
- [ ] Use background URLSession
- [ ] Handle completion callbacks
- [ ] Update database on completion

#### 8.3 App Lifecycle Integration
- [ ] Schedule task on app background
- [ ] Cancel task on app foreground

#### 8.4 Unit Tests
- [ ] Mock BGTaskScheduler
- [ ] Test task scheduling
- [ ] Test task completion

### Success Criteria
- Logs uploaded in background
- Background task completes successfully
- No excessive battery drain

### Code Artifacts
```
Sources/
  └── Background/
        └── BackgroundTaskManager.swift
Tests/
  └── BackgroundTests/
        └── BackgroundTaskManagerTests.swift
```

---

## Phase 9: Public SDK API (Week 9)

### Objectives
- Clean public interface
- Singleton pattern
- Thread-safe initialization

### Deliverables

#### 9.1 LoggerSDK Public Class
- [ ] `LoggerSDK.swift` with shared instance
- [ ] `initialize(config:)` method
- [ ] `log(event:metadata:level:)` method
- [ ] `flush()` method
- [ ] `getMetrics()` method

#### 9.2 Configuration Validation
- [ ] Validate API key
- [ ] Validate URLRequest
- [ ] Set defaults

#### 9.3 Error Handling
- [ ] Wrap all internal errors
- [ ] Never crash host app
- [ ] Log errors internally

#### 9.4 Documentation
- [ ] DocC comments on public methods
- [ ] Usage examples
- [ ] README.md with integration guide

#### 9.5 Integration Tests
- [ ] End-to-end flow test
- [ ] Multiple concurrent logs
- [ ] Offline → Online transition

### Success Criteria
- Public API is intuitive
- Zero crashes in host app
- Documentation is complete

### Code Artifacts
```
Sources/
  └── Public/
        └── LoggerSDK.swift
Tests/
  └── IntegrationTests/
        └── LoggerSDKIntegrationTests.swift
```

---

## Phase 10: Observability & Metrics (Week 10)

### Objectives
- Expose internal metrics
- Track SDK health
- Debug tooling

### Deliverables

#### 10.1 Metrics Collection
- [ ] Track queued logs count
- [ ] Track successful uploads
- [ ] Track failed uploads
- [ ] Track retry count

#### 10.2 Metrics API
- [ ] `getMetrics()` returns LoggerMetrics
- [ ] Real-time data
- [ ] Thread-safe access

#### 10.3 Debug Logging
- [ ] Optional verbose logging
- [ ] OSLog integration
- [ ] Conditional compilation

#### 10.4 Unit Tests
- [ ] Test metrics accuracy
- [ ] Test metrics thread safety

### Success Criteria
- Metrics accurately reflect SDK state
- No performance impact from metrics

### Code Artifacts
```
Sources/
  └── Public/
        └── LoggerMetrics.swift
Tests/
  └── PublicTests/
        └── LoggerMetricsTests.swift
```

---

## Phase 11: Security & Privacy (Week 11)

### Objectives
- Secure API key storage
- HTTPS enforcement
- PII protection

### Deliverables

#### 11.1 Keychain Integration
- [ ] Store API key in Keychain
- [ ] Retrieve on SDK init
- [ ] Delete on SDK reset

#### 11.2 HTTPS Validation
- [ ] Reject non-HTTPS URLs
- [ ] Certificate pinning (optional)

#### 11.3 PII Sanitization
- [ ] Metadata filtering
- [ ] Opt-in PII logging flag
- [ ] Auto-redact sensitive patterns

#### 11.4 Unit Tests
- [ ] Test Keychain operations
- [ ] Test HTTPS enforcement
- [ ] Test PII redaction

### Success Criteria
- API key never in plain text
- All uploads use HTTPS
- PII protected by default

### Code Artifacts
```
Sources/
  └── Security/
        ├── KeychainManager.swift
        └── PIISanitizer.swift
Tests/
  └── SecurityTests/
        └── SecurityTests.swift
```

---

## Phase 12: Performance Optimization (Week 12)

### Objectives
- Minimize battery impact
- Reduce memory footprint
- Optimize database queries

### Deliverables

#### 12.1 Database Optimization
- [ ] Add composite indexes
- [ ] Use prepared statements
- [ ] Enable WAL mode

#### 12.2 Memory Management
- [ ] Limit in-memory batch size
- [ ] Stream large queries
- [ ] Auto-release resources

#### 12.3 Battery Optimization
- [ ] Coalesce network requests
- [ ] Reduce timer frequency when backgrounded
- [ ] Use low-priority QoS

#### 12.4 Performance Tests
- [ ] Measure 10,000 log insertion time
- [ ] Measure memory footprint
- [ ] Measure battery drain (manual)

### Success Criteria
- 10,000 logs inserted in <500ms
- Memory usage <10MB
- Minimal battery impact

### Code Artifacts
```
Tests/
  └── PerformanceTests/
        └── PerformanceTests.swift
```

---

## Phase 13: Testing & QA (Week 13)

### Objectives
- Comprehensive test coverage
- Edge case validation
- Stress testing

### Deliverables

#### 13.1 Unit Test Completion
- [ ] 90%+ code coverage
- [ ] All public methods tested
- [ ] All error paths tested

#### 13.2 Integration Tests
- [ ] Full upload flow
- [ ] Offline → Online
- [ ] App restart persistence
- [ ] Background upload

#### 13.3 Stress Tests
- [ ] 100,000 logs
- [ ] Rapid concurrent logging
- [ ] Network flakiness simulation

#### 13.4 Edge Cases
- [ ] Database corruption
- [ ] Disk full
- [ ] API rate limiting
- [ ] Malformed responses

### Success Criteria
- All tests pass
- No memory leaks
- No crashes under stress

---

## Phase 14: Documentation & Examples (Week 14)

### Objectives
- Complete API documentation
- Sample app
- Integration guides

### Deliverables

#### 14.1 DocC Documentation
- [ ] Document all public APIs
- [ ] Add code examples
- [ ] Create tutorials

#### 14.2 Sample SwiftUI App
- [ ] Demo app with SDK integration
- [ ] Show logging patterns
- [ ] Show metrics UI

#### 14.3 README.md
- [ ] Installation instructions
- [ ] Quick start guide
- [ ] Configuration options
- [ ] Troubleshooting

#### 14.4 Migration Guide
- [ ] From other logging SDKs
- [ ] Version upgrade guide

### Success Criteria
- Documentation is clear and complete
- Sample app compiles and runs
- Developer can integrate in <10 minutes

### Code Artifacts
```
Examples/
  └── LoggerSDKDemo/
        ├── LoggerSDKDemoApp.swift
        └── ContentView.swift
README.md
MIGRATION.md
```

---

## Phase 15: Release & Deployment (Week 15)

### Objectives
- Version 1.0.0 release
- CI/CD setup
- Distribution

### Deliverables

#### 15.1 Versioning
- [ ] Tag v1.0.0
- [ ] CHANGELOG.md
- [ ] Semantic versioning

#### 15.2 CI/CD
- [ ] GitHub Actions workflow
- [ ] Automated testing
- [ ] Automated releases

#### 15.3 Distribution
- [ ] Swift Package Index
- [ ] GitHub releases
- [ ] CocoaPods (optional)

#### 15.4 Monitoring
- [ ] Crash reporting setup
- [ ] Analytics on SDK adoption

### Success Criteria
- Version 1.0.0 released
- CI/CD pipeline working
- No critical bugs

---

## Post-Release Roadmap

### Future Enhancements

**Phase 16: Advanced Features**
- [ ] Custom log transformers
- [ ] Local log querying API
- [ ] Export logs to file
- [ ] Log compression

**Phase 17: Platform Expansion**
- [ ] macOS support
- [ ] watchOS support
- [ ] tvOS support

**Phase 18: Performance Enhancements**
- [ ] Protocol Buffers instead of JSON
- [ ] Delta compression
- [ ] Smart batching based on network quality

---

## Risk Mitigation

| Risk | Mitigation |
|------|------------|
| Database corruption | Regular backups, corruption detection |
| Network failures | Robust retry logic, offline queue |
| Battery drain | Low-priority tasks, coalesced uploads |
| Memory leaks | Strict actor isolation, automated tests |
| API changes | Versioned endpoints, graceful degradation |

---

## Success Metrics

- **Reliability**: 99.9% log delivery rate
- **Performance**: <100ms per log call
- **Scalability**: Handle 100,000+ queued logs
- **Adoption**: <10 min integration time
- **Stability**: Zero crashes in production

---

## Conclusion

This 15-phase plan delivers a production-ready iOS Offline Logging SDK with:
- Robust offline-first architecture
- Thread-safe concurrency
- Efficient battery usage
- Comprehensive testing
- Complete documentation

Estimated timeline: **15 weeks** (3.5 months)

Each phase builds incrementally on the previous, allowing for early testing and validation.
