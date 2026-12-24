import AppKit
import GlyvoxCore
import SwiftUI
import XCTest

@MainActor
final class MicrophonePreviewTests: XCTestCase {
    private final class Monitor: MicrophoneLevelMonitoring, @unchecked Sendable {
        var levelHandler: (@Sendable (Float) -> Void)?
        var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
        var selection: MicrophonePreference?
        var cancellations = 0

        func startLevelMonitoring(microphone: MicrophonePreference) throws { selection = microphone }
        func cancel() { cancellations += 1 }
    }

    func testPreviewStopsWhenInactiveAndResumesOnceOnlyWhenIdle() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        var monitors: [Monitor] = []
        let previews = MicrophoneLevelPreviews {
            let monitor = Monitor()
            monitors.append(monitor)
            return monitor
        }
        func update(_ scene: ScenePhase, visible: Bool = true, active: Bool = true) {
            MicrophonePreviewLifecycle.update(previews, in: app, selectedOnly: false,
                                              visible: visible, scene: scene, windowActive: active)
        }

        update(.active)
        let first = try XCTUnwrap(monitors.first)
        update(.inactive)
        XCTAssertEqual(first.cancellations, 1)
        update(.background)
        update(.active, active: false)
        update(.active, visible: false)
        XCTAssertEqual(monitors.count, 1)
        XCTAssertEqual(first.cancellations, 1)

        app.pipeline.isCapturingMeeting = true
        update(.active)
        XCTAssertTrue(app.pipeline.isCapturingMeeting)
        XCTAssertEqual(monitors.count, 1)
        app.pipeline.isCapturingMeeting = false
        update(.active)
        update(.active)
        XCTAssertEqual(monitors.count, 2)
        update(.active, active: false)
        XCTAssertEqual(monitors.last?.cancellations, 1)
        update(.active)
        update(.active, visible: false)
        XCTAssertEqual(monitors.count, 3)
        XCTAssertEqual(monitors.last?.cancellations, 1)
    }

    /// AD-339: the meters close with the lock, sleep and another user, and open again afterwards.
    func testMetersCloseWhenThePersonLeaves() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        let workspace = NotificationCenter()
        var isAway = false
        app.watchPresence(ScreenPresence(workspace: workspace, session: NotificationCenter(), settle: {}, sessionIsAway: { isAway }))
        var monitors: [Monitor] = []
        let previews = MicrophoneLevelPreviews {
            let monitor = Monitor()
            monitors.append(monitor)
            return monitor
        }
        func update() {
            MicrophonePreviewLifecycle.update(previews, in: app, selectedOnly: false, visible: true, scene: .active, windowActive: true)
        }
        update()
        XCTAssertEqual(monitors.count, 1)
        isAway = true
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        XCTAssertEqual(monitors.first?.cancellations, 1, "Without waiting for the window to notice")
        update()
        XCTAssertEqual(monitors.count, 1)
        isAway = false
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        let deadline = Date().addingTimeInterval(10)
        while app.timesReturned == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(app.timesReturned, 1)
        update()
        XCTAssertEqual(monitors.count, 2)
    }

    func testSetupMonitorsOnlyTheSelectedInputAndPickerHonorsPermission() {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        app.settings.microphone = .systemDefault
        app.microphones.useRenderDevices([
            Microphone(id: 1, uid: "other", name: "Other"),
            Microphone(id: 2, uid: "selected", name: "Selected"),
        ], systemDefaultID: 2)
        var monitors: [Monitor] = []
        let previews = MicrophoneLevelPreviews {
            let monitor = Monitor()
            monitors.append(monitor)
            return monitor
        }
        MicrophonePreviewLifecycle.update(previews, in: app, selectedOnly: true,
                                          visible: true, scene: .active, windowActive: true)
        XCTAssertEqual(monitors.compactMap { $0.selection?.uid }, ["selected"])
        MicrophonePreviewLifecycle.update(previews, in: app, selectedOnly: false,
                                          visible: true, scene: .active, windowActive: true)
        XCTAssertEqual(monitors.count, 2)
        let denied = IsolatedContainer(microphoneAllowed: false)
        defer { denied.tearDown() }
        MicrophonePreviewLifecycle.update(previews, in: denied.container, selectedOnly: false,
                                          visible: true, scene: .active, windowActive: true)
        XCTAssertEqual(monitors.count, 2)
        XCTAssertTrue(monitors.allSatisfy { $0.cancellations == 1 })
    }
}
