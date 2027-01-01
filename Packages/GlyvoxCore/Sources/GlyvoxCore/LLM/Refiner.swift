import Foundation

public struct RefineRequest: Sendable {
    public var transcript: String
    public var profile: RefinementProfile
    public var baseRules: String
    public var context: AppContext
    public var family: AppFamily
    public var dictionary: [DictionaryEntry]
    public var chineseScript: ChineseScript
    /// Canonical speech languages whose writing notes the prompt adds
    /// (`ASRConfig.refinementLanguages`); empty adds none.
    public var speechLanguages: [String]
    /// The user's edited language notes by note ID (`ProfileStore.languageNotes`);
    /// a missing ID uses the default note, an empty one adds none.
    public var languageNoteOverrides: [String: String]

    public init(
        transcript: String,
        profile: RefinementProfile,
        baseRules: String = PromptBuilder.defaultBaseRules,
        context: AppContext,
        family: AppFamily,
        dictionary: [DictionaryEntry],
        chineseScript: ChineseScript = .auto,
        speechLanguages: [String] = [],
        languageNoteOverrides: [String: String] = [:]
    ) {
        self.transcript = transcript
        self.profile = profile
        self.baseRules = baseRules
        self.context = context
        self.family = family
        self.dictionary = dictionary
        self.chineseScript = chineseScript
        self.speechLanguages = speechLanguages
        self.languageNoteOverrides = languageNoteOverrides
    }
}

public struct RefineResult: Sendable, Equatable {
    public var text: String
    public var engine: String
    public var latencyMs: Int
    public var promptVersion: String
    /// Server-side instance id, or the host selected by OpenRouter when reported.
    public var servedBy: String?

    public init(text: String, engine: String, latencyMs: Int, promptVersion: String, servedBy: String? = nil) {
        self.text = text
        self.engine = engine
        self.latencyMs = latencyMs
        self.promptVersion = promptVersion
        self.servedBy = servedBy
    }
}

/// A fresh model-lifecycle probe determines whether speculative local work is
/// supported. A generic/cloud endpoint must never receive an extra inference.
public enum RefinementPreparationBackend: Sendable, Equatable {
    case unmanaged
    case lmStudio
}

public protocol Refiner: Sendable {
    var id: String { get }
    func prepare(_ request: RefineRequest, backend: RefinementPreparationBackend, owner: UUID) async throws -> any Refiner
    func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws
    func refine(_ request: RefineRequest) async throws -> RefineResult
}

extension Refiner {
    public func prepare(_ request: RefineRequest, backend: RefinementPreparationBackend, owner: UUID) async throws -> any Refiner {
        try Task.checkCancellation()
        return self
    }

    /// Optional work has its own task; callers can cancel it when final speech
    /// arrives without spending the refinement deadline waiting for prefill.
    public func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {
        try Task.checkCancellation()
    }
}

public enum RefinerError: Error, LocalizedError {
    case http(status: Int, body: String)
    /// A subscription CLI ended without an answer and named no HTTP status. Its exit
    /// code says nothing to the user, so only its name and own message are kept.
    case toolFailed(name: String, message: String)
    case invalidResponse
    case incompleteOutput
    case emptyOutput
    case timeout
    /// Not sent: this device would clearly not finish in time (AD-470).
    case tooLong
    /// The system reports no network (AD-264).
    case offline
    /// The user has not chosen a model yet (AD-284).
    case modelNotChosen
    /// Codex did not report which model it uses by default, and a request without a name
    /// would carry Codex's own tools and instructions (AD-227).
    case codexDefaultUnknown
    /// The provider answered that it does not serve this model.
    case modelUnavailable(String)
    /// The same answer from the day the provider retires the model on (AD-342).
    case modelRetired(String)

    /// A refused request: one whose model the provider does not serve gets its own case.
    /// `kind` is the cloud provider whose retirements can explain it.
    static func refused(status: Int, body: String, model: String, kind: LLMProviderKind? = nil, now: Date = Date()) -> RefinerError {
        if let retirement = kind.flatMap({ RefinementModelRetirement.of($0, model: model) }),
           retirement.explains(status: status, body: body, model: model, at: now) {
            return .modelRetired(retirement.title)
        }
        return MissingModelReply.matches(status: status, body: body, model: model) ? .modelUnavailable(model) : .http(status: status, body: body)
    }

    public var errorDescription: String? {
        switch self {
        case .http(let status, let body): return FailureText.adding(FailureText.http(status, body: body), to: Self.meaning(of: status))
        case .toolFailed(let name, let message):
            let detail = ProviderErrorBody.summary(message).map { ": \($0)" } ?? "."
            return String(localized: "\(name) reported an error\(detail)", bundle: .module)
        case .invalidResponse: return String(localized: "The refinement provider returned an unexpected response. Try again or choose another model in Models.", bundle: .module)
        case .incompleteOutput: return String(localized: "The refinement response was incomplete.", bundle: .module)
        case .emptyOutput: return String(localized: "The refinement provider returned empty text. Try again or choose another model in Models.", bundle: .module)
        case .timeout: return String(localized: "Refinement took too long. Try again or choose a faster model in Models.", bundle: .module)
        case .tooLong: return FailureText.sentences(String(localized: "This dictation is too long to refine in time.", bundle: .module), Self.tooLongAdvice)
        case .offline: return String(localized: "You’re offline.", bundle: .module)
        case .modelNotChosen: return RecordingPrerequisites.missingRefinementModel
        case .codexDefaultUnknown: return String(localized: "Can’t read Codex’s default model. Choose a model in Models.", bundle: .module)
        case .modelUnavailable(let model):
            return String(localized: "The provider doesn’t offer the model \(model). Choose another refinement model in Models.", bundle: .module)
        case .modelRetired(let model):
            return String(localized: "\(model) may have been retired. Choose another refinement model in Models.", bundle: .module)
        }
    }

    /// An iPhone has no such setting.
    static var tooLongAdvice: String {
        String(localized: "Dictate in shorter parts, or raise Timeout in Models.", bundle: .module)
    }

    /// A subscription CLI signs in instead of using a key, so both are named.
    private static func meaning(of status: Int) -> String {
        switch status {
        case 401, 403: String(localized: "The refinement provider rejected your key or sign-in. Check it in Models.", bundle: .module)
        case 402, 429: String(localized: "The provider's rate or quota limit was reached. Check your account and try again later.", bundle: .module)
        case 408, 500...: String(localized: "The refinement provider isn’t available right now. Try again later, or choose another model in Models.", bundle: .module)
        default: String(localized: "The refinement provider rejected the request. Choose another refinement model in Models.", bundle: .module)
        }
    }
}
