import Foundation

public enum AppIdentity {
    public static let bundleID = "com.ixchen.glyvox"
    public static let legacyBundleID = "com.lightiichen.transcribar"
    /// Unified-log subsystem.
    public static let logSubsystem = "com.ixchen.glyvox"
    private static let migrationKey = "glyvox.legacyDefaultsImported"

    /// Whether an earlier launch already looked for them.
    static func importedLegacyDefaults(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: migrationKey) }

    /// Copy once, preserving any values already saved under the new identity.
    public static func importLegacyDefaults(into defaults: UserDefaults, legacy: [String: Any]) {
        guard !defaults.bool(forKey: migrationKey) else { return }
        for (key, value) in legacy where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: migrationKey)
    }
}
