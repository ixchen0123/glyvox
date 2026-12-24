import Foundation

/// A cloud refinement model its provider is retiring (AD-342), announced the way
/// `SpeechModelRetirement` announces speech models.
///
/// `all` is the only place with these dates. Check them against `source` before each
/// release. It lists models Glyvox can send (Chat Completions, Messages, generateContent)
/// whose provider states a day, including those retired since Glyvox first shipped, since a
/// saved choice may still name one. OpenRouter is absent: other hosts often keep serving a
/// model after its maker stops, and its pages state no day.
public struct RefinementModelRetirement: ModelRetirement, Equatable {
    public let kind: LLMProviderKind
    /// Every ID the source gives the model, dated snapshots included.
    public let models: [String]
    public let date: Date
    /// The model the provider answers with from that day on. Refinement keeps working and
    /// nobody has to choose again, so only Models and `glyvox doctor` mention these.
    public let replacement: String?
    public let source: URL
    public let checkedOn: Date

    /// Named as everywhere else in the app. A snapshot with a day of its own keeps its full
    /// ID, since its readable name is the one of the model that goes on.
    public var title: String {
        let isSnapshot = models[0].range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
        return isSnapshot ? models[0] : LLMConfig.readableModelName(models[0])
    }
    public var replacementTitle: String? { replacement.map(LLMConfig.readableModelName) }

    public static let all: [Self] = {
        let checked = day(2026, 12, 24)
        func openAI(_ date: Date, _ models: String...) -> Self {
            Self(kind: .openAI, models: models, date: date, replacement: nil,
                 source: URL(string: "https://developers.openai.com/api/docs/deprecations")!, checkedOn: checked)
        }
        func anthropic(_ date: Date, _ models: String...) -> Self {
            Self(kind: .anthropic, models: models, date: date, replacement: nil,
                 source: URL(string: "https://platform.claude.com/docs/en/about-claude/model-deprecations")!, checkedOn: checked)
        }
        /// Google's page also gives the earliest day it might retire other models. Those are no announcement.
        func gemini(_ date: Date, _ model: String, page: String = "deprecations") -> Self {
            Self(kind: .gemini, models: [model], date: date, replacement: GeminiModelID.routed[model],
                 source: URL(string: "https://aistudio.google.com/docs/\(page)?generate-content=true")!, checkedOn: checked)
        }
        let january = day(2027, 1, 14), april = day(2027, 4, 1), october = day(2026, 10, 23), december = day(2026, 12, 11)
        return [
            openAI(january, "gpt-4o", "gpt-4o-2024-08-06", "gpt-4o-2024-11-20"),
            openAI(january, "gpt-4o-mini", "gpt-4o-mini-2024-07-18"),
            openAI(january, "gpt-4.1", "gpt-4.1-2025-04-14"),
            openAI(january, "gpt-4.1-mini", "gpt-4.1-mini-2025-04-14"),
            openAI(day(2027, 2, 1), "gpt-5.5-cyber-preview"),
            openAI(april, "gpt-5.1", "gpt-5.1-2025-11-13"),
            openAI(april, "gpt-5.4-nano", "gpt-5.4-nano-2026-03-17"),
            openAI(december, "gpt-5", "gpt-5-2025-08-07"),
            openAI(december, "gpt-5-mini", "gpt-5-mini-2025-08-07"),
            openAI(december, "gpt-5-nano", "gpt-5-nano-2025-08-07"),
            openAI(december, "o3", "o3-2025-04-16"),
            openAI(october, "gpt-4.1-nano", "gpt-4.1-nano-2025-04-14"),
            openAI(october, "gpt-4o-2024-05-13"),
            openAI(october, "gpt-4-turbo", "gpt-4-turbo-2024-04-09"),
            openAI(october, "gpt-4", "gpt-4-0613"),
            openAI(october, "gpt-4-1106-preview"),
            openAI(october, "gpt-3.5-turbo", "gpt-3.5-turbo-0125"),
            openAI(october, "o1", "o1-2024-12-17"),
            openAI(october, "o3-mini", "o3-mini-2025-01-31"),
            openAI(october, "o4-mini", "o4-mini-2025-04-16"),
            openAI(day(2026, 10, 1), "gpt-5.4-cyber"),
            openAI(day(2026, 9, 28), "gpt-3.5-turbo-1106"),
            anthropic(day(2027, 1, 22), "claude-opus-4-5", "claude-opus-4-5-20251101"),
            anthropic(day(2026, 11, 30), "claude-sonnet-4-5", "claude-sonnet-4-5-20250929"),
            gemini(day(2026, 12, 1), "gemini-2.5-pro"),
            gemini(day(2026, 12, 1), "gemini-2.5-flash"),
            gemini(day(2026, 12, 15), "gemini-4-argon"),
            // These two have no retirement day. The release notes give the day Google began to answer with another model.
            gemini(day(2026, 10, 8), "gemini-3.5-flash", page: "changelog"),
            gemini(day(2026, 10, 8), "gemini-3.7-flash", page: "changelog"),
        ]
    }()

    /// The retirement of the model a request would really use.
    public static func of(_ kind: LLMProviderKind, model: String) -> Self? {
        let id = switch kind {
        case .openAI: baseModel(model)
        case .gemini: GeminiModelID.bare(model)
        default: model
        }
        return all.first { $0.kind == kind && $0.models.contains(id) }
    }

    /// OpenAI retires a fine-tuned model with the one it was made from: `ft:<model>:<organization>:…`.
    private static func baseModel(_ model: String) -> String {
        let parts = model.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count > 1 && parts[0] == "ft" ? String(parts[1]) : model
    }

    /// The retiring model dictation refines with. None while refinement is off, or while
    /// neither the chosen profile nor one an app rule picks refines.
    @MainActor
    public static func inUse(profiles: ProfileStore, settings: AppSettings) -> Self? {
        guard settings.effectiveProfile(profiles.activeProfile).usesLLM
                || AppRuleReadiness.setups(profiles: profiles, settings: settings).contains(where: \.checksRefinement) else { return nil }
        return of(settings.llm.kind, model: settings.llm.model)
    }

    /// Whether a refused request means the model is gone. Only from the day on: earlier,
    /// a missing model usually means the key has no access to it.
    func explains(status: Int, body: String, model: String, at now: Date) -> Bool {
        hasPassed(at: now) && ([404, 410].contains(status) || MissingModelReply.matches(status: status, body: body, model: model))
    }
}
