import Foundation

/// How a Claude model takes thinking and effort on the Messages API. The surface
/// changed with nearly every generation: the newest models reject
/// `thinking: disabled`, older ones reject `output_config.effort`, and Haiku 4.5
/// thinks only with a manual budget. Sending a field a model rejects costs a 400
/// and a minimal retry that runs at the model's own default depth, so the request
/// is shaped per model instead.
public struct AnthropicThinking: Sendable, Equatable {
    public enum Shape: Sendable, Equatable {
        /// No thinking control at all (Claude 3.5 and earlier).
        case none
        /// Manual `thinking: {type: enabled, budget_tokens}`: Claude 3.7 Sonnet,
        /// Sonnet 4 and 4.5, Opus 4 and 4.1, Haiku 4.5. Only Opus 4.5 also takes `effort`.
        case budget(effort: Bool)
        /// Adaptive thinking that runs only when asked for (`{type: adaptive}`);
        /// omitting it means no thinking. Opus and Sonnet 4.6 (no `xhigh`), Opus 4.7 and 4.8.
        case adaptiveOptIn(xhigh: Bool)
        /// Adaptive thinking on by default, with the model's own way to turn it off.
        case adaptiveDefault(off: Off)
    }

    /// How an adaptive-by-default model turns thinking off.
    public enum Off: Sendable, Equatable {
        /// `{type: disabled}`, accepted at effort `high` or below: Opus 5, Sonnet 5, Haiku 5.5.
        case disabled
        /// `{type: between_tools}`, Sonnet 5.5's replacement for `disabled`.
        case betweenTools
        /// Thinking cannot be turned off: Opus 5.5, Fable, Mythos and unknown newer
        /// models. The lowest effort is the fastest setting.
        case unavailable
    }

    public let shape: Shape

    public init(model: String) { shape = Self.shape(for: model) }

    /// Levels the model accepts, lowest first. Empty when it takes no control.
    public var levels: [ThinkingEffort] {
        switch shape {
        case .none: return []
        case .budget: return [.off, .low, .medium, .high]
        case .adaptiveOptIn(let xhigh): return xhigh ? [.off, .low, .medium, .high, .xhigh, .max] : [.off, .low, .medium, .high, .max]
        case .adaptiveDefault(.unavailable): return [.low, .medium, .high, .xhigh, .max]
        case .adaptiveDefault: return [.off, .low, .medium, .high, .xhigh, .max]
        }
    }

    /// Thinking budgets for the manual-budget models. Dictation answers are short,
    /// so the answer itself keeps the usual 2,048 tokens on top.
    static func budget(for effort: ThinkingEffort) -> Int {
        switch effort {
        case .off: return 0
        case .minimal, .low: return 1024
        case .medium: return 4096
        default: return 8192
        }
    }

    /// `max_tokens` covers thinking as well as the answer. Thinking-free requests
    /// keep the short cap; deeper effort gets room to think before answering, kept
    /// under the size at which non-streaming requests risk the provider's timeout.
    static func adaptiveMaxTokens(for effort: ThinkingEffort, answerTokens: Int = AnthropicRefiner.maxTokens) -> Int {
        let usual = switch effort {
        case .off, .minimal, .low: 4096
        case .medium: 8192
        case .high: 16_000
        default: 20_000
        }
        return min(usual + answerTokens - AnthropicRefiner.maxTokens, 21_000)
    }

    /// The thinking, effort and `max_tokens` fields for `effort`, already mapped to a
    /// level this model accepts. `answerTokens` is the cap without thinking.
    func fields(for requested: ThinkingEffort, answerTokens: Int) -> [String: Any] {
        guard let effort = requested.supported(in: levels) else { return ["max_tokens": answerTokens] }
        var fields: [String: Any] = [:]
        switch shape {
        case .none:
            fields["max_tokens"] = answerTokens
        case .budget(let takesEffort):
            if effort == .off {
                fields["max_tokens"] = answerTokens
            } else {
                let budget = Self.budget(for: effort)
                fields["thinking"] = ["type": "enabled", "budget_tokens": budget]
                fields["max_tokens"] = budget + answerTokens
            }
            if takesEffort { fields["output_config"] = ["effort": effort.levelName] }
        case .adaptiveOptIn:
            if effort == .off {
                fields["max_tokens"] = answerTokens
            } else {
                fields["thinking"] = ["type": "adaptive"]
                fields["max_tokens"] = Self.adaptiveMaxTokens(for: effort, answerTokens: answerTokens)
            }
            fields["output_config"] = ["effort": effort.levelName]
        case .adaptiveDefault(let off):
            if effort == .off {
                switch off {
                case .disabled: fields["thinking"] = ["type": "disabled"]
                case .betweenTools: fields["thinking"] = ["type": "between_tools"]
                case .unavailable: break  // unreachable: off is not among its levels
                }
                fields["max_tokens"] = answerTokens
            } else {
                fields["max_tokens"] = Self.adaptiveMaxTokens(for: effort, answerTokens: answerTokens)
            }
            fields["output_config"] = ["effort": effort.levelName]
        }
        return fields
    }

    /// Reads the family and version out of an ID such as `claude-haiku-4-5-20251001`,
    /// `claude-opus-5-5` or the older `claude-3-7-sonnet-20250219`.
    static func shape(for model: String) -> Shape {
        let tokens = model.lowercased().split(whereSeparator: { $0 == "-" || $0 == "." || $0 == "@" || $0 == ":" }).map(String.init)
        let families = ["opus", "sonnet", "haiku", "fable", "mythos"]
        guard let family = tokens.first(where: families.contains) else {
            return .adaptiveDefault(off: .unavailable)
        }
        if family == "fable" || family == "mythos" { return .adaptiveDefault(off: .unavailable) }
        // Version numbers are the short numeric tokens; dates are eight digits.
        let numbers = tokens.compactMap { $0.count <= 2 ? Int($0) : nil }
        guard let major = numbers.first else { return .adaptiveDefault(off: .unavailable) }
        let version = Double(major) + Double(numbers.dropFirst().first ?? 0) / 10
        switch family {
        case "opus":
            if version >= 5.5 { return .adaptiveDefault(off: .unavailable) }
            if version >= 5 { return .adaptiveDefault(off: .disabled) }
            if version >= 4.7 { return .adaptiveOptIn(xhigh: true) }
            if version >= 4.6 { return .adaptiveOptIn(xhigh: false) }
            if version >= 4.5 { return .budget(effort: true) }
            return version >= 4 ? .budget(effort: false) : .none
        case "sonnet":
            if version > 5.5 { return .adaptiveDefault(off: .unavailable) }
            if version == 5.5 { return .adaptiveDefault(off: .betweenTools) }
            if version >= 5 { return .adaptiveDefault(off: .disabled) }
            if version >= 4.6 { return .adaptiveOptIn(xhigh: false) }
            return version >= 3.7 ? .budget(effort: false) : .none
        default:  // haiku
            if version > 5.5 { return .adaptiveDefault(off: .unavailable) }
            if version >= 5 { return .adaptiveDefault(off: .disabled) }
            return version >= 4.5 ? .budget(effort: false) : .none
        }
    }
}
