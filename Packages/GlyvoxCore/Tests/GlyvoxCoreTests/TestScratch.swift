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

/// Settings that never reach macOS. Every typed method of `UserDefaults`, such as `bool(forKey:)`,
/// goes through `object`, `set` and `removeObject`, so its conversions stay macOS's own. What a suite does not
/// have comes from launch arguments, registered values and global settings, as in any other.
/// Nothing in Glyvox observes settings, so no change is announced.
class MemoryDefaults: UserDefaults {
    /// Each value as a property list, which is what a file would give back: a copy, never the object itself.
    private final class Values: Sendable { let saved = Mutex<[String: Data]>([:]) }
    private static let suites = Mutex<[String: Values]>([:])
    private let values: Values

    init(_ suite: String) {
        values = Self.suites.withLock { suites in
            let values = suites[suite] ?? Values()
            suites[suite] = values
            return values
        }
        // No file has this name and nothing writes to it.
        super.init(suiteName: TestScratch.domain("in-memory"))!
    }

    static func isOpen(_ suite: String) -> Bool { suites.withLock { $0[suite] != nil } }
    /// Whoever still has the suite open finds it empty.
    static func empty(_ suite: String) { suites.withLock { $0[suite] }?.saved.withLock { $0 = [:] } }

    var names: Set<String> { Set(values.saved.withLock { $0.keys }) }

    override func object(forKey key: String) -> Any? {
        guard let data = values.saved.withLock({ $0[key] }) else { return super.object(forKey: key) }
        return try? PropertyListSerialization.propertyList(from: data, format: nil)
    }

    /// The one conversion that differs here: macOS takes only these words of a saved text for yes.
    override func bool(forKey key: String) -> Bool {
        guard let text = object(forKey: key) as? String else { return super.bool(forKey: key) }
        return ["yes", "true", "1"].contains(text.lowercased())
    }

    override func set(_ value: Any?, forKey key: String) {
        guard let value else { return removeObject(forKey: key) }
        // `UserDefaults` stops the program here as well.
        guard PropertyListSerialization.propertyList(value, isValidFor: .binary),
              let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else {
            fatalError("“\(key)” cannot be saved in settings: \(type(of: value))")
        }
        values.saved.withLock { $0[key] = data }
    }

    override func removeObject(forKey key: String) { values.saved.withLock { _ = $0.removeValue(forKey: key) } }

    override func dictionaryRepresentation() -> [String: Any] {
        var all = super.dictionaryRepresentation()
        for name in names { all[name] = object(forKey: name) }
        return all
    }

    // Domains belong to macOS: a test that clears or reads one has to use the real thing.
    override func persistentDomain(forName name: String) -> [String: Any]? { needsDisk(); return nil }
    override func setPersistentDomain(_ domain: [String: Any], forName name: String) { needsDisk() }
    override func removePersistentDomain(forName name: String) { needsDisk() }
    private func needsDisk() { XCTFail("Settings in memory have no domain: use TestScratch.defaultsOnDisk") }
}
