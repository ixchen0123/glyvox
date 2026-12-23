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
        let clock = Locked(Date())
        init(root: URL, suite: String, factory: EngineFactory) throws {
            self.root = root; self.factory = factory
            history = try HistoryStore(directory: root)
            settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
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

    private func fixture() throws -> Fixture {
        let suite = "transcription-queue-\(UUID())"
        let root = TestScratch.directory.appendingPathComponent(suite)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("Read a credential"); return nil },
                                    transcriberBuilder: { _ in Speech() }, refinerBuilder: { _ in Cleanup() })
        let fixture = try Fixture(root: root, suite: suite, factory: factory)
        let history = fixture.history
        addTeardownBlock {
            try history.close()
            try? FileManager.default.removeItem(at: root)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        return fixture
    }

    private typealias Decode = @Sendable ([Float], Double, ASRConfig) async throws -> [TranscriptWord]

    /// The expiry timer asks for an hour and never fires here.
    private func queue(_ f: Fixture, decode: @escaping Decode = { _, _, _ in [] },
                       resolve: (@MainActor (TranscriptionJobOptions) async throws -> MediaRequest)? = nil,
                       speakers: @escaping MediaJobRunner.SpeakerDecoder = { _, _ in [] },
                       delay: @escaping @Sendable () async -> Void = {}) -> TranscriptionQueue {
        let runner = MediaJobRunner(history: f.history, directory: f.root, factory: f.factory,
                                    credentialReader: { _ in XCTFail("Read a credential"); return nil },
                                    windowDecoder: decode, speakerDecoder: speakers)
        let gate = f.gate, clock = f.clock
        return TranscriptionQueue(history: f.history, directory: f.root, runner: runner,
            resolve: resolve ?? { _ in MediaRequest(configuration: MediaConfiguration(identifySpeakers: false)) },
            allowed: { gate.open }, now: { clock.value }, sleep: { duration in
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
        let deadline = Date().addingTimeInterval(15)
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
        XCTAssertThrowsError(try queue.document(jobID: none.id, itemID: none.items[0].id))
        XCTAssertNoThrow(try queue.document(jobID: none.id, itemID: none.items[1].id))
        f.clock.withLock { $0 += TranscriptionQueue.retention + 1 }
        queue.purgeExpired()
        XCTAssertThrowsError(try queue.document(jobID: none.id, itemID: none.items[1].id), "Held results last a day")
        f.clock.withLock { $0 += 31 * 24 * 3600 }
        queue.purgeExpired()
        XCTAssertTrue(queue.jobs.isEmpty)
        XCTAssertEqual(try f.history.documents().count, 1)
    }

    func testInputsAreOnlyStagedFilesAndDamagedOrForgottenOnesAreHandled() throws {
        let f = try fixture()
        f.gate.open = false
        let file = f.root.appendingPathComponent("transcription-queue.json")
        try Data("{broken".utf8).write(to: file)
        let queue = queue(f)
        queue.start()
        XCTAssertNotNil(queue.issue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("transcription-queue.unreadable.json").path))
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
            .process(Array(repeating: 0.125, count: 32_000)) {}
        XCTAssertEqual(direct.final, document.text)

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

    func testTimedConfigurationKeepsTheChosenEngineOrRefuses() throws {
        XCTAssertEqual(try MediaConfiguration(timing: ASRConfig(kind: .soniox, chineseScript: .simplified), identifySpeakers: false).chineseScript,
                       .simplified)
        for model in MediaConfiguration.LocalModel.allCases {
            let original = MediaConfiguration(identifySpeakers: false, localModel: model).asr
            let timed = try MediaConfiguration(timing: original, identifySpeakers: false)
            XCTAssertEqual(timed.asr.engineID, original.engineID, "\(model)")
        }
        XCTAssertEqual(try MediaConfiguration(timing: ASRConfig(kind: .soniox), identifySpeakers: true).engine, .soniox)
        XCTAssertThrowsError(try MediaConfiguration(timing: ASRConfig(kind: .openAI), identifySpeakers: false)) {
            XCTAssertEqual(TranscriptionItemError($0).code, .unsupported)
        }
    }
}
#endif
