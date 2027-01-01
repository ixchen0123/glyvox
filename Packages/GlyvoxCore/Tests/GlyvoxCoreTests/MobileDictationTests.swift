import Foundation
import XCTest
@testable import GlyvoxCore

/// The iOS flow keeps the macOS pipeline's processing contracts (AD-141):
/// refinement is best effort, fidelity rejections keep the raw transcript and
/// the dictionary has the last word.
final class MobileDictationTests: XCTestCase {
    /// AD-470: someone waits for the keyboard as long as for a paste on the Mac.
    @MainActor func testADictationTooLongToRefineInTimeArrivesAtOnce() async throws {
        let sentence = "We all met on Monday morning and looked at the whole plan again."
        let words = Array(repeating: sentence, count: 120).joined(separator: " ")
        for (seconds, retried, isSent) in [(20.0, false, false), (20, true, false), (4, false, true)] {
            let label = "\(seconds) \(retried)", requests = Locked<[RefineRequest]>([])
            let fixture = try KeptFixture(refiner: { _ in FixtureRefiner(requests: requests, reply: { $0 }) })
            defer { fixture.remove() }
            fixture.settings.llm = LLMConfig(kind: .appleIntelligence)
            for (count, taken) in [(1, 1.0), (60, seconds), (60, seconds), (60, seconds)] {
                let text = Array(repeating: sentence, count: count).joined(separator: " ")
                try fixture.history.save(DictationRecord(mode: "Clean", family: "general", rawTranscript: text, refinedText: text, finalText: text, asrEngine: "fixture",
                                                         llmEngine: AppleIntelligenceRefiner.engineID, audioSeconds: 1, asrMs: 1, llmMs: Int(taken * 1000), inserted: true))
            }
            var result: MobileDictationResult?
            if retried {
                fixture.speech.withLock { $0 = .failure("Fixture failed") }
                result = try await fixture.dictate(seconds: 5)
                XCTAssertNil(result, label)
                fixture.speech.withLock { $0 = .text(words) }
                result = await fixture.dictation.retry()
            } else {
                fixture.speech.withLock { $0 = .text(words) }
                result = try await fixture.dictate(seconds: 5)
            }
            XCTAssertEqual(result?.final, words, label)
            XCTAssertEqual(requests.value.count, isSent ? 1 : 0, label)
            XCTAssertEqual(result?.refinementError, isSent ? nil : "This dictation is too long to refine in time. Dictate in shorter parts, or raise Timeout in Models.", label)
        }
    }

    @MainActor func testProcessingFallsBackToRawTextAndAppliesDictionaryLast() async throws {
        let dictionary = [DictionaryEntry(term: "Glyvox", aliases: ["gly vox"])]
        let speech = "i use gly vox every single day"

        do { // RefinedTextGetsDictionaryCorrection
            let fixture = Fixture(speech: speech, reply: { _ in "I use gly vox every single day." })
            let result = try await XCTUnwrapAsync(await fixture.process(dictionary: dictionary))
            XCTAssertEqual(result.refined, "I use gly vox every single day.")
            XCTAssertEqual(result.final, "I use Glyvox every single day.")
            XCTAssertEqual(result.llmEngine, "fake-refiner")
            XCTAssertNil(result.refinementError)
            XCTAssertEqual(fixture.requests.withLock { $0.map(\.transcript) }, [speech])
        }

        do { // RefinerErrorKeepsRawTranscript
            let fixture = Fixture(speech: speech, reply: { _ in throw URLError(.timedOut) })
            let result = try await XCTUnwrapAsync(await fixture.process(dictionary: dictionary))
            XCTAssertEqual(result.refined, speech)
            XCTAssertEqual(result.final, "i use Glyvox every single day")
            XCTAssertNotNil(result.refinementError)
            XCTAssertFalse(result.refinementRejected)
        }

        do { // TraditionalSpeechIsNotConvertedAgain (AD-404)
            let spoken = "林志杰說范老師家后面有相片。后小姐后天来"
            let fixture = Fixture(speech: spoken, reply: { $0 })
            let result = try await XCTUnwrapAsync(await fixture.process(
                dictionary: [DictionaryEntry(term: "后小姐")],
                asr: ASRConfig(kind: .senseVoiceMultilingual, language: "zh", chineseScript: .traditional)))
            XCTAssertEqual(result.final, "林志杰說范老師家後面有相片。后小姐後天來")
        }

        do { // AChangedNumberIsPutBack (AD-473), before the script and Vocabulary apply
            let fixture = Fixture(speech: "会议改到下午三点半", reply: { _ in "會議改到下午四點半。" })
            let result = try await XCTUnwrapAsync(await fixture.process(
                dictionary: [], asr: ASRConfig(kind: .senseVoiceMultilingual, language: "zh", chineseScript: .traditional)))
            XCTAssertEqual(result.final, "會議改到下午三點半。")
            XCTAssertFalse(result.refinementRejected)
        }

        do { // OutputInAnotherScriptIsRejected
            let fixture = Fixture(speech: speech, reply: { _ in "私は毎日エアドラフトを使います。" })
            let result = try await XCTUnwrapAsync(await fixture.process(dictionary: dictionary))
            XCTAssertTrue(result.refinementRejected)
            XCTAssertEqual(result.final, "i use Glyvox every single day")
        }

        do { // CleanupThatLostMostOfTheSpeechIsRejected (AD-385); Concise may shorten
            let long = "please tell the team that the release moves to next week because the build is broken and nobody could fix it before friday"
            let fixture = Fixture(speech: long, reply: { _ in "Please tell the team." })
            let result = try await XCTUnwrapAsync(await fixture.process(dictionary: []))
            XCTAssertTrue(result.refinementRejected)
            XCTAssertEqual(result.refinementError, "Refinement left out most of what you said.")
            XCTAssertEqual(result.final, long)
            let concise = try await XCTUnwrapAsync(await fixture.process(dictionary: [], profileID: RefinementProfile.conciseID))
            XCTAssertEqual(concise.final, "Please tell the team.")
        }

        do { // VerbatimNeverCallsTheRefiner
            let fixture = Fixture(speech: speech, reply: { _ in "changed" })
            let result = try await XCTUnwrapAsync(await fixture.process(dictionary: [], profileID: RefinementProfile.verbatimID))
            XCTAssertEqual(result.final, speech)
            XCTAssertTrue(fixture.requests.withLock { $0.isEmpty })
        }

        do { // ShortUtteranceSkipsRefinement
            let fixture = Fixture(speech: "hello", reply: { _ in "Hello!" })
            let result = try await XCTUnwrapAsync(await fixture.process(dictionary: []))
            XCTAssertEqual(result.final, "hello")
            XCTAssertTrue(fixture.requests.withLock { $0.isEmpty })
        }

        do { // DigitalSilenceProducesNothing
            let fixture = Fixture(speech: speech, reply: { _ in "x" })
            let result = try await fixture.process(dictionary: [], samples: [Float](repeating: 0, count: 16_000))
            XCTAssertNil(result)
            XCTAssertEqual(fixture.speechCalls.withLock { $0 }, 0)
        }
    }

    @MainActor func testRecordingChecksSetupThenSavesDeliveredTextToHistory() async throws {
        let root = TestScratch.directory.appendingPathComponent("mobile-dictation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "glyvox.mobile-dictation.\(UUID().uuidString)"
        let defaults = TestScratch.defaults(suite)
        defer { TestScratch.removeDefaults(suite) }
        let settings = AppSettings(defaults: defaults)
        settings.asr = ASRConfig(kind: .apple)
        settings.llm = LLMConfig(kind: .none)
        let history = try HistoryStore(directory: root)
        let recorder = FixtureRecorder()
        let microphoneAllowed = Locked(false)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                    transcriberBuilder: { config in FixtureSpeech(id: config.engineID, text: "notes for the meeting", calls: Locked(0)) })
        let dictation = MobileDictation(settings: settings, profiles: ProfileStore(directory: root),
                                        dictionary: DictionaryStore(directory: root), factory: factory,
                                        history: history, recorder: recorder, environment: {
            RecordingPrerequisites.Environment(
                microphoneAuthorized: microphoneAllowed.withLock { $0 }, accessibilityAuthorized: false,
                devices: [Microphone(id: 1, uid: "fixture", name: "Fixture")], defaultDeviceID: 1,
                readCredential: { _ in nil }, installed: { _ in true }, appleIntelligenceUnavailable: { nil })
        })

        do { // MissingMicrophonePermissionNeverOpensTheInput
            XCTAssertThrowsError(try dictation.start())
            XCTAssertNotNil(dictation.readinessIssue())
            XCTAssertFalse(recorder.isRecording)
            XCTAssertEqual(dictation.phase, .idle)
        }

        do { // AcceptedRecordingIsProcessedAndRecorded
            microphoneAllowed.withLock { $0 = true }
            XCTAssertNil(dictation.readinessIssue())
            try dictation.start()
            XCTAssertEqual(dictation.phase, .recording)
            XCTAssertThrowsError(try dictation.start())
            let result = try await XCTUnwrapAsync(await dictation.stop())
            XCTAssertEqual(result.final, "notes for the meeting")
            XCTAssertEqual(dictation.phase, .idle)
            let saved = try XCTUnwrap(dictation.record(result, delivery: .copied))
            XCTAssertEqual(saved.outputDestination, DictationRecord.copyDestination)
            XCTAssertEqual(saved.deliveryStatus, .delivered)
            XCTAssertEqual(try history.recent(limit: 5).map(\.finalText), ["notes for the meeting"])
        }

        do { // CancelDiscardsTheCapture
            try dictation.start()
            dictation.cancel()
            XCTAssertFalse(recorder.isRecording)
            let none = await dictation.stop()
            XCTAssertNil(none)
        }
    }

    /// AD-262: a failure keeps the audio, and a retry uses the setup of that moment.
    @MainActor func testFailedRecordingWaitsForARetryWithTheCurrentSetup() async throws {
        let kit = try KeptFixture()
        defer { kit.remove() }
        kit.speech.value = .failure("Provider unavailable")
        try await kit.dictate(seconds: 5)
        let kept = try XCTUnwrap(kit.dictation.kept)
        XCTAssertEqual(kept.seconds, 5, accuracy: 0.01)
        XCTAssertEqual(kept.reason, KeptFixture.reason("Provider unavailable"))
        XCTAssertNil(kept.replacedSeconds)
        XCTAssertNil(kit.dictation.lastError, "the card shows this failure; it must not appear twice")
        XCTAssertEqual(kit.dictation.phase, .idle)
        XCTAssertEqual(try kit.history.count(), 0)
        XCTAssertTrue(try kit.storedAudio().isEmpty, "kept audio is never written to storage")

        kit.speech.value = .text("open gly vox tomorrow")
        kit.settings.audioRetention = .forever
        kit.dictionary.add(DictionaryEntry(term: "Glyvox", aliases: ["gly vox"]))
        let result = try await XCTUnwrapAsync(await kit.dictation.retry())
        XCTAssertEqual(result.final, "open Glyvox tomorrow")
        XCTAssertEqual(result.audioSeconds, 5, accuracy: 0.01)
        XCTAssertNil(kit.dictation.kept)
        XCTAssertFalse(kit.dictation.isRetrying)
        XCTAssertEqual(kit.dictation.lastResult?.id, result.id)
        let saved = try XCTUnwrap(kit.dictation.record(result, delivery: .copied))
        XCTAssertEqual(try kit.history.audioSamples(for: saved).count, 5 * 16_000, "History follows the audio setting")
        let nothing = await kit.dictation.retry()
        XCTAssertNil(nothing)
    }

    /// AD-262: only a later recording that has to be kept itself replaces the kept one.
    @MainActor func testOnlyAFailedRecordingReplacesTheKeptOne() async throws {
        let kit = try KeptFixture()
        defer { kit.remove() }
        kit.speech.value = .failure("Provider unavailable")
        try await kit.dictate(seconds: 60)
        let kept = try XCTUnwrap(kit.dictation.kept)

        do { // StartingAndCancellingARecordingKeepsIt
            try kit.dictation.start()
            XCTAssertEqual(kit.dictation.kept, kept)
            kit.dictation.cancel()
            XCTAssertEqual(kit.dictation.kept, kept)
        }

        do { // ARecordingRefusedAtTheStartKeepsIt
            kit.recorder.startError = .noAudio("Fixture")
            XCTAssertThrowsError(try kit.dictation.start())
            kit.recorder.startError = nil
            XCTAssertEqual(kit.dictation.kept, kept)
        }

        do { // CancellingWhileTheNextOneIsProcessedKeepsIt, whatever its late outcome
            for late in [SpeechScript.failure("Too late"), .text("too late")] {
                let gate = Gate()
                kit.speech.value = .held(gate, then: late)
                kit.recorder.seconds = 20
                try kit.dictation.start()
                async let stopped = kit.dictation.stop()
                await gate.reached()
                XCTAssertEqual(kit.dictation.kept, kept, "still undecided, so nothing is replaced")
                kit.dictation.cancel()
                gate.open()
                let result = await stopped
                XCTAssertNil(result)
                XCTAssertEqual(kit.dictation.kept, kept)
            }
        }

        do { // ALaterSuccessKeepsIt
            kit.speech.value = .text("the next one works")
            let result = try await XCTUnwrapAsync(await kit.dictate(seconds: 5))
            XCTAssertEqual(result.final, "the next one works")
            XCTAssertEqual(kit.dictation.kept, kept)
        }

        do { // SilenceAndShortRecordingsKeepIt
            kit.recorder.level = 0
            try await kit.dictate(seconds: 30)
            XCTAssertEqual(kit.dictation.kept, kept)
            XCTAssertEqual(kit.dictation.lastError, "No sound was heard in this recording.")
            kit.recorder.level = 0.1
            kit.speech.value = .text("")
            try await kit.dictate(seconds: 1)
            XCTAssertEqual(kit.dictation.kept, kept)
            XCTAssertNil(kit.dictation.lastError)
            kit.speech.value = .failure("Still unavailable")
            try await kit.dictate(seconds: 1)
            XCTAssertEqual(kit.dictation.kept, kept)
            XCTAssertEqual(kit.dictation.lastError, "This short recording wasn’t transcribed or kept. The earlier one is still waiting.")
        }

        do { // ALaterFailureReplacesItAndSaysSo
            try await kit.dictate(seconds: 12)
            let replacement = try XCTUnwrap(kit.dictation.kept)
            XCTAssertNotEqual(replacement.id, kept.id)
            XCTAssertEqual(replacement.seconds, 12, accuracy: 0.01)
            XCTAssertEqual(replacement.replacedSeconds ?? 0, 60, accuracy: 0.01)
            XCTAssertEqual(replacement.reason, KeptFixture.reason("Still unavailable"))
            kit.speech.value = .text("retried")
            let result = try await XCTUnwrapAsync(await kit.dictation.retry())
            XCTAssertEqual(result.audioSeconds, 12, accuracy: 0.01, "the retry reads the new audio")
        }
    }

    /// The words a speech failure shows are made for the person; the log still names what failed (AD-361).
    @MainActor func testASpeechFailureNamesItsCauseInTheLog() async throws {
        let kit = try KeptFixture()
        defer { kit.remove() }
        let snapshot = kit.dictation.currentSnapshot()
        let samples = (0..<16_000).map { Float(sin(Double($0) * 0.1)) * 0.3 }
        // The person reads the next step: before the system's words, or in Glyvox's own, which already say it.
        let own = RefinerError.http(status: 401, body: "account alex@example.test")
        let cases: [(any Error, String, String)] = [
            (URLError(.notConnectedToInternet), "NSURLErrorDomain -1009",
             "The model couldn’t run. Try again or choose another model in Models. ("),
            (own, "RefinerError.http 401", own.localizedDescription),
        ]
        for (cause, expected, words) in cases {
            let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                        transcriberBuilder: { FailingSpeech(id: $0.engineID, error: cause) })
            do {
                _ = try await MobileDictation.process(samples: samples, snapshot: snapshot, factory: factory)
                XCTFail("The failure was lost")
            } catch {
                XCTAssertEqual(LogText.code(error), expected)
                XCTAssertTrue(error.localizedDescription.hasPrefix(words), error.localizedDescription)
            }
        }
    }

    /// AD-262: a retry gives up the recording only for a result.
    @MainActor func testRetryKeepsTheRecordingUntilItHasAResult() async throws {
        let kit = try KeptFixture()
        defer { kit.remove() }
        kit.speech.value = .failure("Provider unavailable")
        try await kit.dictate(seconds: 40)
        try await kit.dictate(seconds: 5)
        let kept = try XCTUnwrap(kit.dictation.kept)
        XCTAssertNotNil(kept.replacedSeconds)

        do { // AnotherFailureUpdatesTheReason
            kit.speech.value = .failure("Check the key")
            let result = await kit.dictation.retry()
            XCTAssertNil(result)
            XCTAssertEqual(kit.dictation.kept?.id, kept.id)
            XCTAssertEqual(kit.dictation.kept?.reason, KeptFixture.reason("Check the key"))
            XCTAssertNil(kit.dictation.kept?.replacedSeconds, "the replaced recording is old news after a retry")
            XCTAssertFalse(kit.dictation.isRetrying)
        }

        do { // NoWordsKeepsIt
            kit.speech.value = .text("  ")
            let result = await kit.dictation.retry()
            XCTAssertNil(result)
            XCTAssertEqual(kit.dictation.kept?.id, kept.id)
            XCTAssertEqual(kit.dictation.kept?.reason, "No speech was recognized.")
        }

        do { // AnEngineThatStopsByItselfKeepsIt
            kit.speech.value = .cancelled
            let result = await kit.dictation.retry()
            XCTAssertNil(result)
            XCTAssertEqual(kit.dictation.kept?.reason, "The speech model stopped before it finished.")
        }

        do { // CancellingKeepsItAndALateResultIsIgnored
            let gate = Gate()
            kit.speech.value = .held(gate, then: .text("too late"))
            async let retried = kit.dictation.retry()
            await gate.reached()
            XCTAssertTrue(kit.dictation.isRetrying)
            XCTAssertThrowsError(try kit.dictation.start(), "one recording at a time")
            let second = await kit.dictation.retry()
            XCTAssertNil(second)
            kit.dictation.discardKept()
            XCTAssertNotNil(kit.dictation.kept, "a retry has to end before its audio can go")
            kit.dictation.cancel()
            XCTAssertFalse(kit.dictation.isRetrying)
            XCTAssertEqual(kit.dictation.phase, .idle)
            gate.open()
            let result = await retried
            XCTAssertNil(result)
            XCTAssertEqual(kit.dictation.kept?.id, kept.id)
            XCTAssertNil(kit.dictation.lastResult)
            XCTAssertTrue(gate.wasCancelled, "a cancelled retry frees the model for the next recording")
        }

        do { // DiscardDropsIt
            kit.dictation.discardKept()
            XCTAssertNil(kit.dictation.kept)
            kit.speech.value = .text("nothing left")
            let result = await kit.dictation.retry()
            XCTAssertNil(result)
        }
    }

    /// AD-266 on the phone: sound without words is kept from three seconds on.
    @MainActor func testRecordingWithoutWordsIsKeptUnlessShortOrSilent() async throws {
        let kit = try KeptFixture()
        defer { kit.remove() }

        do { // AShortOneEndsQuietly
            kit.speech.value = .text("")
            try await kit.dictate(seconds: 2)
            XCTAssertNil(kit.dictation.kept)
            XCTAssertNil(kit.dictation.lastError)
        }

        do { // SilenceSaysSoAndKeepsNothing
            kit.recorder.level = 0
            try await kit.dictate(seconds: 10)
            XCTAssertNil(kit.dictation.kept)
            XCTAssertEqual(kit.dictation.lastError, "No sound was heard in this recording.")
        }

        do { // SoundWithoutWordsIsKept
            kit.recorder.level = 0.1
            try await kit.dictate(seconds: 3)
            XCTAssertEqual(kit.dictation.kept?.reason, "No speech was recognized.")
            XCTAssertNil(kit.dictation.lastError)
            kit.dictation.discardKept()
        }

        do { // AShortFailureIsKeptWhenNothingElseWaits
            kit.speech.value = .cancelled
            try await kit.dictate(seconds: 1)
            XCTAssertEqual(kit.dictation.kept?.reason, "The speech model stopped before it finished.")
        }
    }

    /// AD-265 on the phone: a recording that reaches its limit is processed like any other,
    /// and only that recording says why it stopped.
    @MainActor func testRecordingAtItsLimitIsProcessedAndSaysWhy() async throws {
        let waits = Locked<[Duration]>([])
        let gate = Locked(Gate())
        let kit = try KeptFixture(waitForLimit: { duration in
            waits.withLock { $0.append(duration) }
            await gate.value.hold()
        })
        defer { kit.remove() }
        kit.settings.maxRecordingSeconds = 60
        kit.recorder.seconds = 60
        let reason = "Recording stopped after 1:00, the recording limit in Glyvox Settings. Anything you said after that wasn’t recorded."
        /// Records until the limit, which stops the recording without the user.
        func reachLimit() async throws -> MobileDictationResult? {
            gate.value = Gate()
            try kit.dictation.start()
            XCTAssertEqual(kit.dictation.recordingLimit, 60)
            XCTAssertNil(kit.dictation.limitStopNotice, "a new recording starts without the old reason")
            return await withCheckedContinuation { continuation in
                kit.dictation.onAutomaticStop = { [dictation = kit.dictation] in
                    Task { continuation.resume(returning: await dictation.stop()) }
                }
                gate.value.open()
            }
        }

        do { // TheTextArrivesWithTheReason
            kit.speech.value = .text("everything up to the limit")
            let result = try await XCTUnwrapAsync(await reachLimit())
            XCTAssertEqual(waits.value, [.seconds(60)])
            XCTAssertEqual(result.final, "everything up to the limit")
            XCTAssertEqual(result.audioSeconds, 60, accuracy: 0.01)
            XCTAssertEqual(kit.dictation.limitStopNotice, reason)
            XCTAssertNil(kit.dictation.recordingLimit)
        }

        do { // TheUsersOwnStopHasNoReason
            gate.value = Gate()
            let result = try await XCTUnwrapAsync(await kit.dictate(seconds: 60))
            XCTAssertEqual(result.final, "everything up to the limit")
            XCTAssertNil(kit.dictation.limitStopNotice)
        }

        do { // AFailureKeepsTheRecordingAndItsReason, also while it is retried
            kit.speech.value = .failure("Provider unavailable")
            let result = try await reachLimit()
            XCTAssertNil(result)
            XCTAssertEqual(kit.dictation.kept?.reason, KeptFixture.reason("Provider unavailable"))
            XCTAssertEqual(kit.dictation.kept?.limitStopNotice, reason)
            kit.speech.value = .failure("Check the key")
            let retried = await kit.dictation.retry()
            XCTAssertNil(retried)
            XCTAssertNil(kit.dictation.limitStopNotice, "a retry records nothing, so nothing stopped it")
            XCTAssertEqual(kit.dictation.kept?.reason, KeptFixture.reason("Check the key"))
            XCTAssertEqual(kit.dictation.kept?.limitStopNotice, reason)
        }

        do { // CancelClearsIt
            kit.speech.value = .text("done")
            let result = try await reachLimit()
            XCTAssertNotNil(result)
            kit.dictation.cancel()
            XCTAssertNil(kit.dictation.limitStopNotice)
        }
    }

    /// AD-262: a grant of background time is given back however the work ends, and when iOS
    /// takes it back first, the recording waits for a retry before the app is suspended.
    @MainActor func testBackgroundTimeIsAlwaysGivenBack() async throws {
        let kit = try KeptFixture()
        defer { kit.remove() }
        let phone = FakePhone()
        /// What the app does around each stop or retry.
        func held(_ id: UUID = UUID(), _ work: @MainActor () async -> Void) async {
            let dictation = kit.dictation
            await phone.time.hold(id, expired: { dictation.runOutOfTime() }, while: work)
        }

        do { // TextAndFailure
            for script in [SpeechScript.text("hello"), .failure("Offline"), .text("")] {
                kit.speech.value = script
                kit.recorder.seconds = 30
                try kit.dictation.start()
                await held {
                    XCTAssertEqual(phone.open.count, 1)
                    await kit.dictation.stop()
                }
                XCTAssertTrue(phone.open.isEmpty, "\(script)")
            }
            kit.dictation.discardKept()
        }

        do { // CancelGivesItBackBeforeTheEngineReturns
            let gate = Gate(), id = UUID()
            kit.speech.value = .held(gate, then: .text("too late"))
            try kit.dictation.start()
            async let work: Void = held(id) { await kit.dictation.stop() }
            await gate.reached()
            kit.dictation.cancel()
            phone.time.end(id)
            XCTAssertTrue(phone.open.isEmpty)
            gate.open()
            await work
            XCTAssertNil(kit.dictation.kept)
        }

        do { // TimeRunsOutDuringARecordingsTranscription
            let gate = Gate()
            kit.speech.value = .held(gate, then: .text("too late"))
            try kit.dictation.start()
            async let work: Void = held { await kit.dictation.stop() }
            await gate.reached()
            phone.runOut()
            // Everything below is true before iOS suspends the app.
            XCTAssertTrue(phone.open.isEmpty)
            XCTAssertEqual(kit.dictation.phase, .idle)
            XCTAssertEqual(kit.dictation.kept?.seconds ?? 0, 30, accuracy: 0.01)
            XCTAssertEqual(kit.dictation.kept?.reason, "iOS paused Glyvox before the text was ready.")
            gate.open()
            await work
            XCTAssertTrue(gate.wasCancelled)
            XCTAssertNotNil(kit.dictation.kept, "a late result changes nothing")
        }

        do { // TimeRunsOutDuringItsRetry, then a retry in the foreground works
            let gate = Gate(), kept = kit.dictation.kept?.id
            kit.speech.value = .held(gate, then: .text("too late"))
            async let work: Void = held { await kit.dictation.retry() }
            await gate.reached()
            phone.runOut()
            XCTAssertFalse(kit.dictation.isRetrying)
            XCTAssertEqual(kit.dictation.phase, .idle)
            XCTAssertEqual(kit.dictation.kept?.id, kept)
            gate.open()
            await work
            kit.speech.value = .text("everything")
            let result = await kit.dictation.retry()
            XCTAssertEqual(result?.final, "everything")
            XCTAssertNil(kit.dictation.kept)
        }

        do { // NothingToKeepOutsideProcessing
            XCTAssertFalse(kit.dictation.runOutOfTime())
            try kit.dictation.start()
            XCTAssertFalse(kit.dictation.runOutOfTime(), "an open microphone keeps the app running")
            XCTAssertEqual(kit.dictation.phase, .recording)
            kit.dictation.cancel()
        }

        do { // OneGrantPerWork, and none when iOS refuses
            let id = UUID(), before = phone.requested
            phone.time.begin(id) {}
            phone.time.begin(id) {}
            XCTAssertEqual(phone.requested, before + 1)
            phone.time.end(id)
            phone.time.end(id)
            phone.refuses = true
            await held {}
        }
        XCTAssertTrue(phone.open.isEmpty)
        XCTAssertEqual(phone.returnedTwice, 0)
    }
}

// MARK: - Fixtures

/// iOS's side of background time: which grants are open, and running out of time.
@MainActor
private final class FakePhone {
    private(set) var open: [Int: @MainActor @Sendable () -> Void] = [:]
    private(set) var requested = 0
    private(set) var returnedTwice = 0
    var refuses = false
    private(set) lazy var time = BackgroundTime(request: { [unowned self] expired in
        guard !refuses else { return nil }
        requested += 1
        open[requested] = expired
        return requested
    }, giveBack: { [unowned self] in
        if open.removeValue(forKey: $0) == nil { returnedTwice += 1 }
    })
    func runOut() { for expired in Array(open.values) { expired() } }
}

/// What the fixture engine does with the next audio it gets.
private indirect enum SpeechScript: Sendable {
    case text(String)
    case failure(String)
    /// An engine unloaded during its work.
    case cancelled
    /// Waits inside the engine, so a test can act while the audio is processed.
    case held(Gate, then: SpeechScript)
}

/// Holds a fixture engine: `reached` returns once it works, `open` lets it finish.
private final class Gate: Sendable {
    private let arrival = AsyncStream<Void>.makeStream()
    private let release = AsyncStream<Void>.makeStream()
    private let cancelled = Locked(false)
    var wasCancelled: Bool { cancelled.value }
    func reached() async { for await _ in arrival.stream { return } }
    func open() { release.continuation.finish() }
    func hold() async {
        arrival.continuation.yield()
        for await _ in release.stream {}
        cancelled.value = Task.isCancelled
    }
}

private struct ScriptedSpeech: Transcriber {
    let id: String
    let script: Locked<SpeechScript>
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        var next = script.value
        if case .held(let gate, let then) = next {
            await gate.hold()
            next = then
        }
        switch next {
        case .text(let text): return Transcript(text: text, language: "en", engine: id, latencyMs: 1)
        case .failure(let reason): throw FixtureFailure(errorDescription: reason)
        case .cancelled, .held: throw CancellationError()
        }
    }
    func prepare() async throws {}
}

private struct FixtureFailure: LocalizedError { let errorDescription: String? }

/// A whole phone dictation with a scripted engine and disposable stores.
@MainActor
private final class KeptFixture {
    let speech = Locked<SpeechScript>(.text("hello"))
    let recorder = FixtureRecorder()
    let settings: AppSettings
    let dictionary: DictionaryStore
    let history: HistoryStore
    let dictation: MobileDictation
    private let root = TestScratch.directory.appendingPathComponent("kept-recording-\(UUID().uuidString)")
    private let suite = "glyvox.kept-recording.\(UUID().uuidString)"

    init(refiner: (@Sendable (LLMConfig) -> (any Refiner)?)? = nil,
         waitForLimit: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) throws {
        let script = speech
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .apple)
        settings.llm = LLMConfig(kind: .none)
        dictionary = DictionaryStore(directory: root)
        history = try HistoryStore(directory: root)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                    transcriberBuilder: { ScriptedSpeech(id: $0.engineID, script: script) }, refinerBuilder: refiner)
        dictation = MobileDictation(settings: settings, profiles: ProfileStore(directory: root), dictionary: dictionary,
                                    factory: factory, history: history, recorder: recorder, environment: {
            RecordingPrerequisites.Environment(
                microphoneAuthorized: true, accessibilityAuthorized: false,
                devices: [Microphone(id: 1, uid: "fixture", name: "Fixture")], defaultDeviceID: 1,
                readCredential: { _ in nil }, installed: { _ in true }, appleIntelligenceUnavailable: { nil })
        }, waitForLimit: waitForLimit)
    }

    /// What the user reads when the engine reports `detail`: the next step first, its own words last.
    static func reason(_ detail: String) -> String {
        "The model couldn’t run. Try again or choose another model in Models. (\(detail))"
    }

    @discardableResult
    func dictate(seconds: Double) async throws -> MobileDictationResult? {
        recorder.seconds = seconds
        try dictation.start()
        return await dictation.stop()
    }

    /// Audio files anywhere in the fixture's data folder.
    func storedAudio() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".wav") }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
        TestScratch.removeDefaults(suite)
    }
}

private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}

private struct FixtureSpeech: Transcriber {
    let id: String
    let text: String
    let calls: Locked<Int>
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        calls.withLock { $0 += 1 }
        return Transcript(text: text, language: "en", engine: id, latencyMs: 1)
    }
}

private struct FailingSpeech: Transcriber {
    let id: String
    let error: any Error
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { throw error }
}

private struct FixtureRefiner: Refiner {
    let id = "fake-refiner"
    let requests: Locked<[RefineRequest]>
    let reply: @Sendable (String) throws -> String
    func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        requests.withLock { $0.append(request) }
        return RefineResult(text: try reply(request.transcript), engine: id, latencyMs: 1, promptVersion: "test")
    }
}

@MainActor
private struct Fixture {
    let requests = Locked<[RefineRequest]>([])
    let speechCalls = Locked(0)
    let factory: EngineFactory

    init(speech: String, reply: @escaping @Sendable (String) throws -> String) {
        let requests = self.requests
        let calls = self.speechCalls
        factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                transcriberBuilder: { config in FixtureSpeech(id: config.engineID, text: speech, calls: calls) },
                                refinerBuilder: { _ in FixtureRefiner(requests: requests, reply: reply) })
    }

    func process(dictionary: [DictionaryEntry], profileID: UUID = RefinementProfile.cleanID, asr: ASRConfig = ASRConfig(kind: .apple),
                 samples: [Float] = [Float](repeating: 0.1, count: 16_000)) async throws -> MobileDictationResult? {
        let profile = try XCTUnwrap(RefinementProfile.defaults.first { $0.id == profileID })
        let snapshot = MobileDictationSnapshot(asr: asr, profile: profile,
                                               llm: LLMConfig(kind: .openAI, model: "fixture-model"), baseRules: PromptBuilder.defaultBaseRules,
                                               dictionary: dictionary)
        return try await MobileDictation.process(samples: samples, snapshot: snapshot, factory: factory)
    }
}

/// Unchecked: driven only by the MainActor flow under test.
private final class FixtureRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var seconds: Double = 1
    var level: Float = 0.1
    var startError: AudioRecorderError?
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws {
        if let startError { throw startError }
        isRecording = true
    }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: level, count: Int(seconds * 16_000)) }
    func cancel() { isRecording = false }
}
