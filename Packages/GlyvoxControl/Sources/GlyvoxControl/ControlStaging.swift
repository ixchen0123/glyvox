import Darwin
import Foundation

/// The private folder through which files cross between the tool and the app. The tool
/// copies inputs in with the caller's file access, so the app never opens a path a
/// request names and no macOS permission window can appear. Results too large for a
/// reply, such as audio, come back the same way.
public struct ControlStaging: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// A flat random name that keeps the extension, which media import reads.
    static func makeName(for file: URL) -> String {
        let ext = file.pathExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return UUID().uuidString + (ext.isEmpty ? "" : "." + ext.prefix(12))
    }

    static func isValid(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), UUID(uuidString: String(parts[0])) != nil, parts[0].count == 36 else { return false }
        return parts.count == 1 || (1...12).contains(parts[1].count)
            && parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Clones a regular file in and returns its staged name.
    public func add(_ file: URL) throws -> String {
        let name = Self.makeName(for: file)
        try FileCloner.clone(file, to: directory.appendingPathComponent(name))
        chmod(directory.appendingPathComponent(name).path, 0o600)
        return name
    }

    /// The staged file, refusing anything but a plain file this user put here.
    public func url(for name: String) throws(ControlError) -> URL {
        let file = directory.appendingPathComponent(name)
        var info = stat()
        guard Self.isValid(name), lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid() else {
            throw .invalid("The file is not in Glyvox's staging folder. Send files through the glyvox command.")
        }
        return file
    }

    /// Moves a staged file to its lasting place, such as the job queue's own folder.
    public func adopt(_ name: String, to destination: URL) throws {
        try FileManager.default.moveItem(at: url(for: name), to: destination)
    }

    public func remove(_ name: String) {
        guard Self.isValid(name) else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }

    /// Clears what interrupted commands left: at launch, before anyone can connect, and when audio is
    /// removed, since a file here can be a copy of a recording. Tries every file, then says that one stays.
    public func removeAll() throws {
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) } catch CocoaError.fileReadNoSuchFile { return }
        var failure: (any Error)?
        for file in files {
            do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {} catch { failure = error }
        }
        if let failure { throw failure }
    }
}

public enum FileCloner {
    /// Whether a copy failed because the disk, or this user's share of it, is full.
    static func isDiskFull(_ error: any Error) -> Bool {
        if case SocketError.system(_, let code) = error { return code == ENOSPC || code == EDQUOT }
        return (error as? CocoaError)?.code == .fileWriteOutOfSpace
    }

    /// `clonefile` shares the blocks; another volume gets a real copy.
    public static func clone(_ source: URL, to destination: URL) throws {
        var info = stat()
        guard stat(source.path, &info) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnsupportedScheme) }
        if clonefile(source.path, destination.path, 0) == 0 { return }
        guard errno == EXDEV || errno == ENOTSUP else { throw SocketError.system("clonefile", errno) }
        guard copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL)) == 0 else {
            let code = errno
            unlink(destination.path)
            throw SocketError.system("copyfile", code)
        }
    }
}

/// Writes results with the caller's own file access: a temporary sibling, then a rename,
/// so a reader never sees half a file.
public struct OutputWriter: Sendable {
    public var overwrite: Bool

    public init(overwrite: Bool) { self.overwrite = overwrite }

    public static func existing(_ file: URL) -> ControlError {
        ControlError(.invalidArgument, "“\(file.lastPathComponent)” already exists. Add --overwrite to replace it.",
                     next: "--overwrite", details: ["path": .string(file.path)])
    }

    /// Refuses early, so long work never ends with nowhere to put its result.
    public func check(_ file: URL) throws(ControlError) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder) else { return }
        if isFolder.boolValue { throw .invalid("“\(file.lastPathComponent)” is a folder.") }
        if !overwrite { throw Self.existing(file) }
    }

    /// Refuses a folder that cannot hold results, or cannot be made. Only looks: it creates
    /// nothing, and a disk can still fill up or go away before the results arrive.
    public static func checkFolder(_ folder: URL) throws(ControlError) {
        var place = folder.standardizedFileURL
        var info = stat()
        while stat(place.path, &info) != 0 {
            // A link to nowhere is in the way of the folder.
            if lstat(place.path, &info) == 0 { throw unusable("“\(place.lastPathComponent)” is not a folder.", folder) }
            guard place.path != "/" else { throw unusable("“\(folder.lastPathComponent)” cannot be created.", folder) }
            place.deleteLastPathComponent()
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw unusable("“\(place.lastPathComponent)” is not a folder.", folder) }
        guard access(place.path, W_OK | X_OK) == 0 else {
            throw unusable("Files cannot be written to “\(place.lastPathComponent)”.", folder)
        }
    }

    private static func unusable(_ reason: String, _ folder: URL) -> ControlError {
        ControlError(.invalidArgument, reason + " Choose another folder.", details: ["path": .string(folder.path)])
    }

    public func write(_ text: String, to file: URL) throws(ControlError) {
        try place(file) { try Data(text.utf8).write(to: $0, options: .withoutOverwriting) }
    }

    public func copy(_ source: URL, to file: URL) throws(ControlError) {
        try place(file) { try FileCloner.clone(source, to: $0) }
    }

    private func place(_ file: URL, _ fill: (URL) throws -> Void) throws(ControlError) {
        try check(file)
        let folder = file.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).glyvox")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try fill(temporary)
        } catch {
            unlink(temporary.path)
            throw Self.failure(Self.systemCode(error), file)
        }
        let code = overwrite ? (rename(temporary.path, file.path) == 0 ? 0 : errno) : Self.moveToFreeName(temporary, file)
        guard code == 0 else {
            unlink(temporary.path)
            if code == EEXIST { throw Self.existing(file) }
            throw Self.failure(code, file)
        }
    }

    /// Says why a file could not be written and what helps, when the system's answer leaves no doubt.
    static func failure(_ code: Int32?, _ file: URL,
                        isMissing: (String) -> Bool = { access($0, F_OK) != 0 && errno == ENOENT }) -> ControlError {
        let folder = file.deletingLastPathComponent().lastPathComponent
        let reason: String? = if let disk = missingDisk(file, isMissing: isMissing) {
            // Making its folder again then fails for want of permission, so the disk comes first.
            "The disk “\(disk)” is no longer connected. Connect it again, or choose another folder."
        } else {
            switch code {
            case ENOSPC, EDQUOT: "The disk has no room for “\(file.lastPathComponent)”. Free some space, or choose a folder on another disk."
            case EROFS: "The disk with “\(folder)” is read-only. Choose a folder on another disk."
            case EACCES, EPERM: "There is no permission to write to “\(folder)”. Allow it in Finder, or in System Settings > Privacy & Security for the app that runs this command, or choose another folder."
            default: nil
            }
        }
        var error = ControlError(.internal, reason ?? "“\(file.lastPathComponent)” could not be written.", details: ["path": .string(file.path)])
        error.isLasting = reason != nil
        return error
    }

    /// The name of the disk a path under `/Volumes` belongs to, when that disk is gone.
    private static func missingDisk(_ file: URL, isMissing: (String) -> Bool) -> String? {
        let parts = file.standardizedFileURL.pathComponents
        guard parts.count > 3, parts[1].lowercased() == "volumes", isMissing("/Volumes/\(parts[2])") else { return nil }
        return parts[2]
    }

    /// The system's own error number behind an error of Foundation or of `FileCloner`.
    static func systemCode(_ error: any Error) -> Int32? {
        if case SocketError.system(_, let code) = error { return code }
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain { return Int32(exactly: error.code) }
        if let cause = error.userInfo[NSUnderlyingErrorKey] as? any Error, let code = systemCode(cause) { return code }
        guard error.domain == NSCocoaErrorDomain else { return nil }
        return switch CocoaError.Code(rawValue: error.code) {
        case .fileWriteOutOfSpace: ENOSPC
        case .fileWriteVolumeReadOnly: EROFS
        case .fileWriteNoPermission: EACCES
        default: nil
        }
    }

    /// Gives a finished file its name, or answers `EEXIST` when something has that name. Returns 0 or
    /// the error. `exclusiveRename` is replaced in tests.
    static func moveToFreeName(_ temporary: URL, _ file: URL,
                               exclusiveRename: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }) -> Int32 {
        if exclusiveRename(temporary.path, file.path) == 0 { return 0 }
        let code = errno
        guard code == ENOTSUP || code == EOPNOTSUPP else { return code }
        // FAT and exFAT disks cannot refuse a rename (AD-408). Creating the file can be refused
        // everywhere, so an empty one takes the name first and only that one is replaced.
        let placeholder = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard placeholder >= 0 else { return errno }
        close(placeholder)
        if rename(temporary.path, file.path) == 0 { return 0 }
        let failure = errno
        unlink(file.path)
        return failure
    }

    /// Resolves an artifact's relative name inside the chosen folder, never outside it.
    public static func destination(_ name: String, in folder: URL) throws(ControlError) -> URL {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.hasPrefix("/"), !name.contains("\0"), !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ControlError(.internal, "Glyvox returned a file name this tool refuses to write.")
        }
        return parts.reduce(folder) { $0.appendingPathComponent(String($1)) }
    }
}
