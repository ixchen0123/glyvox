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
}
