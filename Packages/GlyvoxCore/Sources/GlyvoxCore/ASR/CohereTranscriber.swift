import CohereTranscribeASR
import Foundation

/// Cohere Transcribe 2B via speech-swift (MLX). Best open English model on
/// the Open ASR Leaderboard; 14 languages including Chinese, Japanese, Korean.
public actor CohereTranscriber: Transcriber {
    public nonisolated let id: String
    private let modelId: String
    private var model: CohereTranscribeModel?
    private var loading: Task<CohereTranscribeModel, Error>?

    public init(modelId: String) {
        self.modelId = modelId
        self.id = "cohere-transcribe:\(modelId)"
    }

    public func isReady() async -> Bool { model != nil }

    public func prepare() async throws {
        _ = try await loadedModel()
    }

    public func unload() async {
        loading?.cancel()
        loading = nil
        model = nil
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let language = try Self.explicitLanguage(SpeechLanguagePolicy.resolve(ASRConfig(
            kind: .cohere, cohereModel: modelId, language: hints.language ?? ""
        )).language, model: modelId)
        let model = try await loadedModel()
        let started = Date()
        let recovery = LocalASRRecovery(marksGaps: hints.marksGaps, hearsBlanksAgain: hints.hearsBlanksAgain)
        let text = try AudioChunker.transcribe(samples, maxSeconds: 25) { window in
            try recovery.decode(window, using: { part in
                func decode(_ maxTokens: Int) -> String {
                    model.transcribe(audio: part, sampleRate: 16_000,
                                     options: CohereTranscribeDecodingOptions(maxTokens: maxTokens, language: language))
                }
                let text = decode(LocalASRDecodeBudget.cohereTokens)
                return LocalASRDecode(text: text, end: LocalASRDecodeBudget.cohereEnd(text) {
                    decode(LocalASRDecodeBudget.cohereConfirmationTokens)
                })
            })
        }
        recovery.log(engine: id, sampleCount: samples.count)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        var transcript = Transcript(text: text, language: language, engine: id, latencyMs: ms)
        recovery.report(in: &transcript)
        return transcript
    }

    /// The runtime takes a missing or unknown language for English, so never leave it to that.
    static func explicitLanguage(_ language: String?, model: String) throws -> String {
        guard let language, !language.isEmpty else { throw SpeechLanguageError.automaticUnavailable(model: model) }
        return language
    }

    private func loadedModel() async throws -> CohereTranscribeModel {
        if let model { return model }
        if loading == nil {
            let modelId = self.modelId
            guard LocalModels.isInstalled(ASRConfig(kind: .cohere, cohereModel: modelId)) else { throw TranscriberError.modelNotDownloaded }
            loading = Task { try await CohereTranscribeModel.fromPretrained(modelId, cacheDir: LocalModels.cohereFolder(for: modelId), offlineMode: true) }
        }
        do {
            let loaded = try await loading!.value
            model = loaded
            loading = nil
            return loaded
        } catch {
            loading = nil
            throw error
        }
    }
}
