#if os(macOS)
// The macOS dictation pipeline (cursor insertion, shortcuts, HUD); iOS uses MobileDictation.

import Foundation

/// Transcription, best-effort refinement and post-processing for one session.
extension DictationPipeline {
    /// Runs 16 kHz mono samples through transcription, refinement, dictionary and
    /// history exactly like a recording would. Used by self-tests and the CLI.
    public func processSamples(_ samples: [Float], context: AppContext = .empty) {
        guard !isBusy else { return }
        generation = UUID()
        discardRefinementPreparation()
        stopRequestedAt = nil
        let snapshot = recordingSnapshot()
        let token = generation
        let seconds = Double(samples.count) / AudioRecorder.sampleRate
        lastRecordingDuration = seconds
        levelHistory = []
        set(.transcribing)
        processingTask = Task {
            await process(samples: samples, seconds: seconds, context: context, target: nil, token: token, snapshot: snapshot)
        }
    }

    /// A dictation gets the limit the person set, whatever its length.
    nonisolated static func refinementLimit(for text: String, snapshot: RecordingSnapshot) -> TimeInterval {
        var limit = snapshot.llm.timeoutSeconds
        if snapshot.refinesLongText { limit = RefinementParts.timeLimit(for: text, dictation: limit) }
        return snapshot.llm.kind.isCLI ? max(60, limit) : limit
    }

    /// Build once, discover/load a managed model and start a supported CLI while
    /// recording/ASR is running. No transcript is sent until final recognition.
    func startRefinementPreparation(context: AppContext, snapshot: RecordingSnapshot, token: UUID) {
        guard refinementPreparation?.token != token else { return }
        discardRefinementPreparation()
        var config = snapshot.llm
        // Made before the words are known, so it may take as long as the longest text gets.
        if snapshot.refinesLongText { config.timeoutSeconds = max(config.timeoutSeconds, RefinementParts.longest) }
        let profile = snapshot.profile
        guard profile.usesLLM, config.kind != .none else { return }
        // The same context as the final request, or the warmed prompt would be wasted.
        let context = context.forRefinement
        let request = RefineRequest(
            transcript: "",
            profile: profile,
            baseRules: snapshot.baseRules,
            context: context,
            family: AppFamily.classify(context),
            dictionary: snapshot.dictionary,
            chineseScript: snapshot.asr.effectiveChineseScript,
            speechLanguages: snapshot.asr.refinementLanguages(),
            languageNoteOverrides: snapshot.languageNotes
        )
        let preparation = RefinementPreparation(token: token)
        refinementPreparation = preparation
        if !snapshot.refinesLongText {
            preparation.pace = Task { [history] in await RefinementPace.read(from: history, for: config) }
        }
        let prepare = prepareRefinement
        preparation.task = Task { [factory, config] in
            // A cold native load may finish while a long recording continues.
            // Its speculative lifetime is independent of the final refinement
            // deadline, which still bounds the remaining wait plus the request.
            return try await OperationDeadline.run(seconds: 300) { @MainActor in
                try Task.checkCancellation()
                let setupStarted = ProcessInfo.processInfo.systemUptime
                preparation.setupStarted = setupStarted
                guard var refiner = await factory.refiner(for: config) else { throw RefinerError.invalidResponse }
                preparation.setupMs = Self.elapsed(since: setupStarted)
                preparation.setupStarted = nil
                try Task.checkCancellation()
                let modelStarted = ProcessInfo.processInfo.systemUptime
                preparation.modelStarted = modelStarted
                let backend: RefinementPreparationBackend
                do { backend = try await prepare?(config) ?? .unmanaged }
                catch {
                    preparation.modelMs = Self.elapsed(since: modelStarted)
                    preparation.modelStarted = nil
                    throw error
                }
                preparation.modelMs = Self.elapsed(since: modelStarted)
                preparation.modelStarted = nil
                try Task.checkCancellation()
                let warmStarted = ProcessInfo.processInfo.systemUptime
                if config.kind.isCLI { preparation.cliStarted = warmStarted }
                refiner = try await refiner.prepare(request, backend: backend, owner: token)
                if config.kind.isCLI {
                    preparation.cliMs = Self.elapsed(since: warmStarted)
                    preparation.cliStarted = nil
                }
                if backend == .lmStudio {
                    let preparedRefiner = refiner
                    preparation.prefixTask = Task { @MainActor in
                        guard !Task.isCancelled else { return }
                        let prefixStarted = ProcessInfo.processInfo.systemUptime
                        preparation.prefixStarted = prefixStarted
                        defer {
                            preparation.prefixMs = Self.elapsed(since: prefixStarted)
                            preparation.prefixStarted = nil
                        }
                        // Speculative work must never consume the final request's
                        // deadline. It is cancelled as soon as ASR is complete.
                        do {
                            try await OperationDeadline.run(seconds: config.timeoutSeconds) {
                                try await preparedRefiner.prewarmPrompt(request, backend: backend)
                            }
                        } catch {}
                    }
                }
                try Task.checkCancellation()
                return refiner
            }
        }
    }

    func discardRefinementPreparation(for token: UUID? = nil) {
        guard let preparation = refinementPreparation, token == nil || preparation.token == token else { return }
        preparation.task?.cancel()
        preparation.prefixTask?.cancel()
        refinementPreparation = nil
        Task { await CLIRefiner.discardPrewarm(owner: preparation.token) }
    }

    func releaseSpeechSessionPin(for token: UUID? = nil) {
        guard let current = speechSessionPin, token == nil || current.token == token else { return }
        speechSessionPin = nil
        Task { [factory] in await factory.releaseSessionPin(current.pin) }
    }


    // MARK: - Processing

    /// One session's refinement result. Any failure keeps the raw transcript; for an edit
    /// that is the spoken instruction, which is never delivered (`unchangedSelection`).
    struct RefinementStage {
        var refined: String
        var llmMs = 0
        var llmEngine: String?
        var promptVersion: String?
        var skipReason: String?
        var llmError: String?
        var llmRejected = false
        /// What to tell the user about `llmError`, which goes to History as it is.
        var failure: RefinementFailure?
        /// False for every failure, rejection and skipped refinement: `refined` is the raw transcript.
        var isRefined: Bool { llmEngine != nil }
        /// A review in parts can have both: some refined, and an error for the others.
        var outcome: RefinementOutcome { .init(refined: isRefined, failure: llmError) }
    }

    static func finalText(_ refined: String, snapshot: RecordingSnapshot) -> String {
        let normalised = ChineseScriptConverter.written(refined, in: snapshot.asr.effectiveChineseScript,
                                                        keeping: DictionaryPostProcessor.vocabulary(snapshot.dictionary))
        return DictionaryPostProcessor.apply(normalised, entries: snapshot.dictionary)
    }

    func process(samples: [Float], seconds: Double, context: AppContext, target: InsertionTarget?, token: UUID,
                 snapshot: RecordingSnapshot, reviewOnly: Bool = false, delivery: DeliveryPolicy = .normal, isCutShort: Bool = false,
                 live: (any LiveTranscriptSession)? = nil) async {
        defer { live?.cancel() }
        guard isCurrent(token) else { return }
        let processingStarted = ProcessInfo.processInfo.systemUptime
        let stopRequested = stopRequestedAt
        var timings = DictationTimings()
        timings.pressToCaptureMs = pressToCaptureMs(for: token)
        defer {
            discardRefinementPreparation(for: token)
            releaseSpeechSessionPin(for: token)
            // Silent, empty or cancelled sessions end without a notice; never leave
            // their recording's own notice behind.
            clearRecordingNotice(for: token)
            Self.log.notice("processing timing totalMs=\(Self.elapsed(since: processingStarted)) preparationWaitMs=\(timings.preparationWaitMs) refinementRequestMs=\(timings.refinementRequestMs) postProcessingMs=\(timings.postProcessingMs) deliveryMs=\(timings.deliveryMs) historyMs=\(timings.historyMs) stopToDeliveryMs=\(timings.stopToDeliveryMs ?? -1) stopToPasteMs=\(timings.stopToPasteMs ?? -1) targetRefreshMs=\(timings.targetRefreshMs ?? -1) pressToCaptureMs=\(timings.pressToCaptureMs ?? -1)")
        }
        // Silent recordings contain no speech. Recognizers hallucinate on them
        // (AD-143: Whisper wrote subtitle lines onto a quiet room); never let
        // that text reach delivery or history. The threshold sits below quiet speech.
        guard !AudioActivity.isSilent(samples) else {
            finishWithoutWords(samples, seconds: seconds, silent: true, context: context, target: target, token: token,
                               snapshot: snapshot, reviewOnly: reviewOnly, delivery: delivery)
            return
        }
        var context = context
        if snapshot.useAppContext && context.recentDictations.isEmpty && stopRequested == nil {
            context.recentDictations = await prefetchRecentFinals(appBundleId: context.bundleId).finals(for: context.bundleId)
            guard isCurrent(token) else { return }
        }

        // 1. ASR
        guard let transcript = await transcribe(samples, context: context, target: target, token: token,
                                                snapshot: snapshot, reviewOnly: reviewOnly, live: live,
                                                scoresWords: opensReview(snapshot, delivery: delivery, reviewOnly: reviewOnly)) else { return }
        guard isCurrent(token) else { return }
        refinementPreparation?.prefixTask?.cancel()
        lastIssue = nil
        reviewGaps = transcript.gaps
        guard !transcript.isEmpty else {
            finishWithoutWords(samples, seconds: seconds, silent: false, context: context, target: target, token: token,
                               snapshot: snapshot, reviewOnly: reviewOnly, delivery: delivery)
            return
        }

        // 2. LLM (best effort). A retry keeps its audio when cancelled; a new dictation has
        // only these words, so they go to History (AD-264).
        if !reviewOnly, delivery == .normal || delivery == .practice {
            keepCancelledText = (token, { [weak self, context, timings] in
                self?.finishDelivery(Self.cancelledReport, transcript: transcript, refinement: RefinementStage(refined: transcript.text),
                                     final: Self.finalText(transcript.text, snapshot: snapshot), samples: samples, seconds: seconds,
                                     context: context, target: target, snapshot: snapshot, token: token,
                                     processingStarted: processingStarted, timings: timings)
            })
        }
        // Nobody waits for what only History gets, so it has the time it needs (AD-470).
        let refinement = reviewOnly || delivery == .historyOnly
            ? await refineReview(transcript, context: context, snapshot: snapshot, token: token, timings: &timings)
            : await refine(transcript, context: context, snapshot: snapshot, token: token, timings: &timings)
        if keepCancelledText?.token == token { keepCancelledText = nil }
        guard isCurrent(token) else { return }

        // 3. Script normalisation, then the dictionary always has the last word.
        let postStarted = ProcessInfo.processInfo.systemUptime
        var final = Self.finalText(refinement.refined, snapshot: snapshot)
        timings.postProcessingMs = Self.elapsed(since: postStarted)

        if reviewOnly {
            timings.processingMs = Self.elapsed(since: processingStarted)
            reviewOutcome = DictationOutcome(raw: transcript.text, refined: refinement.refined, final: final,
                asrMs: transcript.latencyMs, llmMs: refinement.llmMs, llmSkippedReason: refinement.skipReason, timings: timings)
            resolveRecovery(for: token)
            lastIssue = refinement.outcome.notice
            set(.idle)
            return
        }

        // AD-296: Remove History cleared this recording's destination and context.
        if delivery == .historyOnly {
            let notice = String(localized: "Nothing was pasted because you removed History after this recording.", bundle: .module)
            finishDelivery(DeliveryReport(deliveryError: notice, savedOnly: notice), transcript: transcript, refinement: refinement,
                           final: final, samples: samples, seconds: seconds, context: context, target: nil, snapshot: snapshot,
                           token: token, processingStarted: processingStarted, timings: timings)
            return
        }

        // AD-261: without a refined answer an edit has only the spoken instruction, which
        // would replace the selected text. Nothing is pasted or copied; History keeps it.
        // The same when more is selected than a request can carry.
        if snapshot.request.intent == .editSelection, !refinement.isRefined || context.exceedsSelectionLimit {
            finishDelivery(Self.unchangedSelection(refinement, tooLong: context.exceedsSelectionLimit),
                           transcript: transcript, refinement: refinement, final: final, samples: samples, seconds: seconds, context: context, target: target, snapshot: snapshot,
                           token: token, processingStarted: processingStarted, timings: timings)
            return
        }
        let keptSelection = Self.keptSelection(refinement, context: context, output: snapshot.output,
                                               isCutShort: isCutShort || isIncomplete(token))

        // AD-104: flag high-risk words and decide whether Return follows delivery.
        var check: TextCheck?
        if checksText(snapshot, delivery: delivery) {
            // Nothing is written yet, so Esc and quitting still end this dictation, and its text goes to History.
            if delivery == .normal {
                keepCancelledText = (token, { [weak self, context, timings, final] in
                    self?.finishDelivery(Self.cancelledReport, transcript: transcript, refinement: refinement, final: final,
                                         samples: samples, seconds: seconds, context: context, target: target, snapshot: snapshot,
                                         token: token, processingStarted: processingStarted, timings: timings)
                })
            }
            let mayReview = keptSelection == nil && opensReview(snapshot, delivery: delivery, reviewOnly: reviewOnly)
            check = await compared { [context, final, sampleCount = samples.count] in
                Self.checkText(transcript: transcript, final: final, snapshot: snapshot, sampleCount: sampleCount,
                               reviewingWith: mayReview ? context.recentDictations : nil)
            }
            if keepCancelledText?.token == token { keepCancelledText = nil }
            guard isCurrent(token) else { return }
        }
        var speed = speedPlan(transcript: transcript, final: final, snapshot: snapshot, delivery: delivery,
                              token: token, sampleCount: samples.count, check: check)
        // AD-190: with review on, a cursor dictation stops only for something to
        // check, with its answers. Rewording alone pastes as if review were off.
        // Edits, practice and retries never open it.
        if let flags = speed.flags, let review = check?.review, !review.items.isEmpty {
            // Do not expose even a clipboard write while the proposal is pending.
            isReviewOpen = true
            let choice = await reviewBeforePaste?(review, samples) ?? .draft(final)
            isReviewOpen = false
            guard isCurrent(token) else { return }
            let paste: Bool
            switch choice {
            case .paste(let text): final = text; paste = true
            case .draft(let text): final = text; paste = false
            }
            let empty = final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if empty { final = review.proposed }
            if !paste || empty || (target == nil && insertText == nil) {
                let refused = paste && !empty
                let notice = refused ? TextInserter.refusedPasteNotice
                    : String(localized: "Draft kept in History. Nothing was pasted or sent.", bundle: .module)
                let draft = DeliveryReport(notice: notice, noticeRequiresAttention: refused, reviewDraft: true, refusedPaste: refused,
                                           sendRequest: speed.request, submitted: speed.request == nil ? nil : false,
                                           flags: flags)
                finishDelivery(draft, transcript: transcript, refinement: refinement, final: final, samples: samples,
                               seconds: seconds, context: context, target: target, snapshot: snapshot, token: token,
                               processingStarted: processingStarted, timings: timings)
                return
            }
            speed.reviewed = true
        }
        // Missing speech is explained after delivery, so the window stays for it.
        speed.isIncomplete = isIncomplete(token)
        holdsRecordingWindow = speed.holdsWindow

        // 4. Deliver once, then 5. hand persistence to the delivery tail.
        guard let report = await deliver(final, output: snapshot.output, target: target, token: token,
                                         delivery: delivery, stopRequested: stopRequested, speed: speed,
                                         isEdit: snapshot.request.intent == .editSelection,
                                         keptSelection: keptSelection, app: snapshot.profileApp, timings: &timings) else {
            holdsRecordingWindow = false
            return
        }
        finishDelivery(report, transcript: transcript, refinement: refinement, final: final, samples: samples,
                       seconds: seconds, context: context, target: target, snapshot: snapshot, token: token,
                       processingStarted: processingStarted, timings: timings)
    }

    /// One delivery's flags and send request (AD-104).
    struct SpeedPlan {
        /// Nil when flags were not checked: edits, reviews and practice.
        var flags: [DictationFlag]?
        var request: SendRequest?
        var options = SpeedOptions()
        var reviewed = false
        /// The speech may break off or miss words, so it is pasted and never sent (AD-265, AD-298).
        var isIncomplete = false
        // In-memory only. Identical words can have different acoustic evidence.
        var cueIndices: [Int: Int] = [:]
        var holdsWindow: Bool { isIncomplete || !reviewed && (request != nil || (options.showsFlagsAfterDictation && !(flags ?? []).isEmpty)) }
        static let none = SpeedPlan()
    }

    /// What comparing the recognized words with the text to deliver found.
    struct TextCheck: Sendable {
        var flags: [DictationFlag]
        // In-memory only. Identical words can have different acoustic evidence.
        var cueIndices: [Int: Int] = [:]
        /// Only for a dictation that can open review.
        var review: DictationReview?
    }

    /// Edits and practice are never checked.
    func checksText(_ snapshot: RecordingSnapshot, delivery: DeliveryPolicy) -> Bool {
        snapshot.request.intent == .dictate && (delivery == .normal || delivery == .retry)
    }

    /// `recentDictations` prepares the review with the names refinement could take from them; nil prepares none.
    nonisolated static func checkText(transcript: Transcript, final: String, snapshot: RecordingSnapshot, sampleCount: Int,
                                      reviewingWith recentDictations: [String]? = nil) -> TextCheck {
        let speechLanguages = snapshot.asr.refinementLanguages()
        var check = TextCheck(flags: HighRiskFlags.assess(raw: transcript.text, final: final,
                                                          vocabulary: DictionaryPostProcessor.vocabulary(snapshot.dictionary),
                                                          adjustments: transcript.adjustments,
                                                          identifiersHoldSend: snapshot.speed.identifiersHoldSend,
                                                          speechLanguages: speechLanguages).flags)
        if snapshot.speed.reviewBeforePasting {
            let ending = DictationReview.unsupportedEnding(in: transcript, sampleCount: sampleCount)
            for (index, cue) in transcript.cues.enumerated() where cue.uncertain || index == ending {
                let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, transcript.text.localizedCaseInsensitiveContains(text) else { continue }
                if check.flags.count >= HighRiskFlags.maximumStored { break }
                check.cueIndices[check.flags.count] = index
                check.flags.append(.init(kind: .recognition, text: text,
                                         snippet: HighRiskFlags.snippet(for: text, in: transcript.text)))
            }
        }
        if let recentDictations {
            check.review = DictationReview(transcript: transcript, final: final, flags: check.flags, sampleCount: sampleCount,
                                           cueIndices: check.cueIndices, dictionary: snapshot.dictionary,
                                           recentTerms: PromptBuilder.recentTerms(recentDictations), speechLanguages: speechLanguages)
        }
        return check
    }

    /// Compares texts away from the main actor: a long dictation full of numbers takes long enough to
    /// stop the recording window's animation (AD-403). On a thread of its own, so a paste never waits
    /// for one that other work shares. The caller asks `isCurrent` again before it uses the result.
    func compared<Value: Sendable>(_ compare: @escaping @Sendable () -> Value) async -> Value {
        await comparisonStarts?()
        return await withTaskExecutorPreference(BlockingWorkQueue(label: "com.ixchen.glyvox.text-comparison")) {
            await Self.result(of: compare)
        }
    }

    private nonisolated static func result<Value: Sendable>(of compare: @Sendable () -> Value) async -> Value { compare() }

    /// `check` is what `checkText` found; without it the texts are compared here.
    func speedPlan(transcript: Transcript, final: String, snapshot: RecordingSnapshot,
                   delivery: DeliveryPolicy, token: UUID, sampleCount: Int = 0, check: TextCheck? = nil) -> SpeedPlan {
        defer { if sessionSendLock?.token == token { sessionSendLock = nil } }
        guard checksText(snapshot, delivery: delivery) else { return .none }
        let check = check ?? Self.checkText(transcript: transcript, final: final, snapshot: snapshot, sampleCount: sampleCount)
        var plan = SpeedPlan(flags: check.flags, options: snapshot.speed, cueIndices: check.cueIndices)
        // Only a fresh dictation sends: a retry's destination may show something else now.
        guard delivery == .normal, insertionEnabled, snapshot.output.target == .cursor else { return plan }
        if sessionSendLock?.token == token, sessionSendLock?.locked == true {
            plan.request = .shift
        } else if snapshot.profile.sendsAutomatically {
            plan.request = .auto
        }
        return plan
    }

    /// Whether this run can stop for review before pasting (AD-190): a fresh
    /// cursor dictation whose profile asked for review. Retries, edits, practice
    /// and review-only transcription never open it.
    func opensReview(_ snapshot: RecordingSnapshot, delivery: DeliveryPolicy, reviewOnly: Bool) -> Bool {
        !reviewOnly && insertionEnabled && delivery == .normal && snapshot.request.intent == .dictate
            && snapshot.output.target == .cursor && snapshot.speed.reviewBeforePasting
    }

    /// Speech hints from the recording's captured dictionary and vocabulary choice.
    /// Preferred spellings only; aliases stay with the LLM and post-processing.
    /// `scoresWords` asks engines whose word confidence costs an extra pass
    /// (Qwen3-ASR) to compute it; only a run that can open review needs it.
    func speechHints(for snapshot: RecordingSnapshot, language: String?, scoresWords: Bool = false) -> TranscriptionHints {
        var hints = TranscriptionHints(language: language,
                                       vocabulary: DictionaryPostProcessor.vocabulary(snapshot.dictionary),
                                       chineseScript: snapshot.asr.effectiveChineseScript,
                                       biasOnDeviceSpeech: snapshot.vocabularyBiasesOnDeviceSpeech,
                                       scoresWords: scoresWords)
        hints.marksGaps = snapshot.marksGaps
        return hints
    }

    /// Recognises speech with the captured configuration. A failure keeps the
    /// audio for retry and returns nil, as does a session that is no longer current.
    func transcribe(_ samples: [Float], context: AppContext, target: InsertionTarget?, token: UUID,
                    snapshot: RecordingSnapshot, reviewOnly: Bool,
                    live: (any LiveTranscriptSession)? = nil, scoresWords: Bool = false) async -> Transcript? {
        let asrConfig = snapshot.asr
        do {
            if let reason = snapshot.profile.speechModel?.unavailableReason {
                throw RecordingPrerequisiteError(reason)
            }
            let language = try SpeechLanguagePolicy.resolve(asrConfig)
            try SpeechInputLimits.validate(sampleCount: samples.count, for: asrConfig.kind)
            startRefinementPreparation(context: context, snapshot: snapshot, token: token)
            let hints = speechHints(for: snapshot, language: language.language, scoresWords: scoresWords)
            // AD-123: live text that matches the model and covered the whole
            // recording is the transcript; otherwise transcribe it as before.
            if let live {
                let reused = await withTaskCancellationHandler {
                    await live.finishTranscript(capture: samples)
                } onCancel: { live.cancel() }
                guard isCurrent(token) else { return nil }
                if let reused {
                    Self.log.notice("live text became the transcript engine=\(LogText.engine(reused.engine), privacy: .public) finishMs=\(reused.latencyMs)")
                    return reused
                }
                Self.log.notice("live text did not cover the recording; transcribing it again")
            }
            // The factory prepares an unloaded model before inference (AD-081).
            // An online request may run beside a dictation, whose language this would replace (AD-423).
            if asrConfig.kind.isLocal { SherpaTranscriber.anticipate(hints) }
            // Only a retry, which the person asked for, may install the language of Apple Speech.
            let isRetry = retryingRecovery?.token == token
            return try await factory.transcribe(samples, hints: hints, config: asrConfig, installsLanguage: isRetry) { @MainActor [weak self] in
                guard let self, self.isCurrent(token) else { return }
                self.set(.preparingModel)
            }
        } catch {
            guard isCurrent(token) else { return nil }
            var error = settings.openRouterDates.explained(error, by: asrConfig)
            // Transcribe installs languages in its setup, and Resume does not.
            if asrConfig.kind == .apple, !snapshot.marksGaps, case TranscriberError.modelNotDownloaded = error {
                error = AppleSpeechTranscriber.languageMissing()
            }
            if snapshot.marksGaps { speechFailure = (token, error) }
            keepForRetry(samples, issue: Self.transcriptionFailure(error, isLocal: asrConfig.kind.isLocal),
                         context: context, target: target, token: token, snapshot: snapshot, reviewOnly: reviewOnly)
            return nil
        }
    }

    /// The recording is safe, and that comes before why it has no text.
    static func transcriptionFailure(_ error: any Error, isLocal: Bool) -> String {
        FailureText.sentences(String(localized: "Transcription failed.", bundle: .module),
                              String(localized: "Captured audio is kept for retry.", bundle: .module),
                              FailureText.speech(error, isLocal: isLocal))
    }

    /// Keeps audio that produced no transcript and says why. A retry keeps its own entry.
    private func keepForRetry(_ samples: [Float], issue: String, context: AppContext, target: InsertionTarget?,
                              token: UUID, snapshot: RecordingSnapshot, reviewOnly: Bool) {
        let isCutShort = isIncomplete(token)
        let message = explainingRecording(issue, token: token)
        let retried = retryingRecovery?.token == token ? retryingRecovery?.id : nil
        retryingRecovery = nil
        retain(samples, context: context, target: target, reviewOnly: reviewOnly, output: snapshot.output, profileApp: snapshot.profileApp, request: snapshot.request, issue: message, isCutShort: isCutShort, replacing: retried)
        fail(message, openRecovery: !reviewOnly)
    }

    /// AD-077, AD-265, AD-298: a recording that stopped at its limit or misses a part says so
    /// with its failure too.
    private func explainingRecording(_ failure: String, token: UUID) -> String {
        guard let notice = recordingNotice(for: token) else { return failure }
        clearRecordingNotice(for: token)
        return failure + "\n" + notice
    }

    /// AD-435: a completed dictation with no words never occupies a retry slot.
    /// Only a review of existing History audio keeps its own retry state.
    private func finishWithoutWords(_ samples: [Float], seconds: Double, silent: Bool, context: AppContext,
                                    target: InsertionTarget?, token: UUID, snapshot: RecordingSnapshot,
                                    reviewOnly: Bool, delivery: DeliveryPolicy) {
        lastIssue = nil
        let reason = silent ? String(localized: "No sound was heard in this recording.", bundle: .module)
            : String(localized: "No speech was recognized.", bundle: .module)
        let retrying = retryingRecovery?.token == token
        // What the microphone missed may have been all of it.
        let isLong = seconds >= Self.wordlessNoticeSeconds || captureGap?.token == token
        let keeps = reviewOnly && retrying
        wordlessSession = (token, keeps)
        if keeps {
            keepForRetry(samples, issue: FailureText.sentences(reason, String(localized: "Captured audio is kept for retry.", bundle: .module)),
                         context: context, target: target, token: token, snapshot: snapshot, reviewOnly: reviewOnly)
        } else if reviewOnly {
            // The recording itself stays in History.
            lastIssue = reason
            set(.idle)
        } else if retrying {
            resolveRecovery(for: token)
            fail(explainingRecording(reason, token: token))
        } else if silent, isLong {
            fail(explainingRecording(String(localized: "No sound was heard from \(snapshot.microphone.displayName). Check that it isn’t muted, or choose another microphone.", bundle: .module), token: token))
        } else if delivery == .practice, seconds < Self.practiceTooShortSeconds, recordingNotice(for: token) == nil {
            fail(Self.practiceTooShortNotice(settings.hotkeyBehavior))
        } else if delivery == .practice {
            fail(explainingRecording(String(localized: "No speech was recognized. Try again, a little closer to the microphone.", bundle: .module), token: token))
        } else if isLong {
            fail(explainingRecording(reason, token: token))
        } else {
            set(.idle)
        }
    }

    /// Someone new often taps the shortcut and waits. Moving closer to the microphone would
    /// not help, so practice says how the shortcut works instead (AD-369).
    static func practiceTooShortNotice(_ behavior: HotkeyBehavior) -> String {
        switch behavior {
        case .hold: String(localized: "Keep holding while you speak, then let go when you’re done.", bundle: .module)
        case .toggle: String(localized: "Speak first, then press the shortcut again when you’re done.", bundle: .module)
        }
    }

    /// Why these words are not refined at all; nil when they are.
    static func refinementSkipReason(for text: String, snapshot: RecordingSnapshot, hasSelection: Bool = false) -> String? {
        guard snapshot.profile.usesLLM else { return "\(snapshot.profile.name): no LLM" }
        let wordCount = approximateWordCount(text)
        // A selection too long to send still counts: skipping would paste the words over it.
        guard wordCount >= snapshot.llm.minWordsForLLM || hasSelection else { return "short utterance (\(wordCount) words)" }
        return snapshot.llm.kind == .none ? "LLM off" : nil
    }

    /// Best-effort refinement. Errors, timeouts and fidelity rejections keep
    /// the raw transcript and are reported in the returned stage.
    func refine(_ transcript: Transcript, context: AppContext, snapshot: RecordingSnapshot, token: UUID,
                timings: inout DictationTimings) async -> RefinementStage {
        let llmConfig = snapshot.llm
        let profile = snapshot.profile
        var stage = RefinementStage(refined: transcript.text)
        stage.skipReason = Self.refinementSkipReason(for: transcript.text, snapshot: snapshot, hasSelection: context.hasSelection)
        guard stage.skipReason == nil else { return stage }
        let context = context.forRefinement
        let request = RefineRequest(
            transcript: transcript.text,
            profile: profile,
            baseRules: snapshot.baseRules,
            context: context,
            family: AppFamily.classify(context),
            dictionary: snapshot.dictionary,
            chineseScript: snapshot.asr.effectiveChineseScript,
            speechLanguages: snapshot.asr.refinementLanguages(),
            languageNoteOverrides: snapshot.languageNotes
        )
        let preparation = refinementPreparation
        let limit = Self.refinementLimit(for: transcript.text, snapshot: snapshot)
        if let pace = await preparation?.pace?.value, pace.isTooSlow(for: request, limit: limit) {
            Self.log.notice("refinement skipped: too long for \(Int(limit)) s")
            stage.llmError = FailureText.reason(RefinerError.tooLong)
            stage.failure = .tooLong
            stage.skipReason = "too long for the refinement limit, using raw transcript"
            return stage
        }
        guard isCurrent(token) else { return stage }
        set(.refining)
        let refinementStarted = ProcessInfo.processInfo.systemUptime
        let attempt = RefinementAttempt()
        do {
            let result = try await OperationDeadline.run(seconds: limit) { @MainActor [self] in
                guard isCurrent(token) else { throw CancellationError() }
                guard let task = preparation?.task else { throw RefinerError.invalidResponse }
                let refiner = try await task.value
                preparation?.prefixTask?.cancel()
                try Task.checkCancellation()
                guard isCurrent(token) else { throw CancellationError() }
                attempt.preparationWaitMs = Self.elapsed(since: refinementStarted)
                let requestStarted = ProcessInfo.processInfo.systemUptime
                attempt.requestStarted = requestStarted
                defer {
                    attempt.requestMs = Self.elapsed(since: requestStarted)
                    attempt.requestFinished = true
                }
                return try await refiner.refine(request)
            }
            guard isCurrent(token) else { return stage }
            if let served = result.servedBy { onLLMUsed?(served, llmConfig) }
            let checked = await compared { CheckedRefinement(result.text, for: request) }
            guard isCurrent(token) else { return stage }
            if checked.restored > 0 { Self.log.notice("refinement changed numbers: \(checked.restored, privacy: .public) put back engine=\(LogText.engine(result.engine), privacy: .public)") }
            if let violation = checked.violation {
                Self.log.notice("refinement rejected: \(String(describing: violation), privacy: .public) engine=\(LogText.engine(result.engine), privacy: .public)")
                stage.llmError = violation.message
                stage.llmRejected = true
                stage.failure = .unusable
                stage.skipReason = "LLM output rejected, using raw transcript"
            } else {
                stage.refined = checked.text
                stage.llmEngine = result.engine
                stage.promptVersion = result.promptVersion
            }
        } catch {
            stage.llmError = FailureText.reason(error)
            stage.failure = RefinementFailure(error)
            stage.skipReason = "LLM failed, using raw transcript"
        }
        let llmMs = Int((ProcessInfo.processInfo.systemUptime - refinementStarted) * 1000)
        stage.llmMs = llmMs
        timings.preparationWaitMs = attempt.requestStarted == nil ? llmMs : attempt.preparationWaitMs
        timings.refinementRequestMs = attempt.requestFinished ? attempt.requestMs : attempt.requestStarted.map { Self.elapsed(since: $0) } ?? 0
        timings.refinerSetupMs = preparation?.setupDuration ?? 0
        timings.modelPreparationMs = preparation?.modelDuration ?? 0
        timings.cliWarmupMs = preparation?.cliDuration ?? 0
        timings.promptPrefixMs = preparation?.prefixDuration ?? 0
        let logged = timings
        Self.log.notice("refinement timing totalMs=\(llmMs) setupMs=\(logged.refinerSetupMs) modelPreparationMs=\(logged.modelPreparationMs) cliWarmupMs=\(logged.cliWarmupMs) promptPrefixMs=\(logged.promptPrefixMs) preparationWaitMs=\(logged.preparationWaitMs) requestMs=\(logged.refinementRequestMs) engine=\(LogText.engine(llmConfig), privacy: .public)")
        return stage
    }

    /// Earlier dictations for `<recent_terms>` and the fidelity repeat check.
    /// Delivered dictations the delivery tail has not saved yet are snapshotted
    /// before saved rows are read off the main actor: a record saved in between
    /// is found in the database, and one saved earlier appears only once.
    func prefetchRecentFinals(appBundleId: String?) -> RecentFinalsPrefetch {
        let pending = unsavedHistory.map(\.record)
        let store = history
        let saved = Task.detached(priority: .userInitiated) { () -> [DictationRecord] in
            // Without a known destination, read every app's recent rows and filter later.
            (try? store?.recentRecords(appBundleId: appBundleId, limit: appBundleId == nil ? 200 : HistoryStore.recentFinalsLimit)) ?? []
        }
        return RecentFinalsPrefetch(pending: pending, saved: saved)
    }

    struct RecentFinalsPrefetch {
        let pending: [DictationRecord]
        let saved: Task<[DictationRecord], Never>

        func finals(for appBundleId: String?) async -> [String] {
            HistoryStore.recentFinals(saved: await saved.value, pending: pending, appBundleId: appBundleId)
        }
    }
}

#endif
