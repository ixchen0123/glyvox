import XCTest
@testable import GlyvoxCore

/// AD-306: a failure says what happened and what to do first, and its technical text last.
final class FailureTextTests: XCTestCase {
    func testProviderFailuresPutTheirTechnicalTextLast() {
        for status in [400, 401, 403, 404, 408, 413, 500, 503] {
            let body = #"{"error":"provider words"}"#
            for message in [TranscriberError.http(status: status, body: body).localizedDescription,
                            RefinerError.http(status: status, body: body).localizedDescription] {
                XCTAssertTrue(message.hasSuffix(" (HTTP \(status): provider words)"), message)
                XCTAssertTrue(message.contains("Models"), "Nothing to do next: \(message)")
                XCTAssertFalse(message.hasPrefix("HTTP"), message)
            }
            // A page of markup is no explanation, so only the status stays.
            XCTAssertTrue(TranscriberError.http(status: status, body: "<html></html>").localizedDescription.hasSuffix(" (HTTP \(status))"))
        }
        // The same limit reads the same for speech and refinement.
        for status in [402, 429] {
            XCTAssertTrue(RefinerError.http(status: status, body: "").localizedDescription
                .hasPrefix(TranscriberError.http(status: status, body: "").localizedDescription), "\(status)")
        }
        XCTAssertEqual(TranscriberError.jobFailed("Soniox", nil).localizedDescription,
                       "Soniox: The speech provider couldn’t process the recording. Try again or choose another model in Models.")
        XCTAssertEqual(SpeechConnectionError.server(503).localizedDescription, "The provider isn’t available right now. Try again later. (HTTP 503)")
    }

    func testSystemErrorsBecomeSentences() {
        XCTAssertEqual(FailureText.reason(URLError(.notConnectedToInternet)), SpeechConnectionError.network.localizedDescription)
        XCTAssertEqual(FailureText.reason(URLError(.timedOut)), SpeechConnectionError.timedOut.localizedDescription)
        XCTAssertTrue(FailureText.reason(URLError(.cannotConnectToHost)).hasPrefix("Can’t reach the server."))
        struct Reply: Decodable { let text: String }
        XCTAssertThrowsError(try JSONDecoder().decode(Reply.self, from: Data("{}".utf8))) {
            XCTAssertEqual(FailureText.reason($0), SpeechConnectionError.invalidResponse.localizedDescription)
        }
        // Foundation only says that the operation couldn’t be completed.
        XCTAssertEqual(FailureText.reason(NSError(domain: "com.example.engine", code: 7)), "Something went wrong. Try again. (com.example.engine 7)")
        // Glyvox's own sentences, and those of the file system, already explain themselves.
        XCTAssertEqual(FailureText.reason(TranscriberError.timedOut), TranscriberError.timedOut.localizedDescription)
        XCTAssertEqual(FailureText.speech(TranscriberError.timedOutAfterUpload, isLocal: false),
                       "Transcription took too long. The provider may already have charged for it, and trying again uploads the audio again.")
        let full = CocoaError(.fileWriteOutOfSpace)
        XCTAssertEqual(FailureText.reason(full), full.localizedDescription)
    }

    func testLocalModelFailuresOfferAnotherModel() {
        struct EngineError: LocalizedError { var errorDescription: String? { "tensor shape mismatch" } }
        let lead = "The model couldn’t run. Try again or choose another model in Models."
        XCTAssertEqual(FailureText.speech(NSError(domain: "com.apple.CoreML", code: 0), isLocal: true), lead + " (com.apple.CoreML 0)")
        XCTAssertEqual(FailureText.speech(NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "Metal ran out"]), isLocal: true), lead + " (Metal ran out)")
        XCTAssertEqual(FailureText.speech(TranscriberError.timedOut, isLocal: true), TranscriberError.timedOut.localizedDescription)
        XCTAssertEqual(FailureText.speech(EngineError(), isLocal: false), "tensor shape mismatch")
    }

    /// AD-308: a recording that macOS ends says so first; the technical text comes last.
    func testSystemErrorsKeepTheirTextAfterTheSentence() {
        let lead = "Recording stopped because macOS ended the audio capture."
        let stream = NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3805, userInfo: [NSLocalizedDescriptionKey: "Connection interrupted"])
        XCTAssertEqual(FailureText.system(stream, as: lead), lead + " (Connection interrupted)")
        XCTAssertEqual(FailureText.system(NSError(domain: "x", code: 7), as: lead), lead + " (x 7)")
        XCTAssertEqual(FailureText.system(MeetingError.diskSpace, as: lead), MeetingError.diskSpace.localizedDescription)
    }

    /// AD-310: the same error reads differently before, during and after a recording.
    func testRecordingFailuresSayWhatHappenedToTheAudio() {
        let system = NSError(domain: "com.example.audio", code: 7, userInfo: [NSLocalizedDescriptionKey: "Device lost"])
        let stream = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"
        XCTAssertEqual(MeetingError.notStarted(system), "Recording couldn’t start. Try again. (Device lost)")
        XCTAssertEqual(MeetingError.notStarted(NSError(domain: stream, code: -3801)), MeetingError.permission.localizedDescription)
        XCTAssertEqual(MeetingError.notStarted(MeetingError.sourceGone), MeetingError.sourceGone.localizedDescription)
        // Nothing was recorded, so there is no audio to recover (AD-358).
        for error in [MeetingError.storage, .invalidClock, .diskSpace] {
            XCTAssertEqual(MeetingError.notStarted(error), "Recording couldn’t start. Try again.", "\(error)")
        }
        let space = MeetingError.notStarted(MeetingError.diskSpaceToStart(2_000_000_000))
        XCTAssertEqual(space, "Recording didn’t start because disk space is low. Free up space until 2 GB is available, then try again.")

        XCTAssertEqual(MeetingError.ended(system), "Recording stopped because macOS ended the audio capture. What was recorded is saved in Transcribe. (Device lost)")
        XCTAssertEqual(MeetingError.ended(NSError(domain: stream, code: -3817)), "Recording was stopped from the macOS menu bar.")

        XCTAssertEqual(MeetingError.notProcessed(MediaError.tooLong), "Recording stopped at the two-hour limit.")
        XCTAssertEqual(MeetingError.notProcessed(CocoaError(.fileWriteOutOfSpace)), MeetingError.diskSpace.localizedDescription)
        // The words for a chosen file would name one the person never picked.
        XCTAssertEqual(MeetingError.notProcessed(MediaError.invalidAudio), "Recording stopped because the audio couldn’t be processed. What was recorded is saved in Transcribe.")
        XCTAssertEqual(MeetingError.notSaved(MediaError.invalidAudio), MeetingError.storage.localizedDescription)
        XCTAssertEqual(MeetingError.notSaved(system), MeetingError.storage.localizedDescription + " (Device lost)")
        XCTAssertEqual(MeetingError.notSaved(MeetingError.noAudio), MeetingError.noAudio.localizedDescription)

        let list = "The app list could not be loaded. Allow Screen & System Audio Recording in System Settings, then click Refresh."
        XCTAssertEqual(MeetingError.notListed(NSError(domain: stream, code: -3801)), list)
        XCTAssertEqual(MeetingError.notListed(system), list + " (Device lost)")
    }

    func testAReasonFollowsWhatFailed() {
        let what = "Recording could not be deleted."
        XCTAssertEqual(FailureText.because(what, MediaError.busy), what + " " + MediaError.busy.localizedDescription)
        XCTAssertEqual(FailureText.because(what, NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "disk I/O error"])), what + " (disk I/O error)")
        XCTAssertEqual(FailureText.because(what, NSError(domain: "x", code: 1)), what + " (x 1)")
    }

    /// Each reason ends in the words that say where the raw text is.
    func testEveryRefinementFailureNamesItsReason() {
        XCTAssertEqual(RefinementFailure.timeout.reason, "Refinement took too long")
        XCTAssertEqual(RefinementFailure.key.reason, "Check your refinement key or sign-in in Models")
        for failure in RefinementFailure.allCases { XCTAssertFalse(failure.reason.hasSuffix("."), failure.reason) }
    }

    func testPreviewIssuesNeverLeaveTheRecordingInDoubt() {
        XCTAssertEqual(PreviewIssue.stopped(PreviewIssue.audio), PreviewIssue.audio.message)
        XCTAssertTrue(PreviewIssue.stopped(URLError(.timedOut)).hasPrefix("Live preview stopped. Your recording is unaffected. "))
    }

    /// Chinese and Japanese full stops carry their own space.
    func testSentencesJoinTheWayEachLanguageWritesThem() {
        XCTAssertEqual(FailureText.sentences("Transcription failed.", "Audio is kept."), "Transcription failed. Audio is kept.")
        XCTAssertEqual(FailureText.sentences("轉錄失敗。", "音訊會保留。", "HTTP 503"), "轉錄失敗。音訊會保留。HTTP 503")
        XCTAssertEqual(FailureText.sentences("", "Only one.", ""), "Only one.")
    }
}
