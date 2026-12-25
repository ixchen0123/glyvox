import Foundation
import WhisperKit

/// Local Core ML Whisper via WhisperKit, loaded from the folders the Models
/// page downloads into. Never touches the Hugging Face Hub itself.
public actor WhisperKitTranscriber: Transcriber {
    public nonisolated let id: String
    private let variant: String
    private var pipe: WhisperKit?
    /// WhisperKit is not Sendable, so the shared load publishes into this actor
    /// instead of returning the instance across isolation domains.
    private var loading: Task<Void, Error>?

    /// - Parameter variant: WhisperKit variant name, e.g. `large-v3-v20240930_turbo`.
    public init(variant: String) {
        self.variant = variant
        self.id = "whisperkit:\(variant)"
    }

    public func isReady() async -> Bool { pipe != nil }

    public func prepare() async throws {
        _ = try await loadedPipe()
    }

    public func unload() async {
        loading?.cancel()
        loading = nil
        if let pipe { await pipe.unloadModels() }
        pipe = nil
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let language = try SpeechLanguagePolicy.resolve(ASRConfig(
            kind: .whisperKit, whisperModel: variant, language: hints.language ?? ""
        )).language
        var resolvedHints = hints
        resolvedHints.language = language
        let pipe = try await loadedPipe()
        let started = Date()

        var options = DecodingOptions()
        options.task = .transcribe
        options.language = language
        options.detectLanguage = language == nil
        options.temperature = 0
        options.usePrefillPrompt = true
        options.skipSpecialTokens = true
        // Preserve timestamp seeking inside each bounded window.
        options.withoutTimestamps = false
        // The SDK's one-second clipping default skips sub-second speech entirely.
        options.windowClipTime = 0
        // Decode our bounded windows directly. WhisperKit's long-clip seeking
        // can lose later speech, and its VAD fan-out drops failed chunks.
        options.chunkingStrategy = nil
        if let prompt = resolvedHints.promptText, let tokenizer = pipe.tokenizer {
            // Whisper accepts roughly 224 prompt tokens; keep the tail.
            let tokens = tokenizer.encode(text: " " + prompt).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            options.promptTokens = Array(tokens.suffix(200))
        }

        var cues: [Transcript.Cue] = []
        // One window can hold several segments; they wait here until its decode is accepted.
        var segments: [TranscriptionSegment] = []
        // A recording of one window that comes back blank is left to `LocalASROutputGuard`: it hears
        // the whole window without the no-speech gate, where halves could return only a part.
        let recovery = LocalASRRecovery(marksGaps: hints.marksGaps, hearsBlanksAgain: hints.hearsBlanksAgain && samples.count > 25 * 16_000)
        let text = try await AudioChunker.transcribeAsync(samples, maxSeconds: 25) { window in
            try await recovery.decodeAsync(window, using: { part in
                let results = try await pipe.transcribe(audioArray: part, decodeOptions: options)
                segments = results.flatMap(\.segments)
                return LocalASRDecode(text: TranscriptJoin.join(results.map(\.text)), language: results.first?.language,
                                      end: Self.end(of: segments, options: options, pipe: pipe))
            }, onPart: { part in
                for segment in segments {
                    cues += Self.cues(of: segment, tokenizer: pipe.tokenizer, offset: part.chunk.startSeconds)
                }
            })
        }
        recovery.log(engine: id, sampleCount: samples.count)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        var transcript = Transcript(text: text, language: recovery.language, engine: id, latencyMs: ms)
        recovery.report(in: &transcript)
        transcript.cues = WordConfidence.marked(cues, engine: id)
        return transcript
    }

    /// Whether every decode behind `segments` read its audio to the end (AD-263).
    static func end(of segments: [TranscriptionSegment], options: DecodingOptions, pipe: WhisperKit) -> LocalASRDecode.End {
        guard let tokenizer = pipe.tokenizer else { return .complete }
        return LocalASRDecodeBudget.whisperEnd(segments, promptTokens: options.promptTokens?.count ?? 0,
                                               timeTokenBegin: tokenizer.specialTokens.timeTokenBegin)
    }

    /// One cue per word, at the lowest probability among its tokens, from the
    /// probabilities the decode already returns (AD-190). Word timestamps stay
    /// off: aligning them changes WhisperKit's seeking, and with it the text
    /// (eval/asr-confidence), so every word carries its segment's time.
    /// A segment that is a known subtitle phrase stays one cue with its exact
    /// time: review checks the last cue for a caption decoded from padding.
    static func cues(of segment: TranscriptionSegment, tokenizer: (any WhisperTokenizer)?, offset: Double) -> [Transcript.Cue] {
        let start = offset + Double(segment.start), end = offset + Double(segment.end)
        var probability: [Int: Double] = [:]
        for (index, token) in segment.tokens.enumerated() where index < segment.tokenLogProbs.count {
            if let logProb = segment.tokenLogProbs[index][token] {
                probability[index] = exp(Double(logProb))
            }
        }
        if KnownHallucination.matches(segment.text) {
            let special = tokenizer?.specialTokens.specialTokenBegin ?? .max
            let lowest = segment.tokens.indices.filter { segment.tokens[$0] < special }.compactMap { probability[$0] }.min()
            return [.init(text: segment.text, start: start, end: end,
                          confidence: lowest ?? exp(Double(segment.avgLogprob)))]
        }
        guard let tokenizer, segment.tokens.count == segment.tokenLogProbs.count else {
            return [.init(text: segment.text, start: start, end: end, isApproximate: true,
                          confidence: exp(Double(segment.avgLogprob)))]
        }
        let textTokens = segment.tokens.enumerated().filter { $0.element < tokenizer.specialTokens.specialTokenBegin }
        let (words, wordTokens) = tokenizer.splitToWordTokens(tokenIds: textTokens.map(\.element))
        var next = 0
        var pieces: [WordConfidence.Token] = []
        for (word, ids) in zip(words, wordTokens) {
            let indices = textTokens[next..<min(textTokens.count, next + ids.count)].map(\.offset)
            next += ids.count
            let lowest = indices.compactMap { probability[$0] }.min()
            pieces.append(.init(text: word, start: start, end: end, probability: lowest))
        }
        return WordConfidence.words(pieces).map {
            var cue = $0
            cue.isApproximate = true
            return cue
        }
    }

    /// File jobs call this on bounded windows and checkpoint only complete windows.
    public func transcribeWords(samples: [Float], language: String?, offset: Double) async throws -> MediaWindow {
        let pipe = try await loadedPipe()
        var options = DecodingOptions()
        options.task = .transcribe
        options.language = language
        options.detectLanguage = language == nil
        options.temperature = 0
        options.skipSpecialTokens = true
        options.withoutTimestamps = false
        options.wordTimestamps = true
        options.windowClipTime = 0
        options.chunkingStrategy = nil
        var words: [TranscriptWord] = []
        var segments: [TranscriptionSegment] = []
        // The words below keep their own times, so a cut in the text could not reach them.
        let recovery = LocalASRRecovery(marksGaps: true, repeats: .keep)
        _ = try await recovery.decodeAsync(samples, using: { part in
            let results = try await pipe.transcribe(audioArray: part, decodeOptions: options)
            segments = results.flatMap(\.segments)
            return LocalASRDecode(text: TranscriptJoin.join(results.map(\.text)), end: Self.end(of: segments, options: options, pipe: pipe))
        }, onPart: { part in
            let offset = offset + part.chunk.startSeconds
            words += segments.flatMap { segment -> [TranscriptWord] in
                if let words = segment.words, !words.isEmpty {
                    return words.map { TranscriptWord(start: offset + Double($0.start), end: offset + Double($0.end), text: $0.word) }
                }
                return [TranscriptWord(start: offset + Double(segment.start), end: offset + Double(segment.end), text: segment.text)]
            }
        })
        recovery.log(engine: id, sampleCount: samples.count)
        return MediaWindow(words: words, gaps: recovery.gaps.map { $0.shifted(by: offset) })
    }

    /// Internal for the AD-082 output-guard hooks in WhisperKitTranscriber+Guards.swift.
    func loadedPipe(forMedia: Bool = false) async throws -> WhisperKit {
        if let pipe { return pipe }
        let task: Task<Void, Error>
        if let loading { task = loading }
        else {
            guard LocalModels.isInstalled(ASRConfig(kind: .whisperKit, whisperModel: variant)) else { throw TranscriberError.modelNotDownloaded }
            // Unstructured: a waiter that stops waiting does not cancel the shared load.
            task = Task { try await self.load(forMedia: forMedia) }
            loading = task
        }
        do {
            try await task.value
        } catch {
            if loading == task { loading = nil }
            throw error
        }
        if loading == task { loading = nil }
        // unload() ran while this load finished: never publish late readiness.
        guard let pipe else { throw CancellationError() }
        return pipe
    }

    func prepareForMedia() async throws {
        _ = try await loadedPipe(forMedia: true)
    }

    private func load(forMedia: Bool) async throws {
        var compute = ModelComputeOptions()
        #if os(macOS)
        // Cold compilation of Turbo's large audio encoder on the Neural Engine
        // can take over a minute before the first media window. Keep the decoder
        // and any already-loaded pipeline on their existing compute units.
        if forMedia && variant == WhisperModelVariant.turbo.rawValue {
            compute.audioEncoderCompute = .cpuAndGPU
        }
        #endif
        let config = WhisperKitConfig(
            model: variant,
            modelFolder: LocalModels.whisperFolder(for: variant).path,
            tokenizerFolder: LocalModels.whisperTokenizerFolder,
            computeOptions: compute,
            verbose: false,
            logLevel: .error,
            prewarm: true,
            load: true,
            download: false
        )
        let loaded = try await WhisperKit(config)
        guard !Task.isCancelled else {
            await loaded.unloadModels()
            throw CancellationError()
        }
        pipe = loaded
    }
}
