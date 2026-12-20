import Foundation

/// Turns the files and folders on a command line into a list, with a result name for each.
public struct InputExpansion: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var file: URL
        /// Relative to the output folder, without an extension: folders keep their structure.
        public var output: String
    }

    /// What a folder is searched for. A file named directly is always sent.
    public static let mediaExtensions: Set<String> = [
        "aac", "ac3", "aif", "aifc", "aiff", "amr", "au", "caf", "flac", "m4a", "m4b", "m4r", "mp2", "mp3", "oga",
        "ogg", "opus", "wav", "wave", "3gp", "avi", "m2ts", "m4v", "mov", "mp4", "mpeg", "mpg", "mts", "ts", "webm",
    ]
    public static let maximumItems = 5_000

    public static func expand(_ paths: [String], recursive: Bool, currentDirectory: URL) throws(ControlError) -> [Item] {
        var found: [(file: URL, base: String)] = []
        var seen = Set<String>()
        for path in paths {
            let url = resolve(path, in: currentDirectory)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
                throw .notFound("file", path)
            }
            guard isFolder.boolValue else {
                if seen.insert(url.path).inserted { found.append((url, url.deletingPathExtension().lastPathComponent)) }
                continue
            }
            let files = media(in: url, recursive: recursive)
            guard !files.isEmpty else {
                throw ControlError(.notFound, "“\(path)” has no audio or video files." + (recursive ? "" : " Add --recursive to look inside its folders."))
            }
            for relative in files {
                let file = url.appendingPathComponent(relative)
                guard seen.insert(file.path).inserted else { continue }
                found.append((file, (relative as NSString).deletingPathExtension))
            }
            guard found.count <= maximumItems else { throw .invalid("That is more than \(maximumItems) files. Send fewer at a time.") }
        }
        return unique(found)
    }

    public static func resolve(_ path: String, in directory: URL) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, relativeTo: directory).standardizedFileURL
    }

    /// Paths relative to `folder`. The enumerator resolves symlinks such as `/var`, so its
    /// absolute paths need not start with the folder's own.
    private static func media(in folder: URL, recursive: Bool) -> [String] {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: options) else { return [] }
        return files.compactMap { $0 as? URL }
            .filter { mediaExtensions.contains($0.pathExtension.lowercased())
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map(\.relativePath)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// `talk.mp3` beside `talk.wav` would write the same result, so both keep their extension.
    /// Names are compared without case, like the default macOS volume.
    private static func unique(_ found: [(file: URL, base: String)]) -> [Item] {
        let counts = Dictionary(found.map { ($0.base.lowercased(), 1) }, uniquingKeysWith: +)
        var used = Set<String>()
        return found.map { file, base in
            var name = base
            if counts[base.lowercased(), default: 0] > 1, !file.pathExtension.isEmpty { name += ".\(file.pathExtension)" }
            var candidate = name
            var number = 2
            while !used.insert(candidate.lowercased()).inserted {
                candidate = "\(name) \(number)"
                number += 1
            }
            return Item(file: file, output: candidate)
        }
    }
}
