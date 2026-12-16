import Foundation

/// Gemini's thinking control per model (ai.google.dev thinking guide, checked
/// 2026-12-16). Gemini 2.5 takes a token `thinkingBudget` (0 turns it off on Flash
/// and Flash-Lite; Pro always thinks). Gemini 3 and 4 take a `thinkingLevel` and
/// cannot turn thinking off: Flash-Lite and Flash before 3.8 go down to `minimal`,
/// later Flash, Pro and Gemini 4 start at `low`, and Neon and Hydrogen add `xhigh`.
/// The two fields together are a 400, so a request carries one or the other.
/// Sampling is left at its default from Gemini 3 on: 3.6 ignores `temperature` and
/// later generations reject it.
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

    public init(model: String) { shape = Self.shape(for: model) }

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
        var id = model.lowercased()
        for prefix in ["models/", "google/"] where id.hasPrefix(prefix) { id.removeFirst(prefix.count) }
        let tokens = id.split(separator: "-").map(String.init)
        guard tokens.first == "gemini" else { return .none }
        if tokens.contains(where: { ["tts", "image", "audio", "live", "embedding"].contains($0) }) { return .none }
        let low: [ThinkingEffort] = [.low, .medium, .high]
        let minimal: [ThinkingEffort] = [.minimal, .low, .medium, .high]
        // Aliases such as gemini-flash-latest move between models; every current model
        // takes low to high.
        guard tokens.count > 1, let version = Double(tokens[1]) else { return .level(low) }
        let variant = Set(tokens.dropFirst(2))
        switch version {
        case ..<2.5: return .none
        case ..<3: return .budget(canDisable: !variant.contains("pro"))
        case ..<4:
            if variant.contains("lite") { return .level(minimal) }
            if variant.contains("flash") { return .level(version < 3.8 ? minimal : low) }
            return .level(low)
        default:
            if !variant.isDisjoint(with: ["neon", "hydrogen"]) { return .level(low + [.xhigh]) }
            return .level(low)
        }
    }
}
