import Foundation

/// The reasoning levels each refinement provider accepts for a model, shared by
/// Settings (which levels to offer) and the refiners (which fields to send), so
/// the picker never offers a level the request cannot express.
public enum ReasoningSupport {
    /// Levels lowest first; empty when the model takes no reasoning control. A level
    /// list without `.off` means the model always reasons and its lowest level is fastest.
    /// CLI providers report their own levels through `CLIModelInfo`.
    public static func efforts(for kind: LLMProviderKind, model: String) -> [ThinkingEffort] {
        switch kind {
        case .anthropic: return AnthropicThinking(model: model).levels
        case .openAI: return OpenAIReasoning.levels(for: model)
        case .gemini: return GeminiThinking(model: model).levels
        case .openRouter: return OpenRouterReasoning.levels(for: model)
        case .cerebras, .groq: return HostedReasoning(provider: kind, model: model)?.levels ?? []
        case .openAICompatible: return ThinkingEffort.standard
        case .claudeCode: return CLIRefiner.Tool.claudeCode.effortSuggestions
        case .codex: return CLIRefiner.Tool.codex.effortSuggestions
        case .appleIntelligence, .none: return []
        }
    }
}
