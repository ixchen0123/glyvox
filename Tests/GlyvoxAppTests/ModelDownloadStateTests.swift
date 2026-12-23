import GlyvoxCore
import XCTest

/// What the interface says about a model download, and what setup allows after it failed.
@MainActor
final class ModelDownloadStateTests: XCTestCase {
    private typealias Failure = ModelDownloader.DownloadError
    private typealias Progress = ModelDownloader.Progress

    func testTimeLeftIsRoundedUpAndGivesWayToReconnecting() {
        func note(_ seconds: Double?) -> String? { DownloadText.note(isStalled: false, secondsRemaining: seconds) }
        XCTAssertNil(note(nil))
        XCTAssertNil(note(.infinity))
        XCTAssertEqual(note(0), "Less than a minute left")
        XCTAssertEqual(note(59.9), "Less than a minute left")
        XCTAssertEqual(note(60), "About 2 min left")
        XCTAssertEqual(note(170), "About 3 min left")
        XCTAssertEqual(note(90 * 60), "About 90 min left")
        XCTAssertEqual(note(90 * 60 + 1), "About 2 hr left")
        XCTAssertEqual(DownloadText.note(isStalled: true, secondsRemaining: 170), "Reconnecting…")
    }

    func testAStageWithoutAPercentageNamesItselfAndNoFileNameIsShown() {
        func line(_ progress: Progress) -> String { DownloadText.line(progress, isStalled: false, secondsRemaining: nil) }
        XCTAssertEqual(line(Progress(fraction: 0.42, currentFile: "weights.bin")), "42.0%")
        XCTAssertEqual(line(Progress(fraction: nil, currentFile: "Unpacking…")), "Unpacking…")
        XCTAssertEqual(line(Progress(fraction: 0, currentFile: "Connecting…")), "Connecting…")
        XCTAssertFalse(line(Progress(fraction: nil, currentFile: "weights.bin", receivedBytes: 12_345_678)).contains("weights.bin"))
    }

    func testAStoppedDownloadIsPausedAndAFailureKeepsItsReason() {
        let store = ModelDownloadStore(), config = ASRConfig(kind: .parakeet)
        func state(saved: Double?) -> ModelDownloadState? { ModelDownloadState(store.jobs[config.engineID], saved: saved) }
        XCTAssertNil(state(saved: nil))
        // After a relaunch there is no job, only the bytes on disk.
        XCTAssertEqual(state(saved: 0.42)?.text, "Paused at 42.0%")
        store.setPreviewProgress(Progress(fraction: 0.5, currentFile: "weights.bin"), for: config)
        XCTAssertEqual(state(saved: 0.42)?.isActive, true)
        store.setPreviewFailure(CancellationError(), for: config)
        XCTAssertEqual(state(saved: 0.5), .paused(0.5))
        XCTAssertNil(state(saved: nil), "Nothing arrived, so there is nothing to continue")
        store.setPreviewFailure(Failure.checksumMismatch, for: config)
        XCTAssertEqual(state(saved: 0.5), .failed(Failure.checksumMismatch.localizedDescription, canRetry: false))
    }

    /// The main button must not repeat a download that cannot succeed.
    func testARefusedModelWaitsForAnotherChoice() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        // Neither model needs a chosen language.
        container.settings.asr = ASRConfig(kind: .senseVoice, language: "")
        let speech = OnboardingSpeechChoice(isInstalled: { _ in false })
        speech.configure(container)
        let usable = ModelCatalogue.entries.filter { entry in
            guard entry.isDownloadable, !entry.retired else { return false }
            speech.localChoice = entry.id
            return speech.languageIssue == nil
        }
        let refused = try XCTUnwrap(usable.first), other = try XCTUnwrap(usable.dropFirst().first)
        speech.localChoice = refused.id
        XCTAssertTrue(speech.canContinue)
        container.downloads.setPreviewFailure(Failure.busy, for: speech.localConfig)
        XCTAssertFalse(speech.downloadRefused)
        XCTAssertTrue(speech.canContinue, "The main button is the retry")
        container.downloads.setPreviewFailure(Failure.checksumMismatch, for: speech.localConfig)
        XCTAssertTrue(speech.downloadRefused)
        XCTAssertFalse(speech.canContinue)
        speech.localChoice = other.id
        XCTAssertFalse(speech.downloadRefused)
        XCTAssertTrue(speech.canContinue)
    }
}
