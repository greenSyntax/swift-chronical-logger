import Foundation

/// A single log entry captured by the SDK.
public struct LogEvent: Codable, Sendable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let event: String
    public let metadata: [String: String]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        event: String,
        level: LogLevel = .info,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.timestamp = timestamp
        self.event = event
        self.level = level
        self.metadata = metadata
    }
}
