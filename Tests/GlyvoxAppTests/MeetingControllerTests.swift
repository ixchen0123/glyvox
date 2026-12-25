import AppKit
import GlyvoxCore
import XCTest

/// Recording as a command drives it: wait for real capture, then stop and save.
/// Capture is synthetic, so no microphone, screen permission or playback is involved.
@MainActor
final class MeetingControllerTests: XCTestCase {
    private var root: URL!
    private var history: HistoryStore!
    private var failCapture: (@Sendable (String) -> Void)?
    private var told: [String] = []
    private var callApps: Set<String> = []

    override func setUp() async throws {
        root = TestScratch.directory.appendingPathComponent("glyvox-meeting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        history = try HistoryStore(directory: root)
    }

    override func tearDown() async throws {
        history = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func controller(canStart: Bool = true, failure: (any Error)? = nil, waits: Bool = false,
                            silent: Bool = false, level: Float = 0.2, microphoneSeconds: Int = 0, microphoneGap: Range<Int> = 0..<0, appSeconds: Int = 2, stopFailure: (any Error)? = nil,
                            workspace: NotificationCenter = NotificationCenter()) -> MeetingController {
        let controller = MeetingController(directory: root, history: history, workspace: workspace, canStart: { canStart })
        controller.captureFactory = { [weak self] directory, microphone, _, onFailure in
            self?.failCapture = onFailure
            return try SyntheticCapture(directory: directory, microphone: microphone, failure: failure, waits: waits,
                                        silent: silent, level: level, microphoneSeconds: microphoneSeconds, microphoneGap: microphoneGap, appSeconds: appSeconds, stopFailure: stopFailure)
        }
        controller.onUnexpectedStop = { [weak self] in self?.told.append($0) }
        controller.readCallApps = { [weak self] in self?.callApps ?? [] }
        return controller
    }

    private func record(with controller: MeetingController) async throws {
        controller.start(applicationID: nil, microphoneID: nil, microphone: false)
        try await controller.started()
    }

    private func waitUntilIdle(_ controller: MeetingController) async throws {
        let deadline = Date().addingTimeInterval(10)
        while controller.isBusy {
            guard Date() < deadline else { return XCTFail("The recording did not end") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testCommandWaitsForCaptureAndNamesTheRecording() async throws {
        let controller = controller()
        controller.start(applicationID: nil, microphoneID: nil, microphone: true, title: " Weekly / review ")
        XCTAssertEqual(controller.state, .starting)
        XCTAssertNil(controller.startedAt)
        try await controller.started()
        XCTAssertEqual(controller.state, .recording)
        XCTAssertNotNil(controller.startedAt)
        await controller.stop()
        let saved = try XCTUnwrap(controller.saved)
        XCTAssertEqual(saved.title, "Weekly / review")
        XCTAssertEqual(try history.meetings().map(\.title), ["Weekly / review"])

        // The next recording does not inherit the name.
        controller.start(applicationID: nil, microphoneID: nil, microphone: true)
        try await controller.started()
        await controller.stop()
        XCTAssertNil(controller.saved?.title)
    }

    func testRefusedFailedAndAbandonedStartsThrowAndLeaveNothing() async throws {
        let blocked = controller(canStart: false)
        blocked.start(applicationID: nil, microphoneID: nil, microphone: true)
        do { try await blocked.started(); XCTFail("A refused start reported recording") }
        catch { XCTAssertEqual(error.localizedDescription, MediaError.busy.localizedDescription) }

        let failing = controller(failure: MeetingError.permission)
        failing.start(applicationID: nil, microphoneID: nil, microphone: true)
        do { try await failing.started(); XCTFail("A failed start reported recording") }
        catch { XCTAssertEqual(error.localizedDescription, MeetingError.permission.localizedDescription) }

        // The system's own words come last (AD-310).
        let unavailable = NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "Stream failed"])
        let broken = controller(failure: unavailable)
        broken.start(applicationID: nil, microphoneID: nil, microphone: true)
        do { try await broken.started(); XCTFail("A failed start reported recording") } catch {}
        XCTAssertEqual(broken.issue, "Recording couldn’t start. Try again. (Stream failed)")

        // Nothing was recorded, so nothing can be recovered either (AD-358).
        let staging = root.appendingPathComponent("MeetingStaging")
        try? FileManager.default.removeItem(at: staging)
        try Data("in the way".utf8).write(to: staging)
        let homeless = controller()
        homeless.start(applicationID: nil, microphoneID: nil, microphone: true)
        do { try await homeless.started(); XCTFail("A failed start reported recording") }
        catch { XCTAssertEqual(error.localizedDescription, "Recording couldn’t start. Try again.") }
        XCTAssertEqual(homeless.issue, "Recording couldn’t start. Try again.")
        try FileManager.default.removeItem(at: staging)

        // macOS ended the capture before the first sound arrived.
        failCapture = nil
        let interrupted = controller(waits: true)
        interrupted.start(applicationID: nil, microphoneID: nil, microphone: true)
        while failCapture == nil { await Task.yield() }
        XCTAssertEqual(interrupted.state, .starting)
        failCapture?("Recording stopped because macOS ended the audio capture. What was recorded is saved in Transcribe.")
        try await waitUntilIdle(interrupted)
        XCTAssertEqual(interrupted.issue, "Recording couldn’t start. Try again.")
        XCTAssertTrue(try MeetingAudioStore.drafts(in: root).isEmpty)

        let abandoned = controller(waits: true)
        abandoned.start(applicationID: nil, microphoneID: nil, microphone: true)
        let command = Task { try await abandoned.started() }
        command.cancel()
        do { try await command.value; XCTFail("A cancelled command reported recording") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(abandoned.isBusy)
        XCTAssertTrue(try MeetingAudioStore.drafts(in: root).isEmpty)
        XCTAssertTrue(try history.meetings().isEmpty)
        XCTAssertEqual(told, [], "A start that failed is explained where it was asked for")
    }

    /// AD-295: an ending nobody asked for is told once, after saving, and stays for the menu until seen.
    func testRecordingThatEndsByItselfIsToldOnceWithWhereItIs() async throws {
        let saved = "What was recorded is saved in Transcribe."
        let workspace = NotificationCenter()
        let controller = controller(workspace: workspace)
        try await record(with: controller)
        XCTAssertNil(controller.unseenStop)
        failCapture?("Capture was interrupted.")
        failCapture?("Capture was interrupted.")
        try await waitUntilIdle(controller)
        XCTAssertNotNil(controller.saved, "Told only once the audio is safe")
        XCTAssertEqual(controller.issue, "Capture was interrupted.")
        XCTAssertEqual(told, ["Capture was interrupted. " + saved])
        XCTAssertEqual(controller.unseenStop, told.last)
        controller.noteStopSeen()
        XCTAssertNil(controller.unseenStop)

        // A reason that already names the page is not followed by the same words.
        let reason = MeetingError.invalidClock.localizedDescription
        try await record(with: controller)
        failCapture?(reason)
        try await waitUntilIdle(controller)
        XCTAssertEqual(told.last, reason)

        try await record(with: controller)
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitUntilIdle(controller)
        XCTAssertEqual(told.last, "Recording stopped when the Mac went to sleep. " + saved)
        XCTAssertEqual(told.count, 3)

        // AD-339: nor is another user recorded. A dark display or a return ends nothing.
        try await record(with: controller)
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidBecomeActiveNotification] { workspace.post(name: name, object: nil) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(controller.state, .recording)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        try await waitUntilIdle(controller)
        XCTAssertNotNil(controller.saved)
        XCTAssertEqual(told.last, "Recording stopped when the Mac switched to another user. " + saved)
        XCTAssertEqual(told.count, 4)
    }

    func testOwnStopAndQuitSayNothing() async throws {
        let controller = controller()
        try await record(with: controller)
        await controller.stop()
        try await record(with: controller)
        await controller.prepareForQuit()
        XCTAssertNotNil(controller.saved)
        XCTAssertEqual(told, [])
        XCTAssertNil(controller.unseenStop)
    }

    /// AD-300: missing app audio is written in the recording's details. It did not end the recording.
    func testOwnStopWithoutAppAudioIsOnlyNotedInTheDetails() async throws {
        let controller = controller(level: 0)
        try await record(with: controller)
        await controller.stop()
        XCTAssertEqual(controller.saved?.captureIssue, "No app audio was received.")
        XCTAssertEqual(controller.issue, controller.saved?.captureIssue)
        XCTAssertEqual(told, [])
        XCTAssertNil(controller.unseenStop)
    }

    /// AD-377: the apps went on, so nobody noticed that the microphone was gone. It is told once after the
    /// recording was saved, whoever stopped it, and stays in the details.
    func testMicrophoneThatStoppedDeliveringIsToldAfterTheStop() async throws {
        let gone = "No microphone audio was received after 0:02 in the recording.", saved = "What was recorded is saved in Transcribe."
        let workspace = NotificationCenter()
        let lost = controller(microphoneSeconds: 2, appSeconds: 10, workspace: workspace)
        func start(_ controller: MeetingController) async throws {
            controller.start(applicationID: nil, microphoneID: nil, microphone: true)
            try await controller.started()
        }
        try await start(lost)
        XCTAssertEqual(told, [], "Nothing is said while the microphone could record it")
        await lost.stop()
        XCTAssertEqual(told, ["\(gone) \(saved)"])
        XCTAssertEqual(lost.saved?.captureIssue, gone)
        XCTAssertEqual(lost.issue, gone)
        XCTAssertEqual(lost.unseenStop, told.last)

        // The reason comes first when it did not end by the user.
        try await start(lost)
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitUntilIdle(lost)
        XCTAssertEqual(told.count, 2)
        XCTAssertEqual(told.last, "Recording stopped when the Mac went to sleep. \(gone) \(saved)")

        // Quit says nothing, but the details keep it.
        try await start(lost)
        await lost.prepareForQuit()
        XCTAssertEqual(told.count, 2)
        XCTAssertEqual(lost.saved?.captureIssue?.contains(gone), true)

        // It came and went before it was gone: the notice says only the last, the details name both.
        let failing = controller(microphoneSeconds: 12, microphoneGap: 4..<8, appSeconds: 20)
        try await start(failing)
        await failing.stop()
        let last = "No microphone audio was received after 0:12 in the recording."
        XCTAssertEqual(told.last, "\(last) \(saved)")
        XCTAssertEqual(failing.unseenStop, told.last)
        XCTAssertEqual(failing.saved?.captureIssue, "Microphone gap at 4.0 seconds (4.0 seconds). \(last)")
        told.removeLast()

        // The last two seconds of a recording are only a detail.
        let short = controller(microphoneSeconds: 8, appSeconds: 10)
        try await start(short)
        await short.stop()
        XCTAssertEqual(told.count, 2)
        XCTAssertEqual(short.saved?.captureIssue, "Microphone ended 2.0 seconds before the recording stopped.")

        // Apps that play nothing may deliver nothing, so their silence is only a detail.
        let app = controller(microphoneSeconds: 10, appSeconds: 2)
        try await start(app)
        await app.stop()
        XCTAssertEqual(told.count, 2)
        XCTAssertNil(app.unseenStop)
        XCTAssertEqual(app.saved?.captureIssue, "No app audio was received after 0:02 in the recording.")
    }

    /// AD-379: with All Apps, FaceTime or Phone that opens after the start is told once. The card keeps it until the stop.
    func testCallAppOpenedDuringARecordingIsToldOnce() async throws {
        let workspace = NotificationCenter()
        let controller = controller(workspace: workspace)
        var opened = 0
        controller.onCallAppOpened = { opened += 1 }
        func change(_ apps: Set<String>) async throws {
            callApps = apps
            workspace.post(name: apps.isEmpty ? NSWorkspace.didTerminateApplicationNotification : NSWorkspace.didLaunchApplicationNotification, object: nil)
            try await waitUntil { controller.runningCallApps == apps }
        }
        try await record(with: controller)
        XCTAssertFalse(controller.mayMissCaller, "Neither app runs")
        try await change(["com.apple.FaceTime"])
        XCTAssertTrue(controller.mayMissCaller)
        XCTAssertEqual(opened, 1)
        try await change([])
        XCTAssertTrue(controller.mayMissCaller, "The call was part of this recording")
        try await change(["com.apple.mobilephone"])
        try await change(["com.apple.mobilephone", "com.apple.FaceTime"])
        XCTAssertEqual(opened, 1)
        await controller.stop()
        XCTAssertFalse(controller.mayMissCaller)
        XCTAssertNil(controller.saved?.captureIssue, "An open app does not mean there was a call")

        // One that already ran was in the setup sheet, which names both, so another one is not told either.
        try await change(["com.apple.FaceTime"])
        XCTAssertEqual(opened, 1, "Nothing is recorded")
        try await record(with: controller)
        XCTAssertTrue(controller.mayMissCaller)
        XCTAssertEqual(opened, 1)
        try await change(["com.apple.FaceTime", "com.apple.mobilephone"])
        XCTAssertEqual(opened, 1)
        try await change([])
        try await change(["com.apple.FaceTime"])
        XCTAssertEqual(opened, 1)
        XCTAssertTrue(controller.mayMissCaller)
        await controller.stop()

        // Each recording that began without them is told anew.
        try await change([])
        try await record(with: controller)
        try await change(["com.apple.mobilephone"])
        XCTAssertEqual(opened, 2)
        await controller.stop()

        // A single app is recorded alone: FaceTime matters when it is the one, and never for another.
        for (bundleID, matters) in [("com.apple.FaceTime", true), ("us.zoom.xos", false)] {
            try await change([])
            controller.start(applicationID: 7, bundleID: bundleID, microphoneID: nil, microphone: false)
            try await controller.started()
            XCTAssertEqual(controller.mayMissCaller, matters, bundleID)
            try await change(["com.apple.mobilephone"])
            XCTAssertEqual(controller.mayMissCaller, matters, bundleID)
            XCTAssertEqual(opened, 2)
            await controller.stop()
        }

        // A start that fails has nothing to warn about.
        let failing = self.controller(failure: MeetingError.noDisplay)
        failing.start(applicationID: nil, microphoneID: nil, microphone: false)
        do { try await failing.started(); XCTFail("The start should fail") } catch {}
        XCTAssertFalse(failing.mayMissCaller)
    }

    /// What the setup sheet shows for each choice, and the sentence that needs macOS 26.
    func testSetupWarnsAboutCallsOnlyWhereTheyCanBeMissed() async {
        let faceTime = MeetingAudioSource(id: 1, name: "Anruf", bundleID: "com.apple.FaceTime")
        let zoom = MeetingAudioSource(id: 2, name: "FaceTime", bundleID: "us.zoom.xos")
        func warns(_ source: MeetingAudioSource?, running: Set<String>) -> Bool {
            CallRecordingNotice.isNeeded(applicationID: source?.id, bundleID: source?.bundleID, running: running)
        }
        XCTAssertFalse(warns(nil, running: []))
        XCTAssertTrue(warns(nil, running: ["com.apple.mobilephone"]))
        XCTAssertTrue(warns(faceTime, running: ["com.apple.FaceTime"]))
        XCTAssertFalse(warns(zoom, running: ["com.apple.FaceTime"]), "Known by identifier, never by name")

        // The chosen app quits while the sheet is open: only the notice that it is gone stays.
        let selection = MeetingSourceSelection()
        selection.provider = { [faceTime, zoom] }
        await selection.load()
        selection.select(faceTime)
        selection.update(runningCallApps: ["com.apple.FaceTime", "com.apple.mobilephone"])
        XCTAssertFalse(selection.unavailable)
        selection.update(runningCallApps: ["com.apple.mobilephone"])
        XCTAssertTrue(selection.unavailable)
        selection.select(zoom)
        selection.update(runningCallApps: [])
        XCTAssertFalse(selection.unavailable)

        let limit = "The other person may not be recorded in FaceTime and Phone calls."
        let both = limit + " Use Call Recording there instead (not in every region)."
        XCTAssertEqual(CallRecordingNotice.text(hasCallRecording: false), limit)
        XCTAssertEqual(CallRecordingNotice.text(hasCallRecording: true), both)
        XCTAssertEqual(CallRecordingNotice.command(hasCallRecording: false), limit)
        XCTAssertEqual(CallRecordingNotice.command(hasCallRecording: true), both)
    }

    /// The user's own stop is told too when nothing was kept, or the save failed.
    func testUnsavedRecordingIsToldWhoeverStoppedIt() async throws {
        let silent = controller(silent: true)
        try await record(with: silent)
        await silent.stop()
        XCTAssertEqual(told, ["Nothing was recorded."])
        XCTAssertEqual(silent.issue, MeetingError.noAudio.localizedDescription)
        XCTAssertTrue(silent.drafts.isEmpty)

        // A reason that promises audio in Transcribe gives way when none arrived (AD-310).
        told = []
        try await record(with: silent)
        failCapture?(MeetingError.invalidClock.localizedDescription)
        try await waitUntilIdle(silent)
        XCTAssertEqual(told, [MeetingError.noAudio.localizedDescription])
        told = ["Nothing was recorded."]

        let failing = controller(stopFailure: MeetingError.storage)
        try await record(with: failing)
        await failing.stop()
        XCTAssertEqual(told.count, 2)
        XCTAssertEqual(told.last, failing.issue)
        XCTAssertEqual(failing.issue, MeetingError.storage.localizedDescription, "It already says where the audio is")
        XCTAssertEqual(failing.drafts.count, 1, "The audio waits for recovery")

        let full = controller(stopFailure: CocoaError(.fileWriteOutOfSpace))
        try await record(with: full)
        await full.stop()
        XCTAssertEqual(full.issue?.hasPrefix(MeetingError.storage.localizedDescription + " ("), true, full.issue ?? "")
    }

    /// A recording cut off by a crash or restart waits in the menu without a message.
    func testInterruptedRecordingWaitsInTheMenuUntilSeen() throws {
        XCTAssertNil(controller().unseenStop)
        let writer = try MeetingAudioWriter(directory: root, microphone: false)
        try writer.append([Float](repeating: 0.2, count: 16_000), track: .system, at: 0)
        let relaunched = controller()
        XCTAssertEqual(relaunched.drafts.count, 1)
        XCTAssertEqual(relaunched.unseenStop, "Any captured audio remains available for recovery in Transcribe.")
        XCTAssertEqual(told, [])
        relaunched.noteStopSeen()
        XCTAssertNil(relaunched.unseenStop)
    }

    /// AD-313: a recording cut off before any audio arrived has nothing to recover, so its row goes away.
    func testRecoveringAnEmptyRecordingSaysSoAndRemovesIt() async throws {
        let empty = try MeetingAudioWriter(directory: root, microphone: true).id
        let relaunched = controller()
        XCTAssertEqual(relaunched.drafts.map(\.id), [empty])
        XCTAssertEqual(relaunched.unseenStop, "Nothing was recorded.", "The menu promises no audio")
        relaunched.recover(relaunched.drafts[0])
        await relaunched.recovered()
        XCTAssertEqual(relaunched.issue, "Nothing was recorded, so this empty recording was removed.")
        XCTAssertNil(relaunched.saved)
        XCTAssertTrue(relaunched.drafts.isEmpty)
        XCTAssertNil(relaunched.recoveryIssue)
        XCTAssertTrue(try history.recordings().entries.isEmpty)
        XCTAssertTrue(controller().drafts.isEmpty, "It stays away after a restart")
    }

    /// Anything that might be audio stays: one byte, a file that cannot be read, or one that is missing.
    func testRecoveryKeepsWhateverItCannotCallEmpty() async throws {
        for damage in ["one byte", "locked", "missing"] {
            let id = try MeetingAudioWriter(directory: root, microphone: true).id
            let track = root.appendingPathComponent("MeetingStaging/\(id)/system.pcm")
            switch damage {
            case "one byte": try Data([1]).write(to: track)
            case "locked": try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: track.path)
            default: try FileManager.default.removeItem(at: track)
            }
            let relaunched = controller()
            let draft = try XCTUnwrap(relaunched.drafts.first { $0.id == id }, damage)
            relaunched.recover(draft)
            await relaunched.recovered()
            XCTAssertNil(relaunched.saved, damage)
            XCTAssertNotEqual(relaunched.issue, "Nothing was recorded, so this empty recording was removed.", damage)
            XCTAssertTrue(relaunched.drafts.contains { $0.id == id }, damage)
        }
    }

    /// A save that fails with nothing captured leaves no row, so it must not send anyone to recover it.
    func testFailedSaveWithoutAudioPromisesNothingToRecover() async throws {
        let controller = controller(silent: true, stopFailure: CocoaError(.fileWriteOutOfSpace))
        try await record(with: controller)
        await controller.stop()
        XCTAssertEqual(controller.issue, MeetingError.noAudio.localizedDescription)
        XCTAssertEqual(told, ["Nothing was recorded."])
        XCTAssertTrue(controller.drafts.isEmpty)
        XCTAssertNil(controller.recoveryIssue)
    }

    func testContainerListensForRecordingsThatEndByThemselves() {
        let fixture = IsolatedContainer()
        defer { fixture.tearDown() }
        XCTAssertNotNil(fixture.container.meeting?.onUnexpectedStop)
    }
}

private actor SyntheticCapture: MeetingCapturing {
    nonisolated let id: String
    private let writer: MeetingAudioWriter
    private let failure: (any Error)?
    private let waits: Bool
    private let silent: Bool
    private let level: Float
    private let microphoneSeconds: Int
    private let microphoneGap: Range<Int>
    private let appSeconds: Int
    private let stopFailure: (any Error)?

    init(directory: URL, microphone: Bool, failure: (any Error)?, waits: Bool, silent: Bool, level: Float, microphoneSeconds: Int, microphoneGap: Range<Int>, appSeconds: Int, stopFailure: (any Error)?) throws {
        writer = try MeetingAudioWriter(directory: directory, microphone: microphone)
        id = writer.id
        self.failure = failure
        self.waits = waits
        self.silent = silent
        self.level = level
        self.microphoneSeconds = microphoneSeconds
        self.microphoneGap = microphoneGap
        self.appSeconds = appSeconds
        self.stopFailure = stopFailure
    }

    func start(applicationID: Int32?, microphoneID: String?, includeMicrophone: Bool, microphoneChannel: Int?) async throws {
        if let failure { throw failure }
        if waits { try await Task.sleep(for: .seconds(600)) }
        guard !silent else { return }
        for (track, seconds) in [(MeetingTrack.system, appSeconds), (.microphone, microphoneSeconds)] {
            for second in 0..<seconds where track != .microphone || !microphoneGap.contains(second) { try writer.append([Float](repeating: level, count: 16_000), track: track, at: Double(second)) }
        }
    }

    func stop(reason: String?) async throws -> MeetingDraft {
        if let stopFailure { throw stopFailure }
        return try writer.finish(reason: reason)
    }
}
