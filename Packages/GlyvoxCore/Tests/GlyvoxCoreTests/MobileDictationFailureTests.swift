import XCTest
@testable import GlyvoxCore

/// What the iPhone flow says when a stage fails (AD-312): Glyvox's own words first, the
/// system's last, and never a dictation that is quietly missing from History.
@MainActor
final class MobileDictationFailureTests: XCTestCase {
    func testAFailedStageSaysWhatHappenedAndKeepsTheSystemsWordsLast() async throws {
        do { // SpeechOnThisDevice
            let dictation = try Setup(speech: { throw NSError(domain: "com.apple.coreml", code: 7) }).dictation
            try dictation.start()
            let result = await dictation.stop()
            XCTAssertNil(result)
            XCTAssertEqual(dictation.kept?.reason, "The model couldn’t run. Try again or choose another model in Models. (com.apple.coreml 7)")
        }

        do { // SpeechOnline, whose error already explains itself
            let dictation = try Setup(asr: ASRConfig(kind: .openAI, model: "gpt-transcribe"),
                                      speech: { throw TranscriberError.http(status: 401, body: "") }).dictation
            try dictation.start()
            _ = await dictation.stop()
            XCTAssertEqual(dictation.kept?.reason, "The speech provider rejected the API key. Check it in Models. (HTTP 401)")
        }

        do { // AnEngineThatStopsKeepsTheRecordingToo
            let dictation = try Setup(speech: { throw CancellationError() }).dictation
            try dictation.start()
            _ = await dictation.stop()
            XCTAssertEqual(dictation.kept?.reason, "The speech model stopped before it finished.")
        }

        do { // RefinementKeepsTheWords
            let setup = try Setup(llm: LLMConfig(kind: .openAI, model: "fixture"), refine: { throw URLError(.notConnectedToInternet) })
            try setup.dictation.start()
            let stopped = await setup.dictation.stop()
            let result = try XCTUnwrap(stopped)
            XCTAssertEqual(result.final, "send the notes to the whole team today")
            XCTAssertEqual(result.refinementError, "Could not reach the provider. Check your internet connection and try again.")
        }
    }

    func testADictationMissingFromHistorySaysSoUntilOneIsSaved() async throws {
        let setup = try Setup(speech: { "hello" })
        func dictate() async throws -> MobileDictationResult {
            try setup.dictation.start()
            let result = await setup.dictation.stop()
            return try XCTUnwrap(result)
        }
        let saved = try await dictate()
        XCTAssertNotNil(setup.dictation.record(saved, delivery: .copied))
        XCTAssertNil(setup.dictation.unsaved)

        try setup.history.close()
        let lost = try await dictate()
        XCTAssertNil(setup.dictation.record(lost, delivery: .copied))
        let unsaved = try XCTUnwrap(setup.dictation.unsaved)
        XCTAssertEqual(unsaved.id, lost.id)
        let words = "This dictation isn’t saved in History. Copy the text before you dictate again or close Glyvox."
        XCTAssertTrue(unsaved.reason.hasPrefix(words + " ("), unsaved.reason)

        // A History that never opened saves nothing either.
        let closed = try Setup(speech: { "hello" }, opensHistory: false)
        try closed.dictation.start()
        let stopped = await closed.dictation.stop()
        XCTAssertNil(closed.dictation.record(try XCTUnwrap(stopped), delivery: .shown))
        XCTAssertEqual(closed.dictation.unsaved?.reason, words)
    }
}

// MARK: - Fixtures

private struct FailingSpeech: Transcriber {
    let id: String
    let work: @Sendable () throws -> String
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: try work(), language: "en", engine: id, latencyMs: 1)
    }
}

private struct FailingRefiner: Refiner {
    let id = "fixture-refiner"
    let work: @Sendable () throws -> String
    func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        RefineResult(text: try work(), engine: id, latencyMs: 1, promptVersion: "test")
    }
}

/// Unchecked: driven only by the MainActor flow under test.
private final class ToneRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.1, count: 16_000) }
    func cancel() { isRecording = false }
}

@MainActor
private final class Setup {
    let history: HistoryStore
    let dictation: MobileDictation
    private let root = TestScratch.directory.appendingPathComponent("mobile-failures-\(UUID().uuidString)")
    private let suite = "glyvox.mobile-failures.\(UUID().uuidString)"

    init(asr: ASRConfig = ASRConfig(kind: .apple), llm: LLMConfig = LLMConfig(kind: .none),
         speech: @escaping @Sendable () throws -> String = { "send the notes to the whole team today" },
         refine: @escaping @Sendable () throws -> String = { "" }, opensHistory: Bool = true) throws {
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = asr
        settings.llm = llm
        history = try HistoryStore(directory: root)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in "fixture" },
                                    transcriberBuilder: { FailingSpeech(id: $0.engineID, work: speech) },
                                    refinerBuilder: { _ in FailingRefiner(work: refine) })
        dictation = MobileDictation(settings: settings, profiles: ProfileStore(directory: root),
                                    dictionary: DictionaryStore(directory: root), factory: factory,
                                    history: opensHistory ? history : nil, recorder: ToneRecorder(), environment: {
            RecordingPrerequisites.Environment(
                microphoneAuthorized: true, accessibilityAuthorized: false,
                devices: [Microphone(id: 1, uid: "fixture", name: "Fixture")], defaultDeviceID: 1,
                readCredential: { _ in "fixture" }, installed: { _ in true }, appleIntelligenceUnavailable: { nil })
        })
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: root)
        TestScratch.removeDefaults(suite)
    }
}
