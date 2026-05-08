# Chronicle Logger

A production-ready, offline-first iOS logging SDK built with Swift 6, Swift Package Manager, and actor-based concurrency.

ChronicleLogger captures events from your SwiftUI app, persists them locally to SQLite, batches them, and uploads them to your remote API — even across app restarts and network outages.

---

## Features

- **Offline-first** — logs are persisted to SQLite immediately and survive crashes and restarts
- **Automatic batching** — uploads every 5 seconds (configurable)
- **Exponential backoff retry** — 2s → 4s → 8s → 16s → 32s → 60s cap
- **Thread-safe** — fully actor-based concurrency (Swift 6 strict mode)
- **Zero crashes** — all internal errors are swallowed; the SDK never brings down the host app
- **Metadata sanitization** — keys/values automatically truncated to safe lengths
- **FIFO eviction** — oldest logs deleted when the database exceeds its size limit
- **Manual flush** — drain all queued logs on demand (e.g. before app termination)

---

## Requirements

| | Minimum |
|---|---|
| iOS | 16.0 |
| Swift | 6.0 |
| Xcode | 16.0 |

---

## Installation

### Swift Package Manager

Add the package in Xcode via **File → Add Package Dependencies** and paste your repository URL.

Or add it directly to `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/your-org/swift-chronicle-logger.git", from: "1.0.0")
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [
            .product(name: "ChronicleLogger", package: "swift-chronicle-logger")
        ]
    )
]
```

---

## Quick Start

### 1. Initialize the SDK

Call `LoggerSDK.initialize` once, as early as possible in the app lifecycle.

```swift
// SwiftUI @main
import ChronicleLogger

@main
struct MyApp: App {
    init() {
        var request = URLRequest(url: URL(string: "https://api.example.com/logs")!)
        request.httpMethod = "POST"

        LoggerSDK.initialize(
            apiKey: "your-api-key",
            apiRequest: request
        )
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

```swift
// UIKit AppDelegate
func application(_ application: UIApplication,
                 didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {

    var request = URLRequest(url: URL(string: "https://api.example.com/logs")!)
    request.httpMethod = "POST"

    LoggerSDK.initialize(
        apiKey: "your-api-key",
        apiRequest: request
    )
    return true
}
```

### 2. Log events

```swift
// Default level: .info
LoggerSDK.shared.log(event: "screen_open", metadata: ["screen": "Home"])

// Explicit level
LoggerSDK.shared.log(event: "payment_failed", level: .error, metadata: [
    "code":   "402",
    "reason": "insufficient_funds"
])

// No metadata
LoggerSDK.shared.log(event: "app_backgrounded")
```

### 3. Manual flush (optional)

```swift
// Useful before app termination or after a critical event
await LoggerSDK.shared.flush()
```

---

## Configuration

For full control, use `LoggerConfig` with `initialize(config:)`:

```swift
var request = URLRequest(url: URL(string: "https://api.example.com/logs")!)
request.httpMethod = "POST"
request.timeoutInterval = 30

let config = LoggerConfig(
    apiKey:          "your-api-key",
    apiRequest:      request,
    batchSize:       50,          // logs per upload request  (default: 50)
    uploadInterval:  5.0,         // seconds between uploads  (default: 5.0)
    maxRetries:      5,           // retry attempts per batch (default: 5)
    maxDatabaseSize: 50 * 1024 * 1024  // 50 MB DB cap       (default: 50 MB)
)

LoggerSDK.initialize(config: config)
```

### Configuration reference

| Parameter | Type | Default | Description |
|---|---|---|---|
| `apiKey` | `String` | — | Sent as `X-API-Key` header on every request |
| `apiRequest` | `URLRequest` | — | Base request — URL, timeout, custom headers |
| `batchSize` | `Int` | `50` | Max logs per upload batch |
| `uploadInterval` | `TimeInterval` | `5.0` | Seconds between automatic upload cycles |
| `maxRetries` | `Int` | `5` | Max retry attempts before a batch is abandoned |
| `maxDatabaseSize` | `Int` | `52 428 800` | SQLite size cap in bytes (50 MB) |

---

## Log Levels

```swift
LoggerSDK.shared.log(event: "verbose_info",  level: .debug)
LoggerSDK.shared.log(event: "normal_flow",   level: .info)     // default
LoggerSDK.shared.log(event: "unusual_state", level: .warning)
LoggerSDK.shared.log(event: "handled_error", level: .error)
LoggerSDK.shared.log(event: "fatal_failure", level: .critical)
```

---

## Upload Payload

The SDK POSTs JSON to your endpoint on every batch upload:

```json
{
  "deviceId":   "550E8400-E29B-41D4-A716-446655440000",
  "appVersion": "2.1.0",
  "logs": [
    {
      "id":        "A1B2C3D4-...",
      "timestamp": "2026-05-08T13:00:00Z",
      "level":     "info",
      "event":     "screen_open",
      "metadata":  { "screen": "Home" }
    }
  ]
}
```

| Field | Type | Notes |
|---|---|---|
| `deviceId` | `String` | UUID generated once per install, persisted in UserDefaults |
| `appVersion` | `String` | From `CFBundleShortVersionString` |
| `logs[].id` | `String` | UUID per event |
| `logs[].timestamp` | `String` | ISO 8601 |
| `logs[].level` | `String` | `debug` / `info` / `warning` / `error` / `critical` |
| `logs[].event` | `String` | Event name you passed to `log()` |
| `logs[].metadata` | `Object` | Key-value strings |

Your server should return any **2xx** status code to confirm successful receipt. The SDK interprets:

| Status | Behaviour |
|---|---|
| `2xx` | Batch deleted from local storage |
| `4xx` | Batch abandoned immediately (no retry — bad payload) |
| `5xx` | Batch retained, retry counter incremented |
| Network error | Same as 5xx — retained and retried |

---

## Retry Policy

Failed uploads are retried with exponential backoff:

| Attempt | Delay |
|---|---|
| 1 | 2 s |
| 2 | 4 s |
| 3 | 8 s |
| 4 | 16 s |
| 5 | 32 s |
| 6+ | 60 s (cap) |

After `maxRetries` failed attempts a batch is permanently abandoned and excluded from future uploads.

---

## Observability

```swift
let metrics = await LoggerSDK.shared.getMetrics()

print("Queued:   \(metrics.queuedLogs)")     // events waiting to upload
print("Uploaded: \(metrics.uploadedLogs)")   // successfully delivered
print("Failed:   \(metrics.failedUploads)")  // batches that exhausted retries
print("Retries:  \(metrics.retryCount)")     // total retry attempts
```

---

## Metadata Limits

To prevent unbounded memory and storage growth the SDK automatically truncates:

| Field | Limit |
|---|---|
| Metadata key length | 64 characters |
| Metadata value length | 256 characters |
| Metadata entries per event | 20 key-value pairs |

Excess data is silently trimmed — no error is surfaced to the caller.

---

## Architecture

```
SwiftUI App
    │
    ▼
LoggerSDK          ← Public singleton facade
    │
    ▼
LoggerEngine       ← Actor: ingestion, metadata sanitization, error swallowing
    │
    ▼
SQLiteStorage      ← Actor: WAL-mode SQLite via GRDB, FIFO eviction
    │
    ▼
BatchScheduler     ← Actor: cooperative Task loop, configurable interval
    │
    ▼
UploadManager      ← Actor: fetch → POST → delete on success / retry on failure
    │
    ▼
APIClient          ← Sendable class: URLSession-backed POST, response mapping
    │
    ▼
Remote POST API
```

### Source layout

```
Sources/ChronicleLogger/
├── Public/
│   └── LoggerSDK.swift          Public singleton
├── Core/
│   ├── LoggerEngine.swift       Log ingestion actor
│   ├── UploadManager.swift      Upload orchestration actor
│   ├── BatchScheduler.swift     Timer loop actor
│   ├── RetryPolicy.swift        Exponential backoff calculator
│   └── DeviceInfo.swift         Device/app identity
├── Storage/
│   ├── LogStorage.swift         Protocol + StorageError
│   └── SQLiteStorage.swift      GRDB/SQLite implementation
├── Network/
│   ├── APIClient.swift          HTTP client + URLSession mock protocol
│   └── NetworkError.swift       Network error types
└── Models/
    ├── LogEvent.swift
    ├── LogLevel.swift
    ├── UploadPayload.swift
    ├── LoggerConfig.swift
    └── LoggerMetrics.swift
```

---

## Dependencies

| Package | Version | Purpose |
|---|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) | ≥ 6.0.0 | SQLite wrapper with Swift concurrency support |

---

## Roadmap

| Phase | Feature | Status |
|---|---|---|
| 1–6, 9 | Core SDK (models, storage, engine, network, retry, scheduler, public API) | ✅ Done |
| 7 | Network monitoring (NWPathMonitor offline/resume) | Planned |
| 8 | Background uploads (BGTaskScheduler) | Planned |
| 10 | Observability (OSLog integration) | Planned |
| 11 | Security (Keychain API key, HTTPS enforcement) | Planned |
| 12 | Performance optimisation | Planned |

---

## License

MIT — see [LICENSE](LICENSE) for details.
