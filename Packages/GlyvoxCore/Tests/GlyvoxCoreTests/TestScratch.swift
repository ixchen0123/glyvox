import Foundation

/// The folder every test keeps its disposable files in. GlyvoxAppTests compiles this file too.
///
/// It is the system's temporary folder, unless the test bundle or its checkout sits on
/// another volume. Then it is a temporary folder on that volume, so a Mac that builds on
/// an external drive also keeps test files off its internal one. `TMPDIR` cannot do this:
/// Foundation asks `confstr` and never reads it.
enum TestScratch {
    static let directory: URL = {
        let standard = FileManager.default.temporaryDirectory
        let anchors = [Bundle(for: Anchor.self).bundleURL, URL(fileURLWithPath: #filePath)]
        removeAbandoned(in: links)
        guard let folder = folder(standard: standard, anchors: anchors) else { return standard }
        let link = links.appendingPathComponent(String(getpid()))
        try? FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        atexit { TestScratch.remove(TestScratch.links.appendingPathComponent(String(getpid()))) }
        return folder
    }()

    /// A new folder on the first anchor's volume that is not `standard`'s, or nil.
    static func folder(standard: URL, anchors: [URL], volume: (URL) -> String? = volume) -> URL? {
        guard let home = volume(standard),
              let anchor = anchors.first(where: { volume($0).map { $0 != home } ?? false }) else { return nil }
        return try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                            appropriateFor: anchor, create: true)
    }

    /// One link per process to its folder on another volume, named by process ID. macOS
    /// lets no one list the folder that holds them, so this is how a later run finds the
    /// ones a crashed run left behind.
    private static let links = FileManager.default.temporaryDirectory
        .appendingPathComponent("glyvox-tests", isDirectory: true)

    /// Removes the folders of test processes that no longer run.
    static func removeAbandoned(in links: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: links.path)) ?? [] {
            guard let owner = pid_t(name), owner > 0, kill(owner, 0) == -1, errno == ESRCH else { continue }
            remove(links.appendingPathComponent(name))
        }
    }

    /// Removes a link and the folder it names.
    private static func remove(_ link: URL) {
        guard let folder = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return }
        try? FileManager.default.removeItem(atPath: folder)
        guard !FileManager.default.fileExists(atPath: folder) else { return }
        try? FileManager.default.removeItem(at: link)
    }

    static func volume(_ url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    private final class Anchor {}
}
