import Foundation

/// A snapshot of device and app identity used to populate ``UploadPayload``.
///
/// `deviceId` is generated once per install and persisted in `UserDefaults`.
/// It will be migrated to the Keychain in Phase 11 (Security & Privacy).
public struct DeviceInfo: Sendable {
    public let deviceId: String
    public let appVersion: String
    public let osVersion: String

    public init(deviceId: String, appVersion: String, osVersion: String) {
        self.deviceId = deviceId
        self.appVersion = appVersion
        self.osVersion = osVersion
    }

    /// Reads (or creates) the persisted device identity and resolves live
    /// app/OS version strings. Safe to call from any thread.
    public static func current() -> DeviceInfo {
        DeviceInfo(
            deviceId: persistedDeviceId(),
            appVersion: resolveAppVersion(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString
        )
    }

    // MARK: - Private helpers

    private static let deviceIdKey = "com.chroniclelogger.deviceId"

    private static func persistedDeviceId() -> String {
        if let existing = UserDefaults.standard.string(forKey: deviceIdKey) {
            return existing
        }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: deviceIdKey)
        return fresh
    }

    private static func resolveAppVersion() -> String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String)
            ?? (info?["CFBundleVersion"] as? String)
            ?? "unknown"
    }
}
