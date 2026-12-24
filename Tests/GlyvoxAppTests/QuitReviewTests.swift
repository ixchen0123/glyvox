@testable import GlyvoxCore
import XCTest

/// The quit decision, its localized copy and what an approved quit waits for. No alert or device is needed.
final class QuitReviewTests: XCTestCase {
    func testUnsavedTextAloneGetsOneWaitPerQuitAndSuccessNeedsNoAlert() {
        let first = QuitReview(work: [.unsavedDictations], wait: .initial)
        XCTAssertTrue(first.shouldWait)
        XCTAssertFalse(first.shouldConfirm)

        let saved = QuitReview(work: [], wait: .finished)
        XCTAssertFalse(saved.shouldWait)
        XCTAssertFalse(saved.shouldConfirm)

        let failed = QuitReview(work: [.unsavedDictations], wait: .finished)
        XCTAssertFalse(failed.shouldWait)
        XCTAssertTrue(failed.shouldConfirm)
        XCTAssertTrue(failed.warnsAboutDictations)
        XCTAssertEqual(failed.quitTitle, String(localized: "Discard Unsaved Text and Quit"))
        XCTAssertTrue(QuitReview(work: failed.work, wait: .initial).shouldWait)
    }

    func testRecordingCannotHideFailedDraftSaveOrTimeout() {
        let recording = QuitReview(work: [.meeting], wait: .finished)
        XCTAssertTrue(recording.shouldConfirm)
        XCTAssertFalse(recording.warnsAboutDictations)
        XCTAssertEqual(recording.quitTitle, String(localized: "Save Recording and Quit"))

        for review in [
            QuitReview(work: [.meeting, .unsavedDictations], wait: .finished),
            QuitReview(work: [.meeting, .delivery], wait: .timedOut),
            QuitReview(work: [.meeting], wait: .timedOut)
        ] {
            XCTAssertFalse(review.shouldWait)
            XCTAssertTrue(review.shouldConfirm)
            XCTAssertTrue(review.warnsAboutDictations)
            XCTAssertTrue(review.message.contains(recording.message))
            XCTAssertTrue(review.message.contains(String(localized: "If you quit now, unsaved dictations will be lost. Keep Glyvox open to retry saving them in History.")))
            XCTAssertEqual(review.quitTitle, String(localized: "Save Recording, Discard Text and Quit"))
        }
    }

    func testNewWorkOnResumeOrDuringConfirmationIsNotSilentlyDiscarded() {
        let recording = QuitReview(work: [.meeting, .other], wait: .initial)
        for work in [QuitReview.Work.review, .delivery, .unsavedDictations] {
            XCTAssertTrue(QuitReview(work: [work], wait: .initial).shouldWait)
            let resumed = QuitReview(work: [work], wait: .finished)
            XCTAssertFalse(resumed.shouldWait)
            XCTAssertTrue(resumed.shouldConfirm)
            XCTAssertTrue(resumed.warnsAboutDictations)
            XCTAssertFalse(recording.covers([.meeting, .other, work]))
        }
        XCTAssertTrue(recording.covers([.meeting]))
        XCTAssertTrue(recording.covers([]))
        XCTAssertFalse(recording.covers([.other, .activePipeline]))
        XCTAssertTrue(QuitReview(work: [.activePipeline], wait: .finished).shouldConfirm)
    }

    /// Text that is still on its way to History when quitting is approved arrives there (AD-327).
    @MainActor func testAnApprovedQuitWaitsForHistoryAndRefusesNewRecordings() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        app.pipeline.saveToHistory = { store, record, samples in
            try await Task.sleep(for: .milliseconds(200))
            return try store.save(record, samples: samples)
        }
        app.pipeline.unsavedHistory.append(.init(DictationRecord(
            mode: "Clean", family: "other", rawTranscript: "kept", refinedText: "kept", finalText: "Kept.", asrEngine: "fixture", audioSeconds: 1, asrMs: 0, llmMs: 0, inserted: false), samples: nil))
        app.beginShutdown()
        await app.finishShutdown()
        XCTAssertEqual(try app.pipeline.history?.recent(limit: 5).map(\.finalText), ["Kept."])

        app.pipeline.startRecording()
        XCTAssertTrue(app.pipeline.lastIssue?.hasPrefix("Glyvox is quitting.") == true)
    }

    func testUnrelatedWorkKeepsTheOrdinaryConfirmation() {
        let other = QuitReview(work: [.other], wait: .initial)
        XCTAssertFalse(other.shouldWait)
        XCTAssertTrue(other.shouldConfirm)
        XCTAssertFalse(other.warnsAboutDictations)
        XCTAssertEqual(other.quitTitle, String(localized: "Quit and Discard"))
        XCTAssertFalse(QuitReview(work: [], wait: .initial).shouldConfirm)
    }
}
