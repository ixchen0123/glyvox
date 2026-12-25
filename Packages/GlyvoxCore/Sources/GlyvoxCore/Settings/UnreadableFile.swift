import Foundation

/// What reading a blocked file again did (AD-358).
public enum FileReload: Equatable, Sendable {
    /// The file is in use, or nothing stood in the way of saving any more.
    case done
    case stillUnreadable
    /// The file can be read, but it would replace changes made meanwhile. Nothing was changed.
    case wouldReplaceChanges
}

enum UnreadableFile {
    /// Only what is certainly not there. `fileExists` also says no for a folder that cannot be
    /// entered, and saving later would replace the file inside it.
    static func isMissing(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && [ENOENT, ENOTDIR].contains(errno)
    }

    /// Said first when reading again did not help, so the button visibly did something.
    static var stillUnreadable: String { String(localized: "The file still can’t be read.", bundle: .module) }

    /// Renames a file that failed to decode, so the next save cannot overwrite
    /// the user's data. It stays next to the original for manual recovery.
    @discardableResult
    static func setAside(_ url: URL) -> URL? {
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = url.deletingPathExtension().appendingPathExtension("unreadable-\(stamp)-\(UUID().uuidString.prefix(8)).json")
        do { try FileManager.default.moveItem(at: url, to: backup); return backup }
        catch { return nil }
    }

    /// Deletes the copies set aside for `url`, when the data they hold is deleted.
    static func removeCopies(of url: URL) throws {
        let folder = url.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        // A folder that cannot be listed may hold copies, so it is not the same as none (AD-346).
        for copy in copies(of: url, among: try FileManager.default.contentsOfDirectory(atPath: folder.path)) {
            try FileManager.default.removeItem(at: copy)
        }
    }

    /// The copy set aside last; its name starts with the time.
    static func newestCopy(of url: URL) -> URL? {
        copies(of: url).max { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func copies(of url: URL) -> [URL] {
        copies(of: url, among: (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? [])
    }

    private static func copies(of url: URL, among names: [String]) -> [URL] {
        let prefix = url.deletingPathExtension().lastPathComponent + ".unreadable-"
        return names.filter { $0.hasPrefix(prefix) }.map { url.deletingLastPathComponent().appendingPathComponent($0) }
    }
}
