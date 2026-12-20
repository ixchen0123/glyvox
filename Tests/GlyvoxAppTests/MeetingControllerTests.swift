import GlyvoxCore
import XCTest

/// Recording as a command drives it: wait for real capture, then stop and save.
/// Capture is synthetic, so no microphone, screen permission or playback is involved.
@MainActor
final class MeetingControllerTests: XCTestCase {
    private var root: URL!
    private var history: HistoryStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-meeting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        history = try HistoryStore(directory: root)
    }

    override func tearDown() async throws {
        history = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func controller(canStart: Bool = true, failure: MeetingError? = nil, waits: Bool = false) -> MeetingController {
        let controller = MeetingController(directory: root, history: history, canStart: { canStart })
        controller.captureFactory = { directory, microphone, _, _ in
            try SyntheticCapture(directory: directory, microphone: microphone, failure: failure, waits: waits)
        }
        return controller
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

        let failing = controller(failure: .permission)
        failing.start(applicationID: nil, microphoneID: nil, microphone: true)
        do { try await failing.started(); XCTFail("A failed start reported recording") }
        catch { XCTAssertEqual(error.localizedDescription, MeetingError.permission.localizedDescription) }

        let abandoned = controller(waits: true)
        abandoned.start(applicationID: nil, microphoneID: nil, microphone: true)
        let command = Task { try await abandoned.started() }
        command.cancel()
        do { try await command.value; XCTFail("A cancelled command reported recording") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(abandoned.isBusy)
        XCTAssertTrue(try MeetingAudioStore.drafts(in: root).isEmpty)
        XCTAssertTrue(try history.meetings().isEmpty)
    }
}

private actor SyntheticCapture: MeetingCapturing {
    nonisolated let id: String
    private let writer: MeetingAudioWriter
    private let failure: MeetingError?
    private let waits: Bool

    init(directory: URL, microphone: Bool, failure: MeetingError?, waits: Bool) throws {
        writer = try MeetingAudioWriter(directory: directory, microphone: microphone)
        id = writer.id
        self.failure = failure
        self.waits = waits
    }

    func start(applicationID: Int32?, microphoneID: String?, includeMicrophone: Bool, microphoneChannel: Int?) async throws {
        if let failure { throw failure }
        if waits { try await Task.sleep(for: .seconds(600)) }
        try writer.append([Float](repeating: 0.2, count: 32_000), track: .system, at: 0)
    }

    func stop(reason: String?) async throws -> MeetingDraft { try writer.finish(reason: reason) }
}
