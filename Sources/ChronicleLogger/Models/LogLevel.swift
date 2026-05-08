/// Severity level of a logged event.
public enum LogLevel: String, Codable, Sendable, CaseIterable {
    case debug
    case info
    case warning
    case error
    case critical
}
