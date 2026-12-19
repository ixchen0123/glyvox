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
    }
}

#if os(macOS)
extension DictationPipeline {
    /// Capture the active profile once, with no destination or context from another app.
    /// The review worker uses the same factory (including its loaded model) but has
    /// its own generation, recovery state and preparation tasks, and no history store.
    public func mediaDictation(refine: Bool) -> MediaDictationRequest {
        let current = recordingSnapshot()
        var profile = current.profile
        profile.usesLLM = refine && profile.usesLLM && current.llm.kind != .none
        let snapshot = RecordingSnapshot(asr: current.asr, profile: profile, llm: current.llm,
            microphone: current.microphone, output: current.output, baseRules: current.baseRules,
            dictionary: current.dictionary, useAppContext: false, languageNotes: current.languageNotes,
            vocabularyBiasesOnDeviceSpeech: current.vocabularyBiasesOnDeviceSpeech)
        let selection = MediaDictationSelection(profileID: profile.id, engineID: current.asr.engineID,
            model: current.asr.modelDisplayName, language: current.asr.language,
            chineseScript: current.asr.effectiveChineseScript, uploadsAudio: !current.asr.runsOnThisMac,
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
                return .init(raw: outcome.raw, final: outcome.final, notice: worker.lastIssue)
            }
            if let issue = worker.lastIssue { throw MediaDictationFailure(message: issue) }
            // Quiet audio and empty recognizer results follow dictation's silence policy.
            return .init(raw: "", final: "", notice: nil)
        }
    }
}

private struct MediaDictationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
#endif
