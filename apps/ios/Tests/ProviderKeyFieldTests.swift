import Synchronization
import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// AD-351: a key typed for one provider was saved for the next one chosen, and a key that could not
/// be saved disappeared without a word. The Keychain here is made up; no real one is read.
@MainActor
final class ProviderKeyFieldTests: XCTestCase {
    private final class FakeKeychain: Sendable {
        struct State { var keys: [String: String] = [:]; var writes: [String] = []; var refusesWrites = false; var isLocked = false }
        let state = Mutex(State())
        init(_ keys: [String: String] = [:]) { state.withLock { $0.keys = keys } }
        var keys: [String: String] { state.withLock { $0.keys } }
        var writes: [String] { state.withLock { $0.writes } }
        func set(_ edit: (inout sending State) -> Void) { state.withLock { edit(&$0) } }

        @MainActor func field() -> ProviderKeyField {
            ProviderKeyField(editor: CredentialEditor(read: { account, _ in
                try self.state.withLock {
                    if $0.isLocked { throw Keychain.AccessError.authorizationRequired }
                    return $0.keys[account]
                }
            }, write: { value, account in
                self.state.withLock {
                    $0.writes.append(account)
                    guard !$0.refusesWrites else { return false }
                    $0.keys[account] = value.isEmpty ? nil : value
                    return true
                }
            }))
        }
    }

    func testAKeyTypedForOneProviderNeverReachesAnother() async {
        let keychain = FakeKeychain(), field = keychain.field()
        await field.show("llm.first")
        field.edit()
        field.editor.value = "first-key"
        await field.show("llm.second")
        XCTAssertFalse(field.isEditing)
        XCTAssertEqual(field.editor.value, "")
        await field.save()
        field.edit()
        XCTAssertFalse(field.canSave, "Nothing was typed for this one")
        await field.save()
        XCTAssertEqual(keychain.writes, [])
        field.editor.value = " second-key\n"
        await field.save()
        XCTAssertEqual(keychain.keys, ["llm.second": "second-key"])
        XCTAssertFalse(field.isEditing)
        XCTAssertEqual(field.status, .saved)
    }

    func testAKeyThatCannotBeSavedStaysInItsFieldWithTheReason() async {
        for saved in [nil, "old-key"] {
            let keychain = FakeKeychain(saved.map { ["llm.first": $0] } ?? [:]), field = keychain.field()
            keychain.set { $0.refusesWrites = true }
            await field.show("llm.first")
            field.edit()
            XCTAssertEqual(field.editor.value, "", "The saved key is never shown")
            field.editor.value = "new-key"
            await field.save()
            XCTAssertTrue(field.isEditing)
            XCTAssertEqual(field.editor.value, "new-key")
            XCTAssertNotNil(field.issue)
            await field.show("llm.first")
            XCTAssertEqual(field.editor.value, "new-key", "Coming back to the page keeps it")

            keychain.set { $0.refusesWrites = false }
            await field.save()
            XCTAssertFalse(field.isEditing)
            XCTAssertNil(field.issue)
            XCTAssertEqual(keychain.keys, ["llm.first": "new-key"])
        }
    }

    func testCancelLeavesTheSavedKey() async {
        let keychain = FakeKeychain(["llm.first": "old-key"]), field = keychain.field()
        keychain.set { $0.refusesWrites = true }
        await field.show("llm.first")
        field.edit()
        field.editor.value = "new-key"
        await field.save()
        await field.reload()
        XCTAssertFalse(field.isEditing)
        XCTAssertNil(field.issue, "The failed attempt is over")
        XCTAssertEqual(field.status, .saved)
        XCTAssertEqual(keychain.keys, ["llm.first": "old-key"])
    }

    func testAKeyThatCannotBeReadIsNotMissing() async {
        let keychain = FakeKeychain(["llm.first": "old-key"]), field = keychain.field()
        await field.show("llm.none")
        XCTAssertEqual(field.status, .missing)
        XCTAssertNil(field.issue)
        keychain.set { $0.isLocked = true }
        await field.show("llm.first")
        XCTAssertEqual(field.status, .unreadable)
        XCTAssertNotNil(field.issue)
        await field.remove()
        XCTAssertEqual(keychain.writes, [], "An unread key is never deleted")
        keychain.set { $0.isLocked = false }
        await field.reload()
        XCTAssertEqual(field.status, .saved)
        XCTAssertNil(field.issue)
    }

    func testRemovingSaysWhenItFailed() async {
        let keychain = FakeKeychain(["llm.first": "old-key", "llm.second": "other-key"]), field = keychain.field()
        keychain.set { $0.refusesWrites = true }
        await field.show("llm.first")
        await field.remove()
        XCTAssertEqual(field.status, .saved)
        XCTAssertEqual(field.issue, "The API key could not be removed. It is still saved on this iPhone.")
        keychain.set { $0.refusesWrites = false }
        await field.remove()
        XCTAssertEqual(field.status, .missing)
        XCTAssertNil(field.issue)
        XCTAssertEqual(keychain.keys, ["llm.second": "other-key"])
        XCTAssertEqual(keychain.writes, ["llm.first", "llm.first"])
    }

    /// A reason that belonged to an earlier attempt stood in the field while a new key was typed.
    func testANewAttemptStartsWithoutTheOldReason() async {
        let keychain = FakeKeychain(["llm.first": "old-key"]), field = keychain.field()
        keychain.set { $0.isLocked = true }
        await field.show("llm.first")
        XCTAssertNotNil(field.issue)
        field.edit()
        XCTAssertNil(field.issue, "That it could not be read says nothing about the new one")

        keychain.set { $0.isLocked = false; $0.refusesWrites = true }
        await field.reload()
        await field.remove()
        XCTAssertNotNil(field.issue)
        field.edit()
        XCTAssertNil(field.issue, "Nothing is being removed any more")

        field.editor.value = "new-key"
        await field.save()
        let refused = field.issue
        XCTAssertNotNil(refused)
        XCTAssertNotEqual(refused, "The API key could not be removed. It is still saved on this iPhone.")
        await field.show("llm.second")
        XCTAssertNil(field.issue, "Another provider's failure")
    }
}
