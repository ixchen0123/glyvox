import CoreAudio
import XCTest
@testable import GlyvoxCore

/// AD-160: an input that starts but never delivers a buffer is restarted on a
/// fresh engine, then reported; a recording that captured nothing says so.
@MainActor
final class CaptureStallTests: XCTestCase {
    func testPolicyRestartsSilentInputsThenGivesUp() {
        let wired = CaptureStallPolicy.forInput(transport: kAudioDeviceTransportTypeBuiltIn, sampleRate: 44_100)
        XCTAssertEqual(wired.firstBufferDeadline, 0.5)
        XCTAssertEqual(wired.stallDeadline, 1.5)
        // No first buffer: wait, then restart twice, then give up.
        XCTAssertEqual(wired.action(startedAt: 10, lastBufferAt: nil, now: 10.4, restartsWithoutAudio: 0), .wait)
        XCTAssertEqual(wired.action(startedAt: 10, lastBufferAt: nil, now: 10.5, restartsWithoutAudio: 0), .restart)
        XCTAssertEqual(wired.action(startedAt: 10, lastBufferAt: nil, now: 10.5, restartsWithoutAudio: 1), .restart)
        XCTAssertEqual(wired.action(startedAt: 10, lastBufferAt: nil, now: 10.5, restartsWithoutAudio: 2), .giveUp)
        // Flowing audio waits; a stalled one restarts however many restarts came before.
        XCTAssertEqual(wired.action(startedAt: 10, lastBufferAt: 20, now: 21.4, restartsWithoutAudio: 0), .wait)
        XCTAssertEqual(wired.action(startedAt: 10, lastBufferAt: 20, now: 21.5, restartsWithoutAudio: 2), .restart)

        // Bluetooth, Continuity, virtual and unknown inputs may take seconds to open.
        for transport in [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeContinuityCaptureWireless,
                          kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeUnknown] {
            let slow = CaptureStallPolicy.forInput(transport: transport, sampleRate: 48_000)
            XCTAssertEqual(slow.firstBufferDeadline, 2.5, "transport \(transport)")
            XCTAssertEqual(slow.action(startedAt: 0, lastBufferAt: nil, now: 2.4, restartsWithoutAudio: 0), .wait)
        }
        for transport in [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt] {
            XCTAssertEqual(CaptureStallPolicy.forInput(transport: transport, sampleRate: 48_000).firstBufferDeadline, 0.5)
        }
        // A slow rate leaves room for four tap buffers before either deadline.
        let narrowband = CaptureStallPolicy.forInput(transport: kAudioDeviceTransportTypeUSB, sampleRate: 8_000)
        XCTAssertEqual(narrowband.firstBufferDeadline, 4 * 4096 / 8_000, accuracy: 0.0001)
        XCTAssertEqual(narrowband.stallDeadline, 4 * 4096 / 8_000, accuracy: 0.0001)
    }

    /// AD-298: only audio missing between buffers, or before the stop, is a gap.
    func testGapsAreCountedBetweenBuffersAndNeverBeforeTheFirst() {
        var gap = CaptureGap()
        gap.stopped(at: 9)
        XCTAssertEqual(gap.seconds, 0, "Nothing arrived at all: that is AD-160")
        gap.received(at: 10, duration: 0.1)
        for tick in 1...10 { gap.received(at: 10 + Double(tick) * 0.1, duration: 0.1) }
        gap.received(at: 11.3, duration: 0.1)
        XCTAssertEqual(gap.seconds, 0, "Late buffers are not missing audio")
        gap.received(at: 13.5, duration: 0.1)
        XCTAssertEqual(gap.seconds, 2.1, accuracy: 0.001)
        gap.received(at: 14, duration: 0.1)
        XCTAssertEqual(gap.seconds, 2.5, accuracy: 0.001, "Every gap counts")
        var stopped = gap
        stopped.stopped(at: 14.6)
        XCTAssertEqual(stopped.seconds, 2.5, accuracy: 0.001, "The last buffer of a slow input")
        gap.stopped(at: 17)
        XCTAssertEqual(gap.seconds, 5.5, accuracy: 0.001, "Still silent when the recording stopped")
    }

    func testRecordingThatCapturedNothingSaysNoAudioArrived() async throws {
        let fixture = try PipelineFixture(samples: [])
        defer { fixture.close() }
        // Held long enough to have heard something, with nothing captured.
        try await fixture.pipeline.startFromAutomation()
        fixture.pipeline.recordingStartedAt = Date().addingTimeInterval(-2)
        fixture.pipeline.finishRecording()
        let expected = AudioRecorderError.noAudio("System Default").localizedDescription
        XCTAssertEqual(fixture.pipeline.state, .failed(expected))
        XCTAssertEqual(fixture.pipeline.lastIssue, expected)
        XCTAssertTrue(try fixture.history.recent().isEmpty)
        fixture.pipeline.cancel()

        // A quick tap that captured nothing still ends quietly.
        try await fixture.pipeline.startFromAutomation()
        fixture.pipeline.finishRecording()
        XCTAssertEqual(fixture.pipeline.state, .idle)
    }
}

/// History names the destination app whether or not Read app context is on
/// (AD-159); only the opt-in sends it, with the rest of the context, to refinement.
@MainActor
final class HistoryAppTests: XCTestCase {
    func testHistoryNamesTheDestinationWithoutSendingItToRefinement() async throws {
        let fixture = try PipelineFixture(samples: [Float](repeating: 0.1, count: 16_000))
        defer { fixture.close() }
        fixture.frontmost = "com.anthropic.claudefordesktop"
        try await fixture.pipeline.startFromAutomation()
        fixture.pipeline.stopAndProcess()
        try await fixture.waitIdle()
        let saved = try XCTUnwrap(try fixture.history.recent().first)
        XCTAssertEqual(saved.appBundleId, "com.anthropic.claudefordesktop")
        XCTAssertEqual(saved.appName, "Claude")
        XCTAssertNil(saved.windowTitle)
        let prompt = try XCTUnwrap(fixture.refinements.value.last)
        XCTAssertEqual(prompt, .empty, "Without Read app context nothing about the app reaches refinement")

        // With Read app context on, History and the prompt use what it read.
        fixture.settings.useAppContext = true
        fixture.frontmost = "com.apple.TextEdit"
        try await fixture.pipeline.startFromAutomation()
        fixture.pipeline.stopAndProcess()
        try await fixture.waitIdle()
        let read = try XCTUnwrap(try fixture.history.recent().first)
        XCTAssertEqual(read.appBundleId, "com.example.read")
        XCTAssertEqual(read.appName, "Read App")
        XCTAssertEqual(read.windowTitle, "Draft")
        XCTAssertEqual(fixture.refinements.value.last?.appName, "Read App")

        // Nothing frontmost (Glyvox itself) and no target: no app, as before.
        fixture.settings.useAppContext = false
        fixture.frontmost = nil
        try await fixture.pipeline.startFromAutomation()
        fixture.pipeline.stopAndProcess()
        try await fixture.waitIdle()
        XCTAssertNil(try fixture.history.recent().first?.appBundleId)
        XCTAssertEqual(try fixture.history.recent().count, 3)
    }
}

@MainActor
private final class PipelineFixture {
    let suite = "glyvox.capture-stall.\(UUID())"
    let directory: URL
    let settings: AppSettings
    let history: HistoryStore
    let refinements = Locked<[AppContext]>([])
    var pipeline: DictationPipeline!
    var frontmost: String?

    init(samples: [Float]) throws {
        directory = TestScratch.directory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.asr = ASRConfig(kind: .senseVoice, language: "en")
        settings.llm = LLMConfig(kind: .claudeCode, model: "fixture-refiner", minWordsForLLM: 0)
        settings.livePreviewEnabled = false
        settings.useAppContext = false
        history = try HistoryStore(directory: directory)
        let refinements = refinements
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
            XCTFail("Capture tests must not read credentials"); return nil
        }, transcriberBuilder: { FixtureSpeech(id: $0.engineID) },
           refinerBuilder: { FixtureRefiner(id: $0.model, requests: refinements) })
        let reader = AppContextReader(reading: {
            AppContext(bundleId: "com.example.read", appName: "Read App", windowTitle: "Draft")
        })
        pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
            profiles: ProfileStore(directory: directory), history: history, factory: factory,
            recorder: FixtureRecorder(samples: samples), contextReader: reader,
            insertText: { _, _, _ in InsertionResult(method: .paste, notice: nil) },
            recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        pipeline.insertionEnabled = false
        pipeline.frontmostBundleID = { [weak self] in self?.frontmost }
        pipeline.applicationName = { $0 == "com.anthropic.claudefordesktop" ? "Claude" : nil }
    }

    func waitIdle() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while pipeline.isBusy || pipeline.isFinishingDelivery, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(pipeline.isBusy || pipeline.isFinishingDelivery, "Injected pipeline operation did not complete")
    }

    func close() {
        pipeline.cancel()
        try? history.close()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct FixtureSpeech: Transcriber {
    let id: String
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: "Recorded words", engine: id, latencyMs: 0)
    }
}

private struct FixtureRefiner: Refiner {
    let id: String
    let requests: Locked<[AppContext]>
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        // The warm-up request carries an empty transcript; record the final one.
        if !request.transcript.isEmpty { requests.withLock { $0.append(request.context) } }
        return RefineResult(text: request.transcript, engine: id, latencyMs: 0, promptVersion: "fixture")
    }
}

/// Unchecked: test double driven only by the MainActor pipeline under test;
/// it never touches its fields or handlers from another thread.
private final class FixtureRecorder: AudioRecording, @unchecked Sendable {
    let samples: [Float]
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    init(samples: [Float]) { self.samples = samples }
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return samples }
    func cancel() { isRecording = false }
}
