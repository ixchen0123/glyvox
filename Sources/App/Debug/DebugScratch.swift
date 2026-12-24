#if DEBUG
import Foundation

/// Sample data and settings for renders, previews and self-tests, in one temporary folder per
/// process that goes with it. One that was stopped cannot remove its own, so the next Debug tool
/// does (AD-343). Tests have the same in `TestScratch`.
enum DebugScratch {
    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-debug", isDirectory: true)
    private static let folder: URL = {
        removeAbandoned(in: root)
        atexit { try? FileManager.default.removeItem(at: DebugScratch.folder) }
        let folder = root.appendingPathComponent(String(getpid()), isDirectory: true)
        // Only an ended process with the same ID can have left one.
        try? FileManager.default.removeItem(at: folder)
        return folder
    }()

    /// A folder for sample data. Whoever asks creates it.
    static func directory(_ name: String) -> URL { folder.appendingPathComponent(name, isDirectory: true) }

    /// Removes the folders, named by process ID, of processes that no longer run. An open Xcode
    /// preview or another Debug tool keeps its own.
    static func removeAbandoned(in root: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            guard let owner = pid_t(name), owner > 0, kill(owner, 0) == -1, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// Asking `UserDefaults` for a plain name puts the file in ~/Library/Preferences, and removing
    /// that domain only empties it, so every run would leave one there (AD-302).
    static func defaults(_ suite: String) -> UserDefaults {
        let file = URL(fileURLWithPath: domain(suite))
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return UserDefaults(suiteName: file.path)!
    }

    /// The name `suite` has as a preference domain: an absolute path, without `.plist`.
    static func domain(_ suite: String) -> String {
        directory("settings").appendingPathComponent(suite, isDirectory: true).appendingPathComponent("preferences").path
    }

    static func removeDefaults(_ suite: String) {
        UserDefaults.standard.removePersistentDomain(forName: domain(suite))
        try? FileManager.default.removeItem(at: directory("settings").appendingPathComponent(suite))
    }
}
#endif
