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

public struct MediaDictationRequest: Sendable {
    public let selection: MediaDictationSelection
    let process: @MainActor @Sendable ([Float], @escaping @MainActor @Sendable () -> Void) async throws -> Result

    struct Result: Sendable {
        let raw: String
        let final: String
        let notice: String?
        /// Relative to the samples it was given.
        var gaps: [TranscriptGap] = []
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
        return MediaDictationRequest(selection: selection) { [settings, dictionary, profiles, factory, prepareRefinement] samples, onRefining in
            try Task.checkCancellation()
            if snapshot.asr.kind == .apple, !(await factory.transcriber(for: snapshot.asr).isReady()) {
                throw TranscriberError.modelNotDownloaded
            }
            let worker = DictationPipeline(settings: settings, dictionary: dictionary, profiles: profiles,
                                           history: nil, factory: factory)
            worker.prepareRefinement = prepareRefinement
            worker.onStateChange = { state in
                if state == .refining && !Task.isCancelled { onRefining() }
            }
            worker.reviewGeneration = worker.generation
            worker.set(.transcribing)
            await worker.process(samples: samples, seconds: Double(samples.count) / AudioRecorder.sampleRate,
                                 context: .empty, target: nil, token: worker.generation,
                                 snapshot: snapshot, reviewOnly: true)
            try Task.checkCancellation()
            if let outcome = worker.reviewOutcome {
                return .init(raw: outcome.raw, final: outcome.final, notice: worker.lastIssue, gaps: worker.reviewGaps)
            }
            // A file without words is a finished transcript without text, not a failure.
            if worker.wordlessSession == nil, let issue = worker.lastIssue { throw MediaDictationFailure(message: issue) }
            return .init(raw: "", final: "", notice: nil, gaps: worker.reviewGaps)
        }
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
