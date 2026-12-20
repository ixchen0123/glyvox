import Darwin
import Foundation

/// What is at the place an installer would write to.
public enum InstallStatus: Equatable, Sendable {
    case notInstalled
    case installed(URL)
    /// Made by Glyvox, but for another copy or an older version.
    case outdated(URL)
    /// Not made by Glyvox, so it is never replaced.
    case blocked(URL)
}

/// `glyvox install` and Settings' Install Command: a symbolic link to the bundled tool.
/// It never asks for a password and never touches a file it did not create.
public struct CommandInstaller: Sendable {
    public enum State: String, Sendable { case installed, unchanged, removed, notInstalled = "not_installed" }

    public struct Outcome: Sendable, Equatable {
        public var path: URL
        public var target: URL
        public var state: State
        public var isOnPath: Bool
    }

    public static let name = "glyvox"

    public var tool: URL
    public var folders: [URL]
    public var searchPath: [String]

    /// Settings passes the app's own tool; an app started by Finder has no shell PATH, so
    /// `isOnPath` is only reliable from the command line.
    public init(tool: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                searchPath: [String] = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)) {
        self.tool = tool
        folders = [URL(fileURLWithPath: "/usr/local/bin"), URL(fileURLWithPath: "/opt/homebrew/bin"),
                   home.appendingPathComponent(".local/bin")]
        self.searchPath = searchPath
    }

    /// The link this command would manage, when one exists in a known folder.
    public func installedLink() -> URL? {
        folders.map { $0.appendingPathComponent(Self.name) }.first(where: isOurs)
    }

    /// A link to any copy of Glyvox's tool is ours: an update or a moved app leaves the old one behind.
    func isOurs(_ link: URL) -> Bool {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return false }
        return target == tool.path || target.hasSuffix(".app/Contents/Helpers/\(Self.name)")
    }

    /// What `install()` would find, without changing anything.
    public func status() -> InstallStatus {
        if let link = installedLink() {
            let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
            return target == tool.path ? .installed(link) : .outdated(link)
        }
        var blocked: URL?
        for folder in folders where folder == folders.last || access(folder.path, W_OK) == 0 {
            let link = folder.appendingPathComponent(Self.name)
            var info = stat()
            guard lstat(link.path, &info) == 0 else { return .notInstalled }
            blocked = blocked ?? link
        }
        return blocked.map(InstallStatus.blocked) ?? .notInstalled
    }

    public func install(in chosen: URL? = nil) throws(ControlError) -> Outcome {
        if tool.path.contains("/AppTranslocation/") || tool.path.hasPrefix("/Volumes/") {
            throw ControlError(.setupRequired, "Move Glyvox to the Applications folder first, then open it once.")
        }
        // Refresh the link where it already is before considering another folder.
        let candidates = chosen.map { [$0] } ?? (installedLink().map { [$0.deletingLastPathComponent()] } ?? folders)
        var blocked: URL?
        for folder in candidates {
            let isPersonal = folder == folders.last || chosen != nil
            if isPersonal { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            guard access(folder.path, W_OK) == 0 else { continue }
            let link = folder.appendingPathComponent(Self.name)
            var info = stat()
            if lstat(link.path, &info) == 0 {
                guard isOurs(link) else {
                    blocked = blocked ?? link
                    continue
                }
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == tool.path {
                    return outcome(link, .unchanged)
                }
            }
            // Replacing by rename leaves no moment without a command.
            let temporary = folder.appendingPathComponent(".\(Self.name)-\(UUID().uuidString)")
            guard symlink(tool.path, temporary.path) == 0 else { continue }
            guard rename(temporary.path, link.path) == 0 else {
                unlink(temporary.path)
                continue
            }
            return outcome(link, .installed)
        }
        if let blocked {
            throw ControlError(.invalidArgument, "Another program already uses “\(blocked.path)”. Choose a folder with --directory.",
                               next: "glyvox install --directory <folder>", details: ["path": .string(blocked.path)])
        }
        throw ControlError(.setupRequired, "No folder for commands is writable. Choose one with --directory, or use the full path: \(tool.path)",
                           next: "glyvox install --directory <folder>")
    }

    public func remove(from chosen: URL? = nil) throws(ControlError) -> Outcome {
        let link = chosen.map { $0.appendingPathComponent(Self.name) } ?? installedLink()
        guard let link, isOurs(link) else {
            return outcome(link ?? folders[0].appendingPathComponent(Self.name), .notInstalled)
        }
        guard unlink(link.path) == 0 else { throw ControlError(.internal, "The link could not be removed.") }
        return outcome(link, .removed)
    }

    private func outcome(_ link: URL, _ state: State) -> Outcome {
        Outcome(path: link, target: tool, state: state,
                isOnPath: searchPath.contains(link.deletingLastPathComponent().path))
    }
}
