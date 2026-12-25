import XCTest
@testable import GlyvoxCore

/// AD-351: the reason a transcript stopped belongs to the transcript, not to the app that ran it.
final class TranscriptNoticeTests: XCTestCase {
    func testTheReasonIsSavedWithTheTranscript() throws {
        var document = TranscriptDocument(recordingID: "recording", title: "Talk", configuration: .init())
        XCTAssertNil(document.notice)
        for stage in [TranscriptDocument.Stage.failed, .paused] {
            document.stage = stage
            document.issue = "The speech model isn’t downloaded yet."
            // History stores a transcript in this form, and the next launch reads it.
            let reopened = try JSONDecoder().decode(TranscriptDocument.self, from: JSONEncoder().encode(document))
            XCTAssertEqual(reopened.notice, document.issue)
        }
    }

    func testAnAppThatWasClosedLeavesItPaused() {
        var document = TranscriptDocument(recordingID: "recording", title: "Talk", configuration: .init())
        for stage in [TranscriptDocument.Stage.transcribing, .identifyingSpeakers] {
            document.stage = stage
            XCTAssertEqual(document.notice, "Paused. Resume to continue from the last saved stage.")
        }
    }

    func testAFinishedTranscriptSaysThatItMissesSomething() {
        var document = TranscriptDocument(recordingID: "recording", title: "Talk", configuration: .init())
        document.stage = .completed
        XCTAssertNil(document.notice)
        document.gaps = [.init(start: 192, end: 196)]
        XCTAssertNotNil(document.notice)
        XCTAssertEqual(document.notice, document.gapNotice)
        XCTAssertEqual(document.passages, [.gap(.init(start: 192, end: 196))], "Without a word, the page still shows where")
    }
}
