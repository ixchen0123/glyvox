import Foundation

/// Reasoning controls on Cerebras and Groq, per model (their reasoning guides,
/// checked 2026-12-16). Both reject a `reasoning_effort` value the model does not
/// list and take no local-server `chat_template_kwargs`, so models missing from
/// this table get no reasoning field at all.
public struct HostedReasoning: Sendable {
    public let levels: [ThinkingEffort]
    /// How the reasoning is kept out of the message text.
    let hidesReasoning: Hiding

    enum Hiding: Sendable {
        /// Cerebras returns reasoning in its own field by default.
        case separateByDefault
        /// Groq: `include_reasoning: false` (gpt-oss rejects `reasoning_format`).
        case excludeReasoning
        /// Groq: `reasoning_format: hidden`.
        case hiddenFormat
    }

    public init?(provider: LLMProviderKind, model: String) {
        let off: [ThinkingEffort] = [.off, .low, .medium, .high]
        let oss: [ThinkingEffort] = [.low, .medium, .high]
        switch (provider, model) {
        case (.cerebras, "gpt-oss-120b"): (levels, hidesReasoning) = (oss, .separateByDefault)
        // Qwen's `high` is the model's own extra-high level.
        case (.cerebras, "qwen-3.8-27b"), (.cerebras, "gemma-4-31b"): (levels, hidesReasoning) = (off, .separateByDefault)
        case (.cerebras, "inkling-2-small"):
            (levels, hidesReasoning) = ([.off, .minimal, .low, .medium, .high, .xhigh], .separateByDefault)
        case (.cerebras, "zai-glm-5.3-flash"): (levels, hidesReasoning) = ([.low, .high, .max], .separateByDefault)
        case (.groq, "openai/gpt-oss-20b"), (.groq, "openai/gpt-oss-120b"): (levels, hidesReasoning) = (oss, .excludeReasoning)
        case (.groq, "qwen/qwen3.8-27b"): (levels, hidesReasoning) = (off, .hiddenFormat)
        case (.groq, "meta-models/muse-spark-open"): (levels, hidesReasoning) = (oss + [.xhigh], .excludeReasoning)
        default: return nil
        }
    }

    /// The fields to add to a chat-completions body for `effort`.
    func fields(for effort: ThinkingEffort) -> [String: Any] {
        guard let level = effort.supported(in: levels) else { return [:] }
        var fields: [String: Any] = ["reasoning_effort": level == .off ? "none" : level.rawValue]
        switch hidesReasoning {
        case .separateByDefault: break
        case .excludeReasoning: fields["include_reasoning"] = false
        case .hiddenFormat: fields["reasoning_format"] = "hidden"
        }
        return fields
    }
}
