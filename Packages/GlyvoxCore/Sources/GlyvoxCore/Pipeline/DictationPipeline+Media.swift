import Foundation

/// Only the selection is persisted. A fresh request must match before resuming.
/// Provider URLs, prompts, vocabulary and credentials stay out of the document.
public struct MediaDictationSelection: Codable, Equatable, Sendable {
    public let profileID: UUID
    public let engineID: String
    public let model: String
    public let language: String
    public let chineseScript: ChineseScript
    public let uploadsAudio: Bool
    public let refinement: String?
}

/// One section in two steps, so that its words can be saved before refinement starts (AD-413).
public struct MediaDictationRequest: Sendable {
    public let selection: MediaDictationSelection
    let recognize: @MainActor @Sendable ([Float]) async throws -> Speech
    /// Refines words saved earlier, without their audio.
    let refine: @MainActor @Sendable (String) async throws -> Refined
    /// Goes to a custom server elsewhere, which a dictation always stops: it may have the audio.
    var hidesUploads = false
    /// How much one request refines, in thirds of a token. Nil sends all the words of a section at once.
    var refinedAtOnce: Int?

    struct Speech: Sendable {
        let raw: String
        /// `raw` in the chosen Chinese script and with Vocabulary: what stays when refinement fails.
        let text: String
        /// Relative to the samples it was given.
        var gaps: [TranscriptGap] = []
        /// Nil when these words are not refined.
        var refinement: Refinement?
    }
    /// The model was prepared while the speech was recognized. Without `run`, `discard` lets go of it.
    struct Refinement: Sendable {
        let run: @MainActor @Sendable () async throws -> Refined
        var discard: @MainActor @Sendable () -> Void = {}
    }
    /// Throws only when it was cancelled: a failure keeps the recognized words and gives the reason.
    struct Refined: Sendable {
        let text: String
        var outcome = RefinementOutcome()
    }
}

extension MediaDictationRequest {
    /// Refines `raw` in as many requests as it needs, from where `done` ends. A part that fails keeps
    /// its recognized words, and the others are still refined. `whole` refines all of it with the model
    /// that was prepared while the speech was recognized.
    func refined(_ raw: String, turn: Int = 0, after done: RefinedPart? = nil,
                 whole: (@MainActor @Sendable () async throws -> Refined)? = nil,
                 save: @MainActor (RefinedPart) async throws -> Void = { _ in }) async throws -> Refined {
        let start = done.map { String.Index(utf16Offset: min($0.end, raw.utf16.count), in: raw) } ?? raw.startIndex
        let parts = refinedAtOnce.map { RefinementParts.split(String(raw[start...]), limit: $0) } ?? [raw[start...]]
        guard parts.count > 1 || done != nil else {
            if let whole { return try await whole() }
            return try await refine(raw)
        }
        var text = done?.text ?? "", end = done?.end ?? 0, outcome = done?.outcome ?? .init()
        for part in parts {
            end += part.utf16.count
            let words = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            let refined = try await refine(words)
            text = RefinementParts.join(text, refined.text)
            outcome.add(refined.outcome)
            try await save(RefinedPart(turn: turn, end: end, text: text, outcome: outcome))
        }
        return Refined(text: text, outcome: outcome)
    }
}

/// Speech failed, in the words a dictation uses. `cause` is what the engine or service reported, which
/// tells the queue whether the next file would fail as well (AD-431).
struct MediaDictationFailure: LocalizedError {
    let message: String
    let cause: (any Error)?
    var errorDescription: String? { message }
}

#if os(macOS)
extension DictationPipeline {
    /// Capture the active profile once, with no destination or context from another app.
    /// The review worker uses the same factory (including its loaded model) but has
    /// its own generation, recovery state and preparation tasks, and no history store.
    ///
    /// `profileID`, `speechModel` and `language` apply to this request only; the
    /// chosen profile and the app's speech setup never change.
    public func mediaDictation(refine: Bool, profileID: UUID? = nil, speechModel: ProfileSpeechModel? = nil,
                               language: String? = nil) -> MediaDictationRequest {
        let current = recordingSnapshot(request: RecordingRequest(profileID: profileID))
        let asr = Self.mediaSpeech(current.asr, speechModel: speechModel, language: language)
        var profile = current.profile
        profile.usesLLM = refine && profile.usesLLM && current.llm.kind != .none
        let snapshot = RecordingSnapshot(asr: asr, profile: profile, llm: current.llm,
            microphone: current.microphone, output: current.output, baseRules: current.baseRules,
            dictionary: current.dictionary, useAppContext: false, languageNotes: current.languageNotes,
            vocabularyBiasesOnDeviceSpeech: current.vocabularyBiasesOnDeviceSpeech, marksGaps: true,
            refinesLongText: true)
        let selection = MediaDictationSelection(profileID: profile.id, engineID: asr.engineID,
            model: asr.modelDisplayName, language: asr.language,
            chineseScript: asr.effectiveChineseScript, uploadsAudio: !asr.runsOnThisMac,
            refinement: profile.usesLLM ? current.llm.kind.rawValue + "/" + current.llm.model : nil)
        let worker: @MainActor @Sendable () -> DictationPipeline = { [settings, dictionary, profiles, factory, prepareRefinement] in
            let worker = DictationPipeline(settings: settings, dictionary: dictionary, profiles: profiles,
                                           history: nil, factory: factory)
            worker.prepareRefinement = prepareRefinement
            return worker
        }
        return MediaDictationRequest(selection: selection, recognize: { [factory] samples in
            try Task.checkCancellation()
            if snapshot.asr.kind == .apple, !(await factory.transcriber(for: snapshot.asr).isReady()) {
                throw TranscriberError.modelNotDownloaded
            }
            // The person's own server may be the one the dictation needs, so it is never left at work (AD-423).
            if snapshot.asr.kind == .openAICompatible { SpeechUploads.current?.neverHold() }
            return try await worker().recognizeMedia(samples, snapshot: snapshot)
        }, refine: { try await worker().refineMedia($0, snapshot: snapshot) },
           hidesUploads: snapshot.asr.kind == .openAICompatible && !snapshot.asr.runsOnThisMac,
           refinedAtOnce: Self.refinedAtOnce(snapshot))
    }

    private static func refinedAtOnce(_ snapshot: RecordingSnapshot) -> Int? {
        RefinementParts.size(for: RefineRequest(transcript: "", profile: snapshot.profile, baseRules: snapshot.baseRules,
                                                context: .empty, family: .general, dictionary: [],
                                                speechLanguages: snapshot.asr.refinementLanguages(),
                                                languageNoteOverrides: snapshot.languageNotes), by: snapshot.llm.kind)
    }

    /// Refines what History transcribed again, in as many requests as it needs. A part that fails keeps
    /// its recognized words, and the others are still refined.
    func refineReview(_ transcript: Transcript, context: AppContext, snapshot: RecordingSnapshot, token: UUID,
                      timings: inout DictationTimings) async -> RefinementStage {
        let parts = Self.refinedAtOnce(snapshot).map { RefinementParts.split(transcript.text, limit: $0) } ?? []
        guard parts.count > 1 else {
            return await refine(transcript, context: context, snapshot: snapshot, token: token, timings: &timings)
        }
        var whole = RefinementStage(refined: "")
        for part in parts {
            let words = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            let stage = await refine(Transcript(text: words, engine: transcript.engine, latencyMs: 0),
                                     context: context, snapshot: snapshot, token: token, timings: &timings)
            guard isCurrent(token) else { return stage }
            whole.refined = RefinementParts.join(whole.refined, stage.refined)
            whole.llmMs += stage.llmMs
            whole.llmEngine = whole.llmEngine ?? stage.llmEngine
            whole.promptVersion = whole.promptVersion ?? stage.promptVersion
            guard whole.llmError == nil, stage.llmError != nil else { continue }
            (whole.llmError, whole.failure, whole.llmRejected, whole.skipReason) =
                (stage.llmError, stage.failure, stage.llmRejected, stage.skipReason)
        }
        return whole
    }

    /// Speech as `process` recognizes it for a review, with the same rule for silence. A file without
    /// words is a finished transcript without text, not a failure.
    private func recognizeMedia(_ samples: [Float], snapshot: RecordingSnapshot) async throws -> MediaDictationRequest.Speech {
        guard !AudioActivity.isSilent(samples) else { return .init(raw: "", text: "") }
        let token = generation
        reviewGeneration = token
        set(.transcribing)
        // A dictation began while the service works: it needs the refinement model for itself.
        SpeechUploads.current?.whenHeld { [weak self] in
            Task { @MainActor in self?.discardRefinementPreparation(for: token) }
        }
        let transcript = await transcribe(samples, context: .empty, target: nil, token: token, snapshot: snapshot, reviewOnly: true)
        guard let transcript, !Task.isCancelled else {
            discardRefinementPreparation(for: token)
            try Task.checkCancellation()
            if SpeechUploads.current?.hasRefused == true { throw CancellationError() }
            throw MediaDictationFailure(message: lastIssue ?? TranscriberError.timedOut.localizedDescription,
                                        cause: speechFailure.flatMap { $0.token == token ? $0.error : nil })
        }
        refinementPreparation?.prefixTask?.cancel()
        let raw = transcript.isEmpty ? "" : transcript.text
        var speech = MediaDictationRequest.Speech(raw: raw, text: Self.finalText(raw, snapshot: snapshot), gaps: transcript.gaps)
        if !raw.isEmpty, Self.refinementSkipReason(for: raw, snapshot: snapshot) == nil {
            speech.refinement = .init(run: { try await self.refineMedia(raw, snapshot: snapshot) },
                                      discard: { self.discardRefinementPreparation(for: token) })
        } else {
            discardRefinementPreparation(for: token)
        }
        return speech
    }

    /// Refinement has its own time limit, which starts here and includes what is left of preparing the model.
    private func refineMedia(_ raw: String, snapshot: RecordingSnapshot) async throws -> MediaDictationRequest.Refined {
        let token = generation
        // Does nothing when recognizing the speech began it.
        startRefinementPreparation(context: .empty, snapshot: snapshot, token: token)
        defer { discardRefinementPreparation(for: token) }
        var timings = DictationTimings()
        let stage = await refine(Transcript(text: raw, engine: snapshot.asr.engineID, latencyMs: 0),
                                 context: .empty, snapshot: snapshot, token: token, timings: &timings)
        if !stage.isRefined { try Task.checkCancellation() }
        return .init(text: Self.finalText(stage.refined, snapshot: snapshot), outcome: stage.outcome)
    }

    private static func mediaSpeech(_ current: ASRConfig, speechModel: ProfileSpeechModel?, language: String?) -> ASRConfig {
        var asr = speechModel?.applying(to: current) ?? current
        if let language { asr.language = language }
        return asr
    }

    /// What `mediaRequest(for:)` would use now, without checking anything. The queue compares it with the
    /// setups it holds back (AD-431). Nil when the job's profile is gone or its model gives no times.
    public func mediaSetup(for options: TranscriptionJobOptions) -> TranscriptionSetup? {
        guard let profile = profiles.profiles.first(where: { $0.id == options.profileID }) else { return nil }
        let speech = Self.mediaSpeech(settings.speechConfig(for: profile), speechModel: options.speechModel, language: options.language)
        guard !options.timestamps else {
            return (try? MediaConfiguration(timing: speech, identifySpeakers: options.identifySpeakers)).map { TranscriptionSetup(speech: $0.asr) }
        }
        let refines = options.refine && profile.usesLLM && settings.llm.kind != .none
        return TranscriptionSetup(speech: speech, refinement: refines ? settings.llm : nil)
    }

    /// What one queued file runs with, resolved as it starts so that edits to the
    /// job's profile apply to the files that follow. The profile's output, send and
    /// review settings never apply: the worker only returns text.
    public func mediaRequest(for options: TranscriptionJobOptions) async throws -> MediaRequest {
        guard let profile = profiles.profiles.first(where: { $0.id == options.profileID }) else {
            throw TranscriptionQueueError.profileDeleted
        }
        let speech = Self.mediaSpeech(settings.speechConfig(for: profile), speechModel: options.speechModel, language: options.language)
        if let reason = (options.speechModel ?? profile.speechModel)?.unavailableReason {
            throw RecordingPrerequisiteError(reason, kind: .modelMissing)
        }
        let request: MediaRequest
        if options.timestamps {
            let configuration = try MediaConfiguration(timing: speech, identifySpeakers: options.identifySpeakers,
                                                       expectedSpeakerCount: options.expectedSpeakerCount)
            try configuration.validate()
            request = MediaRequest(configuration: configuration)
        } else {
            request = MediaRequest(configuration: MediaConfiguration(identifySpeakers: false),
                                   dictation: mediaDictation(refine: options.refine, profileID: options.profileID,
                                                             speechModel: options.speechModel, language: options.language))
        }
        // The engine that will run: timing keeps only the settings it uses.
        let asr = options.timestamps ? request.configuration.asr : speech
        let refines = request.dictation?.selection.refinement != nil
        if let mediaPreflight { try await mediaPreflight(asr, settings.llm, refines) }
        else { try RecordingPrerequisites.checkEngines(asr: asr, llm: settings.llm, refinementEnabled: refines) }
        if asr.kind == .apple, !(await factory.transcriber(for: asr).isReady()) {
            throw RecordingPrerequisiteError(TranscriberError.modelNotDownloaded.localizedDescription, kind: .modelMissing)
        }
        return request
    }
}
#endif
