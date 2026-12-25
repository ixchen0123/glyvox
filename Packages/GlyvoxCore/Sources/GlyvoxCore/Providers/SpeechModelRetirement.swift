import Foundation

/// A cloud speech model its provider is retiring (AD-269). Glyvox warns about it
/// and names it when a request fails, and never blocks it or picks another model:
/// providers postpone retirements, and the choice belongs to the user.
///
/// `all` is the only place with these dates. Check them against `source` before
/// each release. A retiring model stays in `SpeechModelInfo` while it works:
/// removing it would only mark it as not in the list for whoever chose it (AD-289).
public struct SpeechModelRetirement: ModelRetirement, Equatable {
    public let kind: ASRProviderKind
    public let model: String
    public let title: String
    public let date: Date
    /// The model's maker, when only it announced the date and the service in use did not.
    public let announcedByMaker: String?
    public var isAnnounced: Bool { announcedByMaker == nil }
    /// The model the provider answers with from that day on. Dictation keeps working and
    /// nobody has to choose again, so only Models and `glyvox doctor` mention these.
    public let replacement: Replacement?
    /// The model the provider names instead when it moves nobody to it. Stated as a fact about
    /// the provider, never selected or recommended (AD-289, AD-344).
    public let successor: Replacement?
    public let source: URL
    public let checkedOn: Date

    public struct Replacement: Sendable, Equatable {
        public let model: String
        public let title: String
    }

    public static let all: [Self] = {
        let soniox = URL(string: "https://docs.soniox.com/stt/models")!
        let assemblyAI = URL(string: "https://www.assemblyai.com/docs/getting-started/model-versions-and-deprecations")!
        let openAI = URL(string: "https://developers.openai.com/api/docs/deprecations")!
        let mistral = URL(string: "https://docs.mistral.ai/models/")!
        let checked = day(2026, 12, 25)
        func entry(_ kind: ASRProviderKind, _ model: String, _ title: String, _ date: Date, maker: String? = nil,
                   replacedBy replacement: Replacement? = nil, successor: Replacement? = nil, _ source: URL) -> Self {
            Self(kind: kind, model: model, title: title, date: date, announcedByMaker: maker, replacement: replacement,
                 successor: successor, source: source, checkedOn: checked)
        }
        // OpenAI names this one and `gpt-live-transcribe`, which takes no finished recording.
        let gptTranscribe = Replacement(model: "gpt-transcribe", title: "GPT-Transcribe")
        return [
            entry(.openAI, "gpt-4o-transcribe", "GPT-4o Transcribe", day(2027, 2, 26), successor: gptTranscribe, openAI),
            entry(.openAI, "gpt-4o-mini-transcribe", "GPT-4o Mini Transcribe", day(2027, 2, 26), successor: gptTranscribe, openAI),
            // OpenRouter has announced nothing, but only the makers serve these there.
            entry(.openRouter, "openai/whisper-1", "Whisper 1", day(2027, 2, 26), maker: "OpenAI", openAI),
            entry(.openRouter, "openai/gpt-4o-transcribe", "GPT-4o Transcribe", day(2027, 2, 26), maker: "OpenAI", openAI),
            entry(.openRouter, "openai/gpt-4o-mini-transcribe", "GPT-4o Mini Transcribe", day(2027, 2, 26), maker: "OpenAI", openAI),
            entry(.openRouter, "mistralai/voxtral-mini-transcribe", "Voxtral Mini Transcribe", day(2027, 4, 30), maker: "Mistral", mistral),
            entry(.mistral, "voxtral-mini-latest", "Voxtral Mini Transcribe", day(2027, 4, 30),
                  successor: .init(model: "voxtral-mini-transcribe-3-0", title: "Voxtral Mini Transcribe 3 (Preview)"), mistral),
            entry(.soniox, "stt-async-v5", "Soniox v5", day(2027, 2, 1),
                  replacedBy: .init(model: "stt-async-v6", title: "Soniox v6"), soniox),
            // Tentative. Its real-time model, used only for live text, is due a month earlier.
            entry(.assemblyAI, "universal-3-5-pro", "Universal-3.5 Pro", day(2027, 3, 1),
                  replacedBy: .init(model: "assemblyai-stt-3-7", title: "AssemblyAI-STT-3.7"), assemblyAI),
        ]
    }()

    public static func of(_ kind: ASRProviderKind, model: String) -> Self? {
        all.first { $0.kind == kind && $0.model == model }
    }

    /// Whether a reply made by `used` is the announced switch, not another model answering.
    /// From the day on any successor counts: the replacement may have been replaced as well.
    func accepts(_ used: String, at now: Date) -> Bool {
        guard let replacement else { return false }
        return used == replacement.model || hasPassed(at: now)
    }

    /// Whether a failed request says this model is gone. Only from the date on:
    /// earlier, a missing model usually means the key has no access to it.
    func explains(status: Int, body: String, at now: Date) -> Bool {
        hasPassed(at: now) && Self.isMissing(model, status: status, body: body)
    }

    /// Whether a refusal reads as the provider not having the model.
    static func isMissing(_ model: String, status: Int, body: String) -> Bool {
        switch status {
        case 404, 410: return true
        // OpenAI answers `model_not_found`, Mistral `invalid_model`, neither always with the name.
        case 400, 403, 422: return body.contains(model) || body.contains("model_not_found") || body.contains("invalid_model")
        default: return false
        }
    }
}

/// One retiring model in use, and where to choose another.
public struct SpeechModelRetirementNotice: Sendable, Equatable, Identifiable {
    public enum Use: Sendable, Equatable {
        case appDefault
        /// The names of the profiles that bind the model.
        case profiles([String])
    }

    public let retirement: SpeechModelRetirement
    public let use: Use

    public init(retirement: SpeechModelRetirement, use: Use) {
        self.retirement = retirement
        self.use = use
    }

    public var id: String {
        "\(use == .appDefault ? "default" : "profiles")/\(retirement.kind.rawValue)/\(retirement.model)"
    }

    /// The app default when a profile uses it, then every bound model. All
    /// profiles count, chosen or not: app rules and shortcuts can pick any of them.
    @MainActor
    public static func current(profiles: ProfileStore, settings: AppSettings) -> [Self] {
        var notices: [Self] = []
        /// The model requests really use, also when a binding was saved without its name.
        func retiring(_ config: ASRConfig) -> SpeechModelRetirement? {
            // A day OpenRouter states itself replaces the maker's (AD-391).
            settings.openRouterDates.statesDay(for: config.kind, model: config.speechModelID) ? nil
                : SpeechModelRetirement.of(config.kind, model: config.speechModelID)
        }
        if profiles.profiles.contains(where: { $0.speechModel == nil }), let retirement = retiring(settings.asr) {
            notices.append(Self(retirement: retirement, use: .appDefault))
        }
        let bound = Self.bound(profiles: profiles, settings: settings).compactMap { name, config in
            retiring(config).map { (name: name, retirement: $0) }
        }
        for retirement in SpeechModelRetirement.all {
            let names = bound.filter { $0.retirement == retirement }.map(\.name)
            if !names.isEmpty { notices.append(Self(retirement: retirement, use: .profiles(names))) }
        }
        return notices
    }

    /// Every profile with a speech model of its own, by the name people see.
    @MainActor
    static func bound(profiles: ProfileStore, settings: AppSettings) -> [(name: String, config: ASRConfig)] {
        profiles.profiles.compactMap { profile in
            profile.speechModel.map { (profile.displayName, $0.applying(to: settings.asr)) }
        }
    }
}
