import Foundation
import os

/// Optional engine hooks for the output guards. Engines without them still get
/// the generic check (language retry with an explicit language).
public protocol LocalASRGuardSupport: Transcriber {
    /// One more decode after an empty result on audible input, with the engine's
    /// no-speech gate relaxed. The guard never calls it for silent audio.
    func transcribeAfterEmptyResult(samples: [Float], hints: TranscriptionHints) async throws -> Transcript
    /// Spoken-language probabilities (0...1, keyed by ISO 639-1 code) for the
    /// first 30 seconds, or nil when the engine cannot measure them.
    func spokenLanguageProbabilities(samples: [Float]) async throws -> [String: Double]?
}

/// Per-chunk decoding budgets that scale with audio duration (AD-082).
public enum LocalASRDecodeBudget {
    /// Fast Mandarin or English dictation stays below about 9 output tokens per
    /// second in Glyvox's mixed-language measurement; this allows ~1.8x that.
    static let qwenTokensPerSecond = 16.0
    static let qwenTokenFloor = 48
    static let qwenTokenCeiling = 1024

    /// Qwen3-ASR's decoder cap for a chunk of `sampleCount` 16 kHz samples. A
    /// decoder loop stops here instead of running to 1,024 tokens, which took
    /// 24 s and an 18.5 GB peak footprint on a 3 s clip.
    public static func qwenMaxTokens(sampleCount: Int, sampleRate: Int = 16_000) -> Int {
        let seconds = Double(sampleCount) / Double(max(1, sampleRate))
        let budget = Int((seconds * qwenTokensPerSecond).rounded(.up)) + qwenTokenFloor
        return min(qwenTokenCeiling, max(qwenTokenFloor, budget))
    }
}

/// Whether a decoder ended by itself or ran into its output cap (AD-263). Read from what each
/// pinned runtime reports; check these against its source when a pin moves.
extension LocalASRDecodeBudget {
    /// About the most tokens a speech tokenizer needs for `text`, without loading one, so that
    /// ordinary speech needs no other check. On the evaluation texts Qwen's tokenizer used at
    /// most 0.73 of this and Cohere's at most 1.24 (Cantonese, Chinese 1.14).
    static func generousTokenCount(_ text: String) -> Int {
        var tenths = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: tenths += 6 // Latin letters share tokens
            case ..<0x900, 0x1E00...0x1EFF: tenths += 10
            case 0xFFFD: tenths += 30 // each byte of a broken character can be a token
            default: tenths += 15
            }
        }
        return tenths / 10
    }

    /// speech-swift returns only text, so its tokens are counted again, and only for text that
    /// could have filled the cap: counting loads the tokenizer. The count misses the language
    /// prefix and can differ where the model spelled a word in other pieces, hence the margin;
    /// measured speech used at most 66% of the cap. A loop needs less proof: nobody repeats a
    /// phrase at half the cap's rate, eight tokens a second.
    static func qwenEnd(_ text: String, maxTokens: Int, tokenCount: () -> Int?) -> LocalASRDecode.End {
        let near = Int(Double(maxTokens) * 0.9)
        guard generousTokenCount(text) >= near else { return .complete }
        let count = tokenCount()
        if let count, count >= near { return .truncated }
        return (count ?? maxTokens) >= maxTokens / 2 && endsInLoop(text) ? .truncated : .complete
    }

    /// speech-swift's default `CohereTranscribeDecodingOptions.maxTokens`.
    static let cohereTokens = 512
    /// The slightly smaller cap that shows whether the first one was reached.
    static let cohereConfirmationTokens = 504

    /// `shorter` decodes the same audio with `cohereConfirmationTokens`. Greedy decoding gives
    /// the same text unless the cap cut it. Asked only for text long enough to have reached it,
    /// which leaves room for Cohere's tokenizer needing more than the estimate.
    static func cohereEnd(_ text: String, shorter: () -> String) -> LocalASRDecode.End {
        guard generousTokenCount(text) >= cohereConfirmationTokens * 4 / 5 else { return .complete }
        return endsInLoop(text) || shorter() != text ? .truncated : .complete
    }

    /// sherpa-onnx's FireRedASR search stops after eight tokens per second of audio.
    static func fireRedEnd(tokenCount: Int, sampleCount: Int) -> LocalASRDecode.End {
        let seconds = Double(sampleCount) / 16_000
        let cap = Int(seconds * 8)
        // The runtime counts feature frames, which can round one token down. A short part
        // cannot be halved, so there a guess would fail a good dictation.
        let near = seconds >= LocalASRRecovery.splitSeconds ? cap - 1 : cap
        return tokenCount > 0 && tokenCount >= near ? .truncated : .complete
    }

    /// FluidAudio's `TdtConfig.maxTokensPerChunk`.
    static let parakeetTokens = 150

    static func parakeetEnd(tokenCount: Int) -> LocalASRDecode.End { tokenCount >= parakeetTokens ? .truncated : .complete }

    /// The text's last words repeat like a decoder loop. True speech can too, so this only
    /// supports a decision the length of the text already allows.
    private static func endsInLoop(_ text: String) -> Bool {
        let units = TranscriptRepetition.units(text)
        guard let loop = TranscriptRepetition.loop(in: units) else { return false }
        return units.count - loop.remove.upperBound < loop.period
    }
}

/// Checks local speech output before refinement (AD-082, AD-098):
///  1. an empty result on audible audio gets one relaxed retry (engines that support it);
///  2. under Auto, a result in a script none of the user's languages use, or a
///     Latin-only result the engine's own language probe attributes to one of the
///     user's languages written in another script (a probable translation, Whisper),
///     is decoded once more with the best explicit language the same model supports.
/// Decoders that stop early or invent repeats are handled inside the engines
/// (`LocalASRRecovery`), which still have the audio: the text alone cannot show whether a
/// person said something eight times.
/// Retries reuse the same engine and lease; models are never switched. Retry
/// failures keep the first result. Every action is recorded on the transcript.
public enum LocalASROutputGuard {
    public struct Policy: Sendable {
        /// The user's languages in preference order (canonical codes).
        public var expectedLanguages: [String]
        /// Minimum spoken probability of an expected non-Latin language before a
        /// Latin-only Auto result is decoded again in that language. Measured with
        /// Whisper Large v3 Turbo: pure English speech scored at most 0.0002 for
        /// Mandarin; English translations of code-switched Mandarin scored 0.14-0.85.
        /// `translationProbabilities` overrides it per language.
        public var translationProbability: Double
        /// Per-language thresholds where English speech scores higher for that
        /// language than for Mandarin (`LocalASROutputGuard.measuredTranslationProbabilities`).
        public var translationProbabilities: [String: Double]
        /// Retries run only when the first decode took at most this long.
        public var retryBudget: @Sendable (_ audioSeconds: Double) -> Double

        public init(expectedLanguages: [String], translationProbability: Double = 0.1,
                    translationProbabilities: [String: Double] = LocalASROutputGuard.measuredTranslationProbabilities,
                    retryBudget: @escaping @Sendable (Double) -> Double = { max(8, $0 * 1.5) }) {
            self.expectedLanguages = expectedLanguages
            self.translationProbability = translationProbability
            self.translationProbabilities = translationProbabilities
            self.retryBudget = retryBudget
        }

        /// The spoken probability `language` needs before a Latin-only result is
        /// treated as its translation.
        public func translationThreshold(for language: String) -> Double {
            translationProbabilities[language] ?? translationProbability
        }

        /// The system's preferred languages plus English, which dictation mixes in everywhere.
        public static var current: Policy {
            Policy(expectedLanguages: LocalASROutputGuard.expectedLanguages(preferred: SystemLanguages.preferred))
        }
    }

    static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "asr-guard")

    /// Canonical, ordered, de-duplicated languages; zh-HK expands to Cantonese and Mandarin.
    public static func expectedLanguages(preferred: [String]) -> [String] {
        var result: [String] = []
        func add(_ code: String) { if !result.contains(code) { result.append(code) } }
        for identifier in preferred {
            guard let code = try? SpeechLanguagePolicy.canonicalLanguage(identifier) else { continue }
            if code == "zh-hk" { add("yue"); add("zh") } else { add(code) }
        }
        add("en")
        return result
    }

    public static func transcribe(engine: any Transcriber, samples: [Float], hints: TranscriptionHints,
                                  config: ASRConfig, policy: Policy = .current) async throws -> Transcript {
        let first = try await engine.transcribe(samples: samples, hints: hints)
        guard config.kind.isLocal else { return first }
        let started = ProcessInfo.processInfo.systemUptime
        let firstSeconds = Double(first.latencyMs) / 1000
        let audioSeconds = Double(samples.count) / 16_000
        // A retry costs about one more decode; skip it when the first was already slow.
        let mayRetry = firstSeconds <= policy.retryBudget(audioSeconds)
        let support = engine as? LocalASRGuardSupport
        let expected = Set(policy.expectedLanguages)
        var result = first

        // 1. Empty output on audible input.
        if result.isEmpty, mayRetry, let support, AudioActivity.isAudible(samples) {
            if let retry = try await attempt({ try await support.transcribeAfterEmptyResult(samples: samples, hints: hints) }),
               !retry.isEmpty, !KnownHallucination.matches(retry.text) {
                result = retry.adding(first.adjustments + [.emptyRetried])
            }
            note(.emptyRetried, engine: engine.id, applied: result.adjustments.contains(.emptyRetried), audioSeconds: audioSeconds)
        }

        // 2. Language sanity under Auto.
        let resolved = try SpeechLanguagePolicy.resolve(config)
        if resolved.language == nil, hints.language == nil, resolved.isAutomatic, !result.isEmpty, mayRetry {
            let profile = ScriptProfile(result.text)
            // One encoder pass, measured at most once and only when a check needs it.
            var probed = false
            var measured: [String: Double]?
            func probe() async throws -> [String: Double]? {
                guard let support else { return nil }
                if !probed {
                    probed = true
                    measured = try await attempt({ try await support.spokenLanguageProbabilities(samples: samples) }) ?? nil
                }
                return measured
            }
            if profile.isImplausible(expected: expected) {
                let supported = policy.expectedLanguages.filter { explicitLanguage(for: config, candidates: [$0]) != nil }
                let ranked = supported.count > 1 ? try await probe() : nil
                if let code = bestLanguage(supported, probabilities: ranked, policy: policy),
                   let language = explicitLanguage(for: config, candidates: [code]) {
                    if let ranked { _ = logProbe(engine: engine.id, language: code, probability: ranked[code] ?? 0) }
                    var retryHints = hints
                    retryHints.language = language
                    if let retry = try await attempt({ try await engine.transcribe(samples: samples, hints: retryHints) }),
                       !retry.isEmpty,
                       ScriptProfile(retry.text).plausibility(expected: expected) > profile.plausibility(expected: expected) {
                        result = retry.adding(result.adjustments + [.languageRetried])
                    }
                    note(.languageRetried, engine: engine.id, applied: result.adjustments.contains(.languageRetried), audioSeconds: audioSeconds)
                }
            } else if profile.isLatinOnly, support != nil {
                let candidates = policy.expectedLanguages.filter { code in
                    nonLatinScript(of: code) != nil && explicitLanguage(for: config, candidates: [code]) != nil
                }
                if !candidates.isEmpty,
                   let probabilities = try await probe(),
                   let language = mostProbable(candidates, probabilities),
                   logProbe(engine: engine.id, language: language, probability: probabilities[language] ?? 0),
                   (probabilities[language] ?? 0) >= policy.translationThreshold(for: language),
                   let script = nonLatinScript(of: language),
                   let explicit = explicitLanguage(for: config, candidates: [language]) {
                    var retryHints = hints
                    retryHints.language = explicit
                    if let retry = try await attempt({ try await engine.transcribe(samples: samples, hints: retryHints) }),
                       ScriptProfile(retry.text).fraction(script) >= 0.2 {
                        result = retry.adding(result.adjustments + [.languageRetried])
                    }
                    note(.languageRetried, engine: engine.id, applied: result.adjustments.contains(.languageRetried), audioSeconds: audioSeconds)
                }
            }
        }

        if result.adjustments != first.adjustments {
            let guardMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            result.latencyMs = first.latencyMs + guardMs
        }
        return result
    }

    /// Whether `transcribe` would decode `result` again, for an engine without `LocalASRGuardSupport`.
    /// Live text asks this once about the joined text and leaves the second decode to the
    /// transcription of the whole recording (AD-421).
    static func decodesAgain(_ result: Transcript, hints: TranscriptionHints, config: ASRConfig, policy: Policy = .current) -> Bool {
        guard config.kind.isLocal, !result.isEmpty, hints.language == nil,
              let resolved = try? SpeechLanguagePolicy.resolve(config), resolved.language == nil, resolved.isAutomatic else { return false }
        return ScriptProfile(result.text).isImplausible(expected: Set(policy.expectedLanguages))
            && explicitLanguage(for: config, candidates: policy.expectedLanguages) != nil
    }

    /// Best explicit language the model accepts, preferring the user's non-English
    /// languages: a forced English decode would drop Chinese from mixed speech.
    static func explicitLanguage(for config: ASRConfig, candidates: [String]) -> String? {
        let ordered = candidates.filter { $0 != "en" } + candidates.filter { $0 == "en" }
        for code in ordered {
            var explicit = config
            explicit.language = code
            guard let resolved = try? SpeechLanguagePolicy.resolve(explicit), let language = resolved.language,
                  [.forced, .hint].contains(resolved.capabilities.manualControl) else { continue }
            return language
        }
        return nil
    }

    /// The user's language to decode an implausible result again in. Without a
    /// language probe: the first non-English language, then English (Qwen3-ASR's
    /// Ukrainian output for Mandarin speech came back right with zh). With one:
    /// the most probable non-English language that reaches its translation
    /// threshold, since mixed speech scores partly English, otherwise the most
    /// probable language. A Russian user's English speech written in Arabic
    /// script is then decoded as English, not translated into Russian.
    static func bestLanguage(_ supported: [String], probabilities: [String: Double]?, policy: Policy) -> String? {
        let preferenceOrder = supported.filter { $0 != "en" } + supported.filter { $0 == "en" }
        guard let probabilities else { return preferenceOrder.first }
        let others = supported.filter { $0 != "en" && (probabilities[$0] ?? 0) >= policy.translationThreshold(for: $0) }
        return mostProbable(others, probabilities) ?? mostProbable(supported, probabilities) ?? preferenceOrder.first
    }

    /// The candidate with the highest probability; ties keep preference order.
    static func mostProbable(_ candidates: [String], _ probabilities: [String: Double]) -> String? {
        var best: (code: String, probability: Double)?
        for code in candidates {
            let probability = probabilities[code] ?? 0
            if best == nil || probability > best!.probability { best = (code, probability) }
        }
        return best?.code
    }

    /// The script a Latin-only result would lack if it were this language's
    /// translation: Han, kana, Hangul, Cyrillic, Arabic, Devanagari and every
    /// other script `WritingScript` knows. nil for Latin-script languages and
    /// for Serbian, written in Latin as often as in Cyrillic.
    static func nonLatinScript(of language: String) -> WritingScript? {
        switch language {
        case "zh", "yue", "zh-hk": return .han
        case "ja": return .kana
        case "ko": return .hangul
        case "sr": return nil
        default:
            let scripts = WritingScript.nativeScripts(of: language)
            return scripts.count == 1 ? scripts.first : nil
        }
    }

    /// Per-language translation thresholds (`Policy.translationProbabilities`),
    /// for a language whose English speech scores near the default. None yet:
    /// with Whisper Large v3 Turbo (eval/mixed-asr, AD-098) 40 English sentences,
    /// half in Indian English voices, scored at most 0.0011 for Russian, 0.0001
    /// for Arabic and 0.00002 for Hindi, as against 0.0002 for Mandarin.
    public static let measuredTranslationProbabilities: [String: Double] = [:]

    /// Retries are best effort: cancellation propagates, other failures keep the first result.
    private static func attempt<Value>(_ body: () async throws -> Value) async throws -> Value? {
        try Task.checkCancellation()
        do { return try await body() } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            log.notice("retry failed: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }

    /// Logs the measured spoken-language probability (no text). Always true.
    private static func logProbe(engine: String, language: String, probability: Double) -> Bool {
        log.notice("engine=\(engine, privacy: .public) probe=\(language, privacy: .public) probability=\(probability)")
        return true
    }

    private static func note(_ action: TranscriptAdjustment, engine: String, applied: Bool, audioSeconds: Double) {
        log.notice("engine=\(engine, privacy: .public) action=\(action.rawValue, privacy: .public) applied=\(applied) audioSeconds=\(audioSeconds)")
    }
}

private extension Transcript {
    func adding(_ earlier: [TranscriptAdjustment]) -> Transcript {
        var copy = self
        var merged = earlier
        for adjustment in adjustments where !merged.contains(adjustment) { merged.append(adjustment) }
        copy.adjustments = merged
        return copy
    }
}
