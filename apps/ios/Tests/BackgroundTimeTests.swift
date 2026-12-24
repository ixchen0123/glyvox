import os
import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// AD-262: the app holds background time from the end of a recording until its text is
/// delivered, and never leaves Home or the keyboard on "transcribing" when it runs out.
@MainActor
final class BackgroundTimeTests: XCTestCase {
    func testEveryWayARecordingEndsGivesTheTimeBack() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }

        do { // Delivered
            kit.speech.withLock { $0 = .success("hello") }
            kit.controller.start(origin: .app)
            XCTAssertTrue(kit.open.isEmpty, "the open microphone keeps the app running")
            await kit.controller.stop()
            XCTAssertEqual(kit.requested, 1)
            XCTAssertEqual(kit.controller.lastResult?.final, "hello")
            XCTAssertTrue(kit.open.isEmpty)
        }

        do { // Failed
            kit.speech.withLock { $0 = .failure(.init()) }
            kit.controller.start(origin: .app)
            await kit.controller.stop()
            XCTAssertNotNil(kit.dictation.kept)
            XCTAssertTrue(kit.open.isEmpty)
        }

        do { // Cancelled, during a retry
            kit.speech.withLock { $0 = nil }
            let retry = Task { await kit.controller.retry() }
            await kit.processing()
            XCTAssertEqual(kit.open.count, 1)
            kit.controller.cancel()
            XCTAssertTrue(kit.open.isEmpty)
            await retry.value
            XCTAssertNotNil(kit.dictation.kept)
            kit.dictation.discardKept()
        }

        do { // Out of time
            let failures = kit.controller.keptFailures
            kit.controller.start(origin: .app)
            let stop = Task { await kit.controller.stop() }
            await kit.processing()
            for expired in Array(kit.open.values) { expired() }
            XCTAssertTrue(kit.open.isEmpty)
            XCTAssertEqual(kit.dictation.phase, .idle)
            XCTAssertNotNil(kit.dictation.kept)
            XCTAssertNil(kit.controller.origin)
            XCTAssertEqual(kit.controller.keptFailures, failures + 1, "Home shows the recording and says it")
            await stop.value
            XCTAssertEqual(kit.controller.keptFailures, failures + 1, "the late end reports nothing again")
        }
    }

    /// AD-352: during a long recording no dictation and no keyboard session starts. Trying a kept
    /// recording again needs no microphone, so it may run, and the one Live Activity stays.
    func testALongRecordingKeepsTheMicrophoneAndTheLiveActivity() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        kit.speech.withLock { $0 = .failure(.init()) }
        kit.controller.start(origin: .app)
        XCTAssertEqual(kit.activities.shown?.situation(isStale: false), .listeningInApp)
        await kit.controller.stop()
        XCTAssertNotNil(kit.dictation.kept)
        XCTAssertTrue(kit.activities.open.isEmpty)

        kit.controller.otherCaptureActive = { true }
        kit.activity.showRecording(since: Date())
        kit.controller.start(origin: .app)
        XCTAssertEqual(kit.dictation.phase, .idle)
        XCTAssertNotNil(kit.controller.notice)
        kit.controller.startSession()
        XCTAssertFalse(kit.controller.isSessionActive)
        XCTAssertNotNil(kit.controller.notice)
        XCTAssertEqual(kit.activities.shown?.situation(isStale: false), .recording)

        kit.speech.withLock { $0 = nil }
        let retry = Task { await kit.controller.retry() }
        await kit.processing()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(kit.activities.shown?.situation(isStale: false), .recording)
        // The recording ends first: the retry is what still runs.
        kit.activity.showRecording(since: nil)
        XCTAssertEqual(kit.activities.shown?.situation(isStale: false), .writingInApp)
        kit.controller.cancel()
        await retry.value
        XCTAssertTrue(kit.activities.open.isEmpty)
    }
}

private struct FixtureFailure: Error {}

/// The app's controller with a scripted engine, no microphone and a fake grant of time.
@MainActor
private final class ControllerFixture {
    /// What the engine returns; nil works until it is cancelled.
    let speech = OSAllocatedUnfairLock<Result<String, FixtureFailure>?>(initialState: nil)
    private(set) var open: [Int: @MainActor @Sendable () -> Void] = [:]
    private(set) var requested = 0
    let dictation: MobileDictation
    private(set) var controller: DictationController!
    let activities = FixtureActivities()
    let activity: LiveActivityController
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("background-time-\(UUID().uuidString)")

    init() throws {
        activity = LiveActivityController(system: activities)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Beside the fixture's data, so removing the folder removes them too.
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        let settings = AppSettings(defaults: defaults), mobile = MobileSettings(defaults: defaults)
        settings.asr = ASRConfig(kind: .apple)
        settings.llm = LLMConfig(kind: .none)
        mobile.copiesResult = false
        let speech = speech
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                    transcriberBuilder: { ScriptedSpeech(id: $0.engineID, script: speech) })
        dictation = MobileDictation(settings: settings, profiles: ProfileStore(directory: folder),
                                    dictionary: DictionaryStore(directory: folder), factory: factory, history: nil,
                                    recorder: FixtureRecorder(), environment: {
            RecordingPrerequisites.Environment(
                microphoneAuthorized: true, accessibilityAuthorized: false,
                devices: [Microphone(id: 1, uid: "fixture", name: "Fixture")], defaultDeviceID: 1,
                readCredential: { _ in nil }, installed: { _ in true }, appleIntelligenceUnavailable: { nil })
        })
        let time = BackgroundTime(request: { [unowned self] expired in
            requested += 1
            open[requested] = expired
            return requested
        }, giveBack: { [unowned self] in open[$0] = nil })
        controller = DictationController(dictation: dictation, recorder: AudioRecorder(), settings: settings,
                                         mobile: mobile, factory: factory, backgroundTime: time, activity: activity)
    }

    /// Returns once the audio is being processed.
    func processing() async {
        while dictation.phase != .transcribing { await Task.yield() }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private struct ScriptedSpeech: Transcriber {
    let id: String
    let script: OSAllocatedUnfairLock<Result<String, FixtureFailure>?>
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard let outcome = script.withLock({ $0 }) else {
            // Cancelled by the test, never slept through.
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        return Transcript(text: try outcome.get(), language: "en", engine: id, latencyMs: 1)
    }
}

private final class FixtureRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.1, count: 16_000 * 10) }
    func cancel() { isRecording = false }
}
