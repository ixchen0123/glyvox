import AppKit
import GlyvoxCore
import XCTest

@MainActor
final class RecordingWindowMessageTests: XCTestCase {
    /// AD-297: None shows only what needs attention, in Classic; every other style is untouched.
    func testNoneShowsOnlyProblemsAndCommandsThatRequireTheWindow() {
        let quiet: [PipelineState] = [.idle, .preparingModel, .recording, .transcribing, .refining, .inserting,
                                      .notice("Copied", requiresAttention: false)]
        let problems: [PipelineState] = [.failed("No audio arrived"), .notice("Stopped at the limit")]
        for state in quiet {
            XCTAssertEqual(HUDStyle.none.shown(for: state, required: false), .none, "\(state)")
            XCTAssertEqual(HUDStyle.none.shown(for: state, required: true), .classic, "\(state)")
        }
        for state in problems {
            XCTAssertEqual(HUDStyle.none.shown(for: state, required: false), .classic, "\(state)")
        }
        for style in HUDStyle.visibleStyles {
            for state in quiet + problems { XCTAssertEqual(style.shown(for: state, required: false), style) }
        }
    }

    /// A message waits for the last of sleep, dark displays and the lock to end, and runs once.
    func testMessageWaitsUntilSomeoneCanSeeTheScreen() async throws {
        let workspace = NotificationCenter(), session = NotificationCenter()
        let presence = ScreenPresence(workspace: workspace, session: session, settle: {})
        var shown: [String] = []
        presence.whenPresent { shown.append("present") }
        XCTAssertEqual(shown, ["present"])

        session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        presence.whenPresent { shown.append("replaced") }
        presence.whenPresent { shown.append("waited") }
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(shown, ["present"], "The lock screen still covers it")

        session.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        let deadline = Date().addingTimeInterval(10)
        while shown.count < 2, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(shown, ["present", "waited"])

        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(shown.count, 2, "A shown message does not come back")
    }

    /// AD-330: only sleep and another user end a recording. A dark display and the lock do not.
    func testOnlySleepAndAnotherUserCountAsLeaving() {
        let workspace = NotificationCenter(), session = NotificationCenter()
        let presence = ScreenPresence(workspace: workspace, session: session, settle: {})
        var left = 0
        presence.onLeave = { left += 1 }
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        XCTAssertEqual(left, 0)
        XCTAssertTrue(presence.isAway)
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(left, 1)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertEqual(left, 1, "Coming back ends nothing")
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        XCTAssertEqual(left, 2)
    }

    /// AD-330: a recording that nobody's held key keeps going ends through the app's own wiring.
    func testLeavingTheMacEndsARecordingStartedByACommand() async throws {
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            let recorder = LeavingRecorder()
            let isolated = IsolatedContainer(transcriber: { _ in LeavingSpeech() }, recorder: recorder)
            defer { isolated.tearDown() }
            let container = isolated.container
            container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
            container.settings.llm.select(.none)
            var profile = container.profiles.activeProfile
            profile.output = ProfileOutput(kind: .copy)
            container.profiles.update(profile)
            let workspace = NotificationCenter()
            container.watchPresence(ScreenPresence(workspace: workspace, session: NotificationCenter(), settle: {}))

            try await container.pipeline.startFromAutomation()
            XCTAssertTrue(recorder.isRecording)
            workspace.post(name: name, object: nil)
            XCTAssertFalse(recorder.isRecording, "The microphone closes before the Mac sleeps")
            XCTAssertFalse(container.pipeline.isRecording)
            container.pipeline.cancel()
        }
    }
}

/// Unchecked: used only on the main actor.
private final class LeavingRecorder: AudioRecording, @unchecked Sendable {
    var levelHandler: (@Sendable (Float) -> Void)?
    var samplesHandler: (@Sendable ([Float]) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    private(set) var isRecording = false
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return Array(repeating: 0.1, count: 16_000) }
    func cancel() { isRecording = false }
}

private struct LeavingSpeech: Transcriber {
    let id = "leaving.fixture"
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: "Words", engine: id, latencyMs: 1)
    }
}
