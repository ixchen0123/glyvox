#if os(macOS)
import Foundation
import os

/// Clears the app's settings and looks whether they are gone (AD-346). `UserDefaults` reports no
/// failure: a locked settings file kept everything, and where the folder could not be written macOS
/// said the settings were gone while the file, which the next launch reads, still held them. So both
/// are asked. Only names are looked at and only their number is logged, never a value.
///
/// Clearing and the look right after it stay on the main thread, so nothing AppKit or the updater
/// writes there can come between them, and whoever observes a setting is told there as usual.
@MainActor
public struct PreferenceReset {
    /// A domain that was not clean right after it was cleared.
    public struct Leftover: Equatable, Sendable {
        public let domain: String
        /// How many settings were left at once.
        public let atOnce: Int
        /// How many of them were left after waiting. None: they went late, and nothing was cleared again.
        public let afterWaiting: Int
    }

    /// Another program writes the file, and a busy Mac may take a moment. Half a second for each of
    /// the two rounds, however many domains there are.
    static let waits: [Duration] = [20, 50, 100, 150, 180].map { .milliseconds($0) }
    var clear: (String) -> Void
    /// The names macOS answers with, and those in the file.
    var names: (String) -> (live: Set<String>, file: Set<String>)
    var pause: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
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
    public func run(_ domains: [String]) async throws -> [Leftover] {
        let found = await clearAndLook(domains)
        let stay = found.filter { $0.afterWaiting > 0 }
        guard !stay.isEmpty else { return found }
        guard await clearAndLook(stay.map(\.domain)).allSatisfy({ $0.afterWaiting == 0 }) else { throw CleanupError.settingsStay }
        return found
    }

    /// Follows only what was left at once. A setting that was gone and is there again is new, such as
    /// the window position AppKit saves while Glyvox stays open: Reset did remove the old one.
    private func clearAndLook(_ domains: [String]) async -> [Leftover] {
        var left: [String: Set<String>] = [:]
        for domain in domains {
            clear(domain)
            left[domain] = self.left(in: domain)
        }
        let atOnce = left.filter { !$0.value.isEmpty }
        for wait in Self.waits where left.contains(where: { !$0.value.isEmpty }) {
            await pause(wait)
            for (domain, names) in left where !names.isEmpty { left[domain] = names.intersection(self.left(in: domain)) }
        }
        return domains.compactMap { domain in
            guard let first = atOnce[domain]?.count else { return nil }
            let last = left[domain]?.count ?? 0
            Self.log.error("\(domain, privacy: .public): \(first) settings left right after clearing, \(last) after waiting")
            return Leftover(domain: domain, atOnce: first, afterWaiting: last)
        }
    }

    /// Settings that should be gone, and marks that should be there: without them the next launch
    /// would take over an older version's settings.
    private func left(in domain: String) -> Set<String> {
        let (live, file) = names(domain), marks = Set(AppResetAdapters.resetMarks.keys)
        return live.union(file).subtracting(marks).union(marks.subtracting(live))
    }

    /// A domain is a bundle ID or, for a file elsewhere, its path without `.plist`.
    nonisolated static func namesInFile(of domain: String) -> Set<String> {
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
