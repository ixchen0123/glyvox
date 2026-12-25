import GlyvoxCore
import XCTest
@testable import Glyvox

/// A failure on iPhone says what happened first and names only this app's own pages (AD-312).
final class PhoneFailureTests: XCTestCase {
    func testCoreSentencesNameThisAppsPages() {
        XCTAssertEqual(RecordingPrerequisites.missingSpeechModel, "Choose a speech model in Glyvox Settings → Speech model.")
        XCTAssertEqual(RecordingPrerequisites.missingRefinementModel,
                       "Choose a refinement model in Glyvox Settings → Refinement, or turn refinement Off.")
        XCTAssertEqual(FailureText.reason(TranscriberError.missingAPIKey("Soniox")),
                       "Add your Soniox API key in Glyvox Settings → Speech model.")
        XCTAssertEqual(FailureText.reason(RefinerError.http(status: 401, body: "")),
                       "The refinement provider rejected your API key. Check it in Glyvox Settings → Refinement. (HTTP 401)")
        XCTAssertEqual(FailureText.reason(Keychain.AccessError.authorizationRequired),
                       "Your saved API key can’t be read right now. Unlock your iPhone, then try again.")
    }

    @MainActor func testAKeyFieldNamesTheIPhoneToo() {
        XCTAssertEqual(CredentialEditor.accessMessage, "Your saved API key can’t be read right now. Unlock your iPhone, then try again.")
    }

    func testWhatHappenedComesBeforeItsReason() {
        XCTAssertEqual(PhoneFailure.recordingStart(RecordingPrerequisiteError(RecordingPrerequisites.missingSpeechModel)),
                       "Recording didn’t start. Choose a speech model in Glyvox Settings → Speech model.")
        XCTAssertEqual(PhoneFailure.recordingStart(MeetingError.diskSpaceToStart(500_000_000)),
                       "Recording didn’t start. Your iPhone is almost out of storage. Free up space until 500 MB is available, then try again.")
        // Nothing was recorded, so nothing is there to recover (AD-352). The Mac's sentences for these say how.
        XCTAssertEqual(PhoneFailure.recordingStart(MeetingError.storage),
                       "Recording didn’t start. The audio could not be written. Check that your iPhone has free storage, then try again.")
        XCTAssertEqual(PhoneFailure.recordingStart(MeetingError.diskSpace),
                       "Recording didn’t start. Your iPhone is almost out of storage. Free up space, then try again.")
        XCTAssertEqual(PhoneFailure.recordingStart(MeetingError.invalidClock),
                       "Recording didn’t start. The microphone sent audio Glyvox couldn’t use. Record again.")
        // A full iPhone ends the recording and keeps it from being saved; once is enough.
        let kept = "The recording isn’t saved yet. Glyvox still has it and will try again the next time you open the app."
        let full = kept + " Your iPhone is almost out of storage. Free up space, then try again."
        XCTAssertEqual(PhoneFailure.recordingSave(MeetingError.diskSpace), full)
        XCTAssertEqual(PhoneFailure.recordingSave(MeetingError.diskSpace, stoppedBy: MeetingError.diskSpace), full)
        XCTAssertEqual(PhoneFailure.recordingSave(MeetingError.diskSpace, stoppedBy: AudioRecorderError.inputChanged),
                       "Recording stopped because a call, Siri or another app took the microphone. " + full)
        // The system's own words close the message.
        let system = CocoaError(.fileReadNoSuchFile)
        XCTAssertEqual(PhoneFailure.fileImport(system),
                       "The file could not be imported. The original is unchanged, so you can import it again. (\(system.localizedDescription))")
        XCTAssertEqual(PhoneFailure.recordingStopped(system, then: PhoneFailure.recordingKept),
                       "Recording stopped because the audio could not be written. What you recorded until then is saved. (\(system.localizedDescription))")
    }

    /// AD-262: a recording that waits for a retry is only in memory. Every page that asks to close
    /// Glyvox looks for one when it is shown, not when the failure happened at launch.
    @MainActor func testNothingAsksToCloseGlyvoxWhileARecordingWaits() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Waiting-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        // Folders in place of the files, so none of them opens.
        for name in ["history.sqlite", "profiles.json", "dictionary.json"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        let container = MobileContainer(defaults: defaults, directory: folder)
        XCTAssertNil(container.history)
        XCTAssertTrue(container.profiles.unreadableOriginal)
        XCTAssertTrue(container.dictionary.unreadableOriginal)
        // These two offer Reload instead (AD-370).
        for again in [false, true] {
            for text in [PhoneFailure.profilesUnreadable(again: again), PhoneFailure.vocabularyUnreadable(again: again)] {
                XCTAssertFalse(text.contains("Close Glyvox") || text.contains("reopen"), text)
                XCTAssertEqual(text.hasPrefix("The file still can’t be read. "), again, text)
            }
        }
        func shown() throws -> [String] {
            [try XCTUnwrap(container.historyError), try XCTUnwrap(container.transcribe.issue)]
        }
        let usual = try shown()
        XCTAssertTrue(usual[0].hasPrefix("History could not be opened, so new dictations aren’t saved. Close Glyvox and open it again. ("), usual[0])
        XCTAssertEqual(usual[1], "Files and recordings can’t be transcribed because History could not be opened. Close Glyvox and open it again.")
        for text in usual { XCTAssertTrue(text.contains(". Close Glyvox and open it again."), text) }

        container.dictation.showPreviewKept(seconds: 83, reason: "Offline")
        for text in try shown() {
            XCTAssertTrue(text.contains(". Retry or discard the recording waiting on Home first. Then close Glyvox and open it again."), text)
            XCTAssertFalse(text.contains(". Close Glyvox"), text)
        }
        container.dictation.discardKept()
        XCTAssertEqual(try shown(), usual)
    }

    /// AD-370: a file that can be read again needs no new launch, and replaces no choice unasked.
    @MainActor func testProfilesAndVocabularyAreReadAgainWithoutClosingGlyvox() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Reload-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let files = ["profiles.json", "dictionary.json"].map(folder.appendingPathComponent)
        // What an earlier launch saved, out of reach behind folders with the same names.
        let earlier = folder.appendingPathComponent("earlier")
        ProfileStore(directory: earlier).setActive(RefinementProfile.conciseID)
        DictionaryStore(directory: earlier).add(spelling: "Glyvox")
        for file in files { try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        let container = MobileContainer(defaults: defaults, directory: folder)
        let profiles = container.profiles, dictionary = container.dictionary

        XCTAssertFalse(profiles.hasUnsavedChanges || dictionary.hasUnsavedChanges, "opening Glyvox changes neither")
        XCTAssertEqual(profiles.reload(), .stillUnreadable)
        XCTAssertEqual(dictionary.reload(), .stillUnreadable)
        profiles.setActive(RefinementProfile.verbatimID)
        for file in files {
            try FileManager.default.removeItem(at: file)
            try FileManager.default.copyItem(at: earlier.appendingPathComponent(file.lastPathComponent), to: file)
        }

        XCTAssertEqual(profiles.reload(), .wouldReplaceChanges)
        XCTAssertEqual(profiles.activeProfileID, RefinementProfile.verbatimID)
        XCTAssertTrue(profiles.unreadableOriginal, "the notice stays after Cancel")
        XCTAssertEqual(profiles.reload(replacingChanges: true), .done)
        XCTAssertEqual(profiles.activeProfileID, RefinementProfile.conciseID)
        XCTAssertEqual(dictionary.reload(), .done, "nothing was changed here, so nothing is asked")
        XCTAssertEqual(dictionary.entries.map(\.term), ["Glyvox"])
        XCTAssertFalse(profiles.unreadableOriginal || dictionary.unreadableOriginal)

        // Changes are saved again from here on.
        dictionary.add(spelling: "GitHub")
        XCTAssertEqual(DictionaryStore(directory: folder).entries.count, 2)
        XCTAssertNil(dictionary.persistenceError)
    }

    /// AD-370: nobody can open the app's folder on iPhone, so no sentence sends them there.
    @MainActor func testAFileSetAsideIsExplainedInIPhoneWords() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-SetAside-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["profiles.json", "dictionary.json"] { try Data("damaged".utf8).write(to: folder.appendingPathComponent(name)) }
        let profiles = ProfileStore(directory: folder), dictionary = DictionaryStore(directory: folder)
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let profileCopy = try XCTUnwrap(kept.first { $0.hasPrefix("profiles.unreadable-") })
        let dictionaryCopy = try XCTUnwrap(kept.first { $0.hasPrefix("dictionary.unreadable-") })
        XCTAssertEqual(profiles.setAsideNotice,
                       "Your profiles could not be read. Glyvox kept the file as \(profileCopy) and started again with the default profiles.")
        XCTAssertEqual(dictionary.setAsideNotice,
                       "Your vocabulary could not be read. Glyvox kept the file as \(dictionaryCopy) and started an empty vocabulary.")
        XCTAssertEqual(profiles.profiles.map(\.id), RefinementProfile.defaults.map(\.id))
        XCTAssertEqual(dictionary.entries, [])
        XCTAssertFalse(profiles.unreadableOriginal || dictionary.unreadableOriginal, "changes are saved again")
    }

    func testModelListNamesTheFieldsBesideIt() {
        let config = LLMConfig(kind: .openAI)
        XCTAssertEqual(PhoneFailure.modelList(RefinerError.http(status: 403, body: ""), from: config),
                       "The provider rejected this API key. Check it, then load the models again.")
        XCTAssertEqual(PhoneFailure.modelList(RefinerError.http(status: 404, body: ""), from: config),
                       "The provider couldn’t list its models (HTTP 404). You can type a model name instead.")
        XCTAssertTrue(PhoneFailure.modelList(URLError(.timedOut), from: config).hasPrefix("The models could not be loaded. You can type a model name instead. The connection timed out."))
    }
}
