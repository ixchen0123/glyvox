#if DEBUG
import Foundation

/// Settings for renders, previews and self-tests, in a temporary folder that goes with the
/// process. Asking `UserDefaults` for a plain name puts the file in ~/Library/Preferences,
/// and removing that domain only empties it, so every run would leave one there (AD-302).
/// Tests have the same in `TestScratch`.
enum DebugScratch {
    private static let settings: URL = {
        atexit { try? FileManager.default.removeItem(at: DebugScratch.settings) }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("glyvox-debug-settings-\(getpid())", isDirectory: true)
    }()

    static func defaults(_ suite: String) -> UserDefaults {
        let file = URL(fileURLWithPath: domain(suite))
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return UserDefaults(suiteName: file.path)!
    }

    /// The name `suite` has as a preference domain: an absolute path, without `.plist`.
    static func domain(_ suite: String) -> String {
        settings.appendingPathComponent(suite, isDirectory: true).appendingPathComponent("preferences").path
    }

    static func removeDefaults(_ suite: String) {
        UserDefaults.standard.removePersistentDomain(forName: domain(suite))
        try? FileManager.default.removeItem(at: settings.appendingPathComponent(suite))
    }
}
#endif
