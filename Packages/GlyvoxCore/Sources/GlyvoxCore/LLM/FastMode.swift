import Foundation

/// Fast mode (AD-168): the same model on the provider's faster, pricier tier. Each
/// provider names it differently; requests and Settings both read this table, so
/// the switch is offered exactly where a request carries the field. The models are the
/// ones each provider lists (checked 2026-12-24), never a guess from a version number:
/// a newer model joins once its provider lists it.
///
/// - Anthropic: top-level `speed: "fast"` on Claude Opus 5.5 and Fable/Mythos 5.2.
///   Opus 5.6 has it only on Google Cloud, Opus 5 needs a beta header and granted
///   access, and other models reject it
///   (platform.claude.com/docs/en/build-with-claude/fast-mode, Availability).
/// - OpenAI: `service_tier: "priority"`, the same as `fast`, on the models with a Fast
///   price (developers.openai.com/api/docs/pricing). Fine-tuned models have none.
/// - OpenRouter: `service_tier: "priority"` on every model: it routes to a fast
///   endpoint when the model has one and otherwise serves, and bills, a standard one.
/// - Gemini: top-level `service_tier: "priority"` on the models the priority guide for
///   generateContent lists, for paid Tier 2 and 3 projects
///   (aistudio.google.com/docs/priority-inference?generate-content=true).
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
    /// 429 (the fast tier's own rate limit), 529 (Anthropic's answer when the tier has no
    /// capacity left), 403 (an account or workspace that may not use the tier) and 400
    /// (an account the tier is not offered to).
    static let refusals: Set<Int> = [400, 403, 429, 529]

    /// A refusal of the account is remembered briefly, so the next dictations go straight to
    /// standard speed instead of paying a round trip. A limit or a full tier passes by itself.
    static func isLasting(_ status: Int) -> Bool { status == 400 || status == 403 }

    /// Scope of a remembered refusal: one endpoint, model and credential.
    static func refusalKey(endpoint: URL, wire: String, model: String, apiKey: String?) throws -> RefinerCompatibility.Key {
        try RefinerCompatibility.Key(endpoint: endpoint, wire: wire + "+fast", model: model, options: [:], apiKey: apiKey)
    }

    /// Family, major and minor version.
    private static let anthropicModels: Set<String> = ["opus-5-5", "fable-5-2", "mythos-5-2"]

    static func anthropicSupports(_ model: String) -> Bool {
        let tokens = model.lowercased().split(whereSeparator: { $0 == "-" || $0 == "." || $0 == "@" || $0 == ":" }).map(String.init)
        guard let family = tokens.first(where: ["opus", "fable", "mythos"].contains) else { return false }
        let numbers = tokens.compactMap { $0.count <= 2 ? Int($0) : nil }
        guard let major = numbers.first else { return false }
        return anthropicModels.contains("\(family)-\(major)-\(numbers.dropFirst().first ?? 0)")
    }

    /// GPT-5.3-Codex has a Fast price too, but no Chat Completions, the endpoint Glyvox calls.
    private static let openAIModels: Set<String> = [
        "gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna",
        "gpt-6.3-astra-healthcare", "gpt-6.2-astra-healthcare", "gpt-6.2-sol-healthcare", "gpt-6.1-sol-healthcare",
        "gpt-6.1-terra-healthcare", "gpt-6-astra-healthcare", "gpt-6-luna-healthcare",
        "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna", "gpt-5.5", "gpt-5.4", "gpt-5.4-mini", "gpt-5.2", "gpt-5.1",
        "gpt-4.1", "gpt-4.1-mini", "gpt-4o", "gpt-4o-mini",
    ]

    static func openAISupports(_ model: String) -> Bool {
        var id = model.lowercased()
        if id.hasPrefix("ft:") { return false }  // fine-tuned models have no fast tier
        if let slash = id.lastIndex(of: "/") { id = String(id[id.index(after: slash)...]) }
        // A dated snapshot, such as gpt-5.1-2025-11-13, is the same model.
        if let date = id.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) { id.removeSubrange(date) }
        return openAIModels.contains(id)
    }

    /// The guide's list, then the aliases, which move between current models, then three
    /// retired IDs Google answers with a listed model (`GeminiModelID.routed`). Of
    /// Gemini 2.5 the guide lists only Flash-Lite, so the other two have no switch.
    private static let geminiModels: Set<String> = [
        "gemini-helium", "gemini-4-carbon", "gemini-4-neon", "gemini-4-hydrogen",
        "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite",
        "gemini-3.1-pro-preview", "gemini-3-flash-preview", "gemini-2.5-flash-lite",
        "gemini-flash-latest", "gemini-flash-lite-latest", "gemini-pro-latest",
        "gemini-3.5-flash", "gemini-3.7-flash", "gemini-4-argon",
    ]

    static func geminiSupports(_ model: String) -> Bool {
        geminiModels.contains(GeminiModelID.bare(model))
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
