import XCTest
@testable import GlyvoxCore

@MainActor
final class HistoryRetranscriptionTests: XCTestCase {
    /// Detached recordings, retranscription and retry after a speech failure stay review-only.
    func testReviewOnlyRetranscriptionAndRetryNeverInsertOrDuplicateHistory() async throws {
        // DetachedRecordingReviewDoesNotRecreateDeletedHistory
        do {
            let fixture = try Fixture(speech: HistorySpeech([.success("Reviewed audio")]))
            defer { fixture.cleanUp() }
            let original = try fixture.saveOriginal()
            let asset = try XCTUnwrap(fixture.history.recording(id: XCTUnwrap(original.recordingID)))
            try fixture.history.deleteHistoryKeepingAudio()
            fixture.pipeline.retranscribe(asset)
            try await waitUntil("Detached recording review finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(fixture.pipeline.reviewOutcome?.final, "Reviewed audio")
            XCTAssertEqual(try fixture.history.count(), 0)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertTrue(fixture.probe.outcomes.isEmpty)
            XCTAssertNotNil(fixture.history.audioURL(for: asset))
        }
        // RetranscriptionReturnsReviewWithoutInsertionOrDuplicateHistory
        do {
            let fixture = try Fixture(speech: HistorySpeech([.success("New transcription")]))
            defer { fixture.cleanUp() }
            let original = try fixture.saveOriginal()

            fixture.pipeline.retranscribe(original)
            try await waitUntil("Retranscription finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }

            XCTAssertEqual(fixture.pipeline.reviewOutcome?.raw, "New transcription")
            XCTAssertEqual(fixture.pipeline.reviewOutcome?.final, "New transcription")
            XCTAssertNil(fixture.pipeline.lastOutcome)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertTrue(fixture.probe.outcomes.isEmpty)
            XCTAssertEqual(try fixture.history.recent(), [original])
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)

            fixture.pipeline.dismissReview()
            XCTAssertNil(fixture.pipeline.reviewOutcome)
            XCTAssertEqual(fixture.pipeline.state, .idle)
        }
        // RetryAfterSpeechFailureKeepsReviewOnlyDelivery
        do {
            let fixture = try Fixture(speech: HistorySpeech([.failure, .success("Recovered transcription")]))
            defer { fixture.cleanUp() }
            let original = try fixture.saveOriginal()

            fixture.pipeline.retranscribe(original)
            try await waitUntil("Failed retranscription retains audio") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertTrue(fixture.pipeline.hasRecoverableRecording)
            XCTAssertNotNil(fixture.pipeline.lastIssue)
            XCTAssertNil(fixture.pipeline.reviewOutcome)
            XCTAssertEqual(fixture.probe.blockedRecordings, 0, "Review errors must stay in the review UI")

            fixture.pipeline.retryRecording()
            try await waitUntil("Retry finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }

            XCTAssertEqual(fixture.pipeline.reviewOutcome?.final, "Recovered transcription")
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertNil(fixture.pipeline.lastOutcome)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertTrue(fixture.probe.outcomes.isEmpty)
            XCTAssertEqual(try fixture.history.recent(), [original])
        }
    }

    /// A cancelled review cannot change a new recording or review, and maintenance rejects active work.
    func testCancelledReviewsAndLateASRCannotChangeNewerWork() async throws {
        // CancelledReviewCannotChangeNewRecordingWhenSpeechReturnsLate
        do {
            let speech = HistorySpeech([.suspended("Late transcription")])
            let fixture = try Fixture(speech: speech)
            defer { fixture.cleanUp(); Task { await speech.release(call: 1) } }
            let original = try fixture.saveOriginal()

            fixture.pipeline.retranscribe(original)
            try await waitUntil("First ASR call starts") { await speech.callCount == 1 }
            fixture.pipeline.dismissReview()
            fixture.pipeline.startRecording()
            try await waitUntil("New recording starts") { fixture.pipeline.isRecording }

            await speech.release(call: 1)
            // Waiting on the same factory lease proves the old ASR operation has returned.
            try await fixture.factory.prepare(fixture.settings.asr)
            for _ in 0..<10 { await Task.yield() }

            XCTAssertEqual(fixture.pipeline.state, .recording)
            XCTAssertTrue(fixture.recorder.isRecording)
            XCTAssertNil(fixture.pipeline.reviewOutcome)
            XCTAssertNil(fixture.pipeline.lastOutcome)
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertEqual(try fixture.history.recent(), [original])
        }
        // CancelledReviewCannotOverwriteNewReview
        do {
            let speech = HistorySpeech([.suspended("Stale transcription"), .success("Current transcription")])
            let fixture = try Fixture(speech: speech)
            defer { fixture.cleanUp(); Task { await speech.release(call: 1) } }
            let original = try fixture.saveOriginal()

            fixture.pipeline.retranscribe(original)
            try await waitUntil("First ASR call starts") { await speech.callCount == 1 }
            fixture.pipeline.dismissReview()
            fixture.pipeline.retranscribe(original)
            await speech.release(call: 1)
            try await waitUntil("Replacement review finishes") {
                fixture.pipeline.reviewOutcome?.final == "Current transcription" && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery
            }

            XCTAssertEqual(fixture.pipeline.reviewOutcome?.raw, "Current transcription")
            XCTAssertNil(fixture.pipeline.lastOutcome)
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertTrue(fixture.probe.outcomes.isEmpty)
            XCTAssertEqual(try fixture.history.recent(), [original])
        }
        // MaintenanceRejectsActiveWorkAndLateCancelledASRCannotRestoreHistory
        do {
            let speech = HistorySpeech([.suspended("Late text")])
            let fixture = try Fixture(speech: speech)
            defer { fixture.cleanUp(); Task { await speech.release(call: 1) } }
            fixture.pipeline.insertionEnabled = false
            fixture.pipeline.processSamples(Fixture.samples)
            try await waitUntil("Speech begins") { await speech.callCount == 1 }
            XCTAssertThrowsError(try fixture.pipeline.beginDataMaintenance())
            fixture.pipeline.cancel()
            try fixture.pipeline.beginDataMaintenance()
            try await fixture.pipeline.prepareDataRemoval(.historyAndAudio)
            try fixture.history.deleteAll()
            await speech.release(call: 1)
            try await fixture.factory.prepare(fixture.settings.asr)
            for _ in 0..<10 { await Task.yield() }
            XCTAssertEqual(try fixture.history.count(), 0)
            XCTAssertNil(fixture.pipeline.lastOutcome)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            fixture.pipeline.endDataMaintenance()
        }
    }

    /// AD-440: a long recording transcribed again had the time limit of a dictation someone waits for, and
    /// Apple Intelligence could not finish it in one request. Dictation itself stays as it was.
    func testALongReviewIsRefinedInPartsWithTimeForItsLength() async throws {
        let sentence = "We all met on Monday morning and looked at the whole plan again."
        // Four parts, so that refined ones stand on both sides of the one that fails.
        let words = Array(repeating: sentence, count: 120).joined(separator: " ")
        let asked = Locked<[String]>([]), limits = Locked<[TimeInterval]>([])
        let fixture = try Fixture(speech: HistorySpeech([.success(words), .success(words)]), refiner: { config in
            limits.withLock { $0.append(config.timeoutSeconds) }
            return ReviewRefiner(asked: asked, failing: 1)
        })
        defer { fixture.cleanUp() }
        fixture.settings.llm = LLMConfig(kind: .appleIntelligence)
        fixture.settings.llm.timeoutSeconds = 20
        let original = try fixture.saveOriginal()

        fixture.pipeline.retranscribe(original)
        try await waitUntil("The review finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
        let parts = asked.value
        XCTAssertGreaterThan(parts.count, 2)
        XCTAssertEqual(parts.joined(separator: " "), words, "Nothing is left out or sent twice")
        XCTAssertEqual(limits.value, [300], "One model for every part, with the longest time a part can get")
        XCTAssertEqual(fixture.pipeline.reviewOutcome?.raw, words)
        XCTAssertEqual(fixture.pipeline.reviewOutcome?.final,
                       parts.enumerated().map { $0.offset == 1 ? $0.element : $0.element + " Done." }.joined(separator: " "),
                       "Only the part that failed keeps its recognized words")
        XCTAssertEqual(fixture.pipeline.lastIssue?.hasPrefix("Part of the text couldn’t be refined; that part is shown as raw text."), true, fixture.pipeline.lastIssue ?? "nil")

        asked.withLock { $0 = [] }
        limits.withLock { $0 = [] }
        fixture.pipeline.insertionEnabled = false
        fixture.pipeline.processSamples(Fixture.samples)
        try await waitUntil("The dictation finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
        XCTAssertEqual(asked.value, [words])
        XCTAssertEqual(limits.value, [20])
    }

    /// AD-470: the person waited for the whole limit and then got the words as recognized anyway.
    func testADictationTooLongToRefineInTimeArrivesAtOnce() async throws {
        let sentence = "We all met on Monday morning and looked at the whole plan again."
        let words = Array(repeating: sentence, count: 120).joined(separator: " ")
        let notice = "This dictation is too long to refine in time; raw text inserted. Dictate in shorter parts, or raise Timeout in Models."
        for (label, seconds, limit, retried, isSent) in [("slow Mac", 20.0, 20.0, false, false), ("slow Mac, retry", 20, 20, true, false),
                                                        ("more time", 20, 60, false, true), ("fast Mac", 4, 20, false, true), ("nothing refined before", 0, 20, false, true)] {
            let asked = Locked<[String]>([])
            let fixture = try Fixture(speech: HistorySpeech((retried ? [.failure] : []) + [.success(words)]), refiner: { _ in ReviewRefiner(asked: asked, failing: -1) })
            defer { fixture.cleanUp() }
            fixture.settings.llm = LLMConfig(kind: .appleIntelligence)
            fixture.settings.llm.timeoutSeconds = limit
            if seconds > 0 {
                try fixture.saveRefined(String(sentence.prefix(20)), seconds: 1)
                for _ in 0..<3 { try fixture.saveRefined(Array(repeating: sentence, count: 60).joined(separator: " "), seconds: seconds) }
            }
            var states: [String] = []
            fixture.pipeline.onStateChange = {
                switch $0 {
                case .refining: states.append("refining")
                case .notice(let text, _): states.append(text)
                default: break
                }
            }
            if retried {
                fixture.pipeline.startRecording()
                try await waitUntil("\(label): recording") { fixture.pipeline.isRecording }
                fixture.pipeline.stopAndProcess()
                try await waitUntil("\(label): kept") { !fixture.pipeline.isBusy && fixture.pipeline.hasRecoverableRecording }
                fixture.pipeline.retryRecording()
            } else {
                fixture.pipeline.processSamples(Fixture.samples)
            }
            try await waitUntil("\(label): finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(asked.value, isSent ? [words] : [], label)
            XCTAssertEqual(fixture.probe.insertedTexts, [isSent ? words + " Done." : words], label)
            XCTAssertEqual(states.contains("refining"), isSent, label)
            XCTAssertEqual(states.contains(notice), !isSent, "\(label): \(states)")
            let record = try XCTUnwrap(fixture.history.recent().first, label)
            XCTAssertEqual(record.error, isSent ? nil : "This dictation is too long to refine in time. Dictate in shorter parts, or raise Timeout in Models.", label)
            if !isSent { XCTAssertEqual(record.llmMs, 0, label) }
        }
    }

    /// AD-470: after Remove History the text of a retry only goes to History, and nobody waits for it.
    func testARetryThatOnlyGoesToHistoryHasTimeForItsLength() async throws {
        let sentence = "We all met on Monday morning and looked at the whole plan again."
        let words = Array(repeating: sentence, count: 120).joined(separator: " ")
        for failing in [-1, 1] {
            let asked = Locked<[String]>([]), limits = Locked<[TimeInterval]>([])
            let fixture = try Fixture(speech: HistorySpeech([.failure, .success(words)]), refiner: { config in
                limits.withLock { $0.append(config.timeoutSeconds) }
                return ReviewRefiner(asked: asked, failing: failing)
            })
            defer { fixture.cleanUp() }
            fixture.settings.llm = LLMConfig(kind: .appleIntelligence)
            fixture.pipeline.startRecording()
            try await waitUntil("recording") { fixture.pipeline.isRecording }
            fixture.pipeline.stopAndProcess()
            try await waitUntil("kept") { !fixture.pipeline.isBusy && fixture.pipeline.hasRecoverableRecording }
            try fixture.pipeline.beginDataMaintenance()
            try await fixture.pipeline.prepareDataRemoval(.history)
            fixture.pipeline.endDataMaintenance()
            try fixture.saveRefined(String(sentence.prefix(20)), seconds: 1)
            // So slow that even one part would seem too long.
            for _ in 0..<3 { try fixture.saveRefined(Array(repeating: sentence, count: 60).joined(separator: " "), seconds: 2_000) }
            asked.withLock { $0 = [] }
            limits.withLock { $0 = [] }

            fixture.pipeline.retryRecording()
            try await waitUntil("saved") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            let parts = asked.value
            XCTAssertGreaterThan(parts.count, 2)
            XCTAssertEqual(parts.joined(separator: " "), words)
            XCTAssertEqual(limits.value, [300])
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.finalText, parts.enumerated().map { $0.offset == failing ? $0.element : $0.element + " Done." }.joined(separator: " "))
            let removed = "Nothing was pasted because you removed History after this recording."
            XCTAssertEqual(record.error, failing < 0 ? removed
                : "Part of the text couldn’t be refined; that part is shown as raw text. The refinement response was incomplete.\n" + removed)
        }
    }

    /// AD-440: only a text nobody waits for gets more than the time the person set.
    func testOnlyLongTextWorkGetsTimeForItsLength() throws {
        let fixture = try Fixture(speech: HistorySpeech([]))
        defer { fixture.cleanUp() }
        let words = String(repeating: "會", count: 1_500)
        for (kind, dictation) in [(LLMProviderKind.appleIntelligence, 20.0), (.codex, 60)] {
            fixture.settings.llm = LLMConfig(kind: kind)
            fixture.settings.llm.timeoutSeconds = 20
            var snapshot = fixture.pipeline.recordingSnapshot()
            XCTAssertEqual(DictationPipeline.refinementLimit(for: words, snapshot: snapshot), dictation)
            snapshot.refinesLongText = true
            XCTAssertEqual(DictationPipeline.refinementLimit(for: words, snapshot: snapshot), 120)
            XCTAssertEqual(DictationPipeline.refinementLimit(for: "", snapshot: snapshot), dictation)
        }
    }

    /// Audio saves follow retention, failed saves retry without duplicates, history and audio cleanup handle pending saves.
    func testAudioRetentionSaveRetryAndCleanupKeepPendingAudioConsistent() async throws {
        // SuccessfulDictationSavesAudioWhenRetentionEnabled
        do {
            let fixture = try Fixture(speech: HistorySpeech([.success("Saved transcription")]))
            defer { fixture.cleanUp() }
            fixture.settings.audioRetention = .week
            fixture.pipeline.insertionEnabled = false

            fixture.pipeline.processSamples(Fixture.samples)
            try await waitUntil("Dictation and audio save finish") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }

            let records = try fixture.history.recent()
            XCTAssertEqual(records.count, 1)
            let record = try XCTUnwrap(records.first)
            XCTAssertEqual(record.finalText, "Saved transcription")
            XCTAssertFalse(record.inserted)
            XCTAssertNotNil(record.audioFilename)
            XCTAssertNotNil(fixture.history.audioURL(for: record))
            let samples = try fixture.history.audioSamples(for: record)
            XCTAssertEqual(samples.count, Fixture.samples.count)
            XCTAssertEqual(try XCTUnwrap(samples.first), 0.125, accuracy: 1.0 / 32767)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Saved transcription")
            XCTAssertEqual(fixture.probe.outcomes.count, 1)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertNil(fixture.pipeline.reviewOutcome)
            XCTAssertNil(fixture.pipeline.historyStorageError)
            XCTAssertNil(fixture.pipeline.audioStorageError)
        }
        // SuccessfulDictationDoesNotSaveAudioByDefault
        do {
            let fixture = try Fixture(speech: HistorySpeech([.success("Text only")]))
            defer { fixture.cleanUp() }
            XCTAssertEqual(fixture.settings.audioRetention, .off)
            fixture.pipeline.insertionEnabled = false

            fixture.pipeline.processSamples(Fixture.samples)
            try await waitUntil("Text-only dictation finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }

            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.finalText, "Text only")
            XCTAssertNil(record.audioFilename)
            XCTAssertNil(fixture.history.audioURL(for: record))
            XCTAssertNil(fixture.pipeline.historyStorageError)
        }
        // FailedAudioSaveRetainsSamplesForExplicitRetryWithoutDuplicates
        do {
            let fixture = try Fixture(speech: HistorySpeech([.success("Pending transcription")]))
            defer { fixture.cleanUp() }
            fixture.settings.audioRetention = .week
            fixture.pipeline.insertionEnabled = false
            let blocker = fixture.directory.appendingPathComponent("Recordings")
            try Data("blocks the recordings directory".utf8).write(to: blocker)

            fixture.pipeline.processSamples(Fixture.samples)
            try await waitUntil("Failed audio save finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }

            XCTAssertNotNil(fixture.pipeline.historyStorageError)
            XCTAssertEqual(try fixture.history.count(), 0)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Pending transcription")

            try FileManager.default.removeItem(at: blocker)
            await fixture.pipeline.retryHistorySave()

            XCTAssertNil(fixture.pipeline.historyStorageError)
            XCTAssertNil(fixture.pipeline.audioStorageError)
            let records = try fixture.history.recent()
            XCTAssertEqual(records.count, 1)
            let record = try XCTUnwrap(records.first)
            XCTAssertEqual(record.finalText, "Pending transcription")
            XCTAssertNotNil(record.audioFilename)
            let samples = try fixture.history.audioSamples(for: record)
            XCTAssertEqual(samples.count, Fixture.samples.count)
            XCTAssertTrue(zip(samples, Fixture.samples).allSatisfy { pair in abs(pair.0 - pair.1) <= 1.0 / 32767 })

            await fixture.pipeline.retryHistorySave()

            XCTAssertEqual(try fixture.history.recent(), [record])
            XCTAssertNil(fixture.pipeline.historyStorageError)
            XCTAssertEqual(try fixture.history.audioSamples(for: record), samples)
        }
        // HistoryCleanupDiscardsPendingTextButKeepsItsAudio
        do {
            let fixture = try Fixture(speech: HistorySpeech([.success("Text to remove")]))
            defer { fixture.cleanUp() }
            fixture.settings.audioRetention = .forever
            fixture.pipeline.insertionEnabled = false
            let blocker = fixture.directory.appendingPathComponent("Recordings")
            try Data([1]).write(to: blocker)
            fixture.pipeline.processSamples(Fixture.samples)
            try await waitUntil("Save fails") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertNotNil(fixture.pipeline.historyStorageError)
            try FileManager.default.removeItem(at: blocker)
            try fixture.pipeline.beginDataMaintenance()
            try await fixture.pipeline.prepareDataRemoval(.history)
            try fixture.history.deleteHistoryKeepingAudio()
            fixture.pipeline.startRecording()
            XCTAssertFalse(fixture.recorder.isRecording, "Maintenance blocks new capture")
            fixture.pipeline.endDataMaintenance()
            await fixture.pipeline.retryHistorySave()
            XCTAssertEqual(try fixture.history.count(), 0)
            XCTAssertEqual(try fixture.history.recordings().entries.count, 1)
            XCTAssertNil(fixture.pipeline.lastOutcome)
        }
        // AudioCleanupPreventsPendingSaveFromRestoringAudio
        do {
            let fixture = try Fixture(speech: HistorySpeech([.success("Keep this text")]))
            defer { fixture.cleanUp() }
            fixture.settings.audioRetention = .forever
            fixture.pipeline.insertionEnabled = false
            let blocker = fixture.directory.appendingPathComponent("Recordings")
            try Data([1]).write(to: blocker)
            fixture.pipeline.processSamples(Fixture.samples)
            try await waitUntil("Save fails") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            try FileManager.default.removeItem(at: blocker)
            try fixture.pipeline.beginDataMaintenance()
            try await fixture.pipeline.prepareDataRemoval(.audio)
            try fixture.history.deleteAllAudio()
            await fixture.pipeline.retryHistorySave()
            XCTAssertEqual(try fixture.history.count(), 0, "Save Retry is fenced")
            fixture.pipeline.endDataMaintenance()
            await fixture.pipeline.retryHistorySave()
            XCTAssertEqual(try fixture.history.recent().first?.finalText, "Keep this text")
            XCTAssertEqual(try fixture.history.recordings().entries.count, 0)
        }
    }

    private final class Probe {
        var insertedTexts: [String] = []
        var outcomes: [DictationOutcome] = []
        var blockedRecordings = 0
    }

    @MainActor
    private struct Fixture {
        static let samples = [Float](repeating: 0.125, count: 16_000)
        let suite: String
        let directory: URL
        let settings: AppSettings
        let history: HistoryStore
        let factory: EngineFactory
        let recorder: HistoryTestRecorder
        let pipeline: DictationPipeline
        let probe: Probe

        init(speech: HistorySpeech, refiner: (@Sendable (LLMConfig) -> any Refiner)? = nil) throws {
            suite = "glyvox.history-retranscription.\(UUID().uuidString)"
            directory = TestScratch.directory.appendingPathComponent(suite)
            settings = AppSettings(defaults: TestScratch.defaults(suite))
            settings.asr = ASRConfig(kind: .parakeet)
            settings.llm = LLMConfig(kind: .none)
            settings.useAppContext = false
            history = try HistoryStore(directory: directory)
            factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Tests must not read credentials")
                return nil
            }, transcriberBuilder: { _ in speech }, refinerBuilder: refiner)
            recorder = HistoryTestRecorder()
            let probe = Probe()
            self.probe = probe
            pipeline = DictationPipeline(settings: settings,
                dictionary: DictionaryStore(directory: directory), profiles: ProfileStore(directory: directory),
                history: history, factory: factory, recorder: recorder,
                insertText: { text, _, _ in
                    probe.insertedTexts.append(text)
                    return InsertionResult(method: .accessibility, notice: nil)
                }, recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
            pipeline.onOutcome = { probe.outcomes.append($0) }
            pipeline.onRecordingBlocked = { probe.blockedRecordings += 1 }
        }

        /// A dictation that Apple Intelligence refined here before.
        func saveRefined(_ text: String, seconds: Double) throws {
            try history.save(DictationRecord(createdAt: Date(timeIntervalSinceNow: -60), mode: "clean", family: "general", rawTranscript: text, refinedText: text,
                                             finalText: text, asrEngine: "original-speech", llmEngine: AppleIntelligenceRefiner.engineID,
                                             audioSeconds: 1, asrMs: 10, llmMs: Int(seconds * 1000), inserted: true))
        }

        func saveOriginal() throws -> DictationRecord {
            _ = try history.save(DictationRecord(
                appBundleId: "test.original", appName: "Original App", mode: "clean", family: "document",
                rawTranscript: "Original raw", refinedText: "Original refined", finalText: "Original final",
                asrEngine: "original-speech", audioSeconds: 1, asrMs: 10, llmMs: 20, inserted: true
            ), samples: Self.samples)
            return try XCTUnwrap(history.recent().first)
        }

        func cleanUp() {
            pipeline.cancel()
            do {
                try history.close()
                try FileManager.default.removeItem(at: directory)
            } catch { XCTFail("Fixture cleanup failed: \(error)") }
            TestScratch.removeDefaults(suite)
        }
    }
}

/// Unchecked: test double driven only by the MainActor pipeline under test;
/// it never touches its fields or handlers from another thread.
private final class HistoryTestRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.125, count: 16_000) }
    func cancel() { isRecording = false }
}

private struct ReviewRefiner: Refiner {
    let id = "history-test-refiner"
    let asked: Locked<[String]>
    let failing: Int
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        let index = asked.withLock { $0.append(request.transcript); return $0.count - 1 }
        if index == failing { throw RefinerError.incompleteOutput }
        return RefineResult(text: request.transcript + " Done.", engine: id, latencyMs: 1, promptVersion: "test")
    }
}

private actor HistorySpeech: Transcriber {
    enum Response: Sendable {
        case success(String)
        case failure
        case suspended(String)
    }

    nonisolated let id = "history-test-speech"
    private let responses: [Response]
    private var pending: [Int: CheckedContinuation<Void, Never>] = [:]
    private(set) var callCount = 0

    init(_ responses: [Response]) { self.responses = responses }
    func prepare() async throws {}

    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        callCount += 1
        guard callCount <= responses.count else {
            XCTFail("Unexpected speech call")
            throw TranscriberError.timedOut
        }
        let text: String
        switch responses[callCount - 1] {
        case .success(let value): text = value
        case .failure: throw TranscriberError.timedOut
        case .suspended(let value):
            let call = callCount
            // Deliberately ignores cancellation to exercise late provider results.
            await withCheckedContinuation { pending[call] = $0 }
            text = value
        }
        return Transcript(text: text, engine: id, latencyMs: 1)
    }

    func release(call: Int) { pending.removeValue(forKey: call)?.resume() }
}
