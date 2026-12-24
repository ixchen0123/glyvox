import Foundation

/// `reasoning_effort` per OpenAI model (checked against the model pages and the
/// reasoning guide at developers.openai.com on 2026-12-24). `/v1/models` reports no
/// reasoning capability, so this is a table: non-reasoning models (GPT-4.1, GPT-4o)
/// reject the field with a 400, the original GPT-5 takes `minimal` but not `none`,
/// GPT-5.1 adds `none`, 5.2 `xhigh`, 5.6 `max`, and GPT-6 Astra and the later Sol
/// models reject `none`.
public enum OpenAIReasoning {
    /// The levels a request may carry on Chat Completions, the endpoint Glyvox calls.
    /// GPT-6.3 Astra takes `max` only on the Responses API; the guide names `xhigh` as
    /// its highest level here. Later models get the same list until their pages say more.
    public static func levels(for model: String) -> [ThinkingEffort] {
        let levels = modelLevels(for: model)
        let tokens = Self.tokens(of: model)
        guard tokens.first == "gpt", tokens.count > 1, let version = Double(tokens[1]), version >= 6.3 else { return levels }
        return levels.filter { $0 != .max }
    }

    private static func tokens(of model: String) -> [String] {
        var id = model.lowercased()
        if id.hasPrefix("ft:") { id.removeFirst(3) }  // fine-tunes keep their base model's controls
        if let slash = id.lastIndex(of: "/") { id = String(id[id.index(after: slash)...]) }
        return id.split(separator: "-").map(String.init)
    }

    /// Every level the model has on any endpoint, which is what OpenRouter offers.
    static func modelLevels(for model: String) -> [ThinkingEffort] {
        let tokens = Self.tokens(of: model)
        guard let first = tokens.first else { return [] }
        // Chat snapshots and search models take no reasoning parameter.
        if tokens.contains("chat") || tokens.contains("search") || tokens.contains("audio") || tokens.contains("realtime") { return [] }
        // o1, o3, o4-mini: the o-series took low, medium and high.
        if first.count >= 2, first.hasPrefix("o"), Int(first.dropFirst()) != nil { return [.low, .medium, .high] }
        // The open-weight gpt-oss models (on OpenRouter) reason at low, medium or high.
        if first == "gpt", tokens.count > 1, tokens[1] == "oss" { return [.low, .medium, .high] }
        guard first == "gpt", tokens.count > 1, let version = Double(tokens[1]) else { return [] }
        let variant = tokens.count > 2 ? tokens[2] : ""
        let all: [ThinkingEffort] = [.off, .low, .medium, .high, .xhigh, .max]
        switch version {
        case ..<5: return []
        case ..<5.1: return [.minimal, .low, .medium, .high]
        case ..<5.2: return [.off, .low, .medium, .high]
        case ..<5.6: return [.off, .low, .medium, .high, .xhigh]
        case ..<6: return all
        default:
            // GPT-6: Astra never turns reasoning off; Sol stopped at 6.1; Terra and Luna
            // still took `none` at 6.1. Later or unnamed models start at low, which every
            // model accepts.
            let takesNone: Bool
            switch variant {
            case "sol": takesNone = version < 6.1
            case "terra", "luna": takesNone = version < 6.2
            default: takesNone = false
            }
            return takesNone ? all : Array(all.dropFirst())
        }
    }
}

/// OpenRouter translates its `reasoning` object for each upstream model, so the levels
/// follow the upstream family: Claude as on its own API, GPT with every level the model
/// has (its page lists `max` for GPT-6.3 Astra), and Gemini by the model named, since
/// Google's routing of retired IDs is not OpenRouter's (pages checked 2026-12-24). Other
/// families keep the standard levels; OpenRouter maps an unsupported level to the
/// nearest one, and providers ignore it for models that do not reason.
public enum OpenRouterReasoning {
    public static func levels(for model: String) -> [ThinkingEffort] {
        let id = model.lowercased()
        let name = id.split(separator: "/").last.map(String.init) ?? id
        if id.hasPrefix("anthropic/") || name.hasPrefix("claude") { return AnthropicThinking(model: name).levels }
        if id.hasPrefix("openai/") { return OpenAIReasoning.modelLevels(for: name) }
        if id.hasPrefix("google/gemini") || name.hasPrefix("gemini") { return GeminiThinking(answeredBy: name).levels }
        return ThinkingEffort.standard
    }
}
