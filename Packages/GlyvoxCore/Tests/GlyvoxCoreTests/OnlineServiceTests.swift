import XCTest
@testable import GlyvoxCore

/// AD-367: on iPhone nothing leaves the device for a service the person has not agreed to,
/// whichever way the request comes, and refusing never costs a recording.
@MainActor
final class OnlineServiceTests: XCTestCase {
    private let speech = ASRConfig(kind: .groq, model: "whisper-large-v3", language: "en")
    private let server = LLMConfig(kind: .openAICompatible, baseURL: "http://192.168.1.20:1234/v1", model: "m")

    func testWhatCountsAsOneService() throws {
        for kind in ASRProviderKind.allCases { XCTAssertEqual(OnlineService(ASRConfig(kind: kind)) == nil, kind.isLocal, kind.rawValue) }
        for kind in LLMProviderKind.allCases {
            XCTAssertEqual(OnlineService(LLMConfig(kind: kind)) != nil, kind.isCloud || kind == .openAICompatible, kind.rawValue)
        }
        // Speech and text are agreed to separately, and another model is still the same service.
        let groq = try XCTUnwrap(OnlineService(speech))
        XCTAssertNotEqual(groq.id, OnlineService(LLMConfig(kind: .groq, model: "m"))?.id)
        XCTAssertEqual(groq, OnlineService(ASRConfig(kind: .groq, model: "another")))
        XCTAssertEqual(groq.name, "Groq")
        // A server is its address, however the path or the letters change.
        let own = try XCTUnwrap(OnlineService(server))
        XCTAssertEqual(own.name, "http://192.168.1.20:1234")
        XCTAssertEqual(own, OnlineService(LLMConfig(kind: .openAICompatible, baseURL: "HTTP://192.168.1.20:1234/api", model: "x")))
        for other in ["http://192.168.1.20:4321/v1", "http://192.168.1.21:1234/v1", "https://192.168.1.20:1234/v1"] {
            XCTAssertNotEqual(own, OnlineService(LLMConfig(kind: .openAICompatible, baseURL: other, model: "m")), other)
        }
        XCTAssertTrue(own.hasAddress)
        XCTAssertEqual(OnlineService(LLMConfig(kind: .openAICompatible, baseURL: ""))?.hasAddress, false)
        // Saved answers are read back by their ID.
        XCTAssertEqual([groq.id, own.id], ["speech:groq", "refinement:openAICompatible:http://192.168.1.20:1234"])
        for service in [groq, own] { XCTAssertEqual(OnlineService(id: service.id), service) }
        for unknown in ["", "speech", "speech:apple", "speech:later", "summary:groq", "refinement:none", "refinement:groq:http://a", "speech:openAICompatible"] {
            XCTAssertNil(OnlineService(id: unknown), unknown)
        }
    }

    func testTheSetupCheckAsksBeforeTheKeyAndOnlyForWhatIsSent() throws {
        var facts = EngineSetupFacts(installed: { _ in true }, key: { _ in XCTFail("the key was read"); return .missing },
                                     appleIntelligence: { .available }, cliInstalled: { _ in true })
        facts.agreed = { _ in false }
        XCTAssertEqual(facts.speech(speech), .issue(.consentMissing(try XCTUnwrap(OnlineService(speech)))))
        XCTAssertEqual(facts.refinement(server), .issue(.consentMissing(try XCTUnwrap(OnlineService(server)))))
        for local in [ASRConfig(kind: .apple, language: "en"), ASRConfig(kind: .senseVoice, language: "en")] { XCTAssertEqual(facts.speech(local), .ready) }
        for local in [LLMConfig(kind: .none), LLMConfig(kind: .appleIntelligence), LLMConfig(kind: .codex)] { XCTAssertEqual(facts.refinement(local), .ready) }
        // A server without an address has nothing to agree to yet.
        XCTAssertEqual(facts.refinement(LLMConfig(kind: .openAICompatible, baseURL: "", model: "m")), .issue(.refinementEndpoint))
    }

    func testTheFactoryBuildsNoEngineForARefusedService() async throws {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("the key was read"); return nil },
                                    agreed: { _ in false },
                                    transcriberBuilder: { XCTFail("built \($0.engineID)"); return ConsentSpeech(id: $0.engineID, calls: Locked(0)) },
                                    refinerBuilder: { _ in XCTFail("built a refiner"); return nil })
        do {
            _ = try await factory.transcribe([Float](repeating: 0.1, count: 16_000), hints: TranscriptionHints(), config: speech)
            XCTFail("transcribed")
        } catch { XCTAssertEqual(error.localizedDescription, "You haven’t agreed to send speech to Groq. Agree in Glyvox Settings → Online services.") }
        let built = await factory.refiner(for: server)
        let refiner = try XCTUnwrap(built)
        do {
            _ = try await refiner.refine(RefineRequest(transcript: "hello", profile: RefinementProfile.defaults[0], context: .empty, family: .email, dictionary: []))
            XCTFail("refined")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "You haven’t agreed to send text to http://192.168.1.20:1234. Agree in Glyvox Settings → Online services, or turn refinement off.")
        }
    }

    // MARK: - Dictation

    /// Services chosen by an earlier version: the choice stays, and nothing records or is sent until the answer.
    func testAnEarlierChoiceWaitsForTheAnswer() async throws {
        let kit = try Kit(asr: speech, llm: server)
        XCTAssertThrowsError(try kit.dictation.start())
        XCTAssertEqual(kit.dictation.phase, .idle)
        let problem = try XCTUnwrap(kit.dictation.setupProblem())
        XCTAssertEqual(problem.page, .onlineServices)
        XCTAssertTrue(problem.message.contains("send speech to Groq"), problem.message)

        kit.agree(OnlineService(speech))
        XCTAssertTrue(try XCTUnwrap(kit.dictation.readinessIssue()).contains("send text to http://192.168.1.20:1234"))
        kit.agree(OnlineService(server))
        XCTAssertNil(kit.dictation.setupProblem())
        try kit.dictation.start()
        let result = await kit.dictation.stop()
        XCTAssertEqual(result?.final, "Send the notes to the whole team today.")
        XCTAssertEqual(kit.settings.asr.kind, .groq)
        XCTAssertEqual(kit.settings.llm.baseURL, server.baseURL)
    }

    func testWithdrawnWhileRecordingKeepsTheRecordingAndTheRetryAsksTheSame() async throws {
        let kit = try Kit(asr: speech, llm: server)
        kit.agree(OnlineService(speech)); kit.agree(OnlineService(server))
        try kit.dictation.start()
        kit.agreed.value = []
        let stopped = await kit.dictation.stop()
        XCTAssertNil(stopped)
        XCTAssertEqual(kit.speechCalls.value, 0)
        let kept = try XCTUnwrap(kit.dictation.kept)
        XCTAssertTrue(kept.reason.contains("send speech to Groq"), kept.reason)

        // With only the speech agreed to, a retry sends neither: its text could not be refined.
        kit.agree(OnlineService(speech))
        let refused = await kit.dictation.retry()
        XCTAssertNil(refused)
        XCTAssertEqual(kit.speechCalls.value, 0)
        XCTAssertEqual(kit.dictation.kept?.id, kept.id)
        XCTAssertTrue(try XCTUnwrap(kit.dictation.kept?.reason).contains("send text to"))
        XCTAssertEqual(kit.dictation.phase, .idle)
        XCTAssertFalse(kit.dictation.isRetrying)

        kit.agree(OnlineService(server))
        let result = await kit.dictation.retry()
        XCTAssertEqual(result?.final, "Send the notes to the whole team today.")
        XCTAssertNil(kit.dictation.kept)
    }

    /// Speech is done when the answer for the text is withdrawn, so the words arrive as spoken.
    func testWithdrawnRefinementDeliversTheWordsAsSpoken() async throws {
        let kit = try Kit(asr: speech, llm: server)
        kit.agree(OnlineService(speech)); kit.agree(OnlineService(server))
        try kit.dictation.start()
        kit.agreed.withLock { [server] in _ = $0.remove(OnlineService(server)!.id) }
        let stopped = await kit.dictation.stop()
        let result = try XCTUnwrap(stopped)
        XCTAssertEqual(result.final, "send the notes to the whole team today")
        XCTAssertTrue(try XCTUnwrap(result.refinementError).contains("send text to"))
        XCTAssertEqual(kit.refinerCalls.value, 0)
    }

    // MARK: - Transcribe

    /// Soniox receives long recordings without the factory. A refused one stays, resumes once agreed
    /// to, and its copy can still be deleted after the answer was withdrawn.
    func testTranscribeKeepsARefusedRecordingAndStillDeletesItsCopy() async throws {
        let root = TestScratch.directory.appendingPathComponent("OnlineService-\(UUID())")
        let history = try HistoryStore(directory: root)
        defer { try? history.close(); try? FileManager.default.removeItem(at: root) }
        let agreed = Locked(false), uploads = Locked(0), cleanups = Locked(0)
        let runner = MediaJobRunner(history: history, directory: root,
                                    factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }, agreed: { _ in agreed.value }),
                                    credentialReader: { _ in nil }, remoteCleanup: { _ in cleanups.withLock { $0 += 1 } })
        runner.cloudTranscriber = { _, _, _ in
            uploads.withLock { $0 += 1 }
            return [TranscriptWord(start: 0, end: 1, text: "Hello")]
        }
        let asset = try history.saveRecording(samples: [Float](repeating: 0.125, count: 16_000), source: .meeting)
        runner.transcribeRecording(asset, configuration: .init(engine: .soniox))
        await runner.finished()
        let id = try XCTUnwrap(runner.document?.id)
        var document = try XCTUnwrap(history.document(id: id))
        XCTAssertEqual(uploads.value, 0)
        XCTAssertEqual(document.stage, .failed)
        XCTAssertEqual(document.issue, "You haven’t agreed to send speech to Soniox. Agree in Glyvox Settings → Online services.")
        XCTAssertNotNil(history.audioURL(for: asset))

        agreed.value = true
        runner.resume(id: id)
        await runner.finished()
        document = try XCTUnwrap(history.document(id: id))
        XCTAssertEqual(uploads.value, 1)
        XCTAssertEqual(document.stage, .completed)

        agreed.value = false
        document.remoteFileID = "11111111-1111-4111-8111-111111111111"
        _ = try history.updateDocument(document)
        try await runner.cleanRemote(documentID: id)
        XCTAssertEqual(cleanups.value, 1)
        XCTAssertNil(try history.document(id: id)?.remoteFileID)
    }
}

// MARK: - Fixtures

private struct ConsentSpeech: Transcriber {
    let id: String
    let calls: Locked<Int>
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        calls.withLock { $0 += 1 }
        return Transcript(text: "send the notes to the whole team today", language: "en", engine: id, latencyMs: 1)
    }
}

private struct ConsentRefiner: Refiner {
    let id = "fixture-refiner"
    let calls: Locked<Int>
    func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        calls.withLock { $0 += 1 }
        return RefineResult(text: "Send the notes to the whole team today.", engine: id, latencyMs: 1, promptVersion: "test")
    }
}

/// Unchecked: driven only by the MainActor flow under test.
private final class ConsentRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.1, count: 16_000 * 4) }
    func cancel() { isRecording = false }
}

@MainActor
private final class Kit {
    let settings: AppSettings
    let dictation: MobileDictation
    let agreed = Locked<Set<String>>([])
    let speechCalls = Locked(0), refinerCalls = Locked(0)
    private let root = TestScratch.directory.appendingPathComponent("consent-\(UUID().uuidString)")
    private let suite = "glyvox.consent.\(UUID().uuidString)"

    init(asr: ASRConfig, llm: LLMConfig) throws {
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = asr
        settings.llm = llm
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in "fixture" },
                                    agreed: { [agreed] service in agreed.withLock { $0.contains(service.id) } },
                                    transcriberBuilder: { [speechCalls] in ConsentSpeech(id: $0.engineID, calls: speechCalls) },
                                    refinerBuilder: { [refinerCalls] _ in ConsentRefiner(calls: refinerCalls) })
        dictation = MobileDictation(settings: settings, profiles: ProfileStore(directory: root),
                                    dictionary: DictionaryStore(directory: root), factory: factory,
                                    history: nil, recorder: ConsentRecorder(), environment: {
            RecordingPrerequisites.Environment(
                microphoneAuthorized: true, accessibilityAuthorized: false,
                devices: [Microphone(id: 1, uid: "fixture", name: "Fixture")], defaultDeviceID: 1,
                readCredential: { _ in "fixture" }, installed: { _ in true }, appleIntelligenceUnavailable: { nil })
        })
    }

    func agree(_ service: OnlineService?) {
        guard let id = service?.id else { return }
        agreed.withLock { _ = $0.insert(id) }
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: root)
        TestScratch.removeDefaults(suite)
    }
}
