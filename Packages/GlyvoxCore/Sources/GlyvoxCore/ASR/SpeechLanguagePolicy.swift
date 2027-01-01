import Foundation

/// What an explicit language selection does at this model's transcription boundary.
public enum SpeechLanguageManualControl: Sendable, Equatable {
    case forced
    case hint
    /// The model jointly recognizes its supported languages; no language parameter is sent.
    case notApplied
    case locale
    case unknown
}

public struct SpeechLanguageCapabilities: Sendable, Equatable {
    public let modelName: String
    /// A complete known set of selectable language codes. nil means unverified, not unsupported.
    public let supportedLanguages: [String]?
    /// nil means the exact model/runtime contract has not been verified.
    public let supportsAutomatic: Bool?
    public let manualControl: SpeechLanguageManualControl
    public let summary: String
}

public struct ResolvedSpeechLanguage: Sendable, Equatable {
    /// The parameter to send to the adapter. nil also covers joint recognition, not just Auto.
    public let language: String?
    /// Canonical user intent, retained even when joint recognition does not take a parameter.
    public let requestedLanguage: String?
    public let capabilities: SpeechLanguageCapabilities
    public var isAutomatic: Bool { requestedLanguage == nil && capabilities.manualControl != .locale }
}

public enum SpeechLanguageError: Error, LocalizedError, Sendable, Equatable {
    case invalidCode(String)
    case ambiguousChineseLocale
    case automaticUnavailable(model: String)
    case unsupportedLanguage(language: String, model: String)

    public var errorDescription: String? {
        switch self {
        case .invalidCode(let code):
            return String(localized: "\"\(code)\" is not a valid speech language code. Choose a language on Models.", bundle: .module)
        case .ambiguousChineseLocale:
            return String(localized: "Choose Mandarin Chinese or Cantonese explicitly on Models instead of zh-HK.", bundle: .module)
        case .automaticUnavailable(let model):
            return String(localized: "\(model) needs an explicit speech language. Choose a supported language on Models or select a model that detects the language automatically.", bundle: .module)
        case .unsupportedLanguage(let language, let model):
            return String(localized: "\(model) does not support \(SpeechLanguagePolicy.languageName(language)). Choose a supported language on Models or another speech model.", bundle: .module)
        }
    }
}

/// Shared by model selection, recording preflight, retries and engine adapters.
/// Capability evidence was checked on 2026-10-05. Only exact model IDs inherit
/// model-specific claims; a future checkpoint or a custom endpoint stays unknown.
public enum SpeechLanguagePolicy {
    // Provider file-transcription contracts verified on 2026-10-07.
    static let assemblyLanguages = [
        "en", "es", "fr", "de", "it", "pt", "ar", "da", "nl", "fi", "he", "hi",
        "ja", "zh", "no", "sv", "tr", "vi"
    ]
    // https://www.assemblyai.com/docs/pre-recorded-audio/supported-languages, checked 2026-12-25
    static let assemblySTT37Languages = [
        "af", "ar", "ca", "da", "de", "en", "es", "et", "fa", "fi", "fr", "gl", "he", "hi", "it", "ja",
        "ko", "mr", "nl", "nn", "no", "pt", "ro", "ru", "sv", "tr", "ur", "vi", "xh", "yue", "zh", "zu"
    ]
    // https://docs.soniox.com/stt/concepts/supported-languages, checked 2027-01-02. Soniox refuses a
    // request whose hint is another code, and has no Cantonese.
    static let sonioxLanguages = [
        "af", "ar", "az", "be", "bg", "bn", "bs", "ca", "cs", "cy", "da", "de", "el", "en", "es", "et",
        "eu", "fa", "fi", "fr", "gl", "gu", "he", "hi", "hr", "hu", "id", "is", "it", "ja", "kk", "kn",
        "ko", "lt", "lv", "mk", "ml", "mr", "ms", "nl", "no", "pa", "pl", "pt", "ro", "ru", "sk", "sl",
        "sq", "sr", "su", "sv", "sw", "ta", "te", "th", "tl", "tr", "uk", "ur", "uz", "vi", "zh"
    ]
    private static let cartesiaLanguages = [
        "en", "zh", "de", "es", "ru", "ko", "fr", "ja", "pt", "tr", "pl", "ca",
        "nl", "ar", "sv", "it", "id", "hi", "fi", "vi", "he", "uk", "el", "ms",
        "cs", "ro", "da", "hu", "ta", "no", "th", "ur", "hr", "bg", "lt", "la",
        "mi", "ml", "cy", "sk", "te", "fa", "lv", "bn", "sr", "az", "sl", "kn",
        "et", "mk", "br", "eu", "is", "hy", "ne", "mn", "bs", "kk", "sq", "sw",
        "gl", "mr", "pa", "si", "km", "sn", "yo", "so", "af", "oc", "ka", "be",
        "tg", "sd", "gu", "am", "yi", "lo", "uz", "fo", "ht", "ps", "tk", "nn",
        "mt", "sa", "lb", "my", "bo", "tl", "mg", "as", "tt", "haw", "ln", "ha",
        "ba", "jw", "su", "yue"
    ]
    private static let speechmaticsLanguages = [
        "ar", "ba", "be", "bg", "bn", "ca", "cs", "cy", "da", "de", "el", "en",
        "eo", "es", "et", "eu", "fa", "fi", "fr", "ga", "gl", "he", "hi", "hr",
        "hu", "ia", "id", "it", "ja", "ko", "lt", "lv", "mn", "mr", "ms", "mt",
        "nl", "no", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "sw", "ta", "th",
        "tl", "tr", "ug", "uk", "ur", "vi", "yue", "zh"
    ]

    public static func capabilities(for config: ASRConfig) -> SpeechLanguageCapabilities {
        // The exact model a request names. One that is not listed, or not chosen yet, is unknown.
        let cloudModel = config.speechModelID
        switch config.kind {
        case .fluidAudio:
            return CoreMLSpeechModelCatalog.model(config.model)?.languageCapabilities ?? unknown(config.model)
        case .haasJa:
            return capability("Haas-ja", ["ja"], true, .notApplied,
                              String(localized: "Recognizes \(languageName("ja")) only.", bundle: .module))
        case .orukeet:
            return capability("Orukeet", parakeetLanguages, true, .notApplied,
                              String(localized: "Automatically recognizes 25 European languages.", bundle: .module))
        case .transcribeCpp:
            return GGUFModelCatalog.model(config.model)?.languageCapabilities ?? unknown(config.model)
        case .qwen3:
            guard ["aufklarer/Qwen3-ASR-1.7B-MLX-5bit", "aufklarer/Qwen3-ASR-0.6B-MLX-4bit"].contains(config.qwen3Model) else {
                return unknown(config.qwen3Model)
            }
            return capability("Qwen3-ASR", qwenLanguages, true, .forced,
                              String(localized: "\(qwenLanguages.count) languages.", bundle: .module))
        case .cohere:
            guard config.cohereModel == "aufklarer/Cohere-Transcribe-2B-MLX-5bit" else {
                return capability(config.cohereModel, nil, false, .forced,
                                  String(localized: "Language coverage unverified. Select an explicit language.", bundle: .module))
            }
            // speech-swift d655076: nil/unknown language becomes English. The
            // experimental unknown-language prompt is not an accepted Auto contract.
            return capability("Cohere Transcribe", cohereLanguages, false, .forced,
                              String(localized: "\(cohereLanguages.count) languages. Choose one; automatic detection is unavailable.", bundle: .module))
        case .fireRed:
            // https://github.com/FireRedTeam/FireRedASR2S (AED recognizer, not FireRedLID)
            return capability("FireRedASR2", ["en", "zh"], true, .notApplied,
                              String(localized: "Automatically recognizes Mandarin and English; selection does not limit recognition.", bundle: .module))
        case .senseVoiceMultilingual:
            // https://huggingface.co/FunAudioLLM/SenseVoiceSmall, sherpa-onnx int8 2024-07-17.
            // AD-083 follow-up measured every language through the app route (eval/eja-asr).
            return capability("SenseVoice", ["en", "ja", "ko", "yue", "zh"], true, .forced,
                              String(localized: "Mandarin, Cantonese, English, Japanese and Korean.", bundle: .module))
        case .senseVoice:
            // The 2025-09-09 archive is ASLP-lab WSYue-ASR sensevoice_small_yue, a
            // Cantonese fine-tune. AD-083 (eval/eja-asr): Japanese lost every kana
            // (CER 76%) and Korean most text (77%), so those are not offered;
            // English remains, at 32% WER. Mandarin and Cantonese: eval/mixed-asr.
            return capability("SenseVoice Cantonese", ["en", "yue", "zh"], true, .forced,
                              String(localized: "Cantonese and Mandarin. Weak with English; no Japanese or Korean.", bundle: .module))
        case .parakeet:
            return capability("Parakeet TDT v3", parakeetLanguages, true, .notApplied,
                              String(localized: "Automatically recognizes 25 European languages; selection has no effect.", bundle: .module))
        case .whisperKit:
            guard let variant = WhisperModelVariant(rawValue: config.whisperModel) else { return unknown(config.whisperModel) }
            if variant.isEnglishOnly {
                return capability(variant.title, ["en"], true, .forced, String(localized: "Recognizes English only.", bundle: .module))
            }
            return capability(variant.title, whisperV3Languages, true, .forced,
                              String(localized: "\(whisperV3Languages.count) languages.", bundle: .module))
        case .apple:
            // The OS owns supported locales/assets. Keep ASRConfig's existing
            // locale selection rather than pretending the stored Auto means LID.
            return capability("Apple Speech", nil, false, .locale,
                              String(localized: "Uses the selected Apple Speech locale; automatic detection is unavailable.", bundle: .module))
        case .openAICompatible:
            return unknown(config.model)
        case .openAI:
            guard ["gpt-transcribe", "gpt-4o-mini-transcribe", "gpt-4o-transcribe"].contains(cloudModel) else {
                return unknown(cloudModel)
            }
            // https://developers.openai.com/api/docs/guides/speech-to-text
            // Its published accuracy list is not an exhaustive rejection list.
            return capability(cloudModel, nil, true, .hint,
                              String(localized: "A selected language is a hint.", bundle: .module))
        case .groq:
            guard ["whisper-large-v3", "whisper-large-v3-turbo"].contains(cloudModel) else { return unknown(cloudModel) }
            // https://console.groq.com/docs/speech-to-text
            return capability(cloudModel, whisperV3Languages, true, .forced,
                              String(localized: "\(whisperV3Languages.count) languages.", bundle: .module))
        case .elevenLabs:
            guard ["scribe_v3", "scribe_v2", "scribe_v2_medical"].contains(cloudModel) else { return unknown(cloudModel) }
            // https://elevenlabs.io/docs/api-reference/speech-to-text/convert
            return capability(cloudModel, nil, true, .hint,
                              String(localized: "Automatic detection supports mixed languages. A selected language is a hint.", bundle: .module))
        case .deepgram:
            switch cloudModel {
            case "nova-3":
                return capability("Deepgram Nova-3", novaLanguages, true, .forced,
                                  String(localized: "Automatic detection covers fewer languages and picks one; select a language if needed.", bundle: .module))
            case "nova-3-multilingual":
                return capability("Deepgram Nova-3 Multilingual", novaMultilingualLanguages, true, .notApplied,
                                  String(localized: "Automatically recognizes \(novaMultilingualLanguages.count) languages; selection has no effect.", bundle: .module))
            case "whisper-large":
                return capability("Deepgram Whisper Large v2", whisperV2Languages, true, .forced,
                                  String(localized: "Automatic detection has its own language coverage; select a language if needed.", bundle: .module))
            default: return unknown(cloudModel)
            }
        case .soniox:
            guard let title = ["stt-async-v6": "Soniox v6", "stt-async-v5": "Soniox v5"][cloudModel] else { return unknown(cloudModel) }
            // https://docs.soniox.com/stt/concepts/language-hints
            return capability(title, sonioxLanguages, true, .hint,
                              String(localized: "Recognizes mixed languages automatically. A selected language is a hint.", bundle: .module))
        case .assemblyAI:
            if cloudModel == "universal-3-6-pro-preview" {
                return capability("AssemblyAI Universal-3.6 Pro (Preview)", nil, nil, .hint,
                                  String(localized: "Batch preview language coverage is unverified. A selected language is a hint.", bundle: .module))
            }
            if cloudModel == AssemblyAITranscriber.stt37 {
                return capability("AssemblyAI-STT-3.7", assemblySTT37Languages, true, .hint,
                                  String(localized: "\(assemblySTT37Languages.count) languages. Automatic detection supports language switching.", bundle: .module))
            }
            guard cloudModel == "universal-3-5-pro" else { return unknown(cloudModel) }
            return capability("AssemblyAI Universal-3.5 Pro", assemblyLanguages, true, .hint,
                              String(localized: "\(assemblyLanguages.count) languages. Automatic detection supports language switching.", bundle: .module))
        case .cartesia:
            guard cloudModel == "ink-whisper" else { return unknown(cloudModel) }
            return capability("Cartesia Ink-Whisper", cartesiaLanguages, false, .forced,
                              String(localized: "Select a speech language; automatic detection is unavailable for the file endpoint.", bundle: .module))
        case .speechmatics:
            guard cloudModel == "enhanced" else { return unknown(cloudModel) }
            return capability("Speechmatics Enhanced", speechmaticsLanguages, true, .forced,
                              String(localized: "Automatic detection chooses one predominant language and works best with 60 seconds of speech.", bundle: .module))
        case .xAI:
            guard cloudModel == "grok-voice-transcribe-2.0" else { return unknown(cloudModel) }
            return capability("Grok Voice Transcribe 2.0", nil, true, .hint,
                              String(localized: "Automatic detection supports language switching. A selected language is a hint.", bundle: .module))
        case .mistral:
            if cloudModel == "voxtral-mini-transcribe-3-0" {
                return capability("Voxtral Mini Transcribe 3", voxtral3Languages, true, .hint,
                                  String(localized: "\(voxtral3Languages.count) languages.", bundle: .module))
            }
            guard cloudModel == "voxtral-mini-latest" else { return unknown(cloudModel) }
            return capability("Voxtral Mini Transcribe", mistralLanguages, true, .hint,
                              String(localized: "\(mistralLanguages.count) languages.", bundle: .module))
        case .gemini:
            guard let title = ["gemini-transcribe-1": "Gemini Transcribe 1", "gemini-3.5-transcribe": "Gemini 3.5 Transcribe"][cloudModel] else {
                return unknown(cloudModel)
            }
            return capability(title, nil, true, .hint,
                              String(localized: "Automatic detection supports mixed languages. A selected language is a hint.", bundle: .module))
        case .openRouter:
            return openRouterCapabilities(model: config.model)
        }
    }

    public static func resolve(_ config: ASRConfig) throws -> ResolvedSpeechLanguage {
        let capabilities = capabilities(for: config)
        let requested = try canonicalLanguage(config.language)
        if config.kind == .whisperKit, WhisperModelVariant(rawValue: config.whisperModel)?.isEnglishOnly == true, requested == nil {
            return ResolvedSpeechLanguage(language: "en", requestedLanguage: nil, capabilities: capabilities)
        }
        if config.kind == .apple {
            return ResolvedSpeechLanguage(language: config.effectiveAppleLocale,
                                          requestedLanguage: requested, capabilities: capabilities)
        }
        guard var language = requested else {
            guard capabilities.supportsAutomatic != false else {
                throw SpeechLanguageError.automaticUnavailable(model: capabilities.modelName)
            }
            return ResolvedSpeechLanguage(language: nil, requestedLanguage: nil, capabilities: capabilities)
        }
        // zh-HK is a locale, not an unambiguous request for Mandarin. Deepgram
        // explicitly defines it as Cantonese; elsewhere require the actual language.
        if language == "zh-hk", capabilities.manualControl != .unknown {
            if config.kind == .deepgram, config.speechModelID == "nova-3" {
                language = "yue"
            } else {
                throw SpeechLanguageError.ambiguousChineseLocale
            }
        }
        // Even an unknown Cohere checkpoint goes through the same SDK tokenizer,
        // whose unrecognized language codes silently become English. Enforce its
        // known input vocabulary without claiming the checkpoint supports it all.
        let supportedLanguages = config.kind == .cohere ? cohereLanguages : capabilities.supportedLanguages
        if let supported = supportedLanguages {
            let aliases = ["fil": "tl", "tl": "fil", "nb": "no", "no": "nb", "jv": "jw", "jw": "jv"]
            if !supported.contains(language), let alias = aliases[language], supported.contains(alias) {
                language = alias
            }
            guard supported.contains(language) else {
                throw SpeechLanguageError.unsupportedLanguage(language: requested ?? language, model: capabilities.modelName)
            }
        }
        if config.kind == .deepgram, config.speechModelID == "nova-3", language != "yue" {
            // Validate the base language above, but preserve documented Nova-3
            // locales on the wire. EngineFactory resolves again before adapters.
            let locale = config.language.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "_", with: "-").lowercased()
            language = novaRegionalLanguages[locale] ?? language
        }
        return ResolvedSpeechLanguage(language: capabilities.manualControl == .notApplied ? nil : language,
                                      requestedLanguage: requested, capabilities: capabilities)
    }

    /// Normalize language intent without inferring unsupported languages or defaulting to English.
    public static func canonicalLanguage(_ value: String) throws -> String? {
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-").lowercased()
        if code.isEmpty || code == "auto" { return nil }
        guard code.range(of: "^[a-z]{2,3}(-[a-z0-9]{2,8})*$", options: .regularExpression) != nil else {
            throw SpeechLanguageError.invalidCode(value)
        }
        let parts = code.split(separator: "-")
        if parts.first == "zh" {
            if parts.contains("yue") { return "yue" }
            if parts.contains("hk") { return "zh-hk" }
            return "zh"
        }
        if parts.first == "cmn" { return "zh" }
        return String(parts[0])
    }

    /// Widely spoken languages, by total speakers, for models whose own language
    /// list Glyvox does not know.
    static let widelySpokenLanguages = [
        "en", "zh", "hi", "es", "ar", "fr", "bn", "pt", "ru", "id", "ur", "de", "ja", "yue", "tr", "vi",
        "ko", "it", "fa", "pl", "uk", "nl", "th", "ms", "fil", "sv",
    ]

    /// Language choices for a model without a known list: the user's own
    /// languages, then widely spoken ones, without duplicates.
    public static func commonLanguages(preferred: [String] = SystemLanguages.preferred) -> [String] {
        var codes: [String] = []
        for identifier in preferred {
            guard let code = try? canonicalLanguage(identifier), code != "zh-hk", !codes.contains(code) else { continue }
            codes.append(code)
        }
        for code in widelySpokenLanguages where !codes.contains(code) { codes.append(code) }
        return codes
    }

    /// A language's name as it reads inside a sentence of the interface language:
    /// French, Spanish and Russian write "anglais", "inglés", "английский" in lower
    /// case there. Use `languageLabel` where the name stands alone.
    public static func languageName(_ code: String) -> String {
        switch code {
        case "zh": return String(localized: "Mandarin Chinese", bundle: .module)
        case "yue": return String(localized: "Cantonese", bundle: .module)
        // macOS has no Spanish name for it and answers in another of the Mac's languages.
        case "luo": return String(localized: "Luo", bundle: .module, comment: "The Luo language of Kenya and Tanzania")
        default:
            // Names follow the interface language Glyvox is shown in, not the system region.
            return interfaceLocale.localizedString(forLanguageCode: code) ?? code
        }
    }

    /// A language with its region in words, such as "Chinese (Taiwan)" for zh_TW.
    static func localeName(_ identifier: String) -> String {
        interfaceLocale.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// A language's name as a standalone label, such as a picker choice: its first
    /// letter capitalized the way the interface language does it ("Anglais").
    public static func languageLabel(_ code: String) -> String {
        startingWithCapital(languageName(code))
    }

    /// Capitalizes only the first letter, by the interface language's rules, for a
    /// label or list that begins with a language name. Later words keep their case:
    /// "chinois mandarin" becomes "Chinois mandarin", never "Chinois Mandarin".
    public static func startingWithCapital(_ text: String) -> String {
        guard let first = text.first else { return text }
        return String(first).capitalized(with: interfaceLocale) + text.dropFirst()
    }

    /// The language Glyvox's interface is shown in.
    static var interfaceLocale: Locale {
        Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
    }

    private static func capability(_ name: String, _ languages: [String]?, _ automatic: Bool?,
                                   _ manual: SpeechLanguageManualControl, _ summary: String) -> SpeechLanguageCapabilities {
        SpeechLanguageCapabilities(modelName: name, supportedLanguages: languages,
                                   supportsAutomatic: automatic, manualControl: manual, summary: summary)
    }

    private static func unknown(_ name: String) -> SpeechLanguageCapabilities {
        capability(name.isEmpty ? String(localized: "This speech model", bundle: .module) : name, nil, nil, .unknown,
                   String(localized: "Language support is unverified for this model and endpoint.", bundle: .module))
    }

    private static func openRouterCapabilities(model: String) -> SpeechLanguageCapabilities {
        // https://openrouter.ai/docs/guides/overview/multimodal/stt
        // The shared wire promises omitted-language Auto. Model-specific language
        // mappings remain unverified, so do not label those hints as forced.
        switch model {
        case "nvidia/parakeet-tdt-0.6b-v3":
            return capability("Parakeet TDT v3", parakeetLanguages, true, .notApplied,
                              String(localized: "Automatically recognizes 25 European languages; selection has no effect.", bundle: .module))
        case "mistralai/voxtral-small-24b-2507-stt", "mistralai/voxtral-mini-3b-2507":
            return capability(model, voxtral2507Languages, true, .hint,
                              String(localized: "\(voxtral2507Languages.count) languages.", bundle: .module))
        case "qwen/qwen3-asr-1.7b", "qwen/qwen3-asr-0.6b":
            return capability(model, qwenLanguages, true, .hint,
                              String(localized: "\(qwenLanguages.count) languages. Language hints through OpenRouter are unverified.", bundle: .module))
        case "openai/whisper-large-v3", "openai/whisper-large-v3-turbo":
            return capability(model, whisperV3Languages, true, .hint,
                              String(localized: "Multilingual Whisper. Language hints through OpenRouter are unverified.", bundle: .module))
        case "openai/whisper-1":
            return capability(model, whisperV2Languages, true, .hint,
                              String(localized: "Multilingual Whisper. Language hints through OpenRouter are unverified.", bundle: .module))
        case "fish-audio/transcribe-1", "fish-audio/transcribe-1-pro":
            // https://docs.fish.audio/features/speech-to-text
            return capability(model, nil, true, .notApplied,
                              String(localized: "Automatically recognizes speech; language selection has no effect.", bundle: .module))
        case "deepgram/nova-3":
            return capability(model, novaLanguages, true, .hint,
                              String(localized: "\(novaLanguages.count) languages. Automatic detection and language hints through OpenRouter are unverified.", bundle: .module))
        case "google/gemini-3.5-transcribe", "assemblyai/universal-3-5-pro",
             "microsoft/mai-transcribe-2", "microsoft/mai-transcribe-1.5",
             "openai/gpt-transcribe", "openai/gpt-4o-mini-transcribe", "openai/gpt-4o-transcribe",
             "qwen/qwen3-asr-flash-2026-02-10", "google/chirp-3":
            // Exact entries audited in Research/Models/Language Compatibility.
            // Partial published lists must not become an exhaustive allowlist.
            return capability(model, nil, true, .hint,
                              String(localized: "Multilingual transcription. Exact language coverage and hints are unverified.", bundle: .module))
        case "nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b":
            // https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b
            // Upstream needs target_lang=auto; the gateway mapping is unverified.
            return capability(model, nil, nil, .unknown,
                              String(localized: "Multilingual. Automatic detection through OpenRouter is unverified.", bundle: .module))
        default:
            // Includes unknown aliases and revisions, muse-voice-transcribe-1.0,
            // grok-stt-1.0 and voxtral-mini-transcribe: never infer from a prefix.
            return unknown(model)
        }
    }

    // Complete language lists, not benchmark-only accuracy lists.
    // https://huggingface.co/Qwen/Qwen3-ASR-1.7B
    private static let qwenLanguages = [
        "ar", "cs", "da", "de", "el", "en", "es", "fa", "fi", "fil", "fr", "hi", "hu", "id", "it",
        "ja", "ko", "mk", "ms", "nl", "pl", "pt", "ro", "ru", "sv", "th", "tr", "vi", "yue", "zh"
    ]
    // https://huggingface.co/CohereLabs/cohere-transcribe-03-2026
    private static let cohereLanguages = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]
    // https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
    private static let parakeetLanguages = [
        "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it", "lt", "lv",
        "mt", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk"
    ]
    // https://huggingface.co/mistralai/Voxtral-Small-24B-2507
    // https://huggingface.co/mistralai/Voxtral-Mini-3B-2507
    private static let mistralLanguages = ["en", "zh", "hi", "es", "ar", "fr", "pt", "ru", "de", "ja", "ko", "it", "nl"]
    // https://docs.mistral.ai/studio/audio/specs-and-limits/languages, checked 2026-12-25
    static let voxtral3Languages = [
        "ar", "bg", "bn", "ca", "cs", "da", "de", "el", "en", "es", "et", "fa", "fi", "fr", "gu", "hi", "hu", "id",
        "is", "it", "ja", "km", "kn", "ko", "lb", "lt", "lv", "mk", "ml", "mr", "ms", "mt", "my", "nl", "no", "or",
        "pa", "pl", "pt", "ro", "ru", "sk", "sl", "sr", "sv", "ta", "te", "th", "tl", "tr", "uk", "vi", "yue", "zh"
    ]
    /// The languages Mistral's real-time model is known to take. Its pages count 46 without
    /// naming them, so any other language is left for it to detect.
    static let voxtralLiveLanguages = mistralLanguages + ["yue"]
    private static let voxtral2507Languages = ["de", "en", "es", "fr", "hi", "it", "nl", "pt"]
    // https://developers.deepgram.com/docs/models-languages-overview
    // Nova-3 table checked 2026-12-24: 100 distinct base languages, with
    // regional variants checked by base and the separate multi mode below.
    // Automatic detection covers 33 of them (docs/language-detection).
    // Cantonese's wire code is zh-HK; the adapter maps the canonical yue intent.
    private static let novaLanguages = [
        "ab", "ady", "af", "ak", "am", "ar", "as", "az", "be", "bg", "bn", "brx", "bs", "ca", "ckb",
        "cs", "cy", "da", "dav", "de", "dv", "el", "en", "es", "et", "eu", "fa", "fi", "fr", "fy",
        "gl", "gu", "ha", "he", "hi", "hr", "hu", "hy", "id", "is", "it", "ja", "ka", "kab", "kbd",
        "kk", "kln", "kmr", "kn", "ko", "kok", "ks", "ky", "lg", "lt", "luo", "lv", "mhr", "mk", "ml",
        "mn", "mr", "ms", "ne", "nl", "no", "nr", "or", "pa", "pl", "ps", "pt", "ro", "ru", "rw",
        "sat", "sd", "si", "sk", "sl", "sq", "sr", "sv", "sw", "ta", "te", "th", "tl", "tn", "tr",
        "ug", "uk", "ur", "uz", "ve", "vi", "yo", "yue", "zh", "zu"
    ]
    // Preserve only the locales explicitly listed for nova-3, not Nova-2 or
    // Nova-3 medical/pharma. Cantonese remains yue until adapter wire mapping.
    private static let novaRegionalLanguages = Dictionary(uniqueKeysWithValues: [
        "af-ZA", "ar-AE", "ar-SA", "ar-QA", "ar-KW", "ar-SY", "ar-LB", "ar-PS", "ar-JO",
        "ar-EG", "ar-SD", "ar-TD", "ar-MA", "ar-DZ", "ar-TN", "ar-IQ", "ar-IR", "as-IN",
        "zh-CN", "zh-Hans", "zh-TW", "zh-Hant", "cs-CZ", "da-DK", "en-US", "en-AU",
        "en-GB", "en-IN", "en-NZ", "nl-BE", "fr-CA", "ka-GE", "de-AT", "de-CH", "de-DE",
        "gu-IN", "is-IS", "kk-KZ", "ko-KR", "ps-AF", "pt-BR", "pt-PT", "pa-IN", "es-419",
        "sv-SE", "th-TH", "tr-TR", "uz-UZ"
    ].map { ($0.lowercased(), $0) })
    // The multi mode's own list, checked 2026-12-24. Deepgram counts Flemish separately.
    static let novaMultilingualLanguages = [
        "af", "ar", "be", "bg", "bn", "bs", "ca", "cs", "da", "de", "el", "en", "es", "et", "fa",
        "fi", "fr", "gl", "gu", "he", "hi", "hr", "hu", "id", "it", "ja", "kn", "ko", "lt", "lv",
        "mk", "mr", "ms", "nl", "no", "pl", "pt", "ro", "ru", "sk", "sl", "sr", "sv", "ta", "te",
        "th", "tl", "tr", "uk", "vi", "xh", "yue", "zh", "zu"
    ]
    // https://github.com/openai/whisper/blob/main/whisper/tokenizer.py
    // Large v2/whisper-1 have the first 99 language tokens; v3 adds Cantonese.
    private static let whisperV2Languages = [
        "af", "am", "ar", "as", "az", "ba", "be", "bg", "bn", "bo", "br", "bs", "ca", "cs", "cy",
        "da", "de", "el", "en", "es", "et", "eu", "fa", "fi", "fo", "fr", "gl", "gu", "ha", "haw",
        "he", "hi", "hr", "ht", "hu", "hy", "id", "is", "it", "ja", "jw", "ka", "kk", "km", "kn",
        "ko", "la", "lb", "ln", "lo", "lt", "lv", "mg", "mi", "mk", "ml", "mn", "mr", "ms", "mt",
        "my", "ne", "nl", "nn", "no", "oc", "pa", "pl", "ps", "pt", "ro", "ru", "sa", "sd", "si",
        "sk", "sl", "sn", "so", "sq", "sr", "su", "sv", "sw", "ta", "te", "tg", "th", "tk", "tl",
        "tr", "tt", "uk", "ur", "uz", "vi", "yi", "yo", "zh"
    ]
    private static let whisperV3Languages = (whisperV2Languages + ["yue"]).sorted()
}
