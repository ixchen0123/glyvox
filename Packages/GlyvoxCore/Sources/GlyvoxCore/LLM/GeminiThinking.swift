import Foundation

/// Gemini model IDs as Google's own API reads them.
enum GeminiModelID {
    /// Retired IDs Google still accepts and answers with a newer model, at that model's
    /// rates and with its request fields (the deprecations page, checked 2026-12-24).
    /// OpenRouter chooses its own hosts, so this holds only for the direct API.
    static let routed = [
        "gemini-2.5-pro": "gemini-3.8-flash",
        "gemini-2.5-flash": "gemini-3.5-flash-lite",
        "gemini-3.5-flash": "gemini-3.6-flash",
        "gemini-3.7-flash": "gemini-3.8-flash",
        "gemini-4-argon": "gemini-4-carbon",
    ]

    /// The ID without a path prefix, in lower case.
    static func bare(_ model: String) -> String {
        var id = model.lowercased()
        for prefix in ["models/", "google/"] where id.hasPrefix(prefix) { id.removeFirst(prefix.count) }
        return id
    }

    /// The model that answers a request for `model`.
    static func answering(_ model: String) -> String {
        let id = bare(model)
        return routed[id] ?? id
    }
}

/// Gemini's thinking control per model (the generateContent thinking guide at
/// aistudio.google.com/docs/thinking, checked 2026-12-24). Gemini 2.5 takes a token
/// `thinkingBudget` (0 turns it off on Flash and Flash-Lite; Pro always thinks); on
/// Google's API only 2.5 Flash-Lite still answers itself. Gemini 3 and 4 take a
/// `thinkingLevel` and cannot turn thinking off: Helium, Flash-Lite and Flash before
/// 3.7 go down to `minimal`, later Flash, Pro and the rest of Gemini 4 start at `low`,
/// and Helium, Neon and Hydrogen add `xhigh`. The two fields together are a 400, so a
/// request carries one or the other. Sampling is left at its default from Gemini 3 on:
/// newer models ignore `temperature` or have removed it.
public struct GeminiThinking: Sendable {
    public enum Shape: Equatable, Sendable {
        /// No thinking control (Gemma, Gemini before 2.5, audio and image models).
        case none
        /// Gemini 2.5: a token budget, where 0 turns thinking off when `canDisable`.
        case budget(canDisable: Bool)
        /// Gemini 3 and later: a named level from this list.
        case level([ThinkingEffort])
    }

    public let shape: Shape

    /// The controls on Google's own API, where a routed ID takes those of the model
    /// that answers it.
    public init(model: String) { self.init(answeredBy: GeminiModelID.answering(model)) }

    /// The controls of exactly this model.
    init(answeredBy model: String) { shape = Self.shape(for: model) }

    public var levels: [ThinkingEffort] {
        switch shape {
        case .none: return []
        case .budget(let canDisable): return (canDisable ? [.off] : []) + [.low, .medium, .high]
        case .level(let levels): return levels
        }
    }

    /// Whether the request may carry `temperature`.
    public var takesTemperature: Bool {
        if case .level = shape { return false }
        return true
    }

    /// The `thinkingConfig` object for `effort`, or nil to send none.
    public func thinkingConfig(for effort: ThinkingEffort) -> [String: Any]? {
        guard let level = effort.supported(in: levels) else { return nil }
        switch shape {
        case .none: return nil
        case .budget: return ["thinkingBudget": Self.budget(for: level)]
        case .level: return ["thinkingLevel": level.rawValue]
        }
    }

    static func budget(for level: ThinkingEffort) -> Int {
        switch level {
        case .off: return 0
        case .minimal, .low: return 1024
        case .medium: return 4096
        default: return 8192
        }
    }

    static func shape(for model: String) -> Shape {
        let tokens = GeminiModelID.bare(model).split(separator: "-").map(String.init)
        guard tokens.first == "gemini" else { return .none }
        if tokens.contains(where: { ["tts", "image", "audio", "live", "embedding"].contains($0) }) { return .none }
        let low: [ThinkingEffort] = [.low, .medium, .high]
        let minimal: [ThinkingEffort] = [.minimal, .low, .medium, .high]
        if tokens.count > 1, tokens[1] == "helium" { return .level(minimal + [.xhigh]) }
        // Aliases such as gemini-flash-latest move between models; every current model
        // takes low to high.
        guard tokens.count > 1, let version = Double(tokens[1]) else { return .level(low) }
        let variant = Set(tokens.dropFirst(2))
        switch version {
        case ..<2.5: return .none
        case ..<3: return .budget(canDisable: !variant.contains("pro"))
        case ..<4:
            if variant.contains("lite") { return .level(minimal) }
            if variant.contains("flash") { return .level(version < 3.7 ? minimal : low) }
            return .level(low)
        default:
            if !variant.isDisjoint(with: ["neon", "hydrogen"]) { return .level(low + [.xhigh]) }
            return .level(low)
        }
    }
}
