import XCTest
@testable import GlyvoxCore

@MainActor
final class PipelineSafetyTests: XCTestCase {
    private func fixture(delay: Double = 0) -> (DictationPipeline, TestRecorder, URL, String) {
        let suite = "glyvox.safety.\(UUID().uuidString)"
        let directory = TestScratch.directory.appendingPathComponent(suite)
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm = LLMConfig(kind: .none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        let recorder = TestRecorder()
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Pipeline tests must not read credentials")
                return nil
            }, transcriberBuilder: { _ in SlowSpeech(delay: delay) })
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
            profiles: ProfileStore(directory: directory), history: nil, factory: factory,
            recorder: recorder, recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        pipeline.insertionEnabled = false
        return (pipeline, recorder, directory, suite)
    }

    private func cleanup(_ directory: URL, _ suite: String) {
        try? FileManager.default.removeItem(at: directory)
        TestScratch.removeDefaults(suite)
    }

    private func begin(_ pipeline: DictationPipeline) async throws {
        pipeline.startRecording()
        for _ in 0..<100 where !pipeline.isRecording { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(pipeline.isRecording)
    }

    /// An old release, a late cancelled ASR result and stale microphone callbacks never touch a newer recording.
    func testStaleReleaseASRAndMicrophoneCallbacksCannotAffectNewRecording() async throws {
        do {
            let (pipeline, recorder, directory, suite) = fixture()
            defer { pipeline.cancel(); cleanup(directory, suite) }
            try await begin(pipeline)
            pipeline.stopAndProcess()
            pipeline.cancel()
            try await begin(pipeline)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(pipeline.state, .recording)
            XCTAssertTrue(recorder.isRecording)
            XCTAssertNil(pipeline.lastOutcome)
        }
        do {
            let (pipeline, recorder, directory, suite) = fixture(delay: 0.25)
            defer { pipeline.cancel(); cleanup(directory, suite) }
            pipeline.processSamples([Float](repeating: 0.1, count: 16000))
            try await Task.sleep(for: .milliseconds(30))
            pipeline.cancel()
            try await begin(pipeline)
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertEqual(pipeline.state, .recording)
            XCTAssertTrue(recorder.isRecording)
            XCTAssertNil(pipeline.lastOutcome)
        }
        do {
            let (pipeline, recorder, directory, suite) = fixture()
            defer { pipeline.cancel(); cleanup(directory, suite) }
            try await begin(pipeline)
            let oldInterruption = recorder.interruptionHandler
            let oldLevel = recorder.levelHandler
            pipeline.cancel()
            try await begin(pipeline)
            oldInterruption?(.inputChanged)
            oldLevel?(0.9)
            for _ in 0..<5 { await Task.yield() }
            XCTAssertTrue(pipeline.isRecording)
            XCTAssertTrue(pipeline.levelHistory.isEmpty)
            XCTAssertNil(pipeline.lastIssue)
        }
    }

    func testFailedRecordingCanRetryAfterProviderRecovery() async throws {
        let suite = "glyvox.recovery.\(UUID().uuidString)"
        let dir = TestScratch.directory.appendingPathComponent(suite)
        defer { cleanup(dir, suite) }
        let engine = RecoveringSpeech()
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm = LLMConfig(kind: .none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: dir),
            profiles: ProfileStore(directory: dir), history: nil,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Pipeline tests must not read credentials")
                return nil
            }, transcriberBuilder: { _ in engine }))
        pipeline.insertionEnabled = false
        pipeline.processSamples([Float](repeating: 0.1, count: 16000))
        for _ in 0..<100 where pipeline.isBusy || pipeline.isFinishingDelivery { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(pipeline.hasRecoverableRecording)
        XCTAssertNotNil(pipeline.lastIssue)
        await engine.recover()
        pipeline.retryRecording()
        for _ in 0..<100 where pipeline.isBusy || pipeline.isFinishingDelivery { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(pipeline.lastOutcome?.raw, "Recovered words")
        XCTAssertFalse(pipeline.hasRecoverableRecording)
    }

    /// The deadline returns without waiting for uncooperative work, a cancelled CLI never launches,
    /// and incomplete completion reasons fail closed.
    func testDeadlineCancelledCLIAndIncompleteCompletionsFailClosed() async throws {
        do {
            // The time is up once the work has begun, and only this test can end that work.
            let work = Locked<CheckedContinuation<String, Never>?>(nil)
            let endWork: @Sendable () -> Bool = {
                let waiting = work.withLock { waiting in
                    defer { waiting = nil }
                    return waiting
                }
                waiting?.resume(returning: "late")
                return waiting != nil
            }
            // A deadline that waits for the work fails below instead of hanging.
            let rescue = Task {
                try await Task.sleep(for: .seconds(20))
                _ = endWork()
            }
            defer { rescue.cancel() }
            do {
                let _: String = try await OperationDeadline.run(seconds: 0.04, sleep: { seconds in
                    XCTAssertEqual(seconds, 0.04)
                    while work.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(1)) }
                }) {
                    await withCheckedContinuation { continuation in work.withLock { $0 = continuation } }
                }
                XCTFail("Expected deadline")
            } catch RefinerError.timeout {}
            XCTAssertTrue(endWork(), "The deadline returned while the work was still going on")
        }
        do {
            let marker = TestScratch.directory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: marker) }
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
                process.arguments = [marker.path]
                return try await CLIProcess.run(process, input: "", timeout: 2)
            }
            do { _ = try await task.value; XCTFail("Expected cancellation") } catch is CancellationError {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        }
        do {
            for reason in [nil, "length", "max_tokens", "MAX_TOKENS", "refusal", "content_filter", "tool_calls"] as [String?] {
                XCTAssertThrowsError(try CompletionReason.validate(reason, allowed: ["stop", "STOP", "end_turn"]))
            }
            try CompletionReason.validate("stop", allowed: ["stop"])
        }
    }
}

/// Unchecked: test double driven only by the MainActor pipeline under test;
/// it never touches its fields or handlers from another thread.
private final class TestRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.1, count: 16000) }
    func cancel() { isRecording = false }
}

private struct SlowSpeech: Transcriber {
    let delay: Double
    let id = "test-speech"
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                continuation.resume(returning: Transcript(text: "Complete transcript", engine: id, latencyMs: 0))
            }
        }
    }
}

private actor RecoveringSpeech: Transcriber {
    nonisolated let id = "recovering"
    private var failing = true
    func recover() { failing = false }
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        if failing { throw TranscriberError.timedOut }
        return Transcript(text: "Recovered words", engine: id, latencyMs: 0)
    }
}

extension PipelineSafetyTests {
    /// The bound profile drives preflight, capture and History across a profile switch, and
    /// processSamples snapshots the binding before its async work.
    func testBoundProfileIsSnapshottedForAutomationAndProcessedSamples() async throws {
        do {
            let fixture = try ProfilePipelineFixture()
            defer { fixture.cleanUp() }
            var checked: ASRConfig?
            let pipeline = fixture.pipeline(preflight: { config in checked = config })
            defer { pipeline.cancel() }
            try await pipeline.startFromAutomation()
            XCTAssertEqual(checked?.kind, .senseVoice)
            fixture.profiles.setActive(RefinementProfile.conciseID)
            pipeline.stopAndProcess()
            for _ in 0..<400 where pipeline.isBusy || pipeline.isFinishingDelivery { try await Task.sleep(for: .milliseconds(5)) }
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.asrEngine, "sherpa-onnx:senseVoice")
            XCTAssertEqual(record.mode, "Bound profile")
            XCTAssertEqual(fixture.settings.asr.kind, .parakeet)
            XCTAssertEqual(pipeline.speechConfig.kind, .parakeet)
        }
        do {
            let fixture = try ProfilePipelineFixture()
            defer { fixture.cleanUp() }
            let pipeline = fixture.pipeline()
            defer { pipeline.cancel() }
            pipeline.processSamples([Float](repeating: 0.1, count: 16000))
            fixture.profiles.setActive(RefinementProfile.cleanID)
            for _ in 0..<400 where pipeline.isBusy || pipeline.isFinishingDelivery { try await Task.sleep(for: .milliseconds(5)) }
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.asrEngine, "sherpa-onnx:senseVoice")
            XCTAssertEqual(record.mode, "Bound profile")
        }
    }

    /// A missing bound model blocks before the microphone; a profile change during preflight cannot start stale recording.
    func testBoundProfileMissingModelOrChangedProfileBlocksCapture() async throws {
        do {
            let fixture = try ProfilePipelineFixture()
            defer { fixture.cleanUp() }
            let pipeline = fixture.pipeline(preflight: { config in
                XCTAssertEqual(config.kind, .senseVoice)
                throw RecordingPrerequisiteError("The profile speech model is not installed.")
            })
            defer { pipeline.cancel() }
            do { try await pipeline.startFromAutomation(); XCTFail("Missing model must block capture") }
            catch { XCTAssertTrue(error.localizedDescription.contains("not installed")) }
            XCTAssertFalse(fixture.recorder.isRecording)
            XCTAssertEqual(try fixture.history.count(), 0)
        }
        do {
            let fixture = try ProfilePipelineFixture()
            defer { fixture.cleanUp() }
            let pipeline = fixture.pipeline(preflight: { _ in
                fixture.profiles.setActive(RefinementProfile.cleanID)
            })
            defer { pipeline.cancel() }
            do { try await pipeline.startFromAutomation(); XCTFail("Changed profile must reject capture") }
            catch { XCTAssertTrue(error.localizedDescription.contains("setup changed")) }
            XCTAssertFalse(fixture.recorder.isRecording)
        }
    }
}

@MainActor
private final class ProfilePipelineFixture {
    let suite = "glyvox.profile-pipeline.\(UUID().uuidString)"
    let directory: URL
    let settings: AppSettings
    let profiles: ProfileStore
    let history: HistoryStore
    let recorder = TestRecorder()

    init() throws {
        directory = TestScratch.directory.appendingPathComponent(suite)
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm = LLMConfig(kind: .none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        profiles = ProfileStore(directory: directory)
        let profile = profiles.add(RefinementProfile(name: "Bound profile", usesLLM: false, instructions: "",
            speechModel: ProfileSpeechModel(config: ASRConfig(kind: .senseVoice))))
        profiles.setActive(profile.id)
        history = try HistoryStore(directory: directory)
    }

    func pipeline(preflight: @escaping @MainActor (ASRConfig) throws -> Void = { _ in }) -> DictationPipeline {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
            XCTFail("Profile fixtures must not read credentials"); return nil
        }, transcriberBuilder: { ProfileSpeechFixture(id: $0.engineID) })
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
            profiles: profiles, history: history, factory: factory, recorder: recorder,
            recordingPreflight: { asr, _, _, _, _ in try preflight(asr) }, requestMicrophoneAccess: { true })
        pipeline.insertionEnabled = false
        return pipeline
    }

    func cleanUp() {
        TestScratch.removeDefaults(suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct ProfileSpeechFixture: Transcriber {
    let id: String
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: "Profile speech test", engine: id, latencyMs: 0)
    }
}
