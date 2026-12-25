import Security
import Synchronization
import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// AD-367: a dictation that ends after the iPhone was locked still reads its key, and moving the keys
/// saved before never loses one. Every Security call is a stand-in; the simulator's Keychain is not used.
@MainActor
final class KeyProtectionTests: XCTestCase {
    nonisolated private static let usual = kSecAttrAccessibleWhenUnlocked as String
    nonisolated private static let wanted = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    /// Two keys as an earlier version saved them.
    private final class Items {
        var saved: [String: (value: String, access: String)] = ["llm.openai": ("one", usual), "asr.soniox": ("two", usual)]
        var refused: Set<String> = []
        var listing = errSecSuccess
        var updates = 0

        var store: CredentialStore {
            CredentialStore(copy: { [self] query in
                XCTAssertNil(query[kSecReturnData as String], "No value is read")
                XCTAssertEqual(query[kSecAttrService as String] as? String, Keychain.service)
                guard listing == errSecSuccess else { return (listing, nil) }
                guard !saved.isEmpty else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, saved.keys.sorted().map { [kSecAttrAccount as String: $0, kSecAttrAccessible as String: saved[$0]!.access] })
            }, add: { [self] attributes in
                let account = attributes[kSecAttrAccount as String] as! String
                guard saved[account] == nil else { return errSecDuplicateItem }
                saved[account] = (String(decoding: attributes[kSecValueData as String] as! Data, as: UTF8.self), attributes[kSecAttrAccessible as String] as! String)
                return errSecSuccess
            }, update: { [self] query, values in
                updates += 1
                let account = query[kSecAttrAccount as String] as! String
                guard let item = saved[account] else { return errSecItemNotFound }
                guard !refused.contains(account) else { return errSecInteractionNotAllowed }
                saved[account] = ((values[kSecValueData as String] as? Data).map { String(decoding: $0, as: UTF8.self) } ?? item.value,
                                  values[kSecAttrAccessible as String] as? String ?? item.access)
                return errSecSuccess
            }, remove: { _ in XCTFail("Moving never deletes"); return errSecSuccess })
        }
    }

    func testNewAndReplacedKeysAreReadableWhileLocked() {
        XCTAssertEqual(CredentialStore.platformAccessibility, Self.wanted)
        let items = Items()
        XCTAssertTrue(items.store.set("new", for: "llm.gemini"))
        XCTAssertTrue(items.store.set("replaced", for: "llm.openai"))
        XCTAssertEqual(items.saved["llm.gemini"]?.access, Self.wanted)
        XCTAssertEqual(items.saved["llm.openai"]?.value, "replaced")
        XCTAssertEqual(items.saved["llm.openai"]?.access, Self.wanted)
    }

    func testMovingStopsPartWayWithoutLosingAKeyAndGoesOnNextTime() {
        let items = Items()
        items.refused = ["asr.soniox"]
        XCTAssertFalse(items.store.adoptAccessibility())
        XCTAssertEqual(items.saved["llm.openai"]?.access, Self.wanted, "One refusal does not stop the others")
        XCTAssertEqual(items.saved["asr.soniox"]?.access, Self.usual)
        XCTAssertEqual(items.saved.mapValues(\.value), ["llm.openai": "one", "asr.soniox": "two"])

        items.refused = []
        items.updates = 0
        XCTAssertTrue(items.store.adoptAccessibility())
        XCTAssertEqual(items.updates, 1, "Only what is left")
        XCTAssertEqual(Set(items.saved.values.map(\.access)), [Self.wanted])
        XCTAssertEqual(items.saved.mapValues(\.value), ["llm.openai": "one", "asr.soniox": "two"])
    }

    func testAListThatCannotBeReadIsNotTakenForNoKeys() {
        let items = Items()
        items.listing = errSecInteractionNotAllowed
        XCTAssertFalse(items.store.adoptAccessibility())
        XCTAssertEqual(items.updates, 0)
        items.listing = errSecSuccess
        items.saved = [:]
        XCTAssertTrue(items.store.adoptAccessibility(), "Nothing saved, nothing to move")
    }

    func testItRunsAgainUntilNoKeyIsLeft() async {
        let answers = Mutex([false, true]), asked = Mutex(0)
        let protection = KeyProtection(move: {
            asked.withLock { $0 += 1 }
            return answers.withLock { $0.removeFirst() }
        })
        await protection.run()?.value
        await protection.run()?.value
        XCTAssertNil(protection.run())
        XCTAssertEqual(asked.withLock { $0 }, 2)
    }
}
