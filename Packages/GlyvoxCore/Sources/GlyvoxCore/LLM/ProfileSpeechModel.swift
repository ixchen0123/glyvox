import Foundation

/// A profile remembers only its speech engine selection. Language, script and
/// credentials remain shared; a custom server retains its endpoint and key reference.
public struct ProfileSpeechModel: Codable, Sendable, Equatable, Hashable {
    public let kind: ASRProviderKind
    public let model: String
    public let baseURL: String?
    public let apiKeyRef: String?

    public init(config: ASRConfig) {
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
        kind = try c.decode(ASRProviderKind.self, forKey: .kind)
        let saved = try c.decode(String.self, forKey: .model)
        // Only versions before AD-289 bound OpenRouter without naming a model; they ran this one.
        let isBlank = saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        model = kind == .openRouter && isBlank ? "openai/whisper-1" : saved
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
        apiKeyRef = try c.decodeIfPresent(String.self, forKey: .apiKeyRef)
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
            config.baseURL = baseURL ?? appDefault.baseURL
            config.apiKeyRef = apiKeyRef ?? appDefault.apiKeyRef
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
