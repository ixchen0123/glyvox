import Foundation

/// A profile remembers only its speech engine selection. Language, script and
/// credentials remain shared; a custom server retains its endpoint and key reference.
public struct ProfileSpeechModel: Codable, Sendable, Equatable, Hashable {
    public let kind: ASRProviderKind
    public let model: String
    public let baseURL: String?
    public let apiKeyRef: String?
    /// The binding of an engine only a newer version has. It reads as an unavailable model, so
    /// dictation asks for another one, and is written back as it was until the user picks it.
    private let newerBinding: RawJSON?

    private enum CodingKeys: String, CodingKey { case kind, model, baseURL, apiKeyRef }

    public init(config: ASRConfig) {
        newerBinding = nil
        kind = config.kind
        switch kind {
        case .qwen3: model = config.qwen3Model
        case .cohere: model = config.cohereModel
        case .whisperKit: model = config.whisperModel
        case .apple, .parakeet, .fireRed, .senseVoice, .senseVoiceMultilingual, .orukeet, .haasJa: model = ""
        default: model = config.speechModelID
        }
        baseURL = kind == .openAICompatible ? config.baseURL : nil
        apiKeyRef = kind == .openAICompatible ? config.apiKeyRef : nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let savedKind = try c.decode(String.self, forKey: .kind)
        guard let known = ASRProviderKind(rawValue: savedKind) else {
            newerBinding = try RawJSON(from: decoder)
            kind = .transcribeCpp
            model = savedKind
            baseURL = nil
            apiKeyRef = nil
            return
        }
        newerBinding = nil
        kind = known
        let saved = try c.decode(String.self, forKey: .model)
        // Only versions before AD-289 bound OpenRouter without naming a model, and versions before
        // AD-344 a provider with a single one; they ran these. A binding made now always names its model.
        let isBlank = saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        model = (isBlank ? ASRConfig.soleModelsBefore[kind] ?? (kind == .openRouter ? "openai/whisper-1" : nil) : nil) ?? saved
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
        apiKeyRef = try c.decodeIfPresent(String.self, forKey: .apiKeyRef)
    }

    public func encode(to encoder: Encoder) throws {
        if let newerBinding { return try newerBinding.encode(to: encoder) }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(model, forKey: .model)
        try c.encodeIfPresent(baseURL, forKey: .baseURL)
        try c.encodeIfPresent(apiKeyRef, forKey: .apiKeyRef)
    }

    public func applying(to appDefault: ASRConfig) -> ASRConfig {
        var config = appDefault
        config.select(kind)
        switch kind {
        case .qwen3: config.qwen3Model = model
        case .cohere: config.cohereModel = model
        case .whisperKit: config.whisperModel = model
        case .apple, .parakeet, .fireRed, .senseVoice, .senseVoiceMultilingual, .orukeet, .haasJa: break
        default:
            config.model = model
            if kind == .elevenLabs { config.elevenLabsModel = model }
        }
        if kind == .openAICompatible {
            if let baseURL { config.changeServer(to: baseURL) }
            if let apiKeyRef { config.apiKeyRef = apiKeyRef }
        }
        return config
    }

    /// Never silently substitute a catalogue default for a retired binding. A cloud model
    /// that is not listed is sent as saved, like the app default (AD-289).
    public var unavailableReason: String? {
        if (kind == .transcribeCpp && GGUFModelCatalog.model(model) == nil) ||
            (kind == .fluidAudio && CoreMLSpeechModelCatalog.model(model) == nil) {
            return String(localized: "This profile's speech model is no longer available. Choose another model or Use App Default in Profiles.", bundle: .module)
        }
        return nil
    }
}
