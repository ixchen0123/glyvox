#if os(macOS)
// Subscription CLIs run as subprocesses; macOS only.

import Foundation

/// A Codex home of Glyvox's own (AD-227). Codex reads `AGENTS.md` (or
/// `AGENTS.override.md`) from its home on every run, with no option to turn it
/// off, and sends it as user instructions: a user's own coding rules then rewrote
/// dictations (Simplified Chinese came back in Traditional). Pointing
/// `CODEX_HOME` at an otherwise empty folder keeps those, and the home's skills,
/// memories, rules and config, out of the request.
///
/// The login stays the user's. `auth.json` and `auth.lock` are symbolic links to
/// the user's own files: Codex resolves a linked `auth.json` before it replaces
/// it atomically and takes its commit lock beside the target, so a refreshed
/// token is written back to the one real file under the same lock the user's
/// own Codex uses. Nothing is copied, so no second refresh token can go stale.
/// A login kept in the keyring instead leaves no `auth.json`, and Codex then
/// runs with the user's own home as before.
enum CodexPrivateHome {
    /// Files linked from the user's home; nothing else is.
    static let linkedFiles = ["auth.json", "auth.lock"]

    /// Removed if they ever appear in the private home: Codex would send them.
    static let instructionFiles = ["AGENTS.md", "AGENTS.override.md"]

    /// One private home per source home, so a changed `CODEX_HOME` (or a test's
    /// own source) never takes over another's links.
    static func location(for source: URL) -> URL {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325  // FNV-1a: stable across launches
        for byte in source.standardizedFileURL.path.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("glyvox-codex-home-" + String(hash, radix: 16), isDirectory: true)
    }

    /// The user's own Codex home: `CODEX_HOME` when set, otherwise `~/.codex`.
    static func sourceHome(environment: [String: String]) -> URL {
        if let value = environment["CODEX_HOME"], !value.isEmpty {
            return URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex", isDirectory: true)
    }

    /// Makes the private home and returns it, or nil when the user's login is not
    /// a file Codex can reach through a link (then the caller keeps the user's home).
    static func prepare(source: URL) -> URL? {
        prepare(source: source, at: location(for: source))
    }

    static func prepare(source: URL, at home: URL) -> URL? {
        let fileManager = FileManager.default
        let auth = source.appendingPathComponent("auth.json")
        guard fileManager.isReadableFile(atPath: auth.path),
              source.standardizedFileURL.resolvingSymlinksInPath() != home.standardizedFileURL.resolvingSymlinksInPath()
        else { return nil }
        do {
            try fileManager.createDirectory(at: home, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            // A folder left by an earlier run, or made by something else, keeps its own mode.
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.path)
            for name in instructionFiles {
                let path = home.appendingPathComponent(name).path
                if (try? fileManager.attributesOfItem(atPath: path)) != nil { try fileManager.removeItem(atPath: path) }
            }
            for name in linkedFiles {
                let target = source.appendingPathComponent(name)
                let link = home.appendingPathComponent(name)
                guard fileManager.fileExists(atPath: target.path) else { continue }
                if (try? fileManager.destinationOfSymbolicLink(atPath: link.path)) == target.path { continue }
                // A regular file here would split the login in two; replace it with the link.
                if (try? fileManager.attributesOfItem(atPath: link.path)) != nil { try fileManager.removeItem(at: link) }
                do {
                    try fileManager.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
                } catch where (try? fileManager.destinationOfSymbolicLink(atPath: link.path)) == target.path {
                    // Another run made the same link first.
                }
            }
        } catch {
            return nil
        }
        return home
    }
}

#endif
