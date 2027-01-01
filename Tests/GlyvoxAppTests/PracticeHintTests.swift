import Foundation
import GlyvoxCore
import XCTest

/// AD-369: Try It asked a new user to hold the shortcut while the model was still
/// downloading, when nothing could answer.
@MainActor
final class PracticeHintTests: XCTestCase {
    private typealias Progress = ModelDownloader.Progress

    func testTheShortcutIsOnlyAskedForWhenItCanAnswer() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let models = isolated.root.appendingPathComponent("models", isDirectory: true)
        let restore = TestScratch.useModels(in: models)
        defer { restore() }
        let container = isolated.container, downloads = container.downloads
        let config = ASRConfig(kind: .senseVoice, language: "en")
        container.settings.asr = config
        func downloading(_ fraction: Double?, phase: Progress.Phase = .downloading, isStalled: Bool = false, seconds: Double?) {
            var progress = Progress(fraction: fraction, currentFile: "weights.bin")
            progress.phase = phase
            downloads.setPreviewProgress(progress, isStalled: isStalled, secondsRemaining: seconds, for: config)
        }

        XCTAssertEqual(container.practiceHint, .blocked, "Not downloaded: the button below comes first")
        downloading(0.4, seconds: 170)
        XCTAssertEqual(container.practiceHint, .wait(.minutes(3)))
        downloading(0.9, seconds: 20)
        XCTAssertEqual(container.practiceHint, .wait(.underAMinute))
        downloading(0.01, seconds: 2 * 3600)
        XCTAssertEqual(container.practiceHint, .wait(.hours(2)))
        downloading(0.4, seconds: nil)
        XCTAssertEqual(container.practiceHint, .wait(nil), "No speed yet")
        downloading(0.4, isStalled: true, seconds: 170)
        XCTAssertEqual(container.practiceHint, .wait(nil), "Reconnecting")
        // Each stage without a measured time, even with one left over from the transfer.
        for phase in [Progress.Phase.preparing, .connecting, .restarting, .verifying, .unpacking] {
            downloading(nil, phase: phase, seconds: 170)
            XCTAssertEqual(container.practiceHint, .wait(nil), "\(phase)")
        }
        downloads.setPreviewFailure(ModelDownloader.DownloadError.busy, for: config)
        XCTAssertEqual(container.practiceHint, .blocked, "Failed")
        downloads.setPreviewFailure(CancellationError(), for: config)
        XCTAssertEqual(container.practiceHint, .blocked, "Stopped")

        // Arrived: loading it still takes a while.
        let folder = try XCTUnwrap(LocalModels.folder(for: config))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["tokens.txt", "model.int8.onnx"] {
            try Data("Never loaded".utf8).write(to: folder.appendingPathComponent(name))
        }
        XCTAssertTrue(LocalModels.isInstalled(config))
        for (state, hint) in [(EngineLoadState.loading, PracticeHint.wait(nil)), (.failed("No"), .blocked), (.ready, .speak), (.notLoaded, .speak)] {
            container.engineStatus.setPreviewState(config.engineID, state)
            XCTAssertEqual(container.practiceHint, hint, "\(state)")
        }

        // Another model chosen in setup is still on its way.
        let chosen = ASRConfig(kind: .parakeet, language: "en")
        container.settings.onboarding.present()
        container.settings.noteSpeechChoice(waitingInSetup: chosen)
        XCTAssertEqual(container.practiceHint, .blocked)
        downloads.setPreviewProgress(Progress(fraction: 0.5, currentFile: "weights.bin"), secondsRemaining: 100, for: chosen)
        XCTAssertEqual(container.practiceHint, .wait(.minutes(2)))
        // A language it does not support needs the person, download or not.
        container.settings.asr.language = "zh"
        XCTAssertNotNil(container.onboardingLanguageIssue)
        XCTAssertEqual(container.practiceHint, .blocked)
    }

    /// AD-442: the title asked people to read aloud while nothing could answer yet.
    func testTheTitleAsksToReadAloudOnlyWhenItCanAnswer() {
        XCTAssertEqual(PracticeHint.speak.title(delivered: false), "Read this aloud")
        for hint in [PracticeHint.blocked, .wait(nil), .wait(.minutes(3))] {
            XCTAssertEqual(hint.title(delivered: false), "Try it out", "\(hint)")
        }
        for hint in [PracticeHint.speak, .blocked, .wait(nil)] {
            XCTAssertEqual(hint.title(delivered: true), "It worked!", "\(hint)")
        }
    }

    /// AD-442: the last step said only to use the shortcut, not whether to hold or press it.
    func testTheLastStepSaysHowTheShortcutWorks() {
        XCTAssertEqual(ShortcutCopy.readyInstruction(.hold), "Click where you want to type, hold your shortcut and speak.")
        XCTAssertEqual(ShortcutCopy.readyInstruction(.press), "Click where you want to type, press your shortcut and speak.")
        XCTAssertEqual(ShortcutCopy.readyInstruction(.holdThenPress),
                       "Click where you want to type, hold your shortcut to start, then speak.")
    }

    func testOnlyAMeasuredWaitNamesATime() {
        XCTAssertNil(PracticeHint.speak.text, "Drawn with the key caps")
        XCTAssertEqual(PracticeHint.wait(nil).text, "You can try this as soon as the speech model is ready.")
        XCTAssertEqual(PracticeHint.wait(.underAMinute).text, "You can try this as soon as the speech model is ready, in less than a minute.")
        XCTAssertEqual(PracticeHint.wait(.minutes(3)).text, "You can try this as soon as the speech model is ready, in about 3 min.")
        XCTAssertEqual(PracticeHint.wait(.hours(2)).text, "You can try this as soon as the speech model is ready, in about 2 hr.")
        XCTAssertEqual(PracticeHint.blocked.text, "Finish the step below first, then try this.")
    }
}
