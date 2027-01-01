#if os(macOS)
import AppKit
#endif
import Foundation
import Synchronization
import XCTest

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

    /// One test's own settings, in this process's memory. The same `suite` opens the same settings again.
    ///
    /// macOS writes a settings file opened by its path again after every change, so long test runs wrote
    /// gigabytes (AD-356). Only a test about the file or about how macOS clears settings needs
    /// `defaultsOnDisk`. `GLYVOX_TEST_SETTINGS_ON_DISK=1` puts the random sequences back on files, to
    /// measure the difference.
    static func defaults(_ suite: String) -> UserDefaults {
        if ProcessInfo.processInfo.environment["GLYVOX_TEST_SETTINGS_ON_DISK"] == "1" { return defaultsOnDisk(suite) }
        if onDisk.withLock({ $0.contains(suite) }) { XCTFail("“\(suite)” is on disk: use defaultsOnDisk") }
        return MemoryDefaults(suite)
    }

    /// The same through macOS, in a file of this process's scratch folder. Asking `UserDefaults`
    /// for a plain name puts the file in ~/Library/Preferences, and removing that domain only
    /// empties it: test runs once left more than 100,000 there (AD-302).
    static func defaultsOnDisk(_ suite: String) -> UserDefaults {
        if MemoryDefaults.isOpen(suite) { XCTFail("“\(suite)” is in memory: use defaults") }
        onDisk.withLock { _ = $0.insert(suite) }
        let file = URL(fileURLWithPath: domain(suite))
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return UserDefaults(suiteName: file.path)!
    }

    private static let onDisk = Mutex<Set<String>>([])

    /// The name a `suite` on disk has as a preference domain: an absolute path, without `.plist`.
    static func domain(_ suite: String) -> String {
        settings.appendingPathComponent(suite, isDirectory: true).appendingPathComponent("preferences").path
    }

    static func removeDefaults(_ suite: String) {
        MemoryDefaults.empty(suite)
        // Asking macOS to remove settings writes too.
        guard onDisk.withLock({ $0.contains(suite) }) else { return }
        UserDefaults.standard.removePersistentDomain(forName: domain(suite))
        try? FileManager.default.removeItem(at: settings.appendingPathComponent(suite))
    }

    /// Goes with the process, so a test that forgets `removeDefaults` leaves nothing either.
    private static let settings: URL = {
        atexit { try? FileManager.default.removeItem(at: TestScratch.settings) }
        return directory.appendingPathComponent("glyvox-test-settings-\(getpid())", isDirectory: true)
    }()

    /// Points `LocalModels` at `folder` until the returned closure runs, for a test that puts files
    /// there. Every other test keeps the empty folder both bundles start with (AD-350).
    static func useModels(in folder: URL) -> () -> Void {
        let name = "GLYVOX_E2E_MODEL_ROOT", previous = ProcessInfo.processInfo.environment[name]
        setenv(name, folder.path, 1)
        return { if let previous { setenv(name, previous, 1) } else { unsetenv(name) } }
    }

    #if os(macOS)
    /// One test's own clipboard. `NSPasteboard.withUniqueName()` names it after the time since the Mac
    /// started, so test processes that run side by side now and then got the same one (AD-447).
    static func clipboard() -> NSPasteboard { NSPasteboard(name: .init("glyvox.test.\(UUID().uuidString)")) }
    #endif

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

extension MemoryDefaults {
    convenience init(_ suite: String) { self.init(suite, unwritten: TestScratch.domain("in-memory")) }
}
