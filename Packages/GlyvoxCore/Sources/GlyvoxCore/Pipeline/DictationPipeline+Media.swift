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
        var notice: String?
    }
    struct Result: Sendable {
        let raw: String
        let final: String
        let notice: String?
        let gaps: [TranscriptGap]
    }

    /// Both steps, for a result that nobody saves in between.
    @MainActor func process(_ samples: [Float]) async throws -> Result {
        let speech = try await recognize(samples)
        let refined = try await speech.refinement?.run()
        return Result(raw: speech.raw, final: refined?.text ?? speech.text, notice: refined?.notice, gaps: speech.gaps)
    }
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
            vocabularyBiasesOnDeviceSpeech: current.vocabularyBiasesOnDeviceSpeech, marksGaps: true)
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
            guard snapshot.asr.kind == .openAICompatible else {
                return try await worker().recognizeMedia(samples, snapshot: snapshot)
            }
            // The person's own server may be the one the dictation needs, so it is never left at work (AD-423).
            return try await SpeechUploads.$current.withValue(nil) { try await worker().recognizeMedia(samples, snapshot: snapshot) }
        }, refine: { try await worker().refineMedia($0, snapshot: snapshot) })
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
            throw MediaDictationFailure(message: lastIssue ?? TranscriberError.timedOut.localizedDescription)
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
        return .init(text: Self.finalText(stage.refined, snapshot: snapshot), notice: stage.llmError.map(Self.rawTextNotice))
    }

    private static func mediaSpeech(_ current: ASRConfig, speechModel: ProfileSpeechModel?, language: String?) -> ASRConfig {
        var asr = speechModel?.applying(to: current) ?? current
        if let language { asr.language = language }
        return asr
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

private struct MediaDictationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
#endif
