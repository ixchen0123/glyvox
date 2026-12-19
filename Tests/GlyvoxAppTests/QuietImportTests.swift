import GlyvoxCore
import XCTest

final class QuietImportTests: XCTestCase {
    private func completedImport() throws -> TranscriptDocument {
        var document = TranscriptDocument(recordingID: "fixture", title: "Quiet", configuration: .init(identifySpeakers: false))
        let selection = """
        {"profileID":"00000000-0000-0000-0000-000000000001","engineID":"test","model":"test",
         "language":"ja","chineseScript":"auto","uploadsAudio":false}
        """
        document.configuration.dictation = try JSONDecoder().decode(MediaDictationSelection.self, from: Data(selection.utf8))
        document.stage = .completed
        document.transcriptionComplete = true
        return document
    }

    func testRetryRequiresLinkedAvailableRecording() throws {
        var document = try completedImport()
        XCTAssertTrue(document.noSpeechMessage(audioAvailable: true).contains(MediaProcessingCopy.timed))
        XCTAssertEqual(document.noSpeechMessage(audioAvailable: false), String(localized: "No speech detected."))
        document.recordingID = nil
        XCTAssertEqual(document.noSpeechMessage(audioAvailable: true), String(localized: "No speech detected."))
    }

    func testIncompleteAndTimedImportsKeepExistingCopy() throws {
        var document = try completedImport()
        document.stage = .paused
        XCTAssertEqual(document.noSpeechMessage(audioAvailable: true), String(localized: "No speech detected."))
        document.stage = .completed
        document.transcriptionComplete = false
        XCTAssertEqual(document.noSpeechMessage(audioAvailable: true), String(localized: "No speech detected."))
        document.transcriptionComplete = true
        document.configuration.dictation = nil
        XCTAssertEqual(document.noSpeechMessage(audioAvailable: true, fallback: "No speech was detected."),
                       String(localized: "No speech was detected."))
    }

    func testClearedPassageDoesNotSuggestRetry() throws {
        var document = try completedImport()
        document.turns = TranscriptTurn.group([TranscriptWord(start: 0, end: 1, text: "Hello")])
        document.turns[0].editedText = ""
        XCTAssertTrue(document.text.isEmpty)
        XCTAssertEqual(document.noSpeechMessage(audioAvailable: true), String(localized: "No speech detected."))
    }
}
