import Foundation

enum UnreadableFile {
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
