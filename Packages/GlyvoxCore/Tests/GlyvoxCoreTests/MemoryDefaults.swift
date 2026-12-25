import Foundation
import Synchronization
import XCTest

// GlyvoxAppTests and the iPhone app's tests compile this file too.

/// Settings that never reach macOS. Every typed method of `UserDefaults`, such as `bool(forKey:)`,
/// goes through `object`, `set` and `removeObject`, so its conversions stay macOS's own. What a suite does not
/// have comes from launch arguments, registered values and global settings, as in any other.
/// Nothing in Glyvox observes settings, so no change is announced.
class MemoryDefaults: UserDefaults {
    /// Each value as a property list, which is what a file would give back: a copy, never the object itself.
    private final class Values: Sendable { let saved = Mutex<[String: Data]>([:]) }
    private static let suites = Mutex<[String: Values]>([:])
    private let values: Values

    /// `unwritten` is the path of a settings file that no one ever writes, for the values a suite does not have.
    init(_ suite: String, unwritten: String) {
        values = Self.suites.withLock { suites in
            let values = suites[suite] ?? Values()
            suites[suite] = values
            return values
        }
        super.init(suiteName: unwritten)!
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
    private func needsDisk() { XCTFail("Settings in memory have no domain: open a file instead") }
}
