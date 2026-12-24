#if os(macOS)
import Foundation
import os

/// Clears the app's settings and looks whether they are gone (AD-346). `UserDefaults` reports no
/// failure: a locked settings file kept everything, and where the folder could not be written macOS
/// said the settings were gone while the file, which the next launch reads, still held them. So both
/// are asked. Only names are looked at and only their number is logged, never a value.
public struct PreferenceReset {
    /// A domain that had to be cleared twice.
    public struct Repeat: Equatable, Sendable {
        public let domain: String
        /// How many settings the first look found.
        public let left: Int
        /// How many a second look found before anything was cleared again. None: the first look was too early.
        public let leftOnSecondLook: Int
    }

    var clear: (String) -> Void
    /// The names macOS answers with, and those in the file.
    var names: (String) -> (live: Set<String>, file: Set<String>)
    private static let log = Logger(subsystem: "com.ixchen.glyvox", category: "reset")

    public init(defaults: UserDefaults = .standard) {
        clear = { domain in
            // macOS writes only what it takes for a change. A setting it calls gone but the file still
            // has would stay there after every Retry, so it is set once more before it is removed.
            let (live, file) = Self.names(in: domain)
            let forgotten = file.subtracting(live)
            if !forgotten.isEmpty { defaults.setPersistentDomain(Dictionary(uniqueKeysWithValues: forgotten.map { ($0, "") }), forName: domain) }
            AppResetAdapters.resetPreferences(in: defaults, domains: [domain])
        }
        names = { Self.names(in: $0) }
    }

    private static func names(in domain: String) -> (live: Set<String>, file: Set<String>) {
        // Writes what is still on its way to the file.
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let live = CFPreferencesCopyKeyList(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        return (Set(live ?? []), namesInFile(of: domain))
    }

    /// Clears every domain, those with settings left once more, and throws when some stay after that.
    @discardableResult
    public func run(_ domains: [String]) throws -> [Repeat] {
        var repeats: [Repeat] = []
        var failed = false
        for domain in domains {
            clear(domain)
            let left = left(in: domain)
            guard left > 0 else { continue }
            let again = Repeat(domain: domain, left: left, leftOnSecondLook: self.left(in: domain))
            repeats.append(again)
            Self.log.error("\(domain, privacy: .public): \(left) settings left after clearing, \(again.leftOnSecondLook) on a second look; clearing again")
            clear(domain)
            let stays = self.left(in: domain)
            guard stays > 0 else { continue }
            failed = true
            Self.log.error("\(domain, privacy: .public): \(stays) settings stay")
        }
        guard !failed else { throw CleanupError.settingsStay }
        return repeats
    }

    /// Settings that should be gone, and marks that should be there: without them the next launch
    /// would take over an older version's settings.
    private func left(in domain: String) -> Int {
        let (live, file) = names(domain), marks = Set(AppResetAdapters.resetMarks.keys)
        return live.union(file).subtracting(marks).count + marks.subtracting(live).count
    }

    /// A domain is a bundle ID or, for a file elsewhere, its path without `.plist`.
    static func namesInFile(of domain: String) -> Set<String> {
        let file = domain.hasPrefix("/") ? URL(fileURLWithPath: domain + ".plist")
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(domain).plist")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let data = try? Data(contentsOf: file),
              let settings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            // Clearing writes a readable file, so this one was not written.
            return ["unreadable file"]
        }
        return Set(settings.keys)
    }
}
#endif
