import Foundation
import XCTest
@testable import GlyvoxCore

/// Real pipeline scheduling with injected capture, engines and delivery. These
/// fixtures never open a microphone, read a key, call a provider or paste text.
@MainActor
final class PipelinePreparationTests: XCTestCase {
    func testRecordingPreparationIsJoinedOnceAndUsesTheRecordingSnapshot() async throws {
        do { // RecordingPreparationIsJoinedOnceAfterSpeechCompletes
            let fixture = try Fixture()
            let gate = PreparationGate()
            defer { fixture.cleanUp(); Task { await gate.release() } }
            fixture.pipeline.prepareRefinement = { config in
                fixture.probe.prepared(config)
                await gate.enter()
                return .unmanaged
            }

            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Preparation starts during capture") { await gate.callCount == 1 }
            XCTAssertTrue(fixture.recorder.isRecording)
            XCTAssertEqual(fixture.probe.builtConfigs, [fixture.settings.llm])
            XCTAssertTrue(fixture.probe.requests.isEmpty)
            let callsBeforeStop = await fixture.speech.callCount
            XCTAssertEqual(callsBeforeStop, 0)

            try fixture.pipeline.stopFromAutomation()
            try await waitUntil("Speech completes while preparation is pending") {
                await fixture.speech.callCount == 1 && fixture.pipeline.state == .refining
            }
            XCTAssertTrue(fixture.probe.requests.isEmpty)
            let preparationsAfterStop = await gate.callCount
            XCTAssertEqual(preparationsAfterStop, 1)
            await gate.release()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.builtConfigs.count, 1)
            XCTAssertEqual(fixture.probe.preparedConfigs.count, 1)
            XCTAssertEqual(fixture.probe.requests.count, 1)
            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            XCTAssertEqual(try fixture.history.count(), 1)
        }

        do { // PreparationAndFinalRequestUseRecordingSnapshotAfterEdits
            let fixture = try Fixture(text: "Final words floze")
            defer { fixture.cleanUp() }
            let entry = DictionaryEntry(term: "Glyvox", aliases: ["floze"])
            fixture.dictionary.add(entry)
            fixture.profiles.setBaseRules("Captured base rules")
            let capturedProfile = fixture.profiles.activeProfile
            let capturedConfig = fixture.settings.llm
            fixture.pipeline.prepareRefinement = { config in fixture.probe.prepared(config); return .unmanaged }
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Captured refiner is prepared") { !fixture.probe.preparedConfigs.isEmpty }

            fixture.settings.llm = LLMConfig(kind: .none)
            fixture.settings.asr.chineseScript = .simplified
            fixture.settings.useAppContext = true
            fixture.profiles.setActive(RefinementProfile.verbatimID)
            fixture.profiles.setBaseRules("New base rules")
            var edited = entry
            edited.term = "Changed"
            fixture.dictionary.update(edited)
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            let request = try XCTUnwrap(fixture.probe.requests.first)
            XCTAssertEqual(fixture.probe.builtConfigs, [capturedConfig])
            XCTAssertEqual(fixture.probe.preparedConfigs, [capturedConfig])
            XCTAssertEqual(request.profile, capturedProfile)
            XCTAssertEqual(request.baseRules, "Captured base rules")
            XCTAssertEqual(request.dictionary, [entry])
            XCTAssertEqual(request.chineseScript, .traditional)
            let capturedVocabulary = await fixture.speech.lastVocabulary
            XCTAssertEqual(capturedVocabulary, ["Glyvox"])
            XCTAssertEqual(fixture.probe.deliveries, ["Final words Glyvox"])

            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await waitUntil("Next capture uses edited settings") { fixture.probe.deliveries.count == 2 && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(fixture.probe.builtConfigs.count, 1)
            XCTAssertEqual(fixture.probe.requests.count, 1)
            XCTAssertEqual(fixture.probe.deliveries.last, "Final words Changed")
            XCTAssertEqual(fixture.pipeline.lastOutcome?.llmSkippedReason, "Verbatim: no LLM")
        }
    }

    func testCancelledPreparationOrPromptPrefixCannotAffectTheReplacementRecording() async throws {
        do { // CancelledLatePreparationCannotReplaceTheNextSession
            let fixture = try Fixture()
            let gate = PreparationGate()
            defer { fixture.cleanUp(); Task { await gate.release() } }
            let original = fixture.settings.llm
            fixture.pipeline.prepareRefinement = { config in
                fixture.probe.prepared(config)
                if config.model == original.model { await gate.enter() }
                return .unmanaged
            }
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Old preparation is suspended") { await gate.callCount == 1 }
            try fixture.pipeline.cancelFromAutomation()
            fixture.settings.llm.model = "replacement-model"
            let replacement = fixture.settings.llm
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            await gate.release()
            for _ in 0..<20 { await Task.yield() }

            XCTAssertEqual(fixture.probe.builtConfigs, [original, replacement])
            XCTAssertEqual(fixture.probe.preparedConfigs, [original, replacement])
            XCTAssertEqual(fixture.probe.requestModels, [replacement.model])
            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            XCTAssertEqual(try fixture.history.count(), 1)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Final words")
        }

        do { // CancelledPromptPrefixCannotRefineOrPublishIntoTheReplacementRecording
            let gate = PreparationGate()
            let originalModel = Fixture.config.model
            let fixture = try Fixture(prefixWork: { config in
                if config.model == originalModel { await gate.enter() }
            })
            defer { fixture.cleanUp(); Task { await gate.release() } }
            fixture.pipeline.prepareRefinement = { _ in .lmStudio }
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Old prompt prefix is pending") { await gate.callCount == 1 }
            try fixture.pipeline.cancelFromAutomation()
            fixture.settings.llm.model = "replacement-prefix-model"
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            await gate.release()
            for _ in 0..<20 { await Task.yield() }

            XCTAssertEqual(fixture.probe.prefixRequests.count, 2)
            XCTAssertEqual(Set(fixture.probe.prefixOwners).count, 2, "Preparation belongs to a distinct recording owner")
            XCTAssertEqual(fixture.probe.requestModels, ["replacement-prefix-model"])
            XCTAssertEqual(fixture.probe.requestUsedPreparedValue, [true])
            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            XCTAssertEqual(try fixture.history.count(), 1)
        }
    }

    func testPromptPrefixSharesTheCapturedRequestAndNeverConsumesTheFinalBudget() async throws {
        do { // APrefixLeavesOutASelectionTooLongToSend (AD-261): otherwise the warmed prompt is wasted.
            let limit = AppContext.maximumSelectionCharacters
            for (count, isSent) in [(limit, true), (limit + 1, false)] {
                let context = AppContext(bundleId: "com.apple.TextEdit", appName: "TextEdit", selectedText: String(repeating: "字", count: count))
                let fixture = try Fixture(prefixWork: { _ in }, context: context)
                defer { fixture.cleanUp() }
                fixture.pipeline.prepareRefinement = { _ in .lmStudio }
                try await fixture.pipeline.startFromAutomation()
                try await waitUntil("Prompt prefix is requested") { !fixture.probe.prefixRequests.isEmpty }
                try fixture.pipeline.stopFromAutomation()
                try await finished(fixture)
                let prefix = try XCTUnwrap(fixture.probe.prefixRequests.first), final = try XCTUnwrap(fixture.probe.requests.first)
                XCTAssertEqual(prefix.context, final.context)
                XCTAssertEqual(PromptBuilder.systemPrompt(for: prefix), PromptBuilder.systemPrompt(for: final))
                XCTAssertEqual(final.context.hasSelection, isSent)
            }
        }
        do { // PromptPrefixPreparationAndFinalRefinementShareTheCapturedRequest
            let gate = PreparationGate()
            let fixture = try Fixture(text: "Final words floze", prefixWork: { _ in await gate.enter() })
            defer { fixture.cleanUp(); Task { await gate.release() } }
            let entry = DictionaryEntry(term: "Glyvox", aliases: ["floze"])
            fixture.dictionary.add(entry)
            fixture.profiles.setBaseRules("Captured prefix rules")
            let captured = fixture.settings.llm
            fixture.pipeline.prepareRefinement = { config in fixture.probe.prepared(config); return .lmStudio }
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Prompt prefix starts during recording") { await gate.callCount == 1 }
            XCTAssertTrue(fixture.recorder.isRecording)
            let prefix = try XCTUnwrap(fixture.probe.prefixRequests.first)
            XCTAssertTrue(prefix.transcript.isEmpty, "Prefix preparation must not contain unfinished speech")

            fixture.settings.llm.kind = .none
            fixture.profiles.setActive(RefinementProfile.verbatimID)
            fixture.profiles.setBaseRules("Changed rules")
            var edited = entry
            edited.term = "Changed"
            fixture.dictionary.update(edited)
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            let stillPending = await gate.waitingCount
            XCTAssertEqual(stillPending, 1, "A prefix operation that ignores cancellation must not block final refinement")

            let final = try XCTUnwrap(fixture.probe.requests.first)
            XCTAssertEqual(PromptBuilder.systemPrompt(for: prefix), PromptBuilder.systemPrompt(for: final))
            XCTAssertEqual(prefix.context, final.context)
            XCTAssertEqual(prefix.baseRules, "Captured prefix rules")
            XCTAssertEqual(prefix.dictionary, [entry])
            XCTAssertEqual(fixture.probe.preparedConfigs, [captured])
            XCTAssertEqual(fixture.probe.prefixBackends, [.lmStudio])
            XCTAssertEqual(fixture.probe.requestUsedPreparedValue, [true],
                           "Refinement must use the refiner returned by prepare, rather than rebuild it")
            XCTAssertEqual(fixture.probe.deliveries, ["Final words Glyvox"])
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(fixture.pipeline.lastOutcome).timings.promptPrefixMs, 300)
            XCTAssertEqual(try fixture.history.count(), 1)
            await gate.release()
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(fixture.probe.deliveries.count, 1)
        }

        do { // TimedOutPromptPrefixDoesNotConsumeTheFinalRequestBudgetOrDeliverLateOutput
            // Both limits are this one second, so the prefix must use up all of its own before the
            // stop: a final request that shared it would have nothing left.
            let gate = PreparationGate(), events = PreparationEvents()
            let fixture = try Fixture(prefixWork: { _ in
                await withTaskCancellationHandler { await gate.enter() } onCancel: { events.add("prefix timed out") }
            })
            defer { fixture.cleanUp(); Task { await gate.release() } }
            fixture.settings.llm.timeoutSeconds = 1
            fixture.pipeline.prepareRefinement = { _ in .lmStudio }
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Prompt prefix starts") { await gate.callCount == 1 }
            try await waitUntil("Prompt prefix times out while recording") { events.all == ["prefix timed out"] }
            XCTAssertTrue(fixture.recorder.isRecording)
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            let outcome = try XCTUnwrap(fixture.pipeline.lastOutcome)
            XCTAssertGreaterThanOrEqual(outcome.timings.promptPrefixMs, 900)
            XCTAssertNil(outcome.llmSkippedReason, "The final request has its whole second")
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertEqual(fixture.probe.requests.count, 1)
            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            let stillPending = await gate.waitingCount
            XCTAssertEqual(stillPending, 1)
            await gate.release()
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(fixture.probe.requests.count, 1)
            XCTAssertEqual(fixture.probe.deliveries.count, 1)
            XCTAssertEqual(try fixture.history.count(), 1)
        }
    }

    /// Failed preparation delivers the raw transcript and persists its error, the deadline
    /// can abandon an uncooperative loader without late delivery, and preparation during
    /// recording can outlast the final request budget without an early timeout.
    func testPreparationFailureDeadlineAndLongLoadsKeepDeliverySingleAndTimely() async throws {
        do { // FailedPreparationDeliversRawTranscriptAndPersistsItsError
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.pipeline.prepareRefinement = { _ in throw PreparationError.unavailable }
            fixture.pipeline.processSamples(Fixture.samples)
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.builtConfigs.count, 1)
            XCTAssertTrue(fixture.probe.requests.isEmpty)
            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            XCTAssertEqual(fixture.pipeline.lastOutcome?.llmSkippedReason, "LLM failed, using raw transcript")
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.finalText, "Final words")
            XCTAssertEqual(record.outputSucceeded, true)
            XCTAssertTrue(record.error?.contains("preparation fixture unavailable") == true)
            XCTAssertNotNil(fixture.pipeline.lastIssue)
        }

        do { // PreparationDeadlineCanAbandonAnUncooperativeLoaderWithoutLateDelivery
            let fixture = try Fixture()
            let gate = PreparationGate()
            defer { fixture.cleanUp(); Task { await gate.release() } }
            fixture.settings.llm.timeoutSeconds = 0.08
            fixture.pipeline.prepareRefinement = { _ in await gate.enter(); return .unmanaged }
            fixture.pipeline.processSamples(Fixture.samples)
            try await waitUntil("Loader starts") { await gate.callCount == 1 }
            try await finished(fixture)
            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            XCTAssertTrue(fixture.probe.requests.isEmpty)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.llmSkippedReason, "LLM failed, using raw transcript")
            let timedOut = try XCTUnwrap(fixture.pipeline.lastOutcome)
            XCTAssertGreaterThanOrEqual(timedOut.timings.modelPreparationMs, 70,
                                        "An unfinished loader still contributes its elapsed preparation time")
            XCTAssertGreaterThanOrEqual(timedOut.timings.preparationWaitMs, 70)
            await gate.release()
            for _ in 0..<20 { await Task.yield() }
            XCTAssertTrue(fixture.probe.requests.isEmpty)
            XCTAssertEqual(fixture.probe.deliveries.count, 1)
            XCTAssertEqual(try fixture.history.count(), 1)
        }

        do { // RecordingPreparationCanOutlastFinalRequestBudgetWithoutAnEarlyTimeout
            let gate = PreparationGate(), events = PreparationEvents()
            let fixture = try Fixture()
            defer { fixture.cleanUp(); Task { await gate.release() } }
            fixture.settings.llm.timeoutSeconds = 1
            fixture.pipeline.prepareRefinement = { _ in await gate.enter(); events.add("prepared"); return .unmanaged }
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Loader starts") { await gate.callCount == 1 }
            // Longer than the final request may take. A shorter limit would leave a busy Mac no room for that request.
            try await Task.sleep(for: .milliseconds(1_100))
            XCTAssertEqual(events.all, [])
            await gate.release()
            try await waitUntil("Loader ends while recording") { events.all == ["prepared"] }
            XCTAssertTrue(fixture.recorder.isRecording)
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.requests.count, 1)
            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            XCTAssertNil(fixture.pipeline.lastIssue)
            let outcome = try XCTUnwrap(fixture.pipeline.lastOutcome)
            XCTAssertNil(outcome.llmSkippedReason, "Work completed while recording must not consume the final request budget")
            XCTAssertGreaterThanOrEqual(outcome.timings.modelPreparationMs, 1_000)
        }
    }

    /// Disabled and Verbatim refinement never build or prepare, a skipped short utterance
    /// reports no speculative failure, and a discarded too-short recording keeps no prepared
    /// refiner for the next capture.
    func testSkippedRefinementNeverBuildsReportsOrKeepsSpeculativePreparation() async throws {
        do { // DisabledAndVerbatimRefinementNeverBuildOrPrepare
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.pipeline.prepareRefinement = { _ in XCTFail("Disabled refinement must not prepare"); return .unmanaged }
            fixture.settings.llm.kind = .none
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            fixture.settings.llm = Fixture.config
            fixture.profiles.setActive(RefinementProfile.verbatimID)
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await waitUntil("Verbatim output completes") { fixture.probe.deliveries.count == 2 && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertTrue(fixture.probe.builtConfigs.isEmpty)
            XCTAssertTrue(fixture.probe.requests.isEmpty)
        }

        do { // SkippedShortUtteranceDoesNotReportSpeculativePreparationFailure
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.settings.llm.minWordsForLLM = 10
            fixture.pipeline.prepareRefinement = { _ in throw PreparationError.unavailable }
            fixture.pipeline.processSamples(Fixture.samples)
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            XCTAssertTrue(fixture.probe.requests.isEmpty)
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertNil(try fixture.history.recent().first?.error)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.llmSkippedReason, "short utterance (2 words)")
        }

        do { // DiscardedTooShortRecordingCannotKeepItsPreparedRefinerForTheNextCapture
            let fixture = try Fixture()
            let gate = PreparationGate()
            defer { fixture.cleanUp(); Task { await gate.release() } }
            fixture.recorder.samples = Array(Fixture.samples.prefix(1_600))
            fixture.pipeline.prepareRefinement = { config in
                fixture.probe.prepared(config)
                await gate.enter()
                return .unmanaged
            }
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Short capture prepares") { await gate.callCount == 1 }
            try fixture.pipeline.stopFromAutomation()
            try await waitUntil("Short capture is discarded") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertTrue(fixture.probe.requests.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)
            await gate.release()
            fixture.recorder.samples = Fixture.samples
            fixture.pipeline.prepareRefinement = { config in fixture.probe.prepared(config); return .unmanaged }
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            XCTAssertEqual(fixture.probe.builtConfigs.count, 2)
            XCTAssertEqual(fixture.probe.requests.count, 1)
            XCTAssertEqual(fixture.probe.deliveries.count, 1)
        }
    }

    func testRetryAndReviewRetranscriptionPrepareTheCurrentRefinerWithoutExtraDeliveryOrHistory() async throws {
        do { // SpeechRetryPreparesTheCurrentRefinerAndKeepsDeliverySingle
            let fixture = try Fixture(speechResponses: [.failure, .text("Recovered words")])
            defer { fixture.cleanUp() }
            fixture.pipeline.prepareRefinement = { config in fixture.probe.prepared(config); return .unmanaged }
            fixture.pipeline.processSamples(Fixture.samples)
            try await waitUntil("Speech audio becomes recoverable") { fixture.pipeline.hasRecoverableRecording && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            fixture.settings.llm.model = "retry-model"
            fixture.pipeline.retryRecording()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.requestModels, ["retry-model"])
            XCTAssertEqual(fixture.probe.deliveries, ["Recovered words"])
            XCTAssertEqual(try fixture.history.count(), 1)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
        }

        do { // ReviewRetranscriptionPreparesButNeverDeliversOrDuplicatesHistory
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.pipeline.prepareRefinement = { config in fixture.probe.prepared(config); return .unmanaged }
            let record = DictationRecord(mode: "clean", family: "document", rawTranscript: "Original words",
                refinedText: "Original words", finalText: "Original words", asrEngine: "fixture",
                audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: false)
            let saved = try fixture.history.save(record, samples: Fixture.samples)
            XCTAssertNotNil(saved.audioFilename)
            XCTAssertEqual(try fixture.history.audioSamples(for: saved).count, Fixture.samples.count)
            fixture.pipeline.retranscribe(saved)
            try await waitUntil("Review finishes") { fixture.pipeline.reviewOutcome != nil && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(fixture.probe.builtConfigs.count, 1)
            XCTAssertEqual(fixture.probe.preparedConfigs.count, 1)
            XCTAssertEqual(fixture.probe.requests.count, 1)
            XCTAssertTrue(fixture.probe.deliveries.isEmpty)
            XCTAssertNil(fixture.pipeline.lastOutcome)
            XCTAssertEqual(try fixture.history.count(), 1)
        }
    }

    /// A service with fixed preparation/decode/refine delays runs through the
    /// production pipeline twice. The control starts service preparation on its
    /// first refine call; the optimized run starts the same work during capture.
    /// Captured audio, grace period, decode, refine, delivery and history match.
    /// The order of events decides, not how long they took: a busy Mac made the old comparison of two
    /// measured waits fail. Whatever the provider needs first is done before recording stops,
    /// and nothing of it is left between the stop and the delivery.
    func testRecordingOverlapLeavesNoProviderPreparationBetweenStopAndDelivery() async throws {
        let preparation = ["preparation began", "preparation ended"]
        for overlaps in [true, false] {
            let events = PreparationEvents()
            let service = PreparationService(events: events)
            let fixture = try Fixture(refineDelay: .milliseconds(80), service: service)
            defer { fixture.cleanUp() }
            if overlaps { fixture.pipeline.prepareRefinement = { _ in try await service.prepare(); return .unmanaged } }
            fixture.pipeline.onOutputDelivered = { events.add("delivered") }
            try await fixture.pipeline.startFromAutomation()
            if overlaps {
                // Fails when preparation waits for the stop again.
                try await waitUntil("Preparation starts while recording") { events.all == ["preparation began"] }
                XCTAssertTrue(fixture.recorder.isRecording)
                await service.release()
                try await waitUntil("Preparation ends while recording") { events.all == preparation }
                XCTAssertTrue(fixture.recorder.isRecording)
            } else {
                await service.release()
            }

            let beforeStop = ProcessInfo.processInfo.systemUptime
            events.add("stopped")
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            let outcome = try XCTUnwrap(fixture.pipeline.lastOutcome)
            // Without the overlap the same work falls between both, so this order can tell them apart.
            XCTAssertEqual(events.all, overlaps ? preparation + ["stopped", "requested", "delivered"]
                                                : ["stopped"] + preparation + ["requested", "delivered"])
            XCTAssertGreaterThanOrEqual(outcome.timings.refinementRequestMs, 70)
            let reported = try XCTUnwrap(outcome.timings.stopToDeliveryMs)
            XCTAssertGreaterThanOrEqual(reported, outcome.asrMs + outcome.llmMs - 5, "Every stage is part of the wait")
            XCTAssertLessThanOrEqual(Double(reported), (ProcessInfo.processInfo.systemUptime - beforeStop) * 1_000)
            let servicePreparations = await service.prepareCount
            XCTAssertEqual(servicePreparations, 1, "Both paths must do exactly the same service preparation")
            XCTAssertEqual(fixture.probe.builtConfigs.count, 1)
            XCTAssertEqual(fixture.probe.deliveries, ["Final words"])
            XCTAssertEqual(try fixture.history.count(), 1)
        }
    }

    private func finished(_ fixture: Fixture) async throws {
        try await waitUntil("Delivery and history complete") { fixture.pipeline.lastOutcome != nil && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
    }

    private func waitUntil(_ description: String, timeout: TimeInterval = 4,
                           file: StaticString = #filePath, line: UInt = #line,
                           condition: () async -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail(description + " timed out", file: file, line: line)
        throw PreparationError.timedOut
    }

    @MainActor
    private struct Fixture {
        static let samples = [Float](repeating: 0.125, count: 16_000)
        static var config: LLMConfig { LLMConfig(kind: .openAICompatible, baseURL: "http://localhost:1234/v1",
                                                model: "captured-model", minWordsForLLM: 0) }
        let suite: String
        let directory: URL
        let settings: AppSettings
        let dictionary: DictionaryStore
        let profiles: ProfileStore
        let history: HistoryStore
        let recorder: PreparationRecorder
        let speech: PreparationSpeech
        let pipeline: DictationPipeline
        let probe: PreparationProbe

        init(text: String = "Final words", speechResponses: [PreparationSpeech.Response]? = nil,
             refineDelay: Duration = .zero,
             service: PreparationService? = nil,
             prefixWork: (@Sendable (LLMConfig) async throws -> Void)? = nil,
             context: AppContext? = nil) throws {
            suite = "glyvox.pipeline-preparation.\(UUID().uuidString)"
            directory = TestScratch.directory.appendingPathComponent(suite)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let script = directory.appendingPathComponent("output.sh")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            settings = AppSettings(defaults: TestScratch.defaults(suite))
            settings.asr = ASRConfig(kind: .parakeet, chineseScript: .traditional)
            settings.llm = Self.config
            settings.useAppContext = context != nil
            settings.livePreviewEnabled = false
            settings.outputDestination = .script
            settings.outputScriptPath = script.path
            history = try HistoryStore(directory: directory)
            dictionary = DictionaryStore(directory: directory)
            profiles = ProfileStore(directory: directory)
            recorder = PreparationRecorder(samples: Self.samples)
            let speech = PreparationSpeech(responses: speechResponses ?? [.text(text)])
            self.speech = speech
            let probe = PreparationProbe()
            self.probe = probe
            let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Preparation fixtures must not read credentials")
                return nil
            }, transcriberBuilder: { _ in speech }, refinerBuilder: { config in
                probe.built(config)
                return PreparationRefiner(config: config, probe: probe, delay: refineDelay, service: service, prefixWork: prefixWork)
            })
            pipeline = DictationPipeline(settings: settings, dictionary: dictionary, profiles: profiles,
                history: history, factory: factory, recorder: recorder, contextReader: AppContextReader(reading: { context ?? .empty }),
                sendScript: { text, _ in probe.delivered(text) },
                recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        }

        func cleanUp() {
            pipeline.cancel()
            pipeline.onOutputDelivered = nil
            do { try history.close(); try FileManager.default.removeItem(at: directory) }
            catch { XCTFail("Preparation fixture cleanup failed: \(error)") }
            TestScratch.removeDefaults(suite)
        }
    }
}

private enum PreparationError: Error, LocalizedError {
    case unavailable, timedOut
    var errorDescription: String? {
        switch self {
        case .unavailable: return "preparation fixture unavailable"
        case .timedOut: return "preparation fixture timed out"
        }
    }
}

/// Ignores cancellation deliberately, like an already accepted native load.
private actor PreparationGate {
    private var waits: [CheckedContinuation<Void, Never>] = []
    private(set) var callCount = 0
    var waitingCount: Int { waits.count }
    func enter() async {
        callCount += 1
        await withCheckedContinuation { waits.append($0) }
    }
    func release() { let current = waits; waits.removeAll(); current.forEach { $0.resume() } }
}

private final class PreparationProbe: Sendable {
    private struct State: Sendable {
        var builds: [LLMConfig] = []
        var preparations: [LLMConfig] = []
        var refinements: [(LLMConfig, RefineRequest)] = []
        var prefixPreparations: [(LLMConfig, RefineRequest, RefinementPreparationBackend, UUID)] = []
        var preparedValueUsed: [Bool] = []
        var outputs: [String] = []
    }
    private let state = Locked(State())
    var builtConfigs: [LLMConfig] { state.value.builds }
    var preparedConfigs: [LLMConfig] { state.value.preparations }
    var requests: [RefineRequest] { state.value.refinements.map(\.1) }
    var requestModels: [String] { state.value.refinements.map { $0.0.model } }
    var deliveries: [String] { state.value.outputs }
    var prefixRequests: [RefineRequest] { state.value.prefixPreparations.map(\.1) }
    var prefixBackends: [RefinementPreparationBackend] { state.value.prefixPreparations.map(\.2) }
    var prefixOwners: [UUID] { state.value.prefixPreparations.map(\.3) }
    var requestUsedPreparedValue: [Bool] { state.value.preparedValueUsed }
    func built(_ config: LLMConfig) { state.withLock { $0.builds.append(config) } }
    func prepared(_ config: LLMConfig) { state.withLock { $0.preparations.append(config) } }
    func prefixPrepared(_ request: RefineRequest, config: LLMConfig, backend: RefinementPreparationBackend, owner: UUID) {
        state.withLock { $0.prefixPreparations.append((config, request, backend, owner)) }
    }
    func refined(_ request: RefineRequest, config: LLMConfig, prepared: Bool) {
        state.withLock { $0.refinements.append((config, request)); $0.preparedValueUsed.append(prepared) }
    }
    func delivered(_ text: String) { state.withLock { $0.outputs.append(text) } }
}

private struct PreparationRefiner: Refiner {
    let config: LLMConfig
    let probe: PreparationProbe
    let delay: Duration
    let service: PreparationService?
    let prefixWork: (@Sendable (LLMConfig) async throws -> Void)?
    var preparedValueBound = false
    var preparationOwner: UUID?
    var id: String { "preparation-fixture:\(config.model)" }
    func prepare(_ request: RefineRequest, backend: RefinementPreparationBackend, owner: UUID) async throws -> any Refiner {
        try Task.checkCancellation()
        var prepared = self
        prepared.preparedValueBound = true
        prepared.preparationOwner = owner
        return prepared
    }
    func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {
        guard let preparationOwner else { throw PreparationError.unavailable }
        probe.prefixPrepared(request, config: config, backend: backend, owner: preparationOwner)
        try await prefixWork?(config)
        try Task.checkCancellation()
    }
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        if let service {
            try await service.prepare()
            service.events.add("requested")
        }
        if delay > .zero { try await Task.sleep(for: delay) }
        try Task.checkCancellation()
        probe.refined(request, config: config, prepared: preparedValueBound)
        return RefineResult(text: request.transcript, engine: id, latencyMs: 0, promptVersion: "fixture")
    }
}

private actor PreparationSpeech: Transcriber {
    enum Response: Sendable { case text(String), failure }
    nonisolated let id = "preparation-fixture-speech"
    private let responses: [Response]
    private(set) var callCount = 0
    private(set) var lastVocabulary: [String] = []
    init(responses: [Response]) { self.responses = responses }
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let index = min(callCount, responses.count - 1)
        callCount += 1
        lastVocabulary = hints.vocabulary
        switch responses[index] {
        case .failure: throw TranscriberError.timedOut
        case .text(let text): return Transcript(text: text, engine: id, latencyMs: 0)
        }
    }
}

/// Unchecked: test double driven only by the MainActor pipeline under test;
/// it never touches its fields or handlers from another thread.
private final class PreparationRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var samples: [Float]
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    init(samples: [Float]) { self.samples = samples }
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return samples }
    func cancel() { isRecording = false }
}

private final class PreparationEvents: Sendable {
    private let events = Locked<[String]>([])
    var all: [String] { events.value }
    func add(_ event: String) { events.withLock { $0.append(event) } }
}

/// What a provider must do once before it can answer. It takes until `release()`.
private actor PreparationService {
    nonisolated let events: PreparationEvents
    private var isReleased = false
    private var hasEnded = false
    private(set) var prepareCount = 0
    init(events: PreparationEvents) { self.events = events }
    func prepare() async throws {
        if prepareCount == 0 {
            prepareCount += 1
            events.add("preparation began")
        }
        while !isReleased { try await Task.sleep(for: .milliseconds(5)) }
        if !hasEnded {
            hasEnded = true
            events.add("preparation ended")
        }
        try Task.checkCancellation()
    }
    func release() { isReleased = true }
}
