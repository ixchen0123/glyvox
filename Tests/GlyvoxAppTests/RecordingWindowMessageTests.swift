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

    /// AD-330, AD-335: the lock, sleep and another user end a recording. A dark display does not.
    func testTheLockSleepAndAnotherUserCountAsLeaving() {
        let workspace = NotificationCenter(), session = NotificationCenter()
        var isLocked = false
        let presence = ScreenPresence(workspace: workspace, session: session, settle: {}, sessionIsAway: { isLocked })
        var left = 0
        presence.onLeave = { left += 1 }
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertEqual(left, 0)
        XCTAssertTrue(presence.isAway, "Nobody can read a message on a dark display")
        XCTAssertFalse(presence.hasLeft, "Someone may still be there")
        isLocked = true
        session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        XCTAssertEqual(left, 1)
        XCTAssertTrue(presence.hasLeft)
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(left, 2)
        isLocked = false
        XCTAssertTrue(presence.hasLeft, "Asleep without a lock")
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertFalse(presence.hasLeft, "A missed unlock notification refuses nothing")
        session.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertEqual(left, 2, "Coming back ends nothing")
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        XCTAssertEqual(left, 3)
    }

    /// AD-330: a recording that nobody's held key keeps going ends through the app's own wiring.
    func testLeavingTheMacEndsARecordingStartedByACommand() async throws {
        let lock = Notification.Name("com.apple.screenIsLocked")
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification, lock] {
            let recorder = LeavingRecorder()
            let isolated = IsolatedContainer(transcriber: { _ in LeavingSpeech() }, recorder: recorder)
            defer { isolated.tearDown() }
            let container = isolated.container
            container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
            container.settings.llm.select(.none)
            var profile = container.profiles.activeProfile
            profile.output = ProfileOutput(kind: .copy)
            container.profiles.update(profile)
            let workspace = NotificationCenter(), session = NotificationCenter()
            var isAway = false, holds = 0
            container.watchPresence(ScreenPresence(workspace: workspace, session: session, settle: {}, sessionIsAway: { isAway },
                                                   holdDisplays: { holds += 1; return { holds -= 1 } }))
            func waitForHolds(_ count: Int) async throws {
                let deadline = Date().addingTimeInterval(10)
                while holds != count, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertEqual(holds, count, "\(name.rawValue)")
            }

            try await container.pipeline.startFromAutomation()
            XCTAssertTrue(recorder.isRecording)
            // Idle displays would go dark, and the lock that follows would end the recording.
            try await waitForHolds(1)
            isAway = name != NSWorkspace.willSleepNotification
            (name == lock ? session : workspace).post(name: name, object: nil)
            XCTAssertFalse(recorder.isRecording, "The microphone closes before the Mac sleeps")
            XCTAssertFalse(container.pipeline.isRecording)
            try await waitForHolds(0)
            container.pipeline.cancel()
            do {
                try await container.pipeline.startFromAutomation()
                XCTFail("Started while away: \(name.rawValue)")
            } catch let error as RecordingPrerequisiteError { XCTAssertEqual(error.kind, .away) }
            XCTAssertFalse(recorder.isRecording)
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
