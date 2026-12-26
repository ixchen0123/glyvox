#if os(macOS)
import Observation
import XCTest
@testable import GlyvoxCore

@MainActor
final class TranscriptionQueueTests: XCTestCase {
    @MainActor @Observable final class Gate { var open = true }

    /// A delay that ends only when the test says so.
    @MainActor private final class ManualDelay {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        var count: Int { waiting.count }
        func wait() async { await withCheckedContinuation { waiting.append($0) } }
        func fire() { let all = waiting; waiting = []; all.forEach { $0.resume() } }
    }

    @MainActor private final class Fixture {
        let root: URL
        let history: HistoryStore
        let factory: EngineFactory
        let settings: AppSettings
        let dictionary: DictionaryStore
        let profiles: ProfileStore
        let gate = Gate()
        /// Closed while what holds the queue back needs it to stop at once.
        let patience = Gate()
        let clock = Locked(Date())
        /// Of the queue made last.
        weak var runner: MediaJobRunner?
        init(root: URL, suite: String, factory: EngineFactory) throws {
            self.root = root; self.factory = factory
            history = try HistoryStore(directory: root)
            settings = AppSettings(defaults: TestScratch.defaults(suite))
            settings.asr = ASRConfig(kind: .parakeet, language: "en")
            settings.llm = LLMConfig(kind: .none)
            dictionary = DictionaryStore(directory: root)
            profiles = ProfileStore(directory: root)
        }
    }

    private struct Speech: Transcriber {
        let id = "queue-speech"
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            Transcript(text: "glide vox \(hints.language ?? "auto")", engine: id, latencyMs: 1)
        }
    }
    private struct Cleanup: Refiner {
        let id = "queue-cleanup"
        func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            RefineResult(text: request.transcript + " [\(request.profile.name)]", engine: id, latencyMs: 1, promptVersion: "test")
        }
    }

    /// An online service that the test answers by hand. It reports its upload as `TranscriptionHTTP`
    /// does; `ProviderTransportTests` checks that with real requests.
    private struct OnlineSpeech: Transcriber {
        enum Answer { case text(String), refusal, refuse(Int, retryAfter: TimeInterval? = nil), moreAudio }
        let id = "queue-online"
        /// Whether the whole recording leaves this Mac.
        let sendsAll = Locked(true)
        /// Whether a dictation, which reports no upload, meets a rate limit.
        let refusesDictation = Locked(false)
        let uploads = Locked(0), stopped = Locked(0)
        let answers = Locked<[Answer]>([])
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            if SpeechUploads.current == nil, refusesDictation.value { throw TranscriberError.http(status: 429, body: "") }
            let current = SpeechUploads.current, request = try current?.begin()
            defer { if let request { current?.ended(request) } }
            if sendsAll.value, let request { current?.sent(request) }
            uploads.withLock { $0 += 1 }
            do {
                while true {
                    let answer: Answer? = answers.withLock { $0.isEmpty ? nil : $0.removeFirst() }
                    switch answer {
                    case .text(let text)?: return Transcript(text: text, engine: id, latencyMs: 1)
                    case .refusal?: throw TranscriberError.http(status: 500, body: "")
                    case .refuse(let status, let retryAfter)?:
                        if let request, [401, 402, 403, 429].contains(status) { current?.isFree(request) }
                        current?.asksToWait(retryAfter)
                        throw TranscriberError.http(status: status, body: "")
                    case .moreAudio?: if let next = try current?.begin() { current?.ended(next) }
                    case nil: try await Task.sleep(for: .milliseconds(5))
                    }
                }
            } catch let error as CancellationError {
                stopped.withLock { $0 += 1 }
                throw error
            }
        }
    }
    private static let groq = ASRConfig(kind: .groq)

    private func fixture(speech: any Transcriber = Speech()) throws -> Fixture {
        let suite = "transcription-queue-\(UUID())"
        let root = TestScratch.directory.appendingPathComponent(suite)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("Read a credential"); return nil },
                                    transcriberBuilder: { _ in speech }, refinerBuilder: { _ in Cleanup() })
        let fixture = try Fixture(root: root, suite: suite, factory: factory)
        let history = fixture.history
        addTeardownBlock {
            try history.close()
            try? FileManager.default.removeItem(at: root)
            TestScratch.removeDefaults(suite)
        }
        return fixture
    }

    private typealias Decode = MediaJobRunner.WindowDecoder

    /// The expiry timer asks for an hour and never fires here.
    private func queue(_ f: Fixture, decode: @escaping Decode = { _, _, _ in [] },
                       resolve: (@MainActor (TranscriptionJobOptions) async throws -> MediaRequest)? = nil,
                       speakers: @escaping MediaJobRunner.SpeakerDecoder = { _, _ in [] },
                       delay: @escaping @Sendable () async -> Void = {}) -> TranscriptionQueue {
        let runner = MediaJobRunner(history: f.history, directory: f.root, factory: f.factory,
                                    credentialReader: { _ in XCTFail("Read a credential"); return nil },
                                    windowDecoder: decode, speakerDecoder: speakers)
        f.runner = runner
        let gate = f.gate, patience = f.patience, clock = f.clock
        return TranscriptionQueue(history: f.history, directory: f.root, runner: runner,
            resolve: resolve ?? { _ in MediaRequest(configuration: MediaConfiguration(identifySpeakers: false)) },
            allowed: { gate.open }, awaitsAnswer: { patience.open }, now: { clock.value }, sleep: { duration in
                if duration > .seconds(60) { try await Task.sleep(for: .seconds(3600)) } else { await delay() }
            })
    }

    private func stage(_ queue: TranscriptionQueue, _ name: String, seconds: Double = 1) throws -> TranscriptionQueue.Input {
        try queue.prepareInputsDirectory()
        let staged = UUID().uuidString + ".wav"
        try WAVEncoder.encode(samples: Array(repeating: 0.125, count: Int(seconds * 16_000)))
            .write(to: queue.inputsDirectory.appendingPathComponent(staged))
        return .staged(staged, name: name, output: "out/" + (name as NSString).deletingPathExtension)
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(45)
        while !condition() {
            guard Date() < deadline else { XCTFail("Timeout: \(what)"); throw MediaError.busy }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private let options = TranscriptionJobOptions(profileID: RefinementProfile.cleanID, timestamps: true)
    private func states(_ queue: TranscriptionQueue, _ id: String) -> [TranscriptionItem.State] {
        queue.job(id)?.items.map(\.state) ?? []
    }

    // MARK: -

    func testAFileWithoutAudioFailsWithItsReason() async throws {
        let f = try fixture()
        let queue = queue(f, decode: { _, offset, _ in [.init(start: offset, end: offset + 1, text: "Words")] })
        queue.start()
        let input = try stage(queue, "notes.wav")
        for file in try FileManager.default.subpathsOfDirectory(atPath: f.root.path) where file.hasSuffix(".wav") {
            try Data("not audio".utf8).write(to: f.root.appendingPathComponent(file))
        }
        let job = try queue.submit([input], options: options)
        try await until("failure") { queue.job(job.id)?.isFinished == true }
        let error = try XCTUnwrap(queue.job(job.id)?.items[0].error)
        XCTAssertEqual(error.media, .invalidAudio)
        XCTAssertEqual(error.code, .unsupported)
        XCTAssertEqual(try JSONDecoder().decode(TranscriptionItemError.self, from: JSONEncoder().encode(error)), error)
        // A job saved before the reason was kept still opens.
        let old = try JSONDecoder().decode(TranscriptionItemError.self, from: Data(#"{"code":"internal","message":"Old"}"#.utf8))
        XCTAssertNil(old.media)
    }

    func testFilesRunInOrderAndOneFailureLeavesTheOthers() async throws {
        let f = try fixture()
        let running = Locked(0), broken = Locked(true)
        let queue = queue(f, decode: { samples, offset, _ in
            XCTAssertEqual(running.withLock { $0 += 1; return $0 }, 1, "One file at a time")
            defer { running.withLock { $0 -= 1 } }
            if samples.count == 32_000, broken.value { throw TranscriberError.invalidResponse }
            return [.init(start: offset, end: offset + 1, text: "Words")]
        })
        XCTAssertThrowsError(try queue.submit([.staged("a.wav", name: "a.wav")], options: options), "Not started")
        queue.start()
        let job = try queue.submit([stage(queue, "One.m4a"), stage(queue, "Two.m4a", seconds: 2), stage(queue, "Three.m4a")], options: options)
        XCTAssertEqual(queue.remainingCount, 3)
        try await until("batch") { queue.job(job.id)?.isFinished == true && queue.activity == nil }
        XCTAssertEqual(states(queue, job.id), [.done, .failed, .done])
        let items = try XCTUnwrap(queue.job(job.id)?.items)
        XCTAssertEqual(items[1].error?.code, .failed)
        XCTAssertFalse(items[1].error?.message.isEmpty ?? true)
        XCTAssertEqual(try queue.document(jobID: job.id, itemID: items[0].id).title, "One", "Titles use the original name")
        XCTAssertThrowsError(try queue.document(jobID: job.id, itemID: items[1].id))
        XCTAssertNil(items[0].input)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: queue.inputsDirectory.path).count, 1,
                       "Only the failed file keeps its staged copy")

        broken.withLock { $0 = false }
        try queue.retry(jobID: job.id)
        try await until("retry") { queue.job(job.id)?.isFinished == true && queue.activity == nil }
        XCTAssertEqual(states(queue, job.id), [.done, .done, .done])
        XCTAssertEqual(queue.job(job.id)?.items[1].documentID, items[1].documentID, "A retry continues the same transcript")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: queue.inputsDirectory.path).isEmpty)
        try queue.remove(jobID: job.id)
        XCTAssertTrue(queue.jobs.isEmpty)
        XCTAssertEqual(try f.history.documents().count, 3, "Removing a job keeps its transcripts")
    }

    func testDictationStopsAtTheCheckpointAndTheFileContinuesAfterwards() async throws {
        let f = try fixture()
        let offsets = Locked<[Double]>([])
        let delay = ManualDelay()
        let queue = queue(f, decode: { _, offset, _ in
            let seen = offsets.withLock { $0.append(offset); return $0.count }
            if seen == 2 { try await Task.sleep(for: .seconds(60)); XCTFail("The interrupted window must not finish") }
            return [.init(start: offset, end: offset + 1, text: " w\(Int(offset))")]
        }, delay: { await delay.wait() })
        queue.start()
        let job = try queue.submit([stage(queue, "Long.wav", seconds: 40)], options: options)
        try await until("second window") { offsets.value.count == 2 }
        let documentID = try XCTUnwrap(queue.activity?.documentID)
        XCTAssertTrue(queue.owns(documentID: documentID))

        f.gate.open = false
        try await until("pause") { states(queue, job.id) == [.paused] }
        XCTAssertTrue(queue.isWaiting)
        let saved = try XCTUnwrap(f.history.document(id: documentID))
        XCTAssertEqual(saved.stage, .paused)
        XCTAssertGreaterThan(saved.completedSeconds, 0)

        // A second dictation right after the first does not restart the batch.
        f.gate.open = true
        try await until("resume delay") { delay.count == 1 }
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        delay.fire()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(offsets.value.count, 2)
        f.gate.open = true
        try await until("second resume delay") { delay.count == 1 }
        delay.fire()
        try await until("finish") { states(queue, job.id) == [.done] }
        XCTAssertEqual(offsets.value[2], offsets.value[1], "Only the unfinished window runs again")
        XCTAssertEqual(offsets.value.count, 3)
        let document = try queue.document(jobID: job.id, itemID: job.items[0].id)
        XCTAssertEqual(document.id, documentID)
        XCTAssertEqual(document.words.count, 2)
        XCTAssertEqual(try f.history.documents().count, 1)
    }

    // MARK: - A section its online service already has (AD-423)

    /// One text-only file that has been sent to `speech`.
    private func sendFile(_ f: Fixture, _ speech: OnlineSpeech, config: ASRConfig = TranscriptionQueueTests.groq, refine: Bool = false, seconds: Double = 1,
                          delay: ManualDelay, prepare: ((LLMConfig) async throws -> RefinementPreparationBackend)? = nil)
        async throws -> (queue: TranscriptionQueue, job: TranscriptionJob) {
        f.settings.llm = LLMConfig(kind: .openAI, model: "fixture-model")
        let pipeline = DictationPipeline(settings: f.settings, dictionary: f.dictionary, profiles: f.profiles, history: f.history,
            factory: f.factory, requestMicrophoneAccess: { XCTFail("Asked for the microphone"); return false })
        pipeline.mediaPreflight = { _, _, _ in }
        pipeline.prepareRefinement = prepare
        let queue = queue(f, resolve: { [pipeline] in try await pipeline.mediaRequest(for: $0) }, delay: { await delay.wait() })
        queue.start()
        let job = try queue.submit([stage(queue, "Online.wav", seconds: seconds)], options: .init(profileID: RefinementProfile.cleanID,
            speechModel: ProfileSpeechModel(config: config), refine: refine))
        try await until("upload") { speech.uploads.value == 1 }
        return (queue, job)
    }

    /// The provider is paid once, and the dictation gets the refinement model to itself.
    func testADictationLetsAServiceFinishTheSectionItHas() async throws {
        let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
        let prepared = Locked(0), discarded = Locked(0)
        let (queue, job) = try await sendFile(f, speech, refine: true, delay: delay, prepare: { _ in
            guard prepared.withLock({ $0 += 1; return $0 }) == 1 else { return .unmanaged }
            do { try await Task.sleep(for: .seconds(3600)) } catch { discarded.withLock { $0 += 1 }; throw error }
            return .unmanaged
        })
        try await until("the refinement model is prepared") { prepared.value == 1 }
        f.gate.open = false
        try await until("the refinement model is let go") { discarded.value == 1 }
        // A second dictation meanwhile neither stops the section nor sends it again.
        f.gate.open = true
        try await Task.sleep(for: .milliseconds(50))
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(states(queue, job.id), [.running])
        XCTAssertEqual(speech.stopped.value, 0)

        // Only its words are saved while the dictation goes on.
        speech.answers.value = [.text("Please check glide vox today")]
        try await until("pause") { states(queue, job.id) == [.paused] }
        let paused = try XCTUnwrap(f.history.documents().first)
        XCTAssertEqual(paused.originalText, "Please check glide vox today")
        XCTAssertEqual(paused.stage, .paused)
        XCTAssertNotNil(paused.unrefinedTurn)
        XCTAssertEqual(paused.issue, TranscriptDocument.pausedNotice)
        XCTAssertEqual(delay.count, 0, "The dictation is not over")

        f.gate.open = true
        try await until("resume delay") { delay.count == 1 }
        delay.fire()
        try await until("finish") { states(queue, job.id) == [.done] }
        XCTAssertEqual(try f.history.documents().map(\.text), ["Please check glide vox today [Clean]"])
        XCTAssertEqual(speech.uploads.value, 1, "The audio is sent once")
    }

    func testAnAnswerAfterTheDictationStillWaitsForTheNextOne() async throws {
        let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
        let (queue, job) = try await sendFile(f, speech, refine: true, delay: delay)
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        f.gate.open = true
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(delay.count, 0, "The file has not stopped, so nothing resumes")
        speech.answers.value = [.text("Please check the notes today")]
        try await until("resume delay") { delay.count == 1 }
        XCTAssertEqual(states(queue, job.id), [.paused])
        delay.fire()
        try await until("finish") { states(queue, job.id) == [.done] }
        XCTAssertEqual(speech.uploads.value, 1)
    }

    func testTheLastSectionFinishesItsFileDuringTheDictationAndTheNextFileWaits() async throws {
        let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
        let (queue, job) = try await sendFile(f, speech, delay: delay)
        let next = try queue.submit([stage(queue, "Next.wav")], options: job.options)
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        speech.answers.value = [.text("Words")]
        try await until("finish") { states(queue, job.id) == [.done] }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(states(queue, next.id), [.queued])
        XCTAssertEqual(speech.uploads.value, 1)
        f.gate.open = true
        try await until("resume delay") { delay.count == 1 }
        speech.answers.value = [.text("More words")]
        delay.fire()
        try await until("next file") { states(queue, next.id) == [.done] }
        XCTAssertEqual(speech.uploads.value, 2)
    }

    func testTheNextSectionIsNotSentDuringTheDictation() async throws {
        let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
        let (queue, job) = try await sendFile(f, speech, seconds: 625, delay: delay)
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        speech.answers.value = [.text("First")]
        try await until("pause") { states(queue, job.id) == [.paused] }
        XCTAssertEqual(speech.uploads.value, 1)
        XCTAssertGreaterThan(try XCTUnwrap(f.history.documents().first).completedSeconds, 500)
        f.gate.open = true
        try await until("resume delay") { delay.count == 1 }
        speech.answers.value = [.text("Second")]
        delay.fire()
        try await until("finish") { states(queue, job.id) == [.done] }
        XCTAssertEqual(try f.history.documents().first?.turns.map(\.originalText), ["First", "Second"])
        XCTAssertEqual(speech.uploads.value, 2)
    }

    /// What has not all been sent stops at once. So does a server the person chose, which may be the
    /// one the dictation needs.
    func testADictationStopsWhatItsServiceDoesNotHaveYet() async throws {
        let own = ASRConfig(kind: .openAICompatible, baseURL: "https://speech.example.com/v1", model: "fixture")
        for (config, sendsAll) in [(Self.groq, false), (own, true)] {
            let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
            speech.sendsAll.value = sendsAll
            let (queue, job) = try await sendFile(f, speech, config: config, delay: delay)
            f.gate.open = false
            try await until("pause") { states(queue, job.id) == [.paused] }
            XCTAssertEqual(speech.stopped.value, 1)
            f.gate.open = true
            try await until("resume delay") { delay.count == 1 }
            speech.answers.value = [.text("Words")]
            delay.fire()
            try await until("finish") { states(queue, job.id) == [.done] }
            XCTAssertEqual(speech.uploads.value, 2)
        }
    }

    /// A long answer cut short makes some services want the audio again in halves. That waits.
    func testAServiceThatNeedsMoreAudioWaitsForTheDictation() async throws {
        let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
        let (queue, job) = try await sendFile(f, speech, delay: delay)
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        speech.answers.value = [.moreAudio]
        try await until("pause") { states(queue, job.id) == [.paused] }
        XCTAssertNil(queue.job(job.id)?.items[0].error)
        f.gate.open = true
        try await until("resume delay") { delay.count == 1 }
        speech.answers.value = [.moreAudio, .text("Words")]
        delay.fire()
        try await until("finish") { states(queue, job.id) == [.done] }
    }

    /// Only a person sends it again: the provider may have charged for it.
    func testAServiceThatFailsDuringTheDictationIsNotAskedAgain() async throws {
        let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
        let (queue, job) = try await sendFile(f, speech, delay: delay)
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        speech.answers.value = [.refusal]
        try await until("failure") { states(queue, job.id) == [.failed] }
        XCTAssertFalse(try XCTUnwrap(queue.job(job.id)?.items[0].error).message.isEmpty)
        f.gate.open = true
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(delay.count, 0)
        XCTAssertEqual(states(queue, job.id), [.failed])
        XCTAssertEqual(speech.uploads.value, 1)
    }

    /// AD-431: the queue learns what the service answered, how long to wait and whether it may charge.
    func testAFailureKeepsWhatTheServiceAnswered() async throws {
        let own = ASRConfig(kind: .openAICompatible, baseURL: "https://speech.example.com/v1", model: "fixture")
        for (config, status) in [(Self.groq, 429), (Self.groq, 503), (own, 429), (own, 503)] {
            let speech = OnlineSpeech(), f = try fixture(speech: speech)
            let (queue, job) = try await sendFile(f, speech, config: config, delay: ManualDelay())
            speech.answers.value = [.refuse(status, retryAfter: 12)]
            try await until("failure") { states(queue, job.id) == [.failed] }
            let runner = try XCTUnwrap(f.runner)
            guard case .failed(let error as MediaDictationFailure)? = runner.outcome,
                  case TranscriberError.http(status, _)? = error.cause else { XCTFail("\(String(describing: runner.outcome))"); continue }
            XCTAssertEqual(runner.mayHaveCharged, status == 503, "\(config.kind) \(status)")
            XCTAssertEqual(runner.retryAfter, 12)
        }
    }

    /// Quitting while the failure is being saved made it a pause, and the audio was sent again.
    func testAFailureThatIsStillBeingSavedIsNoPause() async throws {
        let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
        let (queue, job) = try await sendFile(f, speech, delay: delay)
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        let isHeld = Locked(false), release = DispatchSemaphore(value: 0), database = f.history.dbQueue
        defer { release.signal() }
        DispatchQueue(label: "test.history-holder").async {
            try? database.write { _ in
                isHeld.value = true
                _ = release.wait(timeout: .now() + 60)
            }
        }
        try await until("History is held") { isHeld.value }
        speech.answers.value = [.refusal]
        try await until("the failure") { if case .failed? = f.runner?.outcome { true } else { false } }
        XCTAssertEqual(states(queue, job.id), [.running], "It is not saved yet")

        let isStopping = Locked(false)
        let quitting = Task { isStopping.value = true; await queue.suspendWork() }
        try await until("the queue is stopped") { isStopping.value }
        release.signal()
        await quitting.value
        XCTAssertEqual(states(queue, job.id), [.failed])
        XCTAssertEqual(try f.history.documents().first?.stage, .failed)
        queue.resumeWork()
        f.gate.open = true
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(delay.count, 0)
        XCTAssertEqual(speech.uploads.value, 1)
    }

    /// Everything but a dictation or a recording ends the wait at once, without an answer.
    func testTheWaitForAServiceEndsAtOnce() async throws {
        enum End: CaseIterable { case quit, cleanup, windowWork, windowJob, person }
        for end in End.allCases {
            let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
            let (queue, job) = try await sendFile(f, speech, delay: delay)
            f.gate.open = false
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(states(queue, job.id), [.running], "\(end)")
            // The test's own limit: without an end, these calls would wait for the service.
            let watchdog = Task { try await Task.sleep(for: .seconds(20)); speech.answers.value = [.text("Too late")] }
            defer { watchdog.cancel() }
            switch end {
            case .quit: await queue.suspendWork()
            // Removing history or audio and Reset all begin with this.
            case .cleanup: await queue.beginDataMaintenance()
            case .windowWork:
                let ran = await queue.runFirst { XCTFail("The dictation goes on") }
                XCTAssertFalse(ran)
            case .windowJob: f.patience.open = false
            case .person: try queue.cancel(jobID: job.id)
            }
            let expected: TranscriptionItem.State = end == .person ? .cancelled : .paused
            try await until("\(end)") { states(queue, job.id) == [expected] }
            XCTAssertEqual(speech.stopped.value, 1, "\(end)")
            XCTAssertEqual(speech.uploads.value, 1, "\(end)")
            XCTAssertEqual(try f.history.documents().first?.turns.count, 0, "\(end)")
        }
    }

    /// A provider that refuses the dictation, for example with a rate limit, says nothing about the
    /// section. The dictation keeps its recording.
    func testADictationRefusedByTheSameServiceLeavesTheSection() async throws {
        let speech = OnlineSpeech(), f = try fixture(speech: speech), delay = ManualDelay()
        let (queue, job) = try await sendFile(f, speech, delay: delay)
        f.gate.open = false
        try await Task.sleep(for: .milliseconds(50))
        speech.refusesDictation.value = true
        f.settings.asr = Self.groq
        f.settings.llm = LLMConfig(kind: .none)
        let dictation = DictationPipeline(settings: f.settings, dictionary: f.dictionary, profiles: f.profiles, history: f.history,
            factory: f.factory, requestMicrophoneAccess: { XCTFail("Asked for the microphone"); return false })
        dictation.retranscribe(loadSamples: { Array(repeating: 0.125, count: 16_000) })
        try await until("the refusal") { dictation.recoveries.count == 1 }
        let kept = try XCTUnwrap(dictation.recoveries.first)
        XCTAssertEqual(kept.samples.count, 16_000)
        XCTAssertTrue(kept.info.issue.contains("Captured audio is kept for retry."), kept.info.issue)
        XCTAssertTrue(kept.info.issue.contains("rate or quota limit"), kept.info.issue)
        XCTAssertEqual(states(queue, job.id), [.running])
        XCTAssertEqual(speech.stopped.value, 0)
        speech.answers.value = [.text("Words")]
        try await until("finish") { states(queue, job.id) == [.done] }
        XCTAssertEqual(speech.uploads.value, 1, "Nothing is sent again by itself")

        // The person tries again once the service takes it.
        speech.refusesDictation.value = false
        speech.answers.value = [.text("Dictated")]
        dictation.retryRecording()
        try await until("the retry") { dictation.recoveries.isEmpty && !dictation.isBusy }
        XCTAssertEqual(speech.uploads.value, 2)
    }

    func testRunningFileContinuesAfterARestart() async throws {
        let f = try fixture()
        let offsets = Locked<[Double]>([])
        let decode: Decode = { _, offset, _ in
            let seen = offsets.withLock { $0.append(offset); return $0.count }
            if seen == 2 { try await Task.sleep(for: .seconds(60)) }
            return [.init(start: offset, end: offset + 1, text: " w")]
        }
        let first = queue(f, decode: decode)
        first.start()
        let job = try first.submit([stage(first, "Long.wav", seconds: 40), stage(first, "Next.wav")], options: options)
        try await until("second window") { offsets.value.count == 2 }
        let file = f.root.appendingPathComponent("transcription-queue.json")
        let crashed = try Data(contentsOf: file)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        await first.suspendWork()
        XCTAssertEqual(states(first, job.id), [.paused, .queued])
        // What a killed process leaves: the file still marked as running.
        try crashed.write(to: file)

        let second = queue(f, decode: decode)
        second.start()
        XCTAssertEqual(second.job(job.id)?.options, options)
        XCTAssertEqual(second.job(job.id)?.items.map(\.output), ["out/Long", "out/Next"])
        try await until("restart") { second.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(second, job.id), [.done, .done])
        XCTAssertEqual(offsets.value.count, 4)
        XCTAssertEqual(offsets.value[2], offsets.value[1])
        XCTAssertEqual(try f.history.documents().count, 2)
    }

    /// A changed setup starts the file over on its recording, which cannot say that the file was cut off (AD-397).
    func testAFileThatStartsOverStillMarksItsMissingEnd() async throws {
        let f = try fixture()
        let offsets = Locked<[Double]>([])
        let first = queue(f, decode: { _, offset, _ in
            if offsets.withLock({ $0.append(offset); return $0.count }) == 2 { try await Task.sleep(for: .seconds(60)) }
            return [.init(start: offset, end: offset + 1, text: " w")]
        })
        first.start()
        let input = try stage(first, "Cut.wav", seconds: 60)
        let staged = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: first.inputsDirectory, includingPropertiesForKeys: nil).first)
        try Data(contentsOf: staged).prefix(44 + 40 * 32_000).write(to: staged)
        let job = try first.submit([input], options: options)
        try await until("second window") { offsets.value.count == 2 }
        await first.suspendWork()

        let pipeline = DictationPipeline(settings: f.settings, dictionary: f.dictionary, profiles: f.profiles, history: f.history,
            factory: f.factory, requestMicrophoneAccess: { XCTFail("Asked for the microphone"); return false })
        let second = queue(f, resolve: { _ in MediaRequest(configuration: .init(identifySpeakers: false), dictation: pipeline.mediaDictation(refine: false)) })
        second.start()
        try await until("restart") { second.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(second, job.id), [.done], second.job(job.id)?.items[0].error?.message ?? "")
        let saved = try XCTUnwrap(f.history.documents().first)
        XCTAssertNotNil(saved.configuration.dictation)
        XCTAssertEqual(saved.gaps, [.init(start: 40, end: 60)])
        XCTAssertEqual(try f.history.documents().count, 1)
    }

    func testCancelKeepsFinishedFilesAndResumeContinues() async throws {
        let f = try fixture()
        let calls = Locked(0)
        let queue = queue(f, decode: { _, offset, _ in
            if calls.withLock({ $0 += 1; return $0 }) == 2 { try await Task.sleep(for: .seconds(60)) }
            return [.init(start: offset, end: offset + 1, text: "w")]
        })
        queue.start()
        let job = try queue.submit([stage(queue, "1.wav"), stage(queue, "2.wav"), stage(queue, "3.wav")], options: options)
        let other = try queue.submit([stage(queue, "4.wav")], options: options)
        try await until("second file") { calls.value == 2 }
        XCTAssertThrowsError(try queue.remove(jobID: job.id))
        try queue.cancel(jobID: job.id)
        try await until("other job") { queue.job(other.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done, .cancelled, .cancelled])
        XCTAssertEqual(states(queue, other.id), [.done], "Cancelling one job leaves the next")
        try queue.resume(jobID: job.id)
        try await until("resumed") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done, .done, .done])
        XCTAssertThrowsError(try queue.cancel(jobID: "missing"))
    }

    func testAnEngineThatCancelsItselfIsRetriedAfterADelayNotAtOnce() async throws {
        let f = try fixture()
        let calls = Locked(0)
        let delay = ManualDelay()
        let queue = queue(f, decode: { _, offset, _ in
            if calls.withLock({ $0 += 1; return $0 }) == 1 { throw CancellationError() }
            return [.init(start: offset, end: offset + 1, text: "w")]
        }, delay: { await delay.wait() })
        queue.start()
        let job = try queue.submit([stage(queue, "1.wav")], options: options)
        try await until("delay") { delay.count == 1 }
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(states(queue, job.id), [.paused])
        delay.fire()
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done])
        XCTAssertEqual(calls.value, 2)
    }

    func testAFileWhoseSpeakersFailedFinishesWithoutThem() async throws {
        let f = try fixture()
        let decodes = Locked(0)
        let queue = queue(f, decode: { _, offset, _ in
            decodes.withLock { $0 += 1 }
            return [.init(start: offset, end: offset + 1, text: "Words")]
        }, resolve: { MediaRequest(configuration: MediaConfiguration(identifySpeakers: $0.identifySpeakers)) },
           speakers: { _, _ in throw MediaError.missingSpeakerModel })
        queue.start()
        let job = try queue.submit([stage(queue, "A.wav")], options: .init(profileID: f.profiles.activeProfile.id, timestamps: true, identifySpeakers: true))
        try await until("the speakers failed") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.failed])
        XCTAssertEqual(queue.job(job.id)?.items[0].error?.code, .setupRequired)
        let decoded = decodes.value

        try queue.retry(jobID: job.id)
        try await until("a plain retry failed again") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.failed])

        try queue.retry(jobID: job.id, withoutSpeakers: true)
        try await until("the file finished") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done])
        let document = try queue.document(jobID: job.id, itemID: job.items[0].id)
        XCTAssertFalse(document.configuration.identifySpeakers)
        XCTAssertEqual(document.words.map(\.text), ["Words"])
        XCTAssertEqual(decodes.value, decoded, "The transcribed audio is not decoded again")
    }

    func testKeepTextAndNone() async throws {
        let f = try fixture()
        let queue = queue(f, decode: { _, offset, _ in [.init(start: offset, end: offset + 1, text: "Words")] })
        queue.start()
        var options = options
        options.keep = .text
        let text = try queue.submit([stage(queue, "Text.wav")], options: options)
        options.keep = .none
        let none = try queue.submit([stage(queue, "None.wav"), stage(queue, "Later.wav")], options: options)
        try await until("jobs") { queue.remainingCount == 0 && queue.activity == nil }
        XCTAssertTrue(try f.history.recordings(source: .imported).entries.isEmpty, "No audio stays")
        XCTAssertEqual(try f.history.documents().map(\.title), ["Text"])
        XCTAssertNil(try queue.document(jobID: text.id, itemID: text.items[0].id).recordingID)

        XCTAssertEqual(try queue.document(jobID: none.id, itemID: none.items[0].id).text, "Words")
        try queue.discardResults(jobID: none.id, itemIDs: [none.items[0].id])
        func reason(_ job: TranscriptionJob, _ index: Int) -> MissingTranscriptionResult? {
            do { _ = try queue.document(jobID: job.id, itemID: job.items[index].id); return nil } catch { return error as? MissingTranscriptionResult }
        }
        XCTAssertEqual(reason(none, 0), .expired)
        XCTAssertNoThrow(try queue.document(jobID: none.id, itemID: none.items[1].id))
        let held = f.root.appendingPathComponent("TranscriptionResults/\(none.items[1].id).json")
        let bytes = try Data(contentsOf: held)
        try Data("damaged".utf8).write(to: held)
        XCTAssertEqual(reason(none, 1), .unreadable)
        try bytes.write(to: held)
        f.clock.withLock { $0 += TranscriptionQueue.retention + 1 }
        queue.purgeExpired()
        XCTAssertEqual(reason(none, 1), .expired, "Held results last a day")
        // The list still says done; only the reason tells a deleted transcript from an expired one (AD-359).
        let title = try XCTUnwrap(f.history.documents().first?.id)
        let saved = try XCTUnwrap(f.history.document(id: title))
        try f.history.deleteDocument(id: title)
        XCTAssertEqual(reason(text, 0), .deleted)
        XCTAssertEqual(queue.job(text.id)?.items[0].state, .done)
        XCTAssertEqual(saved.title, "Text")
        f.clock.withLock { $0 += 31 * 24 * 3600 }
        queue.purgeExpired()
        XCTAssertTrue(queue.jobs.isEmpty)
        XCTAssertEqual(try f.history.documents().count, 0, "Only the test deleted it")
    }

    /// A day later the staged audio is gone, so asking again starts nothing and must say so (AD-359).
    func testRequeueingCountsWhatCanRun() async throws {
        let f = try fixture()
        f.gate.open = false
        let queue = queue(f)
        queue.start()
        let job = try queue.submit([stage(queue, "A.wav"), stage(queue, "B.wav")], options: options)
        XCTAssertThrowsError(try queue.checkRemovable(jobID: job.id)) { XCTAssertEqual($0 as? TranscriptionQueueError, .unfinished) }
        XCTAssertEqual(try queue.resume(jobID: job.id), 0, "Nothing was cancelled")
        try queue.cancel(jobID: job.id)
        XCTAssertEqual(try queue.retry(jobID: job.id), 0, "Nothing failed")
        XCTAssertEqual(try queue.resume(jobID: job.id), 2)
        try queue.cancel(jobID: job.id)
        XCTAssertNoThrow(try queue.checkRemovable(jobID: job.id))
        f.clock.withLock { $0 += TranscriptionQueue.retention + 1 }
        queue.purgeExpired()
        XCTAssertEqual(queue.job(job.id)?.items.map(\.hasSource), [false, false])
        XCTAssertEqual(try queue.resume(jobID: job.id), 0)
        XCTAssertEqual(queue.job(job.id)?.items.map(\.state), [.cancelled, .cancelled])
    }

    /// While the list cannot be saved, a finished file's recording is still in Transcribe. Once the
    /// person transcribes it again it is theirs, also after that transcript is gone (AD-327).
    func testARecordingThePersonUsedAgainIsNeverDeleted() async throws {
        for keep in [TranscriptionJobOptions.Keep.text, .none] {
            let f = try fixture()
            let list = f.root.appendingPathComponent("transcription-queue.json").path
            let first = queue(f, decode: { _, offset, _ in
                _ = chflags(list, UInt32(UF_IMMUTABLE))
                return [.init(start: offset, end: offset + 1, text: "Words")]
            })
            defer { _ = chflags(list, 0) }
            first.start()
            var options = options
            options.keep = keep
            _ = try first.submit([stage(first, "Call.wav")], options: options)
            try await until("the file") { first.remainingCount == 0 && first.activity == nil }
            let asset = try XCTUnwrap(f.history.recordings(source: .imported).entries.first?.asset)
            let again = try f.history.createDocument(asset: asset, title: "Again", configuration: MediaConfiguration(identifySpeakers: false))
            _ = chflags(list, 0)
            // The list is saved now, and once more with what that decided.
            for name in ["Next.wav", "Last.wav"] {
                options.keep = .all
                _ = chflags(list, 0)
                _ = try first.submit([stage(first, name)], options: options)
                try await until(name) { first.remainingCount == 0 && first.activity == nil }
                _ = chflags(list, 0)
            }
            XCTAssertNotNil(try f.history.recording(id: asset.id), "\(keep)")

            try f.history.deleteDocument(id: again.id)
            let second = queue(f)
            second.start()
            XCTAssertNotNil(try f.history.recording(id: asset.id), "\(keep) after a restart")
        }
    }

    func testInputsAreOnlyStagedFilesAndDamagedOrForgottenOnesAreHandled() throws {
        let f = try fixture()
        f.gate.open = false
        let file = f.root.appendingPathComponent("transcription-queue.json")
        try Data("{broken".utf8).write(to: file)
        let queue = queue(f)
        queue.start()
        XCTAssertNotNil(queue.issue)
        XCTAssertEqual(try unreadableLists(f), ["{broken"])
        let outside = f.root.appendingPathComponent("secret.wav")
        try Data([1]).write(to: outside)
        try queue.prepareInputsDirectory()
        try FileManager.default.createSymbolicLink(at: queue.inputsDirectory.appendingPathComponent("link.wav"), withDestinationURL: outside)
        for name in ["", ".", "..", "../secret.wav", outside.path, "link.wav", "missing.wav"] {
            XCTAssertThrowsError(try queue.submit([.staged(name, name: "x.wav")], options: options), name)
        }
        XCTAssertThrowsError(try queue.submit([], options: options))
        XCTAssertThrowsError(try queue.submit([.recording(id: "missing", name: "x")], options: options))
        XCTAssertTrue(queue.jobs.isEmpty)

        _ = try queue.submit([stage(queue, "Kept.wav")], options: options)
        f.clock.withLock { $0 += TranscriptionQueue.retention + 60 }
        queue.purgeExpired()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: queue.inputsDirectory.path).count, 1,
                       "Files no job knows are removed, waiting ones never are")
    }

    private func unreadableLists(_ f: Fixture) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: f.root.path).filter { $0.hasPrefix("transcription-queue.unreadable") }
            .map { try String(contentsOf: f.root.appendingPathComponent($0), encoding: .utf8) }.sorted()
    }

    /// AD-319: what cannot be read is never overwritten, and neither are the files it waits for.
    func testAListThatCannotBeReadIsNeverLost() throws {
        let f = try fixture()
        f.gate.open = false
        let file = f.root.appendingPathComponent("transcription-queue.json")
        // Damaged twice: both copies stay.
        for (index, text) in ["{first", "{second"].enumerated() {
            try Data(text.utf8).write(to: file)
            let queue = queue(f)
            queue.start()
            XCTAssertNotNil(queue.issue)
            XCTAssertEqual(try unreadableLists(f), Array(["{first", "{second"].prefix(index + 1)))
        }
        // Cleanup removes every copy, including the one earlier versions kept.
        try Data("{old".utf8).write(to: f.root.appendingPathComponent("transcription-queue.unreadable.json"))
        try queue(f).removeContent(history: true, audio: false)
        XCTAssertEqual(try unreadableLists(f), [])

        // A list that cannot be opened stays where it is, with its staged files.
        let saving = queue(f)
        saving.start()
        let job = try saving.submit([stage(saving, "Waiting.wav")], options: options)
        let saved = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        f.clock.withLock { $0 += TranscriptionQueue.retention + 60 }
        let blocked = queue(f)
        blocked.start()
        XCTAssertNotNil(blocked.issue)
        XCTAssertTrue(blocked.jobs.isEmpty)
        try blocked.removeContent(history: false, audio: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertEqual(try Data(contentsOf: file), saved)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: saving.inputsDirectory.path).count, 1)
        // The next launch reads it again.
        let reopened = queue(f)
        reopened.start()
        XCTAssertEqual(states(reopened, job.id), [.queued])

        // New work moves it aside first, and is refused when even that fails.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let next = queue(f)
        next.start()
        let input = try stage(next, "New.wav")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.root.path) }
        XCTAssertThrowsError(try next.submit([input], options: options))
        XCTAssertTrue(next.jobs.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.root.path)
        let added = try next.submit([input], options: options)
        let copy = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: f.root.path).first { $0.hasPrefix("transcription-queue.unreadable-") })
        let copied = f.root.appendingPathComponent(copy)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copied.path)
        XCTAssertEqual(try Data(contentsOf: copied), saved)
        let last = queue(f)
        last.start()
        XCTAssertEqual(last.jobs.map(\.id), [added.id])
    }

    /// AD-358: a folder that cannot be entered is not an empty list. Its jobs go on once it can be read.
    func testAListThatCannotBeReachedIsReadAgainBeforeNewWork() async throws {
        let f = try fixture()
        f.gate.open = false
        let file = f.root.appendingPathComponent("transcription-queue.json")
        func permit(_ mode: Int, _ url: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        defer { try? permit(0o700, f.root) }
        let first = queue(f)
        first.start()
        let waiting = try first.submit([stage(first, "Waiting.wav")], options: options)
        let saved = try Data(contentsOf: file)
        let input = try stage(first, "New.wav")
        f.clock.withLock { $0 += TranscriptionQueue.retention + 60 }

        try permit(0, f.root)
        let second = queue(f)
        second.start()
        XCTAssertNotNil(second.issue)
        XCTAssertTrue(second.jobs.isEmpty)
        XCTAssertThrowsError(try second.submit([input], options: options))
        XCTAssertThrowsError(try second.removeContent(history: true, audio: false), "The list is still there")
        try permit(0o700, f.root)
        second.purgeExpired()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: first.inputsDirectory.path).count, 2, "Unread jobs may wait for these")
        XCTAssertEqual(try Data(contentsOf: file), saved)

        // Work that could not be saved leaves nothing to save at quit either.
        try permit(0, file)
        try permit(0o500, f.root)
        XCTAssertThrowsError(try second.submit([input], options: options))
        try permit(0o700, f.root)
        await second.suspendWork()
        second.resumeWork()
        XCTAssertEqual(try unreadableNames(f), [])
        try permit(0o600, file)
        XCTAssertEqual(try Data(contentsOf: file), saved)

        let added = try second.submit([input], options: options)
        XCTAssertNil(second.issue)
        XCTAssertEqual(second.jobs.map(\.id), [waiting.id, added.id])
        let last = queue(f)
        last.start()
        XCTAssertEqual(last.jobs.map(\.id), [waiting.id, added.id])
        XCTAssertEqual(states(last, waiting.id), [.queued])
        XCTAssertEqual(try unreadableNames(f), [])
    }
    // MARK: - Files that wait instead of failing (AD-431)

    /// Waits that end when the test moves the clock, and a network that it turns off.
    private final class Waits: Sendable {
        private struct Sleeper { let id: UUID; let end: Date; let continuation: CheckedContinuation<Void, any Error> }
        private let sleepers = Locked<[Sleeper]>([])
        private let watchers = Locked<[UUID: AsyncStream<Bool>.Continuation]>([:])
        private let clock: Locked<Date>
        let isOffline = Locked(false)
        init(_ clock: Locked<Date>) { self.clock = clock }

        /// The seconds each wait still takes, the shortest first.
        var remaining: [TimeInterval] { let now = clock.value; return sleepers.value.map { $0.end.timeIntervalSince(now).rounded() }.sorted() }
        func sleep(_ duration: Duration) async throws {
            // The hourly look for expired files goes on beside every wait.
            if duration == .seconds(60 * 60) { return try await Task.sleep(for: duration) }
            let id = UUID(), end = clock.value.addingTimeInterval(TimeInterval(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    sleepers.withLock { $0.append(Sleeper(id: id, end: end, continuation: continuation)) }
                    if Task.isCancelled { cancel(id) }
                }
            } onCancel: { cancel(id) }
        }
        private func cancel(_ id: UUID) { take { $0.id == id }.forEach { $0.continuation.resume(throwing: CancellationError()) } }
        private func take(_ matches: (Sleeper) -> Bool) -> [Sleeper] {
            sleepers.withLock { all in
                let found = all.filter(matches)
                all.removeAll(where: matches)
                return found
            }
        }
        func pass(_ seconds: TimeInterval) {
            clock.withLock { $0 += seconds }
            let now = clock.value.addingTimeInterval(0.001)
            take { $0.end <= now }.forEach { $0.continuation.resume() }
        }
        /// Ends every wait although the clock says otherwise, as after it was set back.
        func endAll() { take { _ in true }.forEach { $0.continuation.resume() } }
        func setOffline(_ offline: Bool) {
            isOffline.withLock { $0 = offline }
            watchers.value.values.forEach { $0.yield(offline) }
        }
        func offline() -> AsyncStream<Bool> {
            AsyncStream { continuation in
                let id = UUID()
                continuation.onTermination = { [weak self] _ in self?.watchers.withLock { _ = $0.removeValue(forKey: id) } }
                watchers.withLock { $0[id] = continuation }
                continuation.yield(isOffline.value)
            }
        }
    }

    /// Answers each file from a script; an empty script gives words. It counts how often it was asked.
    private struct ScriptedSpeech: Transcriber {
        enum Answer: Sendable { case words, sent(any Error & Sendable), unsent(any Error & Sendable), refused(Int, after: TimeInterval? = nil)
            /// The section went out in two requests, and only the first was answered.
            case secondRefused(Int)
        }
        let id = "queue-script"
        let answers = Locked<[Answer]>([])
        let asked = Locked(0)
        /// Files with more samples than this always lose the connection while they are sent.
        let longest = Locked(Int.max)
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            asked.withLock { $0 += 1 }
            let uploads = SpeechUploads.current, request = try uploads?.begin()
            defer { if let request { uploads?.ended(request) } }
            if samples.count > longest.value { throw URLError(.networkConnectionLost) }
            let answer = answers.withLock { $0.isEmpty ? .words : $0.removeFirst() }
            if case .unsent(let error) = answer { throw error }
            if let request { uploads?.sent(request) }
            switch answer {
            case .sent(let error): throw error
            case .refused(let status, let seconds):
                if let request { uploads?.isFree(request) }
                uploads?.asksToWait(seconds)
                throw TranscriberError.http(status: status, body: "")
            case .secondRefused(let status):
                let second = try uploads?.begin()
                if let second { uploads?.sent(second); uploads?.isFree(second) }
                throw TranscriberError.http(status: status, body: "")
            case .words, .unsent: return Transcript(text: "Please check glide vox today", engine: id, latencyMs: 1)
            }
        }
    }

    private func holdingQueue(_ f: Fixture, _ waits: Waits, whileDecoding: @escaping @Sendable () async -> Void = {}) -> (queue: TranscriptionQueue, pipeline: DictationPipeline) {
        let pipeline = DictationPipeline(settings: f.settings, dictionary: f.dictionary, profiles: f.profiles, history: f.history,
            factory: f.factory, requestMicrophoneAccess: { XCTFail("Asked for the microphone"); return false })
        pipeline.mediaPreflight = { _, _, _ in }
        let runner = MediaJobRunner(history: f.history, directory: f.root, factory: f.factory,
                                    credentialReader: { _ in XCTFail("Read a credential"); return nil },
                                    windowDecoder: { samples, offset, _ in
                                        await whileDecoding()
                                        return [TranscriptWord(start: offset, end: offset + Double(samples.count) / 16_000, text: " here", timing: .segment)] },
                                    speakerDecoder: { _, _ in [] })
        f.runner = runner
        let gate = f.gate, clock = f.clock
        let queue = TranscriptionQueue(history: f.history, directory: f.root, runner: runner,
            resolve: { [pipeline] in try await pipeline.mediaRequest(for: $0) }, setup: { [pipeline] in pipeline.mediaSetup(for: $0) },
            allowed: { gate.open }, offline: { waits.offline() }, now: { clock.value }, sleep: { try await waits.sleep($0) })
        return (queue, pipeline)
    }
    private func textJob(_ queue: TranscriptionQueue, files: Int, model: ASRConfig? = nil) throws -> TranscriptionJob {
        try queue.submit((1...files).map { try stage(queue, "File \($0).wav") },
                         options: .init(profileID: RefinementProfile.cleanID, speechModel: model.map(ProfileSpeechModel.init(config:)), refine: false))
    }
    private func hold(_ queue: TranscriptionQueue, _ job: TranscriptionJob) async throws -> TranscriptionHold {
        try await until("the queue stops") { queue.activity == nil && queue.hold(jobID: job.id) != nil }
        return try XCTUnwrap(queue.hold(jobID: job.id))
    }

    /// A refused request costs nothing, so the same file is tried again: after 1, 2, 5, 15 and 30 minutes, then never.
    func testARateLimitIsTriedAgainFiveTimesAndThenWaitsForThePerson() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        var sleepless = 0
        queue.keepAwake = { sleepless += 1; return { sleepless -= 1 } }
        queue.start()
        speech.answers.value = Array(repeating: .refused(429), count: 6)
        let job = try textJob(queue, files: 3)
        for (index, seconds) in [60.0, 120, 300, 900, 1800].enumerated() {
            let hold = try await hold(queue, job)
            XCTAssertEqual(hold.reason, .rateLimit)
            XCTAssertFalse(hold.needsPerson)
            XCTAssertFalse(hold.error.message.isEmpty)
            XCTAssertEqual(speech.asked.value, index + 1, "One file at a time finds out")
            XCTAssertEqual(states(queue, job.id).count(where: \.isFinished), 0)
            try await until("the wait of \(seconds) seconds") { waits.remaining == [seconds] }
            XCTAssertEqual(sleepless, 0, "Waiting lets the Mac sleep")
            waits.pass(seconds - 1)
            XCTAssertNotNil(queue.hold(jobID: job.id))
            waits.pass(1)
            try await until("try \(index + 2)") { speech.asked.value == index + 2 }
        }
        let last = try await hold(queue, job)
        XCTAssertTrue(last.needsPerson)
        XCTAssertEqual(waits.remaining, [])
        XCTAssertEqual(try queue.continueHeld(jobID: job.id), 3)
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done, .done, .done])
        XCTAssertEqual(queue.holds, [])
        XCTAssertEqual(speech.asked.value, 9)
    }

    func testAnAnswerStartsTheCountAgain() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.refused(429), .refused(429), .words, .refused(429)]
        let job = try textJob(queue, files: 2)
        for seconds in [60.0, 120, 60] {
            _ = try await hold(queue, job)
            try await until("the wait of \(seconds) seconds") { waits.remaining == [seconds] }
            waits.pass(seconds)
        }
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done, .done])
    }

    func testTheServiceSaysHowLongToWaitButNotForMoreThanTwoHours() async throws {
        for (asked, expected) in [(10.0, 60.0), (600, 600), (7_200, 7_200), (7_201, nil), (.infinity, 60)] as [(TimeInterval, TimeInterval?)] {
            let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
            f.settings.asr = Self.groq
            let (queue, _) = holdingQueue(f, waits)
            queue.start()
            speech.answers.value = [.refused(429, after: asked)]
            let hold = try await hold(queue, textJob(queue, files: 1))
            XCTAssertEqual(hold.needsPerson, expected == nil, "\(asked)")
            XCTAssertEqual(hold.remaining(at: f.clock.value)?.rounded(), expected, "\(asked)")
            await queue.suspendWork()
            try await until("quitting leaves no timer") { waits.remaining == [] }
        }
    }

    /// 401 and 402 stop at once, and only what uses the same key waits.
    func testAKeyOrAnEmptyAccountWaitsForThePersonAndOtherSetupsGoOn() async throws {
        for (status, reason) in [(401, TranscriptionHold.Reason.apiKey), (403, .apiKey), (402, .balance)] {
            let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
            let (queue, _) = holdingQueue(f, waits)
            queue.start()
            speech.answers.value = [.refused(status)]
            let first = try textJob(queue, files: 2, model: Self.groq)
            let hold = try await hold(queue, first)
            XCTAssertEqual(hold.reason, reason)
            XCTAssertTrue(hold.needsPerson)
            XCTAssertEqual(waits.remaining, [])
            let other = try textJob(queue, files: 1, model: ASRConfig(kind: .openAI, model: "gpt-transcribe"))
            let local = try queue.submit([stage(queue, "Local.wav")], options: options)
            try await until("the others finish") { queue.job(other.id)?.isFinished == true && queue.job(local.id)?.isFinished == true }
            XCTAssertEqual(states(queue, other.id) + states(queue, local.id), [.done, .done])
            XCTAssertEqual(states(queue, first.id).count(where: \.isFinished), 0)
            XCTAssertNotNil(queue.hold(jobID: first.id))
            XCTAssertEqual(speech.asked.value, 2)
            // Adding a file for the same service tries again, since the person may have dealt with it.
            _ = try textJob(queue, files: 1, model: Self.groq)
            try await until("finish") { queue.remainingCount == 0 }
            XCTAssertEqual(states(queue, first.id), [.done, .done])
        }
    }

    /// What a service has completely may cost: that file fails, and later ones are tried after 5 and 30 minutes.
    func testAFileThatMayHaveCostIsNeverSentAgainByItself() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = Array(repeating: .sent(TranscriberError.http(status: 503, body: "")), count: 3)
        let job = try textJob(queue, files: 5)
        for (index, seconds) in [300.0, 1800].enumerated() {
            let hold = try await hold(queue, job)
            XCTAssertEqual(hold.reason, .unavailable)
            XCTAssertEqual(states(queue, job.id).prefix(index + 1), .init(repeating: .failed, count: index + 1))
            XCTAssertEqual(states(queue, job.id).count(where: { $0 == .queued }), 4 - index)
            try await until("the wait of \(seconds) seconds") { waits.remaining == [seconds] }
            waits.pass(seconds)
            try await until("the next file") { speech.asked.value == index + 2 }
        }
        let last = try await hold(queue, job)
        XCTAssertTrue(last.needsPerson)
        XCTAssertEqual(states(queue, job.id), [.failed, .failed, .failed, .queued, .queued])
        // More files are no reason to spend more.
        _ = try textJob(queue, files: 1)
        XCTAssertNotNil(queue.hold(jobID: job.id))
        XCTAssertEqual(try queue.continueHeld(), 3)
        try await until("the rest") { queue.remainingCount == 0 }
        XCTAssertEqual(states(queue, job.id), [.failed, .failed, .failed, .done, .done])
        XCTAssertEqual(speech.asked.value, 6)
        XCTAssertEqual(try queue.retry(jobID: job.id), 3)
        try await until("the person's own try") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), Array(repeating: .done, count: 5))
    }

    /// A service that answers the first section of every file and fails after the second has been sent
    /// would otherwise cost a part of every file in the folder.
    func testASectionThatGetsThroughDoesNotForgetWhatMayHaveCost() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        let failure = ScriptedSpeech.Answer.sent(TranscriberError.http(status: 503, body: ""))
        speech.answers.value = [.words, failure, .words, failure, .words, failure]
        let long = try stage(queue, "File 1.wav", seconds: 625)
        guard case .staged(let source, _, _) = long else { return XCTFail("Not staged") }
        let copies = try (2...4).map { number in
            let name = UUID().uuidString + ".wav"
            try FileManager.default.copyItem(at: queue.inputsDirectory.appendingPathComponent(source), to: queue.inputsDirectory.appendingPathComponent(name))
            return TranscriptionQueue.Input.staged(name, name: "File \(number).wav", output: "out/File \(number)")
        }
        let job = try queue.submit([long] + copies, options: .init(profileID: RefinementProfile.cleanID, refine: false))
        for (index, seconds) in [300.0, 1800].enumerated() {
            let hold = try await hold(queue, job)
            XCTAssertEqual(hold.charged, index + 1)
            XCTAssertEqual(hold.failures, 1, "The first section got through")
            XCTAssertEqual(speech.asked.value, 2 * (index + 1))
            try await until("the wait of \(seconds) seconds") { waits.remaining == [seconds] }
            waits.pass(seconds)
            try await until("the next file") { speech.asked.value == 2 * (index + 2) }
        }
        let last = try await hold(queue, job)
        XCTAssertTrue(last.needsPerson)
        XCTAssertEqual(last.charged, 3)
        XCTAssertEqual(waits.remaining, [])
        XCTAssertEqual(states(queue, job.id), [.failed, .failed, .failed, .queued])

        // The person goes on, and the whole file that gets through ends the count.
        XCTAssertEqual(try queue.continueHeld(jobID: job.id), 1)
        try await until("the last file") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.failed, .failed, .failed, .done])
        XCTAssertEqual(speech.asked.value, 8)
        XCTAssertEqual(queue.holds, [])
    }

    /// A whole file ends the count of what may have cost, although other files still wait.
    func testAWholeFileEndsTheCountOfWhatMayHaveCost() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        let failure = ScriptedSpeech.Answer.sent(TranscriberError.http(status: 503, body: ""))
        speech.answers.value = [failure, .words, failure]
        let job = try textJob(queue, files: 4)
        for asked in [1, 3] {
            let hold = try await hold(queue, job)
            XCTAssertEqual(speech.asked.value, asked)
            XCTAssertEqual(hold.charged, 1)
            try await until("the first wait") { waits.remaining == [300] }
            waits.pass(300)
            try await until("the next file") { speech.asked.value > asked }
        }
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.failed, .done, .failed, .done])
    }

    /// Nothing was sent, so it is no failed try, however long it lasts.
    func testWithoutANetworkFilesWaitForItAndNothingIsCounted() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        waits.setOffline(true)
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = Array(repeating: .unsent(URLError(.notConnectedToInternet)), count: 8)
        let job = try textJob(queue, files: 2)
        for round in 1...8 {
            let hold = try await hold(queue, job)
            XCTAssertEqual(hold.reason, .offline)
            XCTAssertFalse(hold.needsPerson)
            XCTAssertEqual(hold.failures, 0)
            waits.pass(50_000)
            XCTAssertEqual(speech.asked.value, round, "Time alone brings no network")
            waits.setOffline(false)
            try await until("a moment after the network is back") { waits.remaining == [3] }
            if round < 8 { waits.setOffline(true) }
            waits.pass(3)
            try await until("try \(round + 1)") { speech.asked.value > round }
        }
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done, .done])
    }

    /// Files on this Mac go on without a network, and the return of the network is noticed meanwhile.
    func testTheNetworkComesBackWhileAnotherFileRuns() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        waits.setOffline(true)
        let decoding = ManualDelay(), (queue, _) = holdingQueue(f, waits, whileDecoding: { await decoding.wait() })
        queue.start()
        speech.answers.value = [.unsent(URLError(.notConnectedToInternet))]
        let online = try textJob(queue, files: 1, model: Self.groq)
        let local = try queue.submit([stage(queue, "Local.wav")], options: options)
        try await until("the local file runs") { decoding.count == 1 }
        XCTAssertEqual(queue.hold(jobID: online.id)?.reason, .offline)
        waits.setOffline(false)
        try await until("the network is noticed") { queue.holds.isEmpty }
        decoding.fire()
        try await until("finish") { queue.remainingCount == 0 }
        XCTAssertEqual(states(queue, online.id) + states(queue, local.id), [.done, .done])
    }

    /// GPT-4o gets a long section in parts. The answered ones may be charged although a later one is refused.
    func testASectionWithAnAnsweredPartIsNotSentAgainByItself() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.secondRefused(429)]
        let job = try textJob(queue, files: 2, model: ASRConfig(kind: .openAI, model: "gpt-4o-transcribe"))
        let hold = try await hold(queue, job)
        XCTAssertEqual(hold.reason, .rateLimit)
        XCTAssertEqual(states(queue, job.id), [.failed, .queued])
        try await until("the longer wait") { waits.remaining == [300] }
        waits.pass(300)
        try await until("the other file") { queue.remainingCount == 0 }
        XCTAssertEqual(states(queue, job.id), [.failed, .done])
        XCTAssertEqual(speech.asked.value, 2)
    }

    /// Asking again for a job that the transcript names costs nothing. Without its ID, or once it ended
    /// without text, only a person has another one made.
    func testASavedSonioxJobGoesOnByItselfAndIsNeverReplacedByItself() async throws {
        enum Step: Sendable { case lostBeforeSaving, lostAfterSaving, ended, words }
        let file = UUID().uuidString
        for (steps, isFailed) in [([Step.lostAfterSaving, .lostAfterSaving, .words], false), ([.lostBeforeSaving, .words], true),
                                  ([.ended, .words], true), ([.lostAfterSaving, .ended, .words], true)] {
            let f = try fixture(), waits = Waits(f.clock), (queue, _) = holdingQueue(f, waits)
            let left = Locked(steps), orders = Locked(0), asks = Locked<[Bool]>([])
            let runner = try XCTUnwrap(f.runner)
            runner.handsOver = { _ in true }
            runner.cloudTranscriber = { _, document, checkpoint in
                let step = left.withLock { $0.removeFirst() }, uploads = SpeechUploads.current
                asks.withLock { $0.append(uploads?.mayOrderAgain ?? true) }
                uploads?.order()
                if document.remoteJobID == nil {
                    orders.withLock { $0 += 1 }
                    if step == .lostBeforeSaving { throw URLError(.networkConnectionLost) }
                    try await checkpoint(file, UUID().uuidString)
                }
                switch step {
                case .ended:
                    try await checkpoint(file, nil)
                    throw TranscriberError.jobFailed("Soniox", "Out of capacity")
                case .words: return [TranscriptWord(start: 0, end: 0.5, text: "Hello")]
                case .lostAfterSaving, .lostBeforeSaving: throw URLError(.networkConnectionLost)
                }
            }
            queue.start()
            let job = try queue.submit([stage(queue, "A.wav")], options: .init(profileID: RefinementProfile.cleanID,
                speechModel: ProfileSpeechModel(config: ASRConfig(kind: .soniox, model: "stt-async-v6")), timestamps: true))
            // The usual waits, since these tries cost nothing.
            for seconds in [60.0, 120].prefix(steps.count(where: { $0 == .lostAfterSaving })) {
                let hold = try await hold(queue, job)
                XCTAssertEqual(hold.reason, .unavailable, "\(steps)")
                XCTAssertEqual(hold.charged, 0, "\(steps)")
                XCTAssertEqual(states(queue, job.id), [.paused], "\(steps)")
                try await until("the wait") { waits.remaining == [seconds] }
                waits.pass(seconds)
            }
            try await until("the end of \(steps)") { queue.job(job.id)?.isFinished == true }
            XCTAssertEqual(states(queue, job.id), [isFailed ? .failed : .done], "\(steps)")
            XCTAssertEqual(orders.value, 1, "\(steps)")
            XCTAssertFalse(asks.value.dropFirst().contains(true), "\(steps): the queue's own tries")
            guard isFailed else { continue }
            XCTAssertEqual(try queue.retry(jobID: job.id), 1)
            try await until("the person's try") { states(queue, job.id) == [.done] }
            XCTAssertEqual(orders.value, 2, "\(steps)")
            XCTAssertEqual(asks.value.last, true, "\(steps)")
        }
    }

    /// Soniox no longer has the job of one file, which says nothing about the model or the other files.
    func testAJobThatIsGoneStopsNoOtherFile() async throws {
        let f = try fixture(), waits = Waits(f.clock), (queue, _) = holdingQueue(f, waits), asked = Locked(0)
        let runner = try XCTUnwrap(f.runner)
        runner.handsOver = { _ in true }
        runner.cloudTranscriber = { _, _, checkpoint in
            let number = asked.withLock { $0 += 1; return $0 }, file = UUID().uuidString
            SpeechUploads.current?.order()
            try await checkpoint(file, UUID().uuidString)
            guard number > 1 else {
                SpeechUploads.current?.lostJob()
                try await checkpoint(file, nil)
                throw TranscriberError.http(status: 404, body: "")
            }
            return [TranscriptWord(start: 0, end: 0.5, text: "Hello")]
        }
        queue.start()
        let job = try queue.submit([stage(queue, "A.wav"), stage(queue, "B.wav")], options: .init(profileID: RefinementProfile.cleanID,
            speechModel: ProfileSpeechModel(config: ASRConfig(kind: .soniox, model: "stt-async-v6")), timestamps: true))
        try await until("both files") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.failed, .done])
        XCTAssertEqual(queue.holds, [])
        XCTAssertEqual(asked.value, 2)
    }

    /// One file's upload always breaks off. The next try is another file's, and the others get through.
    func testAFileThatIsNeverSentDoesNotKeepOthersWaiting() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        speech.longest.value = 24_000
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        let job = try queue.submit([stage(queue, "Long.wav", seconds: 2), stage(queue, "Two.wav"), stage(queue, "Three.wav")],
                                   options: .init(profileID: RefinementProfile.cleanID, refine: false))
        _ = try await hold(queue, job)
        XCTAssertEqual(speech.asked.value, 1)
        try await until("the first wait") { waits.remaining == [60] }
        waits.pass(60)
        try await until("the others, then this one again") { speech.asked.value == 4 }
        let last = try await hold(queue, job)
        XCTAssertEqual(states(queue, job.id), [.paused, .done, .done])
        XCTAssertEqual(last.failures, 1, "The service works")
        // Alone, it is tried again by itself, and may be continued.
        try await until("its own wait") { waits.remaining == [60] }
        speech.longest.value = .max
        waits.pass(60)
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done, .done, .done])
    }

    /// A file refused by the service it used before is no longer behind the files that still use it.
    func testAFileWithAnotherModelKeepsItsPlace() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        // Whichever file is asked for second has its key refused.
        speech.answers.value = [.unsent(URLError(.networkConnectionLost)), .refused(401)]
        let first = try textJob(queue, files: 1), second = try textJob(queue, files: 1, model: Self.groq)
        _ = try await hold(queue, first)
        try await until("the wait") { waits.remaining == [60] }
        f.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe")
        try await until("the change is noticed") { waits.remaining.count == 2 }
        waits.pass(60)
        try await until("the second job") { queue.job(second.id)?.isFinished == true }
        XCTAssertEqual(states(queue, second.id), [.done])
        let own = try await hold(queue, first)
        XCTAssertEqual(own.reason, .apiKey)
        XCTAssertEqual(speech.asked.value, 3)
    }

    /// A job added while another waits may depend on settings that the first one never uses.
    func testAJobAddedLaterNoticesItsOwnSettings() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.llm = LLMConfig(kind: .openAI, model: "fixture")
        let (queue, pipeline) = holdingQueue(f, waits)
        pipeline.mediaPreflight = { _, _, refines in
            guard refines else { return }
            var error = RecordingPrerequisiteError("Add a key")
            error.issue = .refinementKeyMissing
            throw error
        }
        queue.start()
        speech.answers.value = [.refused(401)]
        let first = try textJob(queue, files: 1, model: Self.groq)
        _ = try await hold(queue, first)
        let second = try queue.submit([stage(queue, "Refined.wav")], options: .init(profileID: RefinementProfile.cleanID,
            speechModel: ProfileSpeechModel(config: ASRConfig(kind: .openAI, model: "gpt-transcribe"))))
        let own = try await hold(queue, second)
        XCTAssertEqual(own.reason, .refinement)
        f.settings.llm = LLMConfig(kind: .none)
        try await until("the change is noticed") { waits.remaining == [3] }
        waits.pass(3)
        try await until("finish") { queue.job(second.id)?.isFinished == true }
        XCTAssertEqual(states(queue, second.id), [.done])
        XCTAssertNotNil(queue.hold(jobID: first.id), "Its key is still refused")
    }

    /// Files can wait for days until a person continues, so results and audio last a day after the whole job.
    func testNothingExpiresWhileTheJobStillWaits() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.words, .sent(TranscriberError.http(status: 503, body: "")), .refused(401)]
        let job = try queue.submit([stage(queue, "A.wav"), stage(queue, "B.wav"), stage(queue, "C.wav")],
                                   options: .init(profileID: RefinementProfile.cleanID, refine: false, keep: .none))
        _ = try await hold(queue, job)
        try await until("the wait") { waits.remaining.contains(300) }
        waits.pass(300)
        try await until("the person") { queue.activity == nil && queue.hold(jobID: job.id)?.needsPerson == true }
        f.clock.withLock { $0 += 3 * TranscriptionQueue.retention }
        queue.purgeExpired()
        XCTAssertNoThrow(try queue.document(jobID: job.id, itemID: job.items[0].id))
        XCTAssertNotNil(queue.job(job.id)?.items[1].input, "Retry may need it")
        XCTAssertEqual(try queue.continueHeld(jobID: job.id), 1)
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done, .failed, .done])
        f.clock.withLock { $0 += TranscriptionQueue.retention + 1 }
        queue.purgeExpired()
        XCTAssertThrowsError(try queue.document(jobID: job.id, itemID: job.items[0].id))
        XCTAssertNil(queue.job(job.id)?.items[1].input)
    }

    /// A lost connection with a network is the service's, and what was not sent completely goes again.
    func testALostConnectionIsTriedAgain() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.unsent(URLError(.networkConnectionLost))]
        let job = try textJob(queue, files: 1)
        let hold = try await hold(queue, job)
        XCTAssertEqual(hold.reason, .unavailable)
        XCTAssertEqual(hold.failures, 1)
        try await until("the wait") { waits.remaining == [60] }
        waits.pass(60)
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done])
    }

    func testAnotherModelLetsHeldFilesStart() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.refused(401)]
        let job = try textJob(queue, files: 2)
        _ = try await hold(queue, job)
        f.settings.asr.language = "ja"
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotNil(queue.hold(jobID: job.id), "The key is still the same")
        XCTAssertEqual(speech.asked.value, 1)
        f.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe")
        try await until("the change is noticed") { waits.remaining == [3] }
        waits.pass(3)
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done, .done])
        XCTAssertEqual(queue.holds, [])
    }

    /// The time, the reason and the count survive a restart, and a wait that ended meanwhile is over at once.
    func testARestartKeepsTheReasonTheCountAndTheTime() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        speech.answers.value = Array(repeating: .refused(429), count: 3)
        var (queue, _) = holdingQueue(f, waits)
        queue.start()
        let job = try textJob(queue, files: 2)
        let first = try await hold(queue, job)
        await queue.suspendWork()
        try await until("no timer") { waits.remaining == [] }

        f.clock.withLock { $0 += 20 }
        (queue, _) = holdingQueue(f, waits)
        queue.start()
        XCTAssertEqual(queue.hold(jobID: job.id), first)
        try await until("the rest of the wait") { waits.remaining == [40] }
        await queue.suspendWork()
        try await until("no timer") { waits.remaining == [] }

        f.clock.withLock { $0 += 4_000 }
        (queue, _) = holdingQueue(f, waits)
        queue.start()
        let second = try await hold(queue, job)
        XCTAssertEqual(speech.asked.value, 2)
        XCTAssertEqual(second.failures, 2)
        try await until("the second wait") { waits.remaining == [120] }

        // The clock was set back by a day: never longer than the wait itself.
        await queue.suspendWork()
        f.clock.withLock { $0 -= 86_400 }
        (queue, _) = holdingQueue(f, waits)
        queue.start()
        try await until("no more than the wait") { waits.remaining == [120] }
        waits.endAll()
        try await until("the third try") { speech.asked.value == 3 }
        try await until("the third wait") { waits.remaining == [300] }
    }

    func testStoppingAFileOrCleaningUpEndsTheWaitAtOnce() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.refused(429), .refused(429)]
        let job = try textJob(queue, files: 2)
        _ = try await hold(queue, job)
        try await until("the wait") { waits.remaining == [60] }
        try queue.cancel(jobID: job.id)
        XCTAssertEqual(queue.holds, [])
        try await until("no timer") { waits.remaining == [] }
        XCTAssertEqual(try queue.resume(jobID: job.id), 2)
        _ = try await hold(queue, job)
        try await until("the wait") { waits.remaining == [60] }
        await queue.beginDataMaintenance()
        try await until("no timer during a cleanup") { waits.remaining == [] }
        queue.endDataMaintenance()
        try await until("the wait goes on") { waits.remaining == [60] }
    }

    func testAWaitThatEndsDuringADictationGoesOnAfterIt() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.refused(429)]
        let job = try textJob(queue, files: 1)
        _ = try await hold(queue, job)
        try await until("the wait") { waits.remaining == [60] }
        f.gate.open = false
        waits.pass(60)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(speech.asked.value, 1, "The dictation comes first")
        f.gate.open = true
        try await until("the dictation is over") { waits.remaining == [3] }
        waits.pass(3)
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done])
    }

    /// Only what other files would meet as well holds them back.
    func testAFailureOfOneFileLeavesTheOthersAlone() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.sent(TranscriberError.http(status: 400, body: "")), .sent(TranscriberError.invalidResponse), .words]
        let job = try textJob(queue, files: 3)
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.failed, .failed, .done])
        XCTAssertEqual(queue.holds, [])
    }

    func testAFailedSaveChangesNothingAboutTheWait() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        let (queue, _) = holdingQueue(f, waits)
        queue.start()
        speech.answers.value = [.refused(401)]
        let job = try textJob(queue, files: 1)
        let before = try await hold(queue, job)
        let file = f.root.appendingPathComponent("transcription-queue.json").path
        XCTAssertEqual(chflags(file, UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(file, 0) }
        XCTAssertThrowsError(try queue.continueHeld(jobID: job.id))
        XCTAssertThrowsError(try textJob(queue, files: 1))
        XCTAssertEqual(queue.hold(jobID: job.id), before)
        XCTAssertEqual(speech.asked.value, 1)
    }

    /// A reason from a later version holds nothing back and loses no job.
    func testAnUnknownReasonIsLeftOut() async throws {
        let speech = ScriptedSpeech(), f = try fixture(speech: speech), waits = Waits(f.clock)
        f.settings.asr = Self.groq
        speech.answers.value = [.refused(401)]
        var (queue, _) = holdingQueue(f, waits)
        queue.start()
        let job = try textJob(queue, files: 1)
        _ = try await hold(queue, job)
        await queue.suspendWork()
        let file = f.root.appendingPathComponent("transcription-queue.json")
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(saved.contains(#""reason":"api_key""#))
        try Data(saved.replacingOccurrences(of: #""reason":"api_key""#, with: #""reason":"later""#).utf8).write(to: file)
        (queue, _) = holdingQueue(f, waits)
        queue.start()
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done])
        XCTAssertNil(queue.issue)
    }

    func testWhatHoldsBackWhichFiles() throws {
        func server(_ url: String) -> ASRConfig {
            var config = ASRConfig(kind: .openAICompatible, model: "whisper-1")
            config.baseURL = url
            return config
        }
        func cause(_ error: any Error, _ speech: ASRConfig, _ refinement: LLMConfig? = nil) -> TranscriptionHold.Cause? {
            TranscriptionHold.cause(of: error, setup: .init(speech: speech, refinement: refinement))
        }
        let status = { (code: Int, body: String) in TranscriberError.http(status: code, body: body) }
        let soniox = ASRConfig(kind: .soniox, model: "stt-async-v6"), older = ASRConfig(kind: .soniox, model: "stt-async-v5")
        // A key covers every model, a limit only its own.
        XCTAssertEqual(cause(status(401, ""), soniox)?.scope.stops(.init(speech: older)), true)
        XCTAssertEqual(cause(status(429, ""), soniox)?.scope.stops(.init(speech: older)), false)
        XCTAssertEqual(cause(status(429, #"{"code":"insufficient_quota"}"#), soniox)?.reason, .balance)
        // AssemblyAI says it with 400, which otherwise is about the one file.
        let empty = #"{"error":"Your current account balance is negative. Please top up to continue using the API."}"#
        XCTAssertEqual(cause(status(400, empty), ASRConfig(kind: .assemblyAI, model: "universal-3-5-pro"))?.reason, .balance)
        XCTAssertNil(cause(status(400, #"{"error":"The audio is not valid."}"#), ASRConfig(kind: .assemblyAI, model: "universal-3-5-pro")))
        // 404 for a new request is about the model, and for a job that Soniox had it is about that file.
        XCTAssertEqual(cause(status(404, ""), soniox)?.reason, .model)
        for error in [status(404, ""), .modelRetired("Soniox")] {
            XCTAssertNil(TranscriptionHold.cause(of: error, setup: .init(speech: soniox), hasLostJob: true))
        }
        XCTAssertEqual(cause(status(429, "Quota exceeded, check your plan and billing"), soniox)?.reason, .rateLimit)
        // Two custom servers never stop each other.
        let one = server("https://one.example/v1"), two = server("https://two.example/v1")
        XCTAssertEqual(cause(status(500, ""), one)?.scope.stops(.init(speech: one)), true)
        XCTAssertEqual(cause(status(500, ""), one)?.scope.stops(.init(speech: two)), false)
        let named = try XCTUnwrap(cause(status(401, ""), server("https://name:secret@one.example/v1?key=secret")))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(named.scope), as: UTF8.self).contains("secret"))
        // A full disk stops everything, also without a setup; other failures without one are the file's.
        XCTAssertEqual(TranscriptionHold.cause(of: CocoaError(.fileWriteOutOfSpace), setup: nil)?.scope, .everything)
        XCTAssertNil(TranscriptionHold.cause(of: status(401, ""), setup: nil))
        // A model on this Mac stops only files that use it.
        let parakeet = ASRConfig(kind: .parakeet)
        XCTAssertEqual(cause(TranscriberError.modelNotDownloaded, parakeet)?.scope.stops(.init(speech: soniox)), false)
        XCTAssertEqual(cause(TranscriberError.modelNotDownloaded, parakeet)?.scope.stops(.init(speech: parakeet)), true)
        for error in [TranscriberError.emptyAudio, .invalidResponse, .timedOut] { XCTAssertNil(cause(error, parakeet), "\(error)") }
        XCTAssertNil(cause(MediaError.invalidAudio, soniox))
    }

    private func unreadableNames(_ f: Fixture) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: f.root.path).filter { $0.contains("unreadable") }
    }

    /// AD-429: the list as 0.33.0 to 0.35.1 wrote it, with every field they had. Reading it back is
    /// generated code, which asks for every field that is not optional, also one with a default.
    func testTheListEarlierVersionsSavedIsKept() throws {
        let f = try fixture()
        f.gate.open = false
        f.clock.withLock { $0 = Date(timeIntervalSinceReferenceDate: 812_345_700) }
        let recording = try f.history.saveRecording(samples: Array(repeating: 0, count: 16_000), source: .imported)
        let old = #"""
            {"version":1,"jobs":[
             {"id":"job-1","createdAt":812345678.5,
              "options":{"profileID":"6B1F0C1E-0000-4000-8000-000000000001","refine":false,"timestamps":true,"identifySpeakers":false,"keep":"all"},
              "items":[
               {"id":"item-1","name":"First.m4a","output":"out\/First","state":"done","documentID":"document-1","withoutSpeakers":false,
                "holdsResult":false,"startedAt":812345679.5,"finishedAt":812345680.5},
               {"id":"item-2","name":"Second.m4a","input":"second.m4a","state":"failed","withoutSpeakers":false,"holdsResult":false,
                "error":{"code":"unsupported","message":"No audio.","media":"invalidAudio"},"startedAt":812345680.5,"finishedAt":812345681.5},
               {"id":"item-3","name":"Third.m4a","recordingID":"\#(recording.id)","state":"queued","withoutSpeakers":false,"holdsResult":false}]},
             {"id":"job-2","createdAt":812345682.5,
              "options":{"profileID":"6B1F0C1E-0000-4000-8000-000000000001","speechModel":{"kind":"qwen3","model":"example\/qwen"},"language":"en",
                         "refine":true,"timestamps":true,"identifySpeakers":true,"expectedSpeakerCount":2,"keep":"none"},
              "items":[
               {"id":"item-4","name":"Fourth.m4a","state":"done","withoutSpeakers":false,"holdsResult":true,"notice":"Not refined.",
                "startedAt":812345683.5,"finishedAt":812345684.5},
               {"id":"item-5","name":"Fifth.m4a","input":"fifth.m4a","state":"paused","documentID":"document-5","withoutSpeakers":true,
                "holdsResult":false,"startedAt":812345685.5},
               {"id":"item-6","name":"Sixth.m4a","input":"sixth.m4a","state":"running","withoutSpeakers":false,"holdsResult":false,
                "startedAt":812345686.5}]}]}
            """#
        func jobs(_ data: Data) throws -> [NSDictionary] {
            let list = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return Array(try XCTUnwrap(list["jobs"] as? [NSDictionary]).prefix(2))
        }
        let file = f.root.appendingPathComponent("transcription-queue.json")
        try Data(old.utf8).write(to: file)
        // The file that ran when Glyvox ended waits again.
        let expected = try jobs(Data(old.replacingOccurrences(of: #""state":"running""#, with: #""state":"queued""#).utf8))
        let inputs = f.root.appendingPathComponent("TranscriptionInputs")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        for name in ["second.m4a", "fifth.m4a", "sixth.m4a"] { try Data([1]).write(to: inputs.appendingPathComponent(name)) }

        // The second launch reads what this version wrote.
        for launch in 1...2 {
            let queue = queue(f)
            queue.start()
            XCTAssertNil(queue.issue, "launch \(launch)")
            XCTAssertEqual(states(queue, "job-1"), [.done, .failed, .queued], "launch \(launch)")
            XCTAssertEqual(states(queue, "job-2"), [.done, .paused, .queued], "launch \(launch)")
            XCTAssertEqual(queue.job("job-1")?.items[1].error?.media, .invalidAudio)
            XCTAssertEqual(queue.job("job-2")?.options.speechModel?.kind, .qwen3)
            XCTAssertEqual(try unreadableNames(f), [])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inputs.path).count, 3)
            // A new job saves the whole list.
            _ = try queue.submit([.recording(id: recording.id, name: "Later")], options: options)
            XCTAssertEqual(try jobs(Data(contentsOf: file)), expected, "launch \(launch)")
        }
    }

    /// AD-319: one job from another version neither hides the others nor is lost.
    func testAJobFromAnotherVersionStaysInTheList() throws {
        let f = try fixture()
        f.gate.open = false
        let first = queue(f)
        first.start()
        let known = try first.submit([stage(first, "Known.wav")], options: options)
        let newer = try first.submit([stage(first, "Newer.wav")], options: options)
        let file = f.root.appendingPathComponent("transcription-queue.json")
        func saved() throws -> [NSDictionary] {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            return try XCTUnwrap(object["jobs"] as? [NSDictionary])
        }
        var jobs = try saved().map { $0 as! [String: Any] }
        var items = try XCTUnwrap(jobs[1]["items"] as? [[String: Any]])
        items[0]["state"] = "waitingForApproval"
        jobs[1]["items"] = items
        try JSONSerialization.data(withJSONObject: ["version": 2, "jobs": [jobs[1], jobs[0]]]).write(to: file)

        let second = queue(f)
        second.start()
        XCTAssertEqual(second.jobs.map(\.id), [known.id])
        XCTAssertNotNil(second.issue)
        f.clock.withLock { $0 += TranscriptionQueue.retention + 60 }
        second.purgeExpired()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: second.inputsDirectory.path).count, 2,
                       "Its staged file is not a forgotten one")
        try second.cancel(jobID: known.id)
        try second.remove(jobID: known.id)
        XCTAssertEqual(try saved(), [jobs[1] as NSDictionary], "Written back as it was")
        XCTAssertNil(second.job(newer.id))
        XCTAssertNotNil(second.issue, "Saving the others does not hide it")
        try second.removeContent(history: true, audio: true)
        XCTAssertNil(second.issue)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testCleanupScopesRemoveWhatTheQueueHolds() async throws {
        let f = try fixture()
        let queue = queue(f, decode: { _, offset, _ in [.init(start: offset, end: offset + 1, text: "Words")] })
        queue.start()
        var none = options
        none.keep = .none
        let held = try queue.submit([stage(queue, "Held.wav")], options: none)
        try await until("held") { queue.job(held.id)?.isFinished == true }
        f.gate.open = false
        let waiting = try queue.submit([stage(queue, "Waiting.wav")], options: options)
        await queue.suspendWork()
        try queue.removeContent(history: true, audio: false)
        XCTAssertNil(queue.job(held.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("TranscriptionResults").path))
        XCTAssertEqual(states(queue, waiting.id), [.queued])
        try queue.removeContent(history: false, audio: true)
        XCTAssertEqual(states(queue, waiting.id), [.cancelled])
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.inputsDirectory.path))
        try queue.removeContent(history: true, audio: true)
        XCTAssertTrue(queue.jobs.isEmpty)
        queue.resumeWork()
    }

    /// An interrupted cleanup continues at launch before the queue has started.
    func testCleanupBeforeTheQueueStartsKeepsTheSavedJobs() async throws {
        let f = try fixture()
        let offsets = Locked<[Double]>([])
        let decode: Decode = { _, offset, _ in
            let seen = offsets.withLock { $0.append(offset); return $0.count }
            if seen == 2 { try await Task.sleep(for: .seconds(60)) }
            return [.init(start: offset, end: offset + 1, text: " w")]
        }
        let first = queue(f, decode: decode)
        first.start()
        let job = try first.submit([stage(first, "Long.wav", seconds: 40)], options: options)
        try await until("second window") { offsets.value.count == 2 }
        await first.beginDataMaintenance()
        XCTAssertNil(first.activity)
        XCTAssertThrowsError(try first.submit([stage(first, "Late.wav")], options: options), "Nothing joins during a cleanup")

        let second = queue(f, decode: decode)
        await second.beginDataMaintenance()
        await second.beginDataMaintenance()   // A retried cleanup prepares again.
        try f.history.deleteHistoryKeepingAudio()
        try second.removeContent(history: true, audio: false)
        XCTAssertEqual(states(second, job.id), [.paused], "An unfinished file outlives its deleted checkpoint")
        XCTAssertEqual(offsets.value.count, 2)
        second.endDataMaintenance()
        try await until("finish") { states(second, job.id) == [.done] }
        XCTAssertEqual(offsets.value.dropFirst(2).first, 0, "The file starts over: its partial text was deleted")
        XCTAssertEqual(try second.document(jobID: job.id, itemID: job.items[0].id).words.count, 2)
    }

    func testAPersonsMediaWorkRunsBeforeTheBatchAndTheBatchContinues() async throws {
        let f = try fixture()
        let offsets = Locked<[Double]>([])
        let delay = ManualDelay()
        let queue = queue(f, decode: { _, offset, _ in
            let seen = offsets.withLock { $0.append(offset); return $0.count }
            if seen == 2 { try await Task.sleep(for: .seconds(60)) }
            return [.init(start: offset, end: offset + 1, text: " w")]
        }, delay: { await delay.wait() })
        queue.start()
        let job = try queue.submit([stage(queue, "Long.wav", seconds: 40)], options: options)
        try await until("second window") { offsets.value.count == 2 }

        var ran = await queue.runFirst {
            XCTAssertNil(queue.activity, "The current file has stopped")
            XCTAssertEqual(states(queue, job.id), [.paused])
            f.gate.open = false   // What starting a job on the window's runner does.
        }
        XCTAssertTrue(ran)
        ran = await queue.runFirst { XCTFail("Other work holds the engines") }
        XCTAssertFalse(ran)
        XCTAssertEqual(offsets.value.count, 2, "The batch waits for that work")
        f.gate.open = true
        try await until("resume delay") { delay.count == 1 }
        delay.fire()
        try await until("finish") { states(queue, job.id) == [.done] }
        XCTAssertEqual(offsets.value.count, 3, "Only the interrupted window runs again")

        ran = await queue.runFirst {}
        XCTAssertTrue(ran, "Without a batch the work starts at once")
        await queue.beginDataMaintenance()
        ran = await queue.runFirst { XCTFail("A cleanup is running") }
        XCTAssertFalse(ran)
        queue.endDataMaintenance()
    }

    func testProfileAndOverridesApplyToTheJobOnly() async throws {
        let f = try fixture()
        f.settings.llm = LLMConfig(kind: .openAI, model: "fixture-model")
        f.dictionary.add(.init(term: "Glyvox", aliases: ["glide vox"]))
        let checked = Locked<[String]>([])
        let pipeline = DictationPipeline(settings: f.settings, dictionary: f.dictionary, profiles: f.profiles, history: f.history,
            factory: f.factory, insertText: { _, _, _ in XCTFail("A queued file was inserted"); return .init(method: .accessibility, notice: nil) },
            requestMicrophoneAccess: { XCTFail("Asked for the microphone"); return false })
        pipeline.mediaPreflight = { asr, _, refines in checked.withLock { $0.append("\(asr.engineID) \(refines)") } }
        let active = f.profiles.activeProfile
        var profile = RefinementProfile(name: "Notes", instructions: "Keep the words.")
        profile.sendsAutomatically = true
        profile.output = .init(kind: .copy)
        profile = f.profiles.add(profile)
        f.profiles.setActive(active.id)
        let asr = f.settings.asr

        let queue = queue(f, resolve: { [weak pipeline] in try await XCTUnwrap(pipeline).mediaRequest(for: $0) })
        queue.start()
        let job = try queue.submit([stage(queue, "A.wav", seconds: 2)], options: .init(profileID: profile.id,
            speechModel: ProfileSpeechModel(config: ASRConfig(kind: .senseVoiceMultilingual)), language: "ja"))
        try await until("profile") { queue.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(queue, job.id), [.done], queue.job(job.id)?.items[0].error?.message ?? "")
        let document = try queue.document(jobID: job.id, itemID: job.items[0].id)
        XCTAssertEqual(document.originalText, "glide vox ja")
        XCTAssertEqual(document.text, "Glyvox ja [Notes]")
        XCTAssertEqual(document.configuration.dictation?.profileID, profile.id)
        XCTAssertEqual(checked.value, ["sherpa-onnx:senseVoiceMultilingual true"])
        XCTAssertEqual(f.profiles.activeProfile.id, active.id)
        XCTAssertEqual(f.settings.asr, asr)
        XCTAssertEqual(try f.history.count(), 0, "Queued files never become dictations")
        XCTAssertFalse(pipeline.isBusy)

        // The same file through the app's own text-only path gives the same text.
        let direct = try await pipeline.mediaDictation(refine: true, profileID: profile.id,
            speechModel: ProfileSpeechModel(config: ASRConfig(kind: .senseVoiceMultilingual)), language: "ja")
            .recognize(Array(repeating: 0.125, count: 32_000))
        let refined = try await XCTUnwrap(direct.refinement).run()
        XCTAssertEqual(refined.text, document.text)

        f.gate.open = false
        let orphan = try queue.submit([stage(queue, "B.wav")], options: .init(profileID: profile.id))
        f.profiles.remove(id: profile.id)
        f.gate.open = true
        try await until("deleted profile") { queue.job(orphan.id)?.isFinished == true }
        XCTAssertEqual(queue.job(orphan.id)?.items[0].error?.code, .notFound)
        pipeline.mediaPreflight = { _, _, _ in throw RecordingPrerequisiteError("Model missing", kind: .modelMissing) }
        let blocked = try queue.submit([stage(queue, "C.wav")], options: .init(profileID: active.id, refine: false))
        try await until("setup") { queue.job(blocked.id)?.isFinished == true }
        XCTAssertEqual(queue.job(blocked.id)?.items[0].error, .init(code: .setupRequired, message: "Model missing"))

        XCTAssertTrue(pipeline.allowsQueuedMedia)
        pipeline.isProcessingMedia = true
        XCTAssertFalse(pipeline.allowsQueuedMedia, "Window imports come first")
    }

    func testResumingKeepsTheChineseScriptTheTranscriptionStartedWith() async throws {
        let f = try fixture()
        let offsets = Locked<[Double]>([])
        let script = Locked(ChineseScript.traditional)
        let queue = queue(f, decode: { _, offset, _ in
            let seen = offsets.withLock { $0.append(offset); return $0.count }
            if seen == 2 { try await Task.sleep(for: .seconds(60)) }
            return [.init(start: offset, end: offset + 1, text: "这个项目")]
        }, resolve: { _ in
            MediaRequest(configuration: try MediaConfiguration(
                timing: ASRConfig(kind: .senseVoiceMultilingual, chineseScript: script.value), identifySpeakers: false))
        })
        queue.start()
        let job = try queue.submit([stage(queue, "Long.wav", seconds: 40)], options: options)
        try await until("second window") { offsets.value.count >= 2 }
        f.gate.open = false
        try await until("pause") { states(queue, job.id) == [.paused] }
        script.withLock { $0 = .simplified }
        f.gate.open = true
        try await until("finish") { queue.job(job.id)?.isFinished == true }
        let document = try queue.document(jobID: job.id, itemID: job.items[0].id)
        XCTAssertGreaterThan(document.words.count, 1)
        XCTAssertFalse(document.text.contains("这"), document.text)
        XCTAssertFalse(document.originalText.contains("這"), document.originalText)
        XCTAssertEqual(document.configuration.chineseScript, .traditional)
    }

    /// AD-344: a file still waiting from 0.37, whose Soniox model had no name, runs with the one it was given.
    func testAWaitingFileFromBeforeKeepsTheSonioxModelItWasGiven() async throws {
        let f = try fixture()
        f.gate.open = false
        let before = queue(f)
        before.start()
        let job = try before.submit([stage(before, "Waiting.wav")], options: options)
        let file = f.root.appendingPathComponent("transcription-queue.json")
        let saved = try String(contentsOf: file, encoding: .utf8)
        let old = saved.replacingOccurrences(of: #""options"\s*:\s*\{"#, with: #""options":{"speechModel":{"kind":"soniox","model":""},"#,
                                             options: .regularExpression)
        XCTAssertNotEqual(old, saved)
        try Data(old.utf8).write(to: file)

        let used = Locked("")
        let after = queue(f, decode: { _, offset, _ in [.init(start: offset, end: offset + 1, text: "Words")] }, resolve: { options in
            let speech = try XCTUnwrap(options.speechModel).applying(to: ASRConfig())
            let engine = try MediaConfiguration(timing: speech, identifySpeakers: false).asr.engineID
            used.withLock { $0 = engine }
            return MediaRequest(configuration: MediaConfiguration(identifySpeakers: false)) // Nothing is sent to Soniox here.
        })
        after.start()
        f.gate.open = true
        try await until("finish") { after.job(job.id)?.isFinished == true }
        XCTAssertEqual(states(after, job.id), [.done])
        XCTAssertEqual(used.value, "soniox:stt-async-v5")
    }

    func testTimedConfigurationKeepsTheChosenEngineOrRefuses() throws {
        XCTAssertEqual(try MediaConfiguration(timing: ASRConfig(kind: .soniox, model: "stt-async-v6", chineseScript: .simplified), identifySpeakers: false).chineseScript,
                       .simplified)
        for model in MediaConfiguration.LocalModel.allCases {
            let original = MediaConfiguration(identifySpeakers: false, localModel: model).asr
            let timed = try MediaConfiguration(timing: original, identifySpeakers: false)
            XCTAssertEqual(timed.asr.engineID, original.engineID, "\(model)")
        }
        XCTAssertEqual(try MediaConfiguration(timing: ASRConfig(kind: .soniox, model: "stt-async-v5"), identifySpeakers: true).engine, .soniox)
        XCTAssertThrowsError(try MediaConfiguration(timing: ASRConfig(kind: .openAI, model: "gpt-transcribe"), identifySpeakers: false)) {
            XCTAssertEqual(TranscriptionItemError($0).code, .unsupported)
        }
    }
}
#endif
