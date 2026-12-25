import Foundation

/// What refuses a recording because of its speech or refinement setup. The recording
/// check, Home's app rules and the menu-bar icon all read this one judgement, so a new
/// condition added here reaches every one of them.
public enum EngineSetupIssue: Equatable, Sendable {
    case speechLanguage(String)
    /// The bundled catalogue for the model is damaged (reinstall message).
    case speechCatalogue(String)
    case speechModelMissing
    /// A provider or custom server without a chosen model (AD-289).
    case speechModelUnchosen
    /// The custom server's address is not an HTTP(S) URL.
    case speechEndpoint
    case speechKeyMissing
    case speechKeyLocked
    case appleIntelligence(String)
    case refinementKeyMissing
    case refinementKeyLocked
    case refinementCLI
    case refinementEndpoint
    /// A provider without a chosen model (AD-284).
    case refinementModelUnchosen
    /// The person has not agreed that this service receives anything (AD-367). Only on iPhone.
    case consentMissing(OnlineService)
    /// The address of a server of one's own that is never connected to (AD-367). Only on iPhone.
    case serverAddress(OnlineService)

    public var message: String {
        switch self {
        case .speechLanguage(let message), .speechCatalogue(let message), .appleIntelligence(let message): message
        case .speechModelMissing: String(localized: "Install the speech model in Models.", bundle: .module)
        case .speechModelUnchosen: RecordingPrerequisites.missingSpeechModel
        case .speechEndpoint: String(localized: "Check the speech endpoint in Models.", bundle: .module)
        case .speechKeyMissing: String(localized: "Add a speech API key in Models.", bundle: .module)
        case .speechKeyLocked: String(localized: "Speech key locked. Use Allow Access in Models.", bundle: .module)
        case .refinementKeyMissing: String(localized: "Add a refinement API key in Models, or turn refinement Off.", bundle: .module)
        case .refinementKeyLocked: String(localized: "Refinement key locked. Use Allow Access in Models.", bundle: .module)
        case .refinementCLI: String(localized: "Claude Code or Codex wasn’t found. Set it up in Models, or turn refinement Off.", bundle: .module)
        case .refinementEndpoint: String(localized: "Check the refinement base URL in Models.", bundle: .module)
        case .refinementModelUnchosen: RecordingPrerequisites.missingRefinementModel
        case .serverAddress(let service): service.addressProblem ?? OwnServerConnection.httpsNeeded
        case .consentMissing(let service):
            switch service.use {
            case .speech: String(localized: "You haven’t agreed to send speech to \(service.name). Agree in Glyvox Settings → Online services, or choose a speech model on this iPhone.", bundle: .module)
            case .refinement: String(localized: "You haven’t agreed to send text to \(service.name). Agree in Glyvox Settings → Online services, or turn refinement off.", bundle: .module)
            }
        }
    }

    var error: RecordingPrerequisiteError {
        let kind: RecordingPrerequisiteError.Kind = switch self {
        case .speechCatalogue, .speechModelMissing, .speechModelUnchosen: .modelMissing
        case .speechKeyMissing, .speechKeyLocked, .refinementKeyMissing, .refinementKeyLocked: .credential
        case .speechLanguage, .speechEndpoint, .appleIntelligence, .refinementCLI, .refinementEndpoint, .refinementModelUnchosen,
             .consentMissing, .serverAddress: .setup
        }
        var error = RecordingPrerequisiteError(message, kind: kind)
        error.issue = self
        return error
    }
}

public enum EngineSetupStatus: Equatable, Sendable {
    case ready
    /// A fact is still being measured and nothing known refuses the recording.
    case checking
    case issue(EngineSetupIssue)

    public var issue: EngineSetupIssue? {
        if case .issue(let issue) = self { return issue }
        return nil
    }
}

/// Where the judgement reads its facts: the recording check looks at the time, readiness
/// answers from memory. Nil means not known yet. Each is asked only when it matters.
public struct EngineSetupFacts {
    public enum Key: Sendable { case saved, missing, locked }
    public enum AppleIntelligence: Sendable { case available, unavailable(String) }

    public var installed: (ASRConfig) -> Bool?
    public var key: (String) -> Key?
    public var appleIntelligence: () -> AppleIntelligence?
    public var cliInstalled: (LLMConfig) -> Bool?
    /// Whether the person agreed that this service receives speech or text.
    public var agreed: (OnlineService) -> Bool = { _ in true }
    /// Whether a server's `OnlineService.addressProblem` stops it.
    public var checksServerAddress = false

    public init(installed: @escaping (ASRConfig) -> Bool?, key: @escaping (String) -> Key?,
                appleIntelligence: @escaping () -> AppleIntelligence?, cliInstalled: @escaping (LLMConfig) -> Bool?) {
        self.installed = installed
        self.key = key
        self.appleIntelligence = appleIntelligence
        self.cliInstalled = cliInstalled
    }

    private func refusal(_ service: OnlineService?) -> EngineSetupIssue? {
        guard let service else { return nil }
        if checksServerAddress, service.addressProblem != nil { return .serverAddress(service) }
        return agreed(service) ? nil : .consentMissing(service)
    }

    public func speech(_ asr: ASRConfig) -> EngineSetupStatus {
        do { _ = try SpeechLanguagePolicy.resolve(asr) }
        catch { return .issue(.speechLanguage(error.localizedDescription)) }
        if asr.kind.isLocal { return Self.localModel(asr, installed: installed) }
        if asr.needsModel { return .issue(.speechModelUnchosen) }
        if asr.kind == .openAICompatible, !RecordingPrerequisites.isValidEndpoint(asr.baseURL) { return .issue(.speechEndpoint) }
        if let issue = refusal(OnlineService(asr)) { return .issue(issue) }
        switch key(asr.keyRef) {
        case .locked: return .issue(.speechKeyLocked)
        // A custom server's key is optional.
        case .missing: return asr.kind.preset == nil ? .ready : .issue(.speechKeyMissing)
        case nil: return asr.kind.preset == nil ? .ready : .checking
        case .saved: return .ready
        }
    }

    /// Whether the files of a model that runs on this device are there. A list of models asks this
    /// too, so it never marks one that the recording check refuses (AD-351).
    public static func localModel(_ asr: ASRConfig, installed: (ASRConfig) -> Bool? = { LocalModels.isInstalled($0) }) -> EngineSetupStatus {
        if let error = LocalModels.catalogueError(for: asr) { return .issue(.speechCatalogue(error.localizedDescription)) }
        guard let installed = installed(asr) else { return .checking }
        return installed ? .ready : .issue(.speechModelMissing)
    }

    /// For a profile that refines. A server that does not answer is no issue: the raw
    /// transcript is delivered.
    public func refinement(_ llm: LLMConfig) -> EngineSetupStatus {
        if llm.kind == .none { return .ready }
        if llm.kind == .openAICompatible, !RecordingPrerequisites.isValidEndpoint(llm.baseURL) { return .issue(.refinementEndpoint) }
        if let issue = refusal(OnlineService(llm)) { return .issue(issue) }
        if llm.kind == .appleIntelligence {
            switch appleIntelligence() {
            case .unavailable(let reason): return .issue(.appleIntelligence(reason))
            case nil: return .checking
            case .available: break
            }
        }
        if llm.kind.requiresKey {
            switch key(llm.keyRef) {
            case .locked: return .issue(.refinementKeyLocked)
            case .missing: return .issue(.refinementKeyMissing)
            case nil: return llm.needsModel ? .issue(.refinementModelUnchosen) : .checking
            case .saved: break
            }
        }
        if llm.kind.isCLI {
            guard let installed = cliInstalled(llm) else { return .checking }
            if !installed { return .issue(.refinementCLI) }
        }
        return llm.needsModel ? .issue(.refinementModelUnchosen) : .ready
    }
}

/// How a list of speech models shows one that runs on this device.
public enum LocalModelState: Equatable, Sendable {
    case inUse, installed, notInstalled
    /// Dictation uses it, but its files are gone, so it has to be downloaded again.
    case inUseMissing

    public init(_ status: EngineSetupStatus, isSelected: Bool) {
        switch status {
        case .ready: self = isSelected ? .inUse : .installed
        case .checking: self = isSelected ? .inUse : .notInstalled
        case .issue: self = isSelected ? .inUseMissing : .notInstalled
        }
    }

    public var hasFiles: Bool { self == .inUse || self == .installed }
}
