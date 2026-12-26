import AppKit
@testable import GlyvoxCore
import XCTest

/// AD-422: VoiceOver reads a message that needs attention, once, and never into a microphone.
/// Nothing is really spoken: every window here hands its words to the test.
@MainActor
final class SpokenMessageTests: XCTestCase {
    func testOnlyMessagesThatNeedAttentionAreSpoken() {
        for style in [HUDStyle.classic, .none] {
            let window = Window(style: style)
            defer { window.close() }
            for state: PipelineState in [.recording, .transcribing, .refining, .inserting,
                                         .notice("Dictation copied", requiresAttention: false)] {
                window.pipeline.set(state)
            }
            XCTAssertEqual(window.spoken, [], "\(style)")
            window.pipeline.set(.notice("Not sent. Check 12."))
            window.controller.update(for: window.pipeline.state, isStateChange: false)
            window.pipeline.set(.idle)
            window.pipeline.set(.failed("No speech was recognized."))
            XCTAssertEqual(window.spoken, ["Not sent. Check 12.", "No speech was recognized."], "\(style)")
        }
    }

    /// A notice that the closed window does not show again is not read either.
    func testMessageThatStaysHiddenIsNotSpoken() {
        let window = Window(style: .classic)
        defer { window.close() }
        window.pipeline.set(.inserting)
        window.controller.deliveryCompleted()
        window.pipeline.set(.notice("Refinement failed. Raw text pasted."))
        XCTAssertEqual(window.spoken, [])
        window.pipeline.explainsAfterSaving = true
        window.pipeline.set(.notice("History can’t be saved."))
        XCTAssertEqual(window.spoken, ["History can’t be saved."])
    }

    /// The reason for a stop is spoken when the microphone closes, and the result repeats it.
    func testReasonForTheStopIsNotRepeatedWithTheResult() {
        let window = Window(style: .classic)
        defer { window.close() }
        let pipeline = window.pipeline
        pipeline.set(.recording)
        pipeline.limitStop = (pipeline.generation, "Stopped at the limit.")
        pipeline.set(.transcribing)
        pipeline.set(.notice("Stopped at the limit.\nDictation copied. Press ⌘V to paste."))
        // The save that failed afterwards replaces the message and keeps its lines.
        pipeline.set(.notice("Stopped at the limit.\nDictation copied. Press ⌘V to paste.\nHistory can’t be saved."))
        XCTAssertEqual(window.spoken, ["Stopped at the limit.", "Dictation copied. Press ⌘V to paste.", "History can’t be saved."])
        // The next dictation says its own, also in the same words.
        pipeline.generation = UUID()
        pipeline.set(.notice("Dictation copied. Press ⌘V to paste."))
        XCTAssertEqual(window.spoken.count, 4)
    }

    /// Two presses that are refused for the same reason are two answers.
    func testEveryRefusedPressIsAnswered() {
        let window = Window(style: .none)
        defer { window.close() }
        window.pipeline.isProcessingMedia = true
        window.pipeline.startRecording()
        window.pipeline.startRecording()
        XCTAssertEqual(window.spoken.count, 2)
        XCTAssertEqual(Set(window.spoken).count, 1)
    }

    /// AD-378: the explanation joins the earlier result. Of an ordinary result only the explanation is read.
    func testIgnoredPressIsExplainedOnce() {
        let explanation = DictationPipeline.ignoredPressNotice
        let results: [(PipelineState, [String])] = [
            (.idle, [explanation]),
            (.notice("Dictation copied", requiresAttention: false), [explanation]),
            (.notice("Not sent."), ["Not sent.\n" + explanation]),
            (.failed("Failed."), ["Failed.\n" + explanation]),
        ]
        for (result, expected) in results {
            let window = Window(style: .classic)
            defer { window.close() }
            window.pipeline.set(.transcribing)
            window.pipeline.ignorePress(isHeld: false)
            XCTAssertEqual(window.spoken, [HUDNotRecordingLabel.text])
            window.pipeline.set(result)
            XCTAssertEqual(Array(window.spoken.dropFirst()), expected, "\(result)")
        }
    }

    /// A recording in Transcribe would contain VoiceOver. What is told once it has ended is read.
    func testNothingIsSpokenIntoAnOpenMicrophone() {
        let window = Window(style: .classic)
        defer { window.close() }
        window.microphoneIsOpen = true
        window.pipeline.set(.failed("Transcribe is recording."))
        window.controller.present("Shown")
        XCTAssertEqual(window.spoken, [])
        window.microphoneIsOpen = false
        window.controller.present("Recording stopped.")
        XCTAssertEqual(window.spoken, ["Recording stopped."])
    }

    /// The container shows such a message once more when the person is back, and reads it then.
    func testMessageForSomeoneAwayIsSpokenOnTheirReturn() {
        let window = Window(style: .classic)
        defer { window.close() }
        let pipeline = window.pipeline
        window.isAway = true
        pipeline.set(.recording)
        pipeline.limitStop = (pipeline.generation, "Your Mac was locked.")
        pipeline.set(.transcribing)
        let message = "Your Mac was locked.\nDictation copied. Press ⌘V to paste."
        pipeline.set(.notice(message))
        XCTAssertEqual(window.spoken, [])
        window.isAway = false
        window.controller.present(message)
        XCTAssertEqual(window.spoken, [message])
    }

    /// The microphone counts as open from the first buffer until capture ends.
    func testPipelineReportsAnOpenMicrophone() {
        let window = Window(style: .classic)
        defer { window.close() }
        let pipeline = window.pipeline
        XCTAssertFalse(pipeline.microphoneIsOpen)
        pipeline.startingCapture = pipeline.generation
        XCTAssertTrue(pipeline.microphoneIsOpen, "The destination is still being found")
        pipeline.startingCapture = nil
        pipeline.state = .recording
        XCTAssertTrue(pipeline.microphoneIsOpen)
        pipeline.state = .transcribing
        XCTAssertFalse(pipeline.microphoneIsOpen)
        pipeline.state = .idle
    }

    /// A recording window far outside every display, wired to a real pipeline that never records.
    @MainActor
    private final class Window {
        let fixture = IsolatedContainer()
        private let clipboard = NSPasteboard.withUniqueName()
        private(set) var controller: IndicatorPanelController!
        private(set) var spoken: [String] = []
        private var panel: NSWindow?
        var microphoneIsOpen = false
        var isAway = false
        var pipeline: DictationPipeline { fixture.container.pipeline }

        init(style: HUDStyle) {
            controller = IndicatorPanelController(pipeline: pipeline, style: { style }, messagePasteboard: clipboard,
                screenFrame: { NSRect(x: -30_000, y: -30_000, width: 800, height: 600) },
                microphoneIsOpen: { [weak self] in self?.microphoneIsOpen == true },
                isAway: { [weak self] in self?.isAway == true },
                announce: { [weak self] text, window in
                    self?.spoken.append(text)
                    self?.panel = window
                })
            pipeline.onStateChange = { [weak self] in self?.controller.update(for: $0) }
            pipeline.onIgnoredPress = { [weak self] in self?.controller.ignoredPress($0) }
        }

        func close() {
            pipeline.onStateChange = nil
            pipeline.onIgnoredPress = nil
            pipeline.set(.idle)
            controller.deliveryCompleted()
            panel?.orderOut(nil)
            clipboard.releaseGlobally()
            fixture.tearDown()
        }
    }
}
