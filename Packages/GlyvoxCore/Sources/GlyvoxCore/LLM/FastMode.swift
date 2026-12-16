import Foundation

/// Fast mode (AD-168): the same model on the provider's faster, pricier tier. Each
/// provider names it differently; requests and Settings both read this table, so
/// the switch is offered exactly where a request carries the field.
///
/// - Anthropic: top-level `speed: "fast"` on Claude Opus 5.5 and Fable/Mythos 5.2
///   (Opus 5 needs a beta header and granted access; other models reject it).
/// - OpenAI: `service_tier: "priority"` (the tier OpenAI now calls Fast) on GPT-4o,
///   GPT-4.1 and GPT-5 or later, except nano and pro; o-series and fine-tunes have none.
/// - OpenRouter: `service_tier: "priority"` on every model: it routes to a fast
///   endpoint when the model has one and otherwise serves, and bills, a standard one.
/// - Gemini: top-level `service_tier: "priority"` from Gemini 3 and on 2.5 Flash-Lite,
///   for paid Tier 2 and 3 projects.
/// - Claude Code and Codex: the installed CLI's own catalogue says which models take
///   it (`CLIModelInfo.supportsFastMode`).
/// - Groq (enterprise only), Cerebras (private preview), local servers and Apple
///   Intelligence: none.
public enum FastMode {
    public struct Field: Equatable, Sendable {
        public let key: String
        public let value: String
    }

    /// The request field that asks for the fast tier, or nil when the model has none.
    public static func field(for kind: LLMProviderKind, model: String) -> Field? {
        switch kind {
        case .anthropic: return anthropicSupports(model) ? Field(key: "speed", value: "fast") : nil
        case .openAI: return openAISupports(model) ? Field(key: "service_tier", value: "priority") : nil
        case .openRouter: return Field(key: "service_tier", value: "priority")
        case .gemini: return geminiSupports(model) ? Field(key: "service_tier", value: "priority") : nil
        case .openAICompatible, .cerebras, .groq, .claudeCode, .codex, .appleIntelligence, .none: return nil
        }
    }

    /// Whether an API provider's model takes fast mode. CLIs answer through their catalogue.
    public static func isAvailable(for kind: LLMProviderKind, model: String) -> Bool {
        field(for: kind, model: model) != nil
    }

    /// Statuses after which a fast request is sent once more at standard speed:
    /// 429 (the fast tier's own rate limit), 403 (an account or workspace that may
    /// not use the tier) and 400 (an account the tier is not offered to).
    static let refusals: Set<Int> = [400, 403, 429]

    /// A refusal other than a rate limit is remembered briefly, so the next
    /// dictations go straight to standard speed instead of paying a round trip.
    static func isLasting(_ status: Int) -> Bool { status != 429 }

    /// Scope of a remembered refusal: one endpoint, model and credential.
    static func refusalKey(endpoint: URL, wire: String, model: String, apiKey: String?) throws -> RefinerCompatibility.Key {
        try RefinerCompatibility.Key(endpoint: endpoint, wire: wire + "+fast", model: model, options: [:], apiKey: apiKey)
    }

    static func anthropicSupports(_ model: String) -> Bool {
        let tokens = model.lowercased().split(whereSeparator: { $0 == "-" || $0 == "." || $0 == "@" || $0 == ":" }).map(String.init)
        guard let family = tokens.first(where: ["opus", "fable", "mythos"].contains) else { return false }
        let numbers = tokens.compactMap { $0.count <= 2 ? Int($0) : nil }
        guard let major = numbers.first else { return false }
        let version = Double(major) + Double(numbers.dropFirst().first ?? 0) / 10
        return version >= (family == "opus" ? 5.5 : 5.2)
    }

    static func openAISupports(_ model: String) -> Bool {
        var id = model.lowercased()
        if id.hasPrefix("ft:") { return false }  // fine-tuned models have no fast tier
        if let slash = id.lastIndex(of: "/") { id = String(id[id.index(after: slash)...]) }
        let tokens = id.split(separator: "-").map(String.init)
        guard tokens.first == "gpt", tokens.count > 1 else { return false }
        let excluded: Set<String> = ["nano", "pro", "oss", "chat", "search", "audio", "realtime", "image", "transcribe", "tts", "codex"]
        guard excluded.isDisjoint(with: tokens) else { return false }
        if tokens[1] == "4o" { return true }
        guard let version = Double(tokens[1]) else { return false }
        return version >= 4.1
    }

    static func geminiSupports(_ model: String) -> Bool {
        var id = model.lowercased()
        for prefix in ["models/", "google/"] where id.hasPrefix(prefix) { id.removeFirst(prefix.count) }
        let tokens = id.split(separator: "-").map(String.init)
        guard tokens.first == "gemini" else { return false }
        if tokens.contains(where: { ["tts", "image", "audio", "live", "embedding"].contains($0) }) { return false }
        // Aliases such as gemini-flash-latest follow current models, which all take it.
        guard tokens.count > 1, let version = Double(tokens[1]) else { return true }
        if version >= 3.1 { return true }
        // Gemini 3 itself: Flash only. 2.5: Flash-Lite only (not Flash or Pro).
        if version >= 3 { return tokens.contains("flash") }
        return version >= 2.5 && tokens.contains("lite")
    }
}

/// One request's fast mode: the field it carries, and where a refusal of that
/// field is remembered. The fast field rides only on the full request; the
/// minimal compatibility retry never carries it.
struct FastRequest: Sendable {
    /// Nil when fast mode is off, the model has no fast tier, or the provider
    /// recently refused it for this endpoint, model and key.
    let field: FastMode.Field?
    private let key: RefinerCompatibility.Key?

    init(enabled: Bool, kind: LLMProviderKind, model: String, endpoint: URL, wire: String,
         apiKey: String?, compatibility: RefinerCompatibility) async throws {
        guard enabled, let field = FastMode.field(for: kind, model: model) else {
            self.field = nil
            self.key = nil
            return
        }
        let key = try FastMode.refusalKey(endpoint: endpoint, wire: wire, model: model, apiKey: apiKey)
        self.key = key
        self.field = await compatibility.prefersMinimal(key) ? nil : field
    }

    func adding(to payload: [String: Any]) -> [String: Any] {
        guard let field else { return payload }
        var payload = payload
        payload[field.key] = field.value
        return payload
    }

    /// Whether a response to the fast request is the provider turning fast mode
    /// down, so the same request is worth sending once at standard speed.
    func isRefusal(_ status: Int) -> Bool {
        field != nil && FastMode.refusals.contains(status)
    }

    /// Remembers a lasting refusal once the standard request it fell back to succeeded.
    func remember(refusal status: Int?, in compatibility: RefinerCompatibility) async {
        guard let status, let key, FastMode.isLasting(status) else { return }
        await compatibility.recordSuccess(key)
    }
}
