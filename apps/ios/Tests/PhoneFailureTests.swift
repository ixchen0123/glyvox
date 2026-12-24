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

    func testModelListNamesTheFieldsBesideIt() {
        XCTAssertEqual(PhoneFailure.modelList(RefinerError.http(status: 403, body: "")),
                       "The provider rejected this API key. Check it, then load the models again.")
        XCTAssertEqual(PhoneFailure.modelList(RefinerError.http(status: 404, body: "")),
                       "The provider couldn’t list its models (HTTP 404). You can type a model name instead.")
        XCTAssertTrue(PhoneFailure.modelList(URLError(.timedOut)).hasPrefix("The models could not be loaded. You can type a model name instead. The connection timed out."))
    }
}
