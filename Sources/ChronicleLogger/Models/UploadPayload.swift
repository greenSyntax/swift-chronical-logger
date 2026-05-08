/// The JSON body sent to the remote logging API in a single upload.
public struct UploadPayload: Codable, Sendable {
    public let deviceId: String
    public let appVersion: String
    public let logs: [LogEvent]

    public init(deviceId: String, appVersion: String, logs: [LogEvent]) {
        self.deviceId = deviceId
        self.appVersion = appVersion
        self.logs = logs
    }
}
