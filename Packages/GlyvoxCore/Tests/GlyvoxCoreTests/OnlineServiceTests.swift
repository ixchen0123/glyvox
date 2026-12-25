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
        } catch { XCTAssertEqual(error.localizedDescription, "You haven’t agreed to send speech to Groq. Agree in Glyvox Settings → Online services, or choose a speech model on this iPhone.") }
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

    /// A public address over plain http is refused before the key is read, also after an Agree. Only where asked for: the Mac may use it.
    func testAPublicAddressNeedsHTTPS() async throws {
        let open = LLMConfig(kind: .openAICompatible, baseURL: "http://8.8.8.8:1234/v1", model: "m")
        var facts = EngineSetupFacts(installed: { _ in true }, key: { _ in .saved }, appleIntelligence: { .available }, cliInstalled: { _ in true })
        XCTAssertEqual(facts.refinement(open), .ready)
        facts.checksServerAddress = true
        XCTAssertEqual(facts.refinement(open), .issue(.serverAddress(try XCTUnwrap(OnlineService(open)))))
        let openSpeech = ASRConfig(kind: .openAICompatible, baseURL: open.baseURL, model: "m", language: "en")
        XCTAssertEqual(facts.speech(openSpeech), .issue(.serverAddress(try XCTUnwrap(OnlineService(openSpeech)))))
        // A saved address that is the iPhone itself: agreeing to it would lead nowhere.
        facts.agreed = { _ in false }
        for address in ["http://localhost:1234/v1", "https://127.0.0.1/v1", "http://[::1]:8000/v1"] {
            let here = try XCTUnwrap(OnlineService(LLMConfig(kind: .openAICompatible, baseURL: address, model: "m")))
            XCTAssertEqual(facts.refinement(LLMConfig(kind: .openAICompatible, baseURL: address, model: "m")), .issue(.serverAddress(here)), address)
            XCTAssertEqual(EngineSetupIssue.serverAddress(here).message, "Your server’s address is the iPhone itself. In Glyvox Settings, enter the address it has on the network.")
        }
        facts.agreed = { _ in true }
        XCTAssertEqual(facts.refinement(server), .ready)

        let built = Locked(0)
        func factory(checksServerAddress: Bool) -> EngineFactory {
            EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }, checksServerAddress: checksServerAddress,
                          refinerBuilder: { _ in built.withLock { $0 += 1 }; return nil })
        }
        let refused = await factory(checksServerAddress: true).refiner(for: open)
        do {
            _ = try await XCTUnwrap(refused).refine(RefineRequest(transcript: "hello", profile: RefinementProfile.defaults[0], context: .empty, family: .email, dictionary: []))
            XCTFail("refined")
        } catch { XCTAssertEqual(error.localizedDescription, OwnServerConnection.httpsNeeded) }
        XCTAssertEqual(built.value, 0)
        _ = await factory(checksServerAddress: true).refiner(for: server)
        _ = await factory(checksServerAddress: false).refiner(for: open)
        XCTAssertEqual(built.value, 2)
    }

    /// The Mac passes neither check, so it must keep every service and address it had.
    func testWithoutTheChecksNothingIsRefused() throws {
        let factory = EngineFactory(status: EngineStatus())
        for kind in ASRProviderKind.allCases { XCTAssertNil(factory.refusal(to: OnlineService(ASRConfig(kind: kind))), kind.rawValue) }
        for kind in LLMProviderKind.allCases { XCTAssertNil(factory.refusal(to: OnlineService(LLMConfig(kind: kind))), kind.rawValue) }
        let environment = RecordingPrerequisites.Environment(microphoneAuthorized: false, accessibilityAuthorized: false, devices: [], defaultDeviceID: nil,
                                                             readCredential: { _ in "fixture" }, installed: { _ in true }, appleIntelligenceUnavailable: { nil })
        for address in ["http://localhost:1234/v1", "http://127.0.0.1:8080/v1", "http://[::1]:8000/v1", "http://8.8.8.8:1234/v1"] {
            let asr = ASRConfig(kind: .openAICompatible, baseURL: address, model: "m", language: "en")
            let llm = LLMConfig(kind: .openAICompatible, baseURL: address, model: "m")
            for service in [OnlineService(asr), OnlineService(llm)] { XCTAssertNil(factory.refusal(to: try XCTUnwrap(service)), address) }
            XCTAssertNoThrow(try RecordingPrerequisites.checkEngines(asr: asr, llm: llm, refinementEnabled: true, environment: environment), address)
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

    /// Withdrawing while the service works does not wait for its answer.
    func testWithdrawnWhileTheSpeechIsOnItsWayStopsAndKeepsTheRecording() async throws {
        let kit = try Kit(asr: speech, llm: server), service = try XCTUnwrap(OnlineService(speech))
        kit.agree(service); kit.agree(OnlineService(server))
        try kit.dictation.start()
        XCTAssertFalse(kit.dictation.stopSending(to: service), "nothing is sent while it records")
        XCTAssertEqual(kit.dictation.phase, .recording)
        kit.speechWaits.value = true
        let stopping = Task { await kit.dictation.stop() }
        try await wait { kit.speechCalls.value == 1 }
        XCTAssertFalse(kit.dictation.stopSending(to: try XCTUnwrap(OnlineService(server))), "another service")
        kit.agreed.value = [try XCTUnwrap(OnlineService(server)).id]
        XCTAssertTrue(kit.dictation.stopSending(to: service))
        let stopped = await stopping.value
        XCTAssertNil(stopped)
        XCTAssertEqual(kit.dictation.phase, .idle)
        let kept = try XCTUnwrap(kit.dictation.kept)
        XCTAssertTrue(kept.reason.contains("send speech to Groq"), kept.reason)
        try await wait { kit.interrupted.value == 1 }

        // The same during its retry.
        kit.agree(service)
        let retrying = Task { await kit.dictation.retry() }
        try await wait { kit.speechCalls.value == 2 }
        XCTAssertTrue(kit.dictation.stopSending(to: service))
        let retried = await retrying.value
        XCTAssertNil(retried)
        XCTAssertEqual(kit.dictation.kept?.id, kept.id)
        XCTAssertFalse(kit.dictation.isRetrying)
    }

    func testWithdrawnWhileTheTextIsOnItsWayDeliversTheWordsAsSpoken() async throws {
        let kit = try Kit(asr: speech, llm: server), service = try XCTUnwrap(OnlineService(server))
        kit.agree(OnlineService(speech)); kit.agree(service)
        kit.refinerWaits.value = true
        try kit.dictation.start()
        let stopping = Task { await kit.dictation.stop() }
        try await wait { kit.refinerCalls.value == 1 }
        kit.agreed.withLock { _ = $0.remove(service.id) }
        XCTAssertFalse(kit.dictation.stopSending(to: service))
        let stopped = await stopping.value
        let result = try XCTUnwrap(stopped)
        XCTAssertEqual(result.final, "send the notes to the whole team today")
        XCTAssertEqual(result.refinementError?.contains("send text to"), true, result.refinementError ?? "")
        XCTAssertEqual(kit.interrupted.value, 1)
    }

    private func wait(_ done: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<4_000 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), "still waiting", file: file, line: line)
    }

    // MARK: - Transcribe

    /// Withdrawn during an upload: the job pauses, the list deletes what Soniox already has of every
    /// unfinished transcript, and continuing later starts with a new upload.
    func testWithdrawnDuringAnUploadPausesItAndDeletesTheCopies() async throws {
        let root = TestScratch.directory.appendingPathComponent("OnlineService-\(UUID())")
        let history = try HistoryStore(directory: root)
        defer { try? history.close(); try? FileManager.default.removeItem(at: root) }
        let fileID = "11111111-1111-4111-8111-111111111111", earlierID = "33333333-3333-4333-8333-333333333333"
        let agreed = Locked(true), waits = Locked(true), uploads = Locked<[String?]>([]), handed = Locked<[CloudCopy]>([])
        let runner = MediaJobRunner(history: history, directory: root,
                                    factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }, agreed: { _ in agreed.value }),
                                    credentialReader: { _ in nil }, remoteCleanup: { _ in XCTFail("asked the provider") })
        runner.handsOver = { copies in handed.withLock { $0 += copies }; return true }
        runner.cloudTranscriber = { _, document, checkpoint in
            uploads.withLock { $0.append(document.remoteFileID) }
            if waits.value {
                try await checkpoint(fileID, nil)
                try await Task.sleep(for: .seconds(60))
            }
            return [TranscriptWord(start: 0, end: 1, text: "Hello")]
        }
        let asset = try history.saveRecording(samples: [Float](repeating: 0.125, count: 16_000), source: .meeting)
        let configuration = MediaConfiguration(engine: .soniox), service = try XCTUnwrap(OnlineService(configuration.asr))
        var earlier = try history.createDocument(asset: asset, title: "Earlier", configuration: configuration)
        earlier.stage = .paused; earlier.remoteFileID = earlierID
        earlier = try history.updateDocument(earlier)

        runner.transcribeRecording(asset, configuration: configuration)
        try await wait { runner.document?.remoteFileID == fileID }
        let id = try XCTUnwrap(runner.document?.id)
        // Another service's answer changes nothing here.
        await runner.stopSending(to: try XCTUnwrap(OnlineService(speech)))
        XCTAssertTrue(runner.isBusy)
        agreed.value = false
        await runner.stopSending(to: service)
        XCTAssertFalse(runner.isBusy)
        XCTAssertEqual(try history.document(id: id)?.stage, .paused)
        XCTAssertEqual(Set(handed.value), [CloudCopy(.sonioxFile, fileID), CloudCopy(.sonioxFile, earlierID)])
        for document in [id, earlier.id] { XCTAssertNil(try history.document(id: document)?.remoteFileID) }
        XCTAssertNotNil(history.audioURL(for: asset))

        runner.resume(id: id)
        await runner.finished()
        XCTAssertEqual(uploads.value, [nil], "nothing more is sent")
        agreed.value = true; waits.value = false
        runner.resume(id: id)
        await runner.finished()
        XCTAssertEqual(uploads.value, [nil, nil], "a new upload, not the deleted copy")
        XCTAssertEqual(try history.document(id: id)?.stage, .completed)
    }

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
        XCTAssertEqual(document.issue, "You haven’t agreed to send speech to Soniox. Agree in Glyvox Settings → Online services, or choose a speech model on this iPhone.")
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

private func holdIfAsked(_ waits: Locked<Bool>, _ interrupted: Locked<Int>) async throws {
    guard waits.value else { return }
    do { try await Task.sleep(for: .seconds(60)) } catch { interrupted.withLock { $0 += 1 }; throw error }
}

private struct ConsentSpeech: Transcriber {
    let id: String
    let calls: Locked<Int>
    /// Works until it is cancelled, and then counts itself in `interrupted`.
    var waits = Locked(false), interrupted = Locked(0)
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        calls.withLock { $0 += 1 }
        try await holdIfAsked(waits, interrupted)
        return Transcript(text: "send the notes to the whole team today", language: "en", engine: id, latencyMs: 1)
    }
}

private struct ConsentRefiner: Refiner {
    let id = "fixture-refiner"
    let calls: Locked<Int>
    let waits: Locked<Bool>, interrupted: Locked<Int>
    func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        calls.withLock { $0 += 1 }
        try await holdIfAsked(waits, interrupted)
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
    let speechWaits = Locked(false), refinerWaits = Locked(false), interrupted = Locked(0)
    private let root = TestScratch.directory.appendingPathComponent("consent-\(UUID().uuidString)")
    private let suite = "glyvox.consent.\(UUID().uuidString)"

    init(asr: ASRConfig, llm: LLMConfig) throws {
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = asr
        settings.llm = llm
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in "fixture" },
                                    agreed: { [agreed] service in agreed.withLock { $0.contains(service.id) } },
                                    transcriberBuilder: { [speechCalls, speechWaits, interrupted] in ConsentSpeech(id: $0.engineID, calls: speechCalls, waits: speechWaits, interrupted: interrupted) },
                                    refinerBuilder: { [refinerCalls, refinerWaits, interrupted] _ in ConsentRefiner(calls: refinerCalls, waits: refinerWaits, interrupted: interrupted) })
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
