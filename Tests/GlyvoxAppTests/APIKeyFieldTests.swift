import GlyvoxCore
import Synchronization
import XCTest

/// What Return does in every API key field, and what setup says while a key is not saved (AD-442).
@MainActor
final class APIKeyFieldTests: XCTestCase {
    func testReturnSavesAKeyOnceAndNeverRemovesOne() async {
        let saved = Mutex<[String]>([])
        let editor = CredentialEditor(read: { _, _ in "original" }, write: { value, _ in
            saved.withLock { $0.append(value) }
            return true
        })
        await editor.load(account: "speech.example")
        XCTAssertFalse(editor.hasUnsavedKey, "Nothing was typed")
        await editor.saveOnReturn()

        // Clearing the field and pressing Save removes the key. Return must not.
        for blank in ["", "  \n"] {
            editor.value = blank
            XCTAssertFalse(editor.hasUnsavedKey)
            await editor.saveOnReturn()
        }
        XCTAssertEqual(saved.withLock { $0 }, [])
        XCTAssertEqual(editor.savedValue, "original")

        editor.value = " replacement "
        XCTAssertTrue(editor.hasUnsavedKey)
        await editor.saveOnReturn()
        XCTAssertFalse(editor.hasUnsavedKey)
        await editor.saveOnReturn()
        XCTAssertEqual(saved.withLock { $0 }, ["replacement"], "A second Return has nothing to save")
    }

    func testAFailedSaveOnReturnStaysUnsaved() async {
        let editor = CredentialEditor(read: { _, _ in nil }, write: { _, _ in false })
        await editor.load(account: "speech.example")
        editor.value = "new-key"
        await editor.saveOnReturn()
        XCTAssertTrue(editor.failed)
        XCTAssertTrue(editor.hasUnsavedKey)
        XCTAssertEqual(editor.savedValue, "")
    }

    /// Continue and Return share a key, so a typed key that is not saved keeps Continue off.
    func testSetupAsksToSaveTheKeyBeforeContinuing() {
        let speech = OnboardingSpeechChoice(isInstalled: { _ in true }, keyPresent: true)
        speech.useCloud = true
        XCTAssertFalse(speech.canContinue)
        XCTAssertFalse(speech.needsKeySaved, "The provider comes first")
        speech.cloudChoice = .groq
        XCTAssertFalse(speech.needsKeySaved, "The model comes next")
        speech.cloudModel = "whisper-large-v3-turbo"
        XCTAssertTrue(speech.canContinue)
        XCTAssertFalse(speech.needsKeySaved)

        speech.hasUnsavedKey = true
        XCTAssertFalse(speech.canContinue)
        XCTAssertTrue(speech.needsKeySaved)

        speech.useCloud = false
        XCTAssertTrue(speech.canContinue, "A local model needs no key")
        XCTAssertFalse(speech.needsKeySaved)
    }

    func testSetupSaysThatTheKeyIsMissingOnlyOnceItLooked() {
        let speech = OnboardingSpeechChoice(isInstalled: { _ in true })
        speech.useCloud = true
        speech.cloudChoice = .groq
        speech.cloudModel = "whisper-large-v3-turbo"
        XCTAssertFalse(speech.canContinue)
        XCTAssertFalse(speech.needsKeySaved, "Still looking")
        speech.noteKey(.missing)
        XCTAssertTrue(speech.needsKeySaved)
        // The field itself offers Allow Access.
        speech.noteKey(.unavailable)
        XCTAssertFalse(speech.needsKeySaved)
        XCTAssertFalse(speech.canContinue)
        speech.noteKey(.saved)
        XCTAssertFalse(speech.needsKeySaved)
        XCTAssertTrue(speech.canContinue)
    }
}
