import Foundation

public enum ASRProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case qwen3
    case fireRed
    case cohere
    /// SenseVoice Cantonese: the 2025-09-09 WSYue fine-tune. Its raw value and
    /// engine ID predate the multilingual artifact and stay unchanged.
    case senseVoice
    /// SenseVoice: the original multilingual SenseVoiceSmall (2024-07-17).
    case senseVoiceMultilingual
    case parakeet
    case whisperKit
    case fluidAudio
    case orukeet
    case haasJa
    case transcribeCpp
    case apple
    case openAICompatible
    case openAI
    case openRouter
    case groq
    case elevenLabs
    case deepgram
    case soniox
    case assemblyAI
    case cartesia
    case speechmatics
    case xAI
    case mistral
    case gemini
    public var id: String { rawValue }
    public var isLocal: Bool {
        switch self {
        case .openAICompatible, .openAI, .openRouter, .groq, .elevenLabs, .deepgram, .soniox,
             .assemblyAI, .cartesia, .speechmatics, .xAI, .mistral, .gemini: return false
        default: return true
        }
    }
    public var preset: EndpointPreset.Speech? { EndpointPreset.asr.first { $0.kind == self } }
}

/// Where refinement runs. Cloud providers are native: each speaks its own API
/// with its own key, so nothing depends on a compatibility shim.
public enum LLMProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Any OpenAI-compatible server you host: LM Studio, Ollama, vLLM, custom.
    case openAICompatible
    case openAI
    case anthropic
    case gemini
    case openRouter
    case cerebras
    case groq
    /// A coding-agent CLI already installed and logged in on this Mac; the
    /// user's own subscription pays for it, so there is no API key.
    case claudeCode
    case codex
    /// Apple's on-device system language model (macOS 26+).
    case appleIntelligence
    /// Insert the raw transcript.
    case none

    public var id: String { rawValue }

    /// Request shape the provider speaks.
    public enum Wire: Sendable { case openAIChat, anthropicMessages, geminiGenerateContent, cli, appleIntelligence }

    public var wire: Wire {
        switch self {
        case .appleIntelligence: return .appleIntelligence
        case .anthropic: return .anthropicMessages
        case .gemini: return .geminiGenerateContent
        case .claudeCode, .codex: return .cli
        default: return .openAIChat
        }
    }

    /// The CLI this provider drives, if any.
    public var cliTool: CLIRefiner.Tool? {
        switch self {
        case .claudeCode: return .claudeCode
        case .codex: return .codex
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .openAICompatible: return String(localized: "Local / self-hosted", bundle: .module)
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .openRouter: return "OpenRouter"
        case .cerebras: return "Cerebras"
        case .groq: return "Groq"
        case .claudeCode: return "Claude Code CLI"
        case .codex: return "Codex CLI"
        case .appleIntelligence: return AppleIntelligenceName.shown
        case .none: return String(localized: "Off", bundle: .module)
        }
    }

    /// Compact name for the menu bar.
    public var shortTitle: String {
        switch self {
        case .openAICompatible: return String(localized: "Local", bundle: .module)
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Gemini"
        case .openRouter: return "OpenRouter"
        case .cerebras: return "Cerebras"
        case .groq: return "Groq"
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .appleIntelligence: return AppleIntelligenceName.shown
        case .none: return String(localized: "Off", bundle: .module)
        }
    }

    public var isCloud: Bool {
        switch self {
        case .openAI, .anthropic, .gemini, .openRouter, .cerebras, .groq: return true
        case .openAICompatible, .claudeCode, .codex, .appleIntelligence, .none: return false
        }
    }

    /// Runs a local CLI instead of talking to an endpoint.
    public var isCLI: Bool { cliTool != nil }

    public var defaultBaseURL: String {
        switch self {
        case .openAICompatible: return "http://localhost:1234/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .cerebras: return "https://api.cerebras.ai/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .claudeCode, .codex: return ""
        case .appleIntelligence, .none: return ""
        }
    }

    /// Keychain account holding this provider's key.
    public var keyRef: String {
        switch self {
        case .openAICompatible: return "llm.lmstudio"
        case .openAI: return "llm.openai"
        case .anthropic: return "llm.anthropic"
        case .gemini: return "llm.gemini"
        case .openRouter: return "llm.openrouter"
        case .cerebras: return "llm.cerebras"
        case .groq: return "llm.groq"
        case .claudeCode, .codex: return ""
        case .appleIntelligence, .none: return ""
        }
    }

    /// Where the user creates a key, linked from the key field.
    public var keyConsoleURL: URL? {
        switch self {
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .anthropic: return URL(string: "https://console.anthropic.com/settings/keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .openRouter: return URL(string: "https://openrouter.ai/keys")
        case .cerebras: return URL(string: "https://cloud.cerebras.ai")
        case .groq: return URL(string: "https://console.groq.com/keys")
        case .openAICompatible, .claudeCode, .codex, .appleIntelligence, .none: return nil
        }
    }

    /// Cloud keys are required; a local server usually needs none.
    public var requiresKey: Bool { isCloud }
}

/// How much the model may think before answering. Dictation cleanup is a simple
/// task, so the default is the cheapest setting the provider offers; the models
/// that default to deep reasoning are otherwise seconds slower per dictation.
public enum ThinkingEffort: String, Codable, CaseIterable, Sendable, Identifiable {
    case off
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .off: return String(localized: "Off", bundle: .module)
        case .minimal: return String(localized: "Minimal", bundle: .module)
        case .low: return String(localized: "Low", bundle: .module)
        case .medium: return String(localized: "Medium", bundle: .module)
        case .high: return String(localized: "High", bundle: .module)
        case .xhigh: return String(localized: "Extra high", bundle: .module)
        case .max: return String(localized: "Max", bundle: .module)
        case .ultra: return String(localized: "Ultra", bundle: .module)
        }
    }

    /// Level name for providers that take one; `off` has no level of its own.
    var levelName: String { self == .off ? "low" : rawValue }

    /// Existing HTTP providers keep their original controls. CLI capabilities
    /// come from the installed CLI's model catalogue instead.
    public static let standard: [Self] = [.off, .low, .medium, .high]

    static func cliValue(_ value: String) -> Self? {
        value == "none" ? .off : Self(rawValue: value)
    }

    /// Preserve the request when supported; otherwise use the closest lower
    /// level, or the model's minimum when thinking cannot be disabled.
    public func supported(in levels: [Self]) -> Self? {
        let ordered = Self.allCases.filter { levels.contains($0) }
        guard !ordered.isEmpty else { return nil }
        let rank = Self.allCases.firstIndex(of: self)!
        return ordered.last { Self.allCases.firstIndex(of: $0)! <= rank } ?? ordered.first
    }
}

public enum ChineseScript: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Leave whatever the engines produce.
    case auto
    /// Bias ASR and LLM toward Traditional Chinese and convert any leftovers.
    case traditional
    /// Same, toward Simplified Chinese.
    case simplified
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: return String(localized: "Auto", bundle: .module)
        case .traditional: return "繁體中文"
        case .simplified: return "简体中文"
        }
    }

    /// The script a new setup starts with: Simplified when the first Chinese entry in
    /// the preferred languages is written in Simplified script (zh-Hans, zh-CN, zh-SG),
    /// otherwise Traditional. A Mac that lists no Chinese language starts with Auto:
    /// a Chinese script rule would rewrite Japanese kanji and steer refinement of
    /// every other language toward Chinese. Only unsaved settings use it; saved
    /// choices are kept.
    public static func systemDefault(preferredLanguages: [String] = SystemLanguages.preferred) -> ChineseScript {
        for identifier in preferredLanguages {
            let language = Locale.Language(identifier: identifier)
            guard language.languageCode?.identifier.lowercased() == "zh" else { continue }
            let script = language.script ?? Locale.Language(identifier: language.maximalIdentifier).script
            return script == .hanSimplified ? .simplified : .traditional
        }
        return .auto
    }

    /// Whether a speech language can produce Chinese characters that this
    /// setting should normalise: Mandarin, Cantonese and Auto.
    public static func applies(toSpeechLanguage language: String) -> Bool {
        let code = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "_", with: "-").split(separator: "-").first.map(String.init) ?? ""
        return ["", "auto", "zh", "yue", "cmn"].contains(code)
    }

    /// Apple Speech locale for Mandarin written in this script.
    public var appleMandarinLocale: String { self == .simplified ? "zh-CN" : "zh-TW" }
}

/// Glyvox recommends no provider's speech model (AD-289): a provider that serves several
/// waits for the user to choose one, and a saved choice is never replaced by another.
public struct ASRConfig: Codable, Sendable, Equatable, OwnServerSetup {
    public var kind: ASRProviderKind
    /// WhisperKit variant name.
    public var whisperModel: String
    /// Hugging Face id of the Qwen3-ASR MLX weights.
    public var qwen3Model: String
    /// Hugging Face id of the Cohere Transcribe MLX weights.
    public var cohereModel: String
    /// BCP-47 locale for Apple speech recognition.
    public var appleLocale: String
    /// Kept for compatibility with older Scribe settings.
    public var elevenLabsModel: String
    public var baseURL: String
    /// Empty until the user chooses one (`needsModel`).
    public var model: String
    /// Last selected file-transcription model for each cloud provider and the custom server.
    public var modelByProvider: [String: String]
    /// ISO 639-1 or empty for auto-detect.
    public var language: String
    public var chineseScript: ChineseScript
    /// Keychain account name holding the API key.
    public var apiKeyRef: String
    public var keyRefByServer: [String: String] = [:]

    public init(
        kind: ASRProviderKind = .whisperKit,
        whisperModel: String = "large-v3-v20240930_turbo",
        qwen3Model: String = "aufklarer/Qwen3-ASR-1.7B-MLX-5bit",
        cohereModel: String = "aufklarer/Cohere-Transcribe-2B-MLX-5bit",
        appleLocale: String = "zh-TW",
        elevenLabsModel: String = "scribe_v2",
        baseURL: String = "https://api.openai.com/v1",
        model: String = "",
        modelByProvider: [String: String] = [:],
        language: String = "",
        chineseScript: ChineseScript = .traditional,
        apiKeyRef: String = "asr.openai"
    ) {
        self.kind = kind
        self.whisperModel = whisperModel
        self.qwen3Model = qwen3Model
        self.cohereModel = cohereModel
        self.appleLocale = appleLocale
        self.elevenLabsModel = elevenLabsModel
        self.baseURL = baseURL
        self.model = model
        self.modelByProvider = modelByProvider
        self.language = language
        self.chineseScript = chineseScript
        self.apiKeyRef = apiKeyRef
    }

    /// A new setup's speech config: the Chinese script and the Apple Speech locale
    /// follow the system's languages.
    public static func systemDefault(preferredLanguages: [String] = SystemLanguages.preferred,
                                     region: String? = Locale.current.region?.identifier) -> ASRConfig {
        var config = ASRConfig(appleLocale: systemAppleLocale(preferredLanguages: preferredLanguages, region: region),
                               chineseScript: ChineseScript.systemDefault(preferredLanguages: preferredLanguages))
        #if os(macOS)
        if let nano = firstRunModel(for: preferredLanguages.first) {
            config.kind = .transcribeCpp
            config.model = nano.id
        }
        #endif
        return config
    }

    #if os(macOS)
    /// A small automatic download for new setups. Keep the language-specific
    /// choices available when Nano cannot recognize the primary language.
    public static func firstRunModel(for language: String?) -> GGUFModel? {
        guard let code = LocalSpeechRecommendation.normalized(language),
              let nano = GGUFModelCatalog.model("cohere-transcribe-2.0-nano"),
              nano.automatic, nano.supportedLanguages.contains(code) else { return nil }
        return nano
    }
    #endif

    /// The same engine and model with the language and script of `other`.
    func speaking(like other: ASRConfig) -> ASRConfig {
        var config = self
        (config.language, config.chineseScript, config.appleLocale) = (other.language, other.chineseScript, other.appleLocale)
        return config
    }

    /// The Apple Speech and live-preview locale of a new setup: Mandarin in the
    /// system's Chinese script when a Chinese language is preferred, otherwise the
    /// first preferred language with its region (fr-FR, es-MX), and en-US without
    /// any. The OS resolves an unsupported region to a supported one of the same
    /// language (`AppleSpeechTranscriber.resolvedLocale`).
    public static func systemAppleLocale(preferredLanguages: [String] = SystemLanguages.preferred,
                                         region: String? = Locale.current.region?.identifier) -> String {
        let script = ChineseScript.systemDefault(preferredLanguages: preferredLanguages)
        if script != .auto { return script.appleMandarinLocale }
        guard let first = preferredLanguages.first,
              let code = Locale.Language(identifier: first).languageCode?.identifier.lowercased(), !code.isEmpty else {
            return "en-US"
        }
        // es-419 names a region group, not a country; use the formatting region then.
        let isCountry: (String) -> Bool = { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        let country = [Locale.Language(identifier: first).region?.identifier, region]
            .compactMap { $0 }.first(where: isCountry)
        return country.map { "\(code)-\($0.uppercased())" } ?? code
    }

    // Older settings blobs lack the new keys; decode them leniently.
    private enum CodingKeys: String, CodingKey {
        case kind, whisperModel, qwen3Model, cohereModel, appleLocale, elevenLabsModel, baseURL, model, modelByProvider, language, chineseScript, apiKeyRef, keyRefByServer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ASRConfig()
        kind = try c.decodeIfPresent(ASRProviderKind.self, forKey: .kind) ?? defaults.kind
        whisperModel = try c.decodeIfPresent(String.self, forKey: .whisperModel) ?? defaults.whisperModel
        qwen3Model = try c.decodeIfPresent(String.self, forKey: .qwen3Model) ?? defaults.qwen3Model
        cohereModel = try c.decodeIfPresent(String.self, forKey: .cohereModel) ?? defaults.cohereModel
        appleLocale = try c.decodeIfPresent(String.self, forKey: .appleLocale) ?? defaults.appleLocale
        elevenLabsModel = try c.decodeIfPresent(String.self, forKey: .elevenLabsModel) ?? defaults.elevenLabsModel
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? defaults.baseURL
        let savedModel = try c.decodeIfPresent(String.self, forKey: .model)
        model = savedModel ?? ""
        modelByProvider = try c.decodeIfPresent([String: String].self, forKey: .modelByProvider) ?? [:]
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? defaults.language
        chineseScript = try c.decodeIfPresent(ChineseScript.self, forKey: .chineseScript) ?? defaults.chineseScript
        apiKeyRef = try c.decodeIfPresent(String.self, forKey: .apiKeyRef) ?? defaults.apiKeyRef
        keyRefByServer = try c.decodeIfPresent([String: String].self, forKey: .keyRefByServer) ?? [:]
        // Migrate only the exact built-in endpoints and credentials. A custom
        // server or key reference must never be redirected to a different service.
        if kind == .openAICompatible {
            let endpoint = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if endpoint == "https://api.openai.com/v1", apiKeyRef == "asr.openai" {
                kind = .openAI
            } else if endpoint == "https://api.groq.com/openai/v1", apiKeyRef == "asr.groq" {
                kind = .groq
            }
        }
        // A blob without the key means what it meant when it was written.
        if savedModel == nil { model = kind == .elevenLabs ? elevenLabsModel : Self.modelsBeforeChoice[kind]?.first ?? "gpt-transcribe" }
    }

    /// The models each provider offered before AD-289, its default first. Only
    /// `keepModelsBeforeChoice` reads it; never add a newer model.
    private static let modelsBeforeChoice: [ASRProviderKind: [String]] = [
        .openAI: ["gpt-transcribe", "gpt-4o-mini-transcribe", "gpt-4o-transcribe"],
        .openRouter: ["openai/whisper-1"],
        .groq: ["whisper-large-v3-turbo", "whisper-large-v3"],
        .elevenLabs: ["scribe_v2", "scribe_v2_medical"],
        .deepgram: ["nova-3", "nova-3-multilingual", "whisper-large"],
        .soniox: ["stt-async-v5"],
        .assemblyAI: ["universal-3-5-pro", "universal-3-6-pro-preview"],
        .cartesia: ["ink-whisper"],
        .speechmatics: ["enhanced"],
        .xAI: ["grok-voice-transcribe-2.0"],
        .mistral: ["voxtral-mini-latest"],
        .gemini: ["gemini-3.5-transcribe"],
    ]

    /// Earlier versions ran the provider's first model when none was saved, or when they no
    /// longer offered the saved one. Names the model such a setup has been using, so an update
    /// changes nothing. Applied once to settings saved before AD-289 (`AppSettings.loadSpeech`).
    mutating func keepModelsBeforeChoice() {
        func used(_ kind: ASRProviderKind, _ id: String) -> String {
            guard let offered = Self.modelsBeforeChoice[kind], !offered.contains(id) else { return id }
            let isBlank = id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return kind == .openRouter && !isBlank ? id : offered[0]
        }
        if kind == .elevenLabs, used(kind, model) != model { model = elevenLabsModel } // The first Scribe settings.
        model = used(kind, model)
        for (provider, id) in modelByProvider {
            if let kind = ASRProviderKind(rawValue: provider) { modelByProvider[provider] = used(kind, id) }
        }
        if kind == .elevenLabs { elevenLabsModel = model }
        // They kept the custom server's model only here, and only until another provider was chosen.
        let sharesModel = kind == .transcribeCpp || kind == .fluidAudio || kind.preset != nil
        let isCloudURL = EndpointPreset.asr.contains { $0.baseURL == baseURL }
        if !sharesModel, !isCloudURL, !model.isEmpty { modelByProvider[ASRProviderKind.openAICompatible.rawValue] = model }
    }

    /// The one model each of these providers had from AD-289 until AD-344. It ran without being
    /// named, so a blank setup means it. Never add a newer model.
    static let soleModelsBefore: [ASRProviderKind: String] = [
        .soniox: "stt-async-v5", .mistral: "voxtral-mini-latest", .gemini: "gemini-3.5-transcribe",
    ]

    /// Names the model a setup has been using, now that its provider has more than one. Applied
    /// once to settings saved before AD-344 (`AppSettings.loadSpeech`).
    mutating func nameSoleModels() {
        func used(_ kind: ASRProviderKind, _ id: String) -> String {
            id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.soleModelsBefore[kind] ?? id : id
        }
        model = used(kind, model)
        for (provider, id) in modelByProvider {
            if let kind = ASRProviderKind(rawValue: provider) { modelByProvider[provider] = used(kind, id) }
        }
    }

    /// The Chinese script that conversion, speech hints and refinement apply: the
    /// saved script for Mandarin, Cantonese and Auto, and Auto for every other
    /// selected speech language. Japanese kanji and Korean hanja must never become
    /// Chinese script, and other languages get no Chinese rule in their prompts.
    public var effectiveChineseScript: ChineseScript {
        // Apple Speech recognizes its fixed locale, which Auto would leave unset here.
        ChineseScript.applies(toSpeechLanguage: kind == .apple ? effectiveAppleLocale : language) ? chineseScript : .auto
    }

    /// No speech language is selected, so the engine or the recording decides it.
    var detectsLanguage: Bool {
        kind != .apple && ["", "auto"].contains(language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// The languages refinement writes for this setup, which choose the prompt's
    /// language notes: the selected speech language, or under Auto the user's
    /// first three preferred languages. Captured with the recording's settings,
    /// so the warm-up prompt prefix matches the final request.
    public func refinementLanguages(preferredLanguages: [String] = SystemLanguages.preferred) -> [String] {
        let selected = kind == .apple ? effectiveAppleLocale : language
        if let code = (try? SpeechLanguagePolicy.canonicalLanguage(selected)) ?? nil { return [code] }
        var codes: [String] = []
        for identifier in preferredLanguages {
            guard let code = (try? SpeechLanguagePolicy.canonicalLanguage(identifier)) ?? nil, !codes.contains(code) else { continue }
            codes.append(code)
            if codes.count == 3 { break }
        }
        return codes
    }

    public var effectiveAppleLocale: String {
        // Mandarin follows the selected script: Simplified is zh-CN, not zh-TW.
        if language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "zh" {
            return chineseScript.appleMandarinLocale
        }
        return AppleSpeechTranscriber.locale(forLanguage: language) ?? appleLocale
    }

    /// Identity of the engine this config selects. Equal to the `id` of the
    /// transcriber EngineFactory builds for it, so the UI can look up load state.
    public var engineID: String {
        switch kind {
        case .fluidAudio: return "fluidaudio:\(model)"
        case .orukeet: return "sherpa-onnx:orukeet"
        case .haasJa: return "sherpa-onnx:haasJa"
        case .transcribeCpp: return "transcribe-cpp:\(model)"
        case .whisperKit: return "whisperkit:\(whisperModel)"
        case .qwen3: return "qwen3-asr:\(qwen3Model)"
        case .cohere: return "cohere-transcribe:\(cohereModel)"
        case .fireRed: return "sherpa-onnx:fireRed"
        case .senseVoice: return "sherpa-onnx:senseVoice"
        case .senseVoiceMultilingual: return "sherpa-onnx:senseVoiceMultilingual"
        case .parakeet: return "sherpa-onnx:parakeet"
        case .apple: return "apple-speech:\(effectiveAppleLocale)"
        case .elevenLabs: return "elevenlabs:\(speechModelID)"
        case .openAI, .openRouter, .groq, .deepgram, .soniox, .assemblyAI, .cartesia, .speechmatics, .xAI, .mistral, .gemini:
            return "\(kind.rawValue):\(speechModelID)"
        case .openAICompatible: return "openai-compatible:\(URL(string: baseURL)?.host ?? "?")/\(model)"
        }
    }

    /// Built-in providers always use their own credential and endpoint.
    public var keyRef: String { kind.preset?.keyRef ?? apiKeyRef }

    /// Keychain account that every speech server of one's own shared before AD-469. Accounts named after a
    /// server begin with it.
    public static let customKeyRef = "asr.custom"
    public static var serverKeyRef: String { customKeyRef }
    public static var namedServers: [EndpointPreset] { [] }

    /// A provider's key belongs to that provider's own address, and there only once the person chose the
    /// address as a server of their own.
    public var ownsServerKey: Bool {
        guard let provider = EndpointPreset.asr.first(where: { $0.keyRef == apiKeyRef }) else { return true }
        return kind == .openAICompatible && OwnServerID.of(provider.baseURL) == OwnServerID.of(baseURL)
    }

    /// The provider whose key goes to the person's own server. Nil at that provider's own address. An earlier
    /// version may have saved the server's own key there, which only the person knows (`SharedServerKey`),
    /// so the same server keeps it and another one never gets it.
    public var providerOfSharedKey: EndpointPreset.Speech? {
        guard kind == .openAICompatible, !ownsServerKey else { return nil }
        return EndpointPreset.asr.first { $0.keyRef == apiKeyRef }
    }

    /// Gives the person's own server its own key in place of a provider's.
    public mutating func leaveProviderKey(known: [String: String] = [:]) {
        if providerOfSharedKey != nil { apiKeyRef = keyRef(ofServer: baseURL, known: known) }
    }

    /// The model a request names: the saved one exactly as it is, listed or not, or the only
    /// one its provider has. Empty while the user still has to choose.
    public var speechModelID: String {
        guard model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return model }
        return SpeechModelInfo.onlyModel(of: kind)?.id ?? ""
    }

    /// A cloud provider or custom server whose model has not been chosen. It blocks dictation
    /// as a missing key does.
    public var needsModel: Bool { !kind.isLocal && speechModelID.isEmpty }

    /// The saved model is not one Glyvox lists for its provider. It is still sent as saved.
    /// OpenRouter has its own live catalogue.
    public var isModelUnlisted: Bool {
        kind.preset != nil && kind != .openRouter && !needsModel
            && !SpeechModelInfo.models(for: kind).contains { $0.id == speechModelID }
    }

    /// Catalogue details of the chosen cloud model; one that is not listed goes by its ID.
    public var selectedSpeechModel: SpeechModelInfo? {
        guard let preset = kind.preset, !needsModel else { return nil }
        let id = speechModelID
        if let choice = SpeechModelInfo.models(for: kind).first(where: { $0.id == id }) { return choice }
        return kind == .openRouter ? OpenRouterSpeechCatalog.placeholder(id: id) : .unlisted(id: id, documentationURL: preset.pricingURL)
    }

    public mutating func selectModel(_ id: String) {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind.preset != nil, !id.isEmpty else { return }
        model = id
        modelByProvider[kind.rawValue] = id
        if kind == .elevenLabs { elevenLabsModel = id }
    }

    /// Switches provider with the model last chosen there. Without one, only a provider that
    /// has a single model gets it; any other waits for `selectModel`. The person's own server never
    /// takes over the key of the provider used before.
    public mutating func select(_ provider: ASRProviderKind) {
        if !kind.isLocal { modelByProvider[kind.rawValue] = speechModelID.isEmpty ? nil : speechModelID }
        // The provider's address takes the place of the server's.
        if provider.preset != nil { keepServerKey() }
        let isNewChoice = kind != provider
        kind = provider
        guard !provider.isLocal else { return }
        model = modelByProvider[provider.rawValue] ?? ""
        if let preset = provider.preset {
            baseURL = preset.baseURL
            apiKeyRef = preset.keyRef
            selectModel(speechModelID)
        } else if isNewChoice {
            leaveProviderKey()
        }
    }

    public var engineLabel: String {
        switch kind {
        case .fluidAudio: return CoreMLSpeechModelCatalog.model(model)?.title ?? "Choose a Core ML speech model"
        case .orukeet: return "Orukeet"
        case .haasJa: return "Haas-ja"
        case .transcribeCpp: return GGUFModelCatalog.model(model)?.title ?? "Choose a local speech model"
        case .whisperKit: return "WhisperKit · \(whisperModel)"
        case .qwen3: return "Qwen3-ASR · \((qwen3Model as NSString).lastPathComponent)"
        case .fireRed: return "FireRedASR2-AED"
        case .cohere: return "Cohere Transcribe · \((cohereModel as NSString).lastPathComponent)"
        case .senseVoice: return "SenseVoice-small-yue (WSYue, 2025-09-09)"
        case .senseVoiceMultilingual: return "SenseVoice-small (2024-07-17)"
        case .parakeet: return "Parakeet TDT v3"
        case .apple: return "Apple Speech · \(appleLocale)"
        case .openAI, .openRouter, .groq, .elevenLabs, .deepgram, .soniox,
             .assemblyAI, .cartesia, .speechmatics, .xAI, .mistral, .gemini:
            return "\(kind.preset?.name ?? kind.rawValue) · \(selectedSpeechModel?.title ?? "no model")"
        case .openAICompatible: return "\(URL(string: baseURL)?.host ?? baseURL) · \(needsModel ? "no model" : model)"
        }
    }

    /// Readable catalogue name of the selected speech model, matching the
    /// titles in Models. Unknown or custom models fall back to their raw ID.
    public var modelDisplayName: String {
        switch kind {
        case .fluidAudio: return CoreMLSpeechModelCatalog.model(model)?.title ?? model
        case .orukeet: return "Orukeet"
        case .haasJa: return "Haas-ja"
        case .transcribeCpp: return GGUFModelCatalog.model(model)?.title ?? model
        case .whisperKit: return WhisperModelVariant(rawValue: whisperModel)?.title ?? "Whisper \(whisperModel)"
        case .qwen3:
            switch qwen3Model {
            case "aufklarer/Qwen3-ASR-1.7B-MLX-5bit": return "Qwen3-ASR 1.7B"
            case "aufklarer/Qwen3-ASR-0.6B-MLX-4bit": return "Qwen3-ASR 0.6B"
            default: return (qwen3Model as NSString).lastPathComponent
            }
        case .fireRed: return "FireRedASR2"
        case .cohere:
            return cohereModel == "aufklarer/Cohere-Transcribe-2B-MLX-5bit"
                ? "Cohere Transcribe" : (cohereModel as NSString).lastPathComponent
        case .senseVoice: return "SenseVoice Cantonese"
        case .senseVoiceMultilingual: return "SenseVoice"
        case .parakeet: return "Parakeet TDT v3"
        case .apple: return "Apple Speech"
        case .openAI, .openRouter, .groq, .elevenLabs, .deepgram, .soniox,
             .assemblyAI, .cartesia, .speechmatics, .xAI, .mistral, .gemini:
            return selectedSpeechModel?.title ?? kind.preset?.name ?? kind.rawValue
        case .openAICompatible: return model.isEmpty ? String(localized: "Custom server", bundle: .module) : model
        }
    }

    /// Runtime of a local model, or who hosts a cloud model. Same-family
    /// variants (Core ML, GGUF and MLX builds) stay distinguishable with it.
    public var modelSource: String? {
        switch kind {
        case .qwen3, .cohere: return "MLX"
        case .fireRed, .senseVoice, .senseVoiceMultilingual, .parakeet, .orukeet, .haasJa: return "ONNX"
        case .whisperKit, .fluidAudio: return "Core ML"
        case .transcribeCpp: return GGUFModelCatalog.model(model).map { "GGUF \($0.quantization)" } ?? "GGUF"
        case .apple: return nil
        case .openAI, .openRouter, .groq, .elevenLabs, .deepgram, .soniox,
             .assemblyAI, .cartesia, .speechmatics, .xAI, .mistral, .gemini:
            return kind.preset?.name
        case .openAICompatible: return URL(string: baseURL)?.host ?? String(localized: "Custom server", bundle: .module)
        }
    }

    /// User-facing model label: readable name plus runtime or host. Raw
    /// identifiers stay in `engineLabel` for tooltips and diagnostics.
    public var displayName: String {
        guard let source = modelSource, !source.isEmpty, source != modelDisplayName else { return modelDisplayName }
        return "\(modelDisplayName) · \(source)"
    }
}

/// Glyvox recommends no provider's model (AD-284): refinement starts off, and a
/// provider that serves several models waits for the user to choose one.
public struct LLMConfig: Codable, Sendable, Equatable, OwnServerSetup {
    public var kind: LLMProviderKind
    /// Endpoint of the local / self-hosted server. Cloud providers use their own.
    public var baseURL: String
    /// Empty until the user chooses one; for Claude Code and Codex that means the tool's own default.
    public var model: String
    /// Last model used per provider, and per server address (`serverKey`), so switching back
    /// and forth keeps each choice.
    public var modelByProvider: [String: String]
    /// A server saved without a model before AD-284. Some servers run one model whatever the
    /// request says, so that setup keeps working.
    public var serverWithoutModel: String?
    /// Resolved executable path per CLI provider, so a non-standard install is only found once.
    public var cliPaths: [String: String]
    /// Keychain account for the local / self-hosted server (cloud keys come from the provider).
    public var apiKeyRef: String
    public var keyRefByServer: [String: String] = [:]
    public var temperature: Double
    public var timeoutSeconds: Double
    /// Utterances shorter than this skip the LLM entirely.
    public var minWordsForLLM: Int
    public var thinkingEffort: ThinkingEffort
    public var effortByProvider: [String: ThinkingEffort]
    /// The provider's faster, pricier tier for the same model (AD-168), sent only
    /// where `FastMode` says the selected model takes it. Off by default.
    public var fastMode: Bool
    public var fastModeByProvider: [String: Bool]
    public var openRouterRoutingByModel: [String: OpenRouterRouting]

    public var openRouterRouting: OpenRouterRouting {
        get { openRouterRoutingByModel[model] ?? OpenRouterRouting() }
        set { openRouterRoutingByModel[model] = newValue }
    }

    public init(
        kind: LLMProviderKind = .none,
        baseURL: String = LLMProviderKind.openAICompatible.defaultBaseURL,
        model: String = "",
        modelByProvider: [String: String] = [:],
        cliPaths: [String: String] = [:],
        apiKeyRef: String = LLMProviderKind.openAICompatible.keyRef,
        temperature: Double = 0.2,
        timeoutSeconds: Double = 20,
        minWordsForLLM: Int = 3,
        thinkingEffort: ThinkingEffort = .off,
        effortByProvider: [String: ThinkingEffort] = [:],
        fastMode: Bool = false,
        fastModeByProvider: [String: Bool] = [:],
        openRouterRoutingByModel: [String: OpenRouterRouting] = [:]
    ) {
        self.kind = kind
        self.baseURL = baseURL
        self.model = model
        self.modelByProvider = modelByProvider
        self.cliPaths = cliPaths
        self.apiKeyRef = apiKeyRef
        self.temperature = temperature
        self.timeoutSeconds = timeoutSeconds
        self.minWordsForLLM = minWordsForLLM
        self.thinkingEffort = thinkingEffort
        self.effortByProvider = effortByProvider
        self.fastMode = fastMode
        self.fastModeByProvider = fastModeByProvider
        self.openRouterRoutingByModel = openRouterRoutingByModel
    }

    /// What settings saved before AD-284 mean where they say nothing: refinement ran through
    /// LM Studio with this model unless the user changed it. Never a default for new setups.
    static let beforeModelChoice = LLMConfig(kind: .openAICompatible, model: "google/gemma-4-26b-a4b-qat")

    private enum CodingKeys: String, CodingKey {
        case kind, baseURL, model, modelByProvider, serverWithoutModel, cliPaths, apiKeyRef, keyRefByServer, temperature, timeoutSeconds, minWordsForLLM, thinkingEffort, effortByProvider
        case fastMode, fastModeByProvider, openRouterRoutingByModel
        /// Removed setting, still read from older stored configs.
        case disableThinking
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.beforeModelChoice
        kind = try c.decodeIfPresent(LLMProviderKind.self, forKey: .kind) ?? d.kind
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        modelByProvider = try c.decodeIfPresent([String: String].self, forKey: .modelByProvider) ?? d.modelByProvider
        serverWithoutModel = try c.decodeIfPresent(String.self, forKey: .serverWithoutModel)
        cliPaths = try c.decodeIfPresent([String: String].self, forKey: .cliPaths) ?? d.cliPaths
        apiKeyRef = try c.decodeIfPresent(String.self, forKey: .apiKeyRef) ?? d.apiKeyRef
        keyRefByServer = try c.decodeIfPresent([String: String].self, forKey: .keyRefByServer) ?? [:]
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? d.temperature
        timeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
        minWordsForLLM = try c.decodeIfPresent(Int.self, forKey: .minWordsForLLM) ?? d.minWordsForLLM
        effortByProvider = try c.decodeIfPresent([String: ThinkingEffort].self, forKey: .effortByProvider) ?? [:]
        fastMode = try c.decodeIfPresent(Bool.self, forKey: .fastMode) ?? d.fastMode
        fastModeByProvider = try c.decodeIfPresent([String: Bool].self, forKey: .fastModeByProvider) ?? [:]
        openRouterRoutingByModel = try c.decodeIfPresent([String: OpenRouterRouting].self, forKey: .openRouterRoutingByModel) ?? [:]
        // Migrates the old on/off switch: thinking disabled becomes effort off.
        if let effort = try c.decodeIfPresent(ThinkingEffort.self, forKey: .thinkingEffort) {
            thinkingEffort = effort
        } else if let disabled = try c.decodeIfPresent(Bool.self, forKey: .disableThinking) {
            thinkingEffort = disabled ? .off : .high
        } else {
            thinkingEffort = d.thinkingEffort
        }
        // Only the exact former built-in Groq preset is migrated. Custom URLs
        // and credential references remain untouched.
        if kind == .openAICompatible, baseURL == LLMProviderKind.groq.defaultBaseURL,
           apiKeyRef == LLMProviderKind.groq.keyRef {
            kind = .groq
            baseURL = LLMProviderKind.openAICompatible.defaultBaseURL
            apiKeyRef = LLMProviderKind.openAICompatible.keyRef
        }
    }

    /// Endpoint actually used: the editable one for a local server, the provider's own for cloud.
    public var endpoint: URL? {
        guard kind != .appleIntelligence && kind != .none && !kind.isCLI else { return nil }
        return URL(string: kind.isCloud ? kind.defaultBaseURL : baseURL)
    }

    /// Keychain account holding the key for the selected provider.
    public var keyRef: String { kind == .appleIntelligence || kind == .none || kind.isCLI ? "" : (kind.isCloud ? kind.keyRef : apiKeyRef) }

    /// Executable for the selected CLI provider: the stored path, else wherever it is installed.
    public var cliExecutable: String? {
        guard let tool = kind.cliTool else { return nil }
        if let stored = cliPaths[kind.rawValue], FileManager.default.isExecutableFile(atPath: stored) { return stored }
        return tool.locate()
    }

    /// Refinement cannot run until the user chooses a model.
    public var needsModel: Bool {
        guard kind.isCloud || kind == .openAICompatible, model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return kind.isCloud || baseURL != serverWithoutModel
    }

    /// Marks a server that settings saved before AD-284 use without a model.
    mutating func keepServerWithoutModel() {
        if (kind == .openAICompatible ? model : modelByProvider[LLMProviderKind.openAICompatible.rawValue]) == "" {
            serverWithoutModel = baseURL
        }
    }

    private static func serverKey(_ baseURL: String) -> String { "\(LLMProviderKind.openAICompatible.rawValue) \(baseURL)" }

    public static var serverKeyRef: String { "llm.custom" }
    public static var namedServers: [EndpointPreset] { EndpointPreset.llm }

    /// A cloud provider's key belongs to that provider's own address.
    public var ownsServerKey: Bool {
        guard let provider = LLMProviderKind.allCases.first(where: { $0.isCloud && $0.keyRef == apiKeyRef }) else { return true }
        return OwnServerID.of(provider.defaultBaseURL) == OwnServerID.of(baseURL)
    }

    /// Changes to another server, with the model last used there or none.
    public mutating func select(_ server: EndpointPreset) {
        guard server.baseURL != baseURL else { return }
        modelByProvider[Self.serverKey(baseURL)] = model
        changeServer(to: server.baseURL)
        model = modelByProvider[Self.serverKey(baseURL)] ?? ""
    }

    /// Switches provider, remembering the model chosen for the one being left. A provider
    /// chosen for the first time has none.
    public mutating func select(_ newKind: LLMProviderKind) {
        guard newKind != kind else { return }
        modelByProvider[kind.rawValue] = model
        effortByProvider[kind.rawValue] = thinkingEffort
        fastModeByProvider[kind.rawValue] = fastMode
        kind = newKind
        model = modelByProvider[newKind.rawValue] ?? ""
        thinkingEffort = effortByProvider[newKind.rawValue] ?? .off
        fastMode = fastModeByProvider[newKind.rawValue] ?? false
        if newKind == .openAICompatible, baseURL.isEmpty { changeServer(to: newKind.defaultBaseURL) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encode(model, forKey: .model)
        try c.encode(modelByProvider, forKey: .modelByProvider)
        try c.encodeIfPresent(serverWithoutModel, forKey: .serverWithoutModel)
        try c.encode(cliPaths, forKey: .cliPaths)
        try c.encode(apiKeyRef, forKey: .apiKeyRef)
        try c.encode(keyRefByServer, forKey: .keyRefByServer)
        try c.encode(temperature, forKey: .temperature)
        try c.encode(timeoutSeconds, forKey: .timeoutSeconds)
        try c.encode(minWordsForLLM, forKey: .minWordsForLLM)
        try c.encode(thinkingEffort, forKey: .thinkingEffort)
        try c.encode(effortByProvider, forKey: .effortByProvider)
        try c.encode(fastMode, forKey: .fastMode)
        try c.encode(fastModeByProvider, forKey: .fastModeByProvider)
        try c.encode(openRouterRoutingByModel, forKey: .openRouterRoutingByModel)
    }

    public var engineLabel: String {
        switch kind {
        case .appleIntelligence: return "Apple Intelligence"
        case .none: return String(localized: "Off", bundle: .module)
        case .openAICompatible: return "\(endpoint?.host ?? baseURL) · \(model)"
        case .claudeCode, .codex: return "\(kind.title) · \(model.isEmpty ? String(localized: "default model", bundle: .module) : model)"
        default: return "\(kind.title) · \(model)"
        }
    }

    /// Who serves refinement: a known local server by name, a custom
    /// server by host, otherwise the provider's compact title.
    public var providerDisplayName: String {
        guard kind == .openAICompatible else { return kind.shortTitle }
        let host = endpoint?.host ?? baseURL
        let normalized = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if let preset = EndpointPreset.llm.first(where: {
            $0.name != "Custom" && $0.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) == normalized
        }) {
            return preset.name.replacingOccurrences(of: " (local)", with: "")
        }
        return host.isEmpty ? kind.title : host
    }

    /// Readable model name; the raw ID stays in `engineLabel`.
    public var modelDisplayName: String {
        if model.trimmingCharacters(in: .whitespaces).isEmpty { return kind.isCLI ? String(localized: "Default model", bundle: .module) : "" }
        return Self.readableModelName(model)
    }

    /// Provider plus readable model, for summaries such as Home.
    public var displayName: String {
        switch kind {
        case .appleIntelligence, .none: return kind.title
        default:
            let name = modelDisplayName
            return name.isEmpty ? providerDisplayName : "\(providerDisplayName) · \(name)"
        }
    }

    /// Turns a provider model ID into a readable name without a catalogue:
    /// `google/gemma-4-26b-a4b-qat` → `Gemma 4 26B A4B QAT`,
    /// `claude-haiku-4-5-20251001` → `Claude Haiku 4.5`. Mixed-case IDs and
    /// IDs that yield nothing readable are returned unchanged.
    public static func readableModelName(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        guard !base.isEmpty, base == base.lowercased() else { return base.isEmpty ? trimmed : base }
        var tokens = base.split(whereSeparator: { "-_: ".contains($0) }).map(String.init)
        // Release dates and floating tags identify a snapshot, not the model:
        // `20251001`, `2024-08-06`, `0528` and `latest`.
        func isDigits(_ token: String, _ count: Int) -> Bool { token.count == count && token.allSatisfy(\.isNumber) }
        while tokens.count > 1 {
            if let last = tokens.last, last == "latest" || isDigits(last, 8) {
                tokens.removeLast()
            } else if tokens.count > 3, isDigits(tokens[tokens.count - 3], 4), isDigits(tokens[tokens.count - 2], 2),
                      isDigits(tokens[tokens.count - 1], 2) {
                tokens.removeLast(3)
            } else {
                break
            }
        }
        // OpenAI writes its reasoning series in lower case with hyphens: o3-mini, o4-mini.
        if let first = tokens.first, first.range(of: #"^o\d+$"#, options: .regularExpression) != nil {
            return tokens.joined(separator: "-")
        }
        // Split major-minor versions such as `4-5` back into `4.5`.
        var merged: [String] = []
        for token in tokens {
            if let previous = merged.last, previous.count == 1, previous.allSatisfy(\.isNumber),
               token.count == 1, token.allSatisfy(\.isNumber) {
                merged[merged.count - 1] = "\(previous).\(token)"
            } else {
                merged.append(token)
            }
        }
        let acronyms: Set<String> = ["gpt", "oss", "qat", "mlx", "gguf", "awq", "it", "asr", "tts", "vl", "moe", "glm",
                                     "fp8", "fp16", "bf16", "gptq", "lfm2"]
        // Brands whose own spelling is not plain capitalization.
        let brands = ["deepseek": "DeepSeek", "qwq": "QwQ", "chatgpt": "ChatGPT", "openai": "OpenAI",
                      "minimax": "MiniMax", "smollm": "SmolLM", "smollm2": "SmolLM2", "smollm3": "SmolLM3",
                      "internlm": "InternLM", "internlm2": "InternLM2", "internlm3": "InternLM3", "llava": "LLaVA",
                      "olmo": "OLMo", "exaone": "EXAONE", "xai": "xAI"]
        func word(_ token: String) -> String {
            if let brand = brands[token] { return brand }
            if acronyms.contains(token) { return token.uppercased() }
            // Parameter counts (26b, 1.5b, 270m), mixtures (8x7b), active-expert
            // tags (a4b, e4b) and expert counts (16e).
            if token.range(of: #"^(\d+(\.\d+)?|\d+x\d+(\.\d+)?|[a-z]\d+(\.\d+)?)[bmkte]$"#, options: .regularExpression) != nil {
                return token.uppercased().replacingOccurrences(of: "X", with: "x")
            }
            if token.range(of: #"^[a-z]+\d+(\.\d+)?$"#, options: .regularExpression) != nil
                || token.range(of: #"^[a-z]+$"#, options: .regularExpression) != nil {
                return token.prefix(1).uppercased() + token.dropFirst()
            }
            return token
        }
        var words: [String] = []
        for token in merged {
            let next = word(token)
            // GPT joins its version or variant with a hyphen: GPT-4.1, GPT-OSS, ChatGPT-4o.
            if let last = words.last, last == "GPT" || last == "ChatGPT" {
                words[words.count - 1] = "\(last)-\(next)"
            } else {
                words.append(next)
            }
        }
        let name = words.joined(separator: " ")
        return name.isEmpty ? trimmed : name
    }
}

/// One-click endpoint presets shown in Settings. Keys are never stored here.
public struct EndpointPreset: Identifiable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let baseURL: String
    public let keyRef: String

    /// Local / self-hosted servers for the OpenAI-compatible kind.
    public static let llm: [EndpointPreset] = [
        .init(name: String(localized: "LM Studio (local)", bundle: .module), baseURL: LLMProviderKind.openAICompatible.defaultBaseURL,
              keyRef: LLMProviderKind.openAICompatible.keyRef),
        .init(name: String(localized: "Ollama (local)", bundle: .module), baseURL: "http://localhost:11434/v1", keyRef: "llm.ollama"),
        .init(name: String(localized: "Custom", bundle: .module), baseURL: "http://localhost:8000/v1", keyRef: "llm.custom"),
    ]

    /// Curated file-transcription APIs. OpenRouter rates vary by model and
    /// billing unit; its preset deliberately does not quote an hourly price.
    public struct Speech: Identifiable, Sendable, Equatable {
        public var id: String { kind.rawValue }
        public let kind: ASRProviderKind
        public let name: String
        public let baseURL: String
        public let keyRef: String
        public let purpose: String
        public let price: String
        public let consoleURL: URL
        public let pricingURL: URL
    }

    public static let asr: [Speech] = [
        .init(kind: .soniox, name: "Soniox", baseURL: "https://api.soniox.com/v1",
              keyRef: "asr.soniox", purpose: "Value & mixed languages",
              price: NumberText.dollarsPerHour(0.10, estimated: true),
              consoleURL: URL(string: "https://console.soniox.com")!, pricingURL: URL(string: "https://soniox.com/pricing")!),
        .init(kind: .groq, name: "Groq", baseURL: "https://api.groq.com/openai/v1",
              keyRef: "asr.groq", purpose: "Speed & lowest cost",
              price: NumberText.dollarsPerHour(0.04),
              consoleURL: URL(string: "https://console.groq.com/keys")!, pricingURL: URL(string: "https://console.groq.com/docs/speech-to-text")!),
        .init(kind: .elevenLabs, name: "ElevenLabs", baseURL: "https://api.elevenlabs.io/v1",
              keyRef: "asr.elevenlabs", purpose: "Broad language coverage",
              price: NumberText.dollarsPerHour(0.20),
              consoleURL: URL(string: "https://elevenlabs.io/app/developers/api-keys")!, pricingURL: URL(string: "https://elevenlabs.io/pricing/api")!),
        .init(kind: .openAI, name: "OpenAI", baseURL: "https://api.openai.com/v1",
              keyRef: "asr.openai", purpose: "Names & technical vocabulary",
              price: NumberText.dollarsPerHour(0.27),
              consoleURL: URL(string: "https://platform.openai.com/api-keys")!, pricingURL: URL(string: "https://developers.openai.com/api/docs/pricing")!),
        .init(kind: .openRouter, name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1",
              keyRef: "llm.openrouter", purpose: "Choose a hosted speech model",
              price: String(localized: "Varies by model", bundle: .module),
              consoleURL: URL(string: "https://openrouter.ai/keys")!, pricingURL: URL(string: "https://openrouter.ai/models?output_modalities=transcription")!),
        .init(kind: .deepgram, name: "Deepgram", baseURL: "https://api.deepgram.com/v1",
              keyRef: "asr.deepgram", purpose: "Noisy audio & formatting",
              price: NumberText.dollarsPerHour(0.258),
              consoleURL: URL(string: "https://console.deepgram.com")!, pricingURL: URL(string: "https://deepgram.com/pricing")!),
        .init(kind: .assemblyAI, name: "AssemblyAI", baseURL: "https://api.assemblyai.com/v2",
              keyRef: "asr.assemblyai", purpose: "Batch accuracy & vocabulary",
              price: NumberText.dollarsPerHour(0.21...0.26),
              consoleURL: URL(string: "https://www.assemblyai.com/dashboard")!, pricingURL: URL(string: "https://www.assemblyai.com/pricing")!),
        .init(kind: .cartesia, name: "Cartesia", baseURL: "https://api.cartesia.ai",
              keyRef: "asr.cartesia", purpose: "File recognition with a chosen language",
              price: String(localized: "See pricing", bundle: .module),
              consoleURL: URL(string: "https://play.cartesia.ai/keys")!, pricingURL: URL(string: "https://www.cartesia.ai/pricing")!),
        .init(kind: .speechmatics, name: "Speechmatics", baseURL: "https://eu1.asr.api.speechmatics.com/v2",
              keyRef: "asr.speechmatics", purpose: "Batch recognition & custom vocabulary",
              price: NumberText.dollarsPerHour(0.75),
              consoleURL: URL(string: "https://portal.speechmatics.com")!, pricingURL: URL(string: "https://www.speechmatics.com/pricing")!),
        .init(kind: .xAI, name: "xAI", baseURL: "https://api.x.ai/v1",
              keyRef: "asr.xai", purpose: "Multilingual speech & keyterms",
              price: NumberText.dollarsPerHour(0.10),
              consoleURL: URL(string: "https://console.x.ai")!, pricingURL: URL(string: "https://docs.grok.com/developers/pricing")!),
        .init(kind: .mistral, name: "Mistral", baseURL: "https://api.mistral.ai/v1",
              keyRef: "asr.mistral", purpose: "Compact multilingual transcription",
              price: NumberText.dollarsPerHour(0.21),
              consoleURL: URL(string: "https://console.mistral.ai/api-keys")!, pricingURL: URL(string: "https://docs.mistral.ai/inference/pricing")!),
        .init(kind: .gemini, name: "Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta",
              keyRef: "asr.gemini", purpose: "Verbatim speech & vocabulary hints",
              price: NumberText.dollarsPerHour(0.19, estimated: true),
              consoleURL: URL(string: "https://aistudio.google.com/api-keys")!, pricingURL: URL(string: "https://aistudio.google.com/docs/pricing")!),
    ]

    public static let elevenLabsKeyRef = "asr.elevenlabs"
}

/// AD-142: where a stage ran, for the per-model statistics on Home. A custom
/// server counts as this Mac only at a loopback address.
enum ProviderLocation {
    static func isLoopback(_ baseURL: String) -> Bool {
        let host = (URL(string: baseURL)?.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return ["localhost", "127.0.0.1", "::1"].contains(host)
    }
}

extension ASRConfig {
    /// Speech recognized on this Mac rather than by an online service.
    public var runsOnThisMac: Bool {
        kind.isLocal || (kind == .openAICompatible && ProviderLocation.isLoopback(baseURL))
    }
}

extension LLMConfig {
    /// Refinement computed on this Mac. Subscription CLIs run here but send the
    /// text to their service, so they count as online.
    public var runsOnThisMac: Bool {
        kind == .appleIntelligence || (kind == .openAICompatible && ProviderLocation.isLoopback(baseURL))
    }
}

extension LogText {
    /// An engine's ID as the log may show it. A custom server's address, or a model that server names
    /// after a file, can say whose it is; this Mac and the built-in services stay readable. A fine-tuned
    /// model's name holds the organization it belongs to, so only the model it is based on stays.
    static func engine(_ id: String) -> String {
        let id = id.replacingOccurrences(of: "(^|[:/])(ft:[^:]+):.*", with: "$1$2", options: .regularExpression)
        let prefix = "openai-compatible:"
        guard id.hasPrefix(prefix) else { return id }
        let parts = id.dropFirst(prefix.count).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let host = parts[0], model = parts.count > 1 ? parts[1] : ""
        let known = ProviderLocation.isLoopback("http://\(host)") || LLMProviderKind.allCases.contains {
            URL(string: $0.defaultBaseURL)?.host == host
        }
        let isFile = model.hasPrefix("/") || model.hasPrefix("~") || model.contains("\\")
        return "\(prefix)\(known ? host : "custom")/\(isFile ? "file" : model)"
    }

    static func engine(_ config: LLMConfig) -> String {
        config.kind == .openAICompatible ? engine("openai-compatible:\(config.endpoint?.host ?? "?")/\(config.model)")
            : engine("\(config.kind.rawValue):\(config.model.isEmpty ? "default" : config.model)")
    }
}
