import Foundation
import GlyvoxControl
import GlyvoxCore

/// The prompt every refining profile shares, and refinement of a given text.
@MainActor
enum PromptHandlers {
    static let handlers: [String: ControlOperation] = [
        "prompts show": show, "prompts set": set, "prompts reset": reset, "refine": refine,
    ]

    private static let base = "base"
    private static var allIDs: [String] { [base] + PromptBuilder.languageNoteIDs }

    private static func title(_ id: String) -> String {
        id == base ? "Base system prompt"
            : Locale(identifier: "en").localizedString(forLanguageCode: id).map { "\($0) note" } ?? id
    }

    private static func prompt(_ query: String) throws(ControlError) -> String {
        try ControlMatch.one(query, in: allIDs, kind: "prompt", next: "glyvox prompts show", id: { $0 },
                             names: { id in
                                 MainActor.assumeIsolated { [title(id), title(id).replacingOccurrences(of: " note", with: "")] }
                             }, describe: { .string($0) })
    }

    private static func describe(_ id: String, _ store: ProfileStore) -> JSONValue {
        let isBase = id == base
        return ["id": .string(id), "title": .string(title(id)),
                "customized": .bool(isCustomized(id, store)),
                "text": .string(isBase ? store.baseRules : store.languageNote(id))]
    }

    private static func isCustomized(_ id: String, _ store: ProfileStore) -> Bool {
        id == base ? !store.baseRulesAreDefault : store.languageNote(id) != (PromptBuilder.defaultLanguageNote(id) ?? "")
    }

    private static func show(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.profiles
        if let name = context.arguments.string("profile") {
            guard !context.arguments.has("prompt") else { throw ControlError.invalid("Give either a prompt or --profile.") }
            let profile = try ProfileHandlers.find(name, in: context.container)
            guard profile.usesLLM else {
                throw ControlError.invalid("“\(profile.displayName)” keeps exact words and sends no prompt.")
            }
            let text = PromptBuilder.systemPrompt(for: PromptVocabulary.preview(RefinementRun.request("", profile: profile, context.container),
                                                                                     by: context.container.settings.llm.kind))
            return ControlResult(["profile": .string(profile.displayName), "text": .string(text)], text: text)
        }
        let query = context.arguments.string("prompt") ?? "all"
        let ids = query == "all" ? allIDs : [try prompt(query)]
        return ControlResult(["prompts": .array(ids.map { describe($0, store) })])
    }

    private static func set(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.profiles
        let id = try prompt(context.arguments.required("prompt"))
        guard let text = context.arguments.string("text") else {
            throw ControlError.invalid("Give the new text, --text-file or stdin.", next: "glyvox help prompts set")
        }
        if id == base {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ControlError.invalid("The base prompt cannot be empty.", next: "glyvox prompts reset base")
            }
            store.setBaseRules(text)
        } else {
            var notes = currentNotes(store)
            notes[id] = text
            store.setLanguageNotes(notes)
        }
        try ProfileHandlers.checkSaved(context)
        return ControlResult(["prompt": describe(id, store)])
    }

    /// Every note as the editor holds them; the store keeps only those that differ.
    private static func currentNotes(_ store: ProfileStore) -> [String: String] {
        Dictionary(uniqueKeysWithValues: PromptBuilder.languageNoteIDs.map { ($0, store.languageNote($0)) })
    }

    private static func reset(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.profiles
        let query = try context.arguments.required("prompt")
        let ids = query == "all" ? allIDs : [try prompt(query)]
        let changed = ids.map { isCustomized($0, store) }
        if !context.isDryRun, changed.contains(true) {
            if ids.contains(base) { store.resetBaseRules() }
            var notes = currentNotes(store)
            for id in ids where id != base { notes[id] = PromptBuilder.defaultLanguageNote(id) ?? "" }
            store.setLanguageNotes(notes)
        }
        // Also when nothing is left to change: an earlier reset may still not be on disk.
        if !context.isDryRun { try ProfileHandlers.checkSaved(context) }
        return ControlResult(["prompts": .array(zip(ids, changed).map { ["id": .string($0), "changed": .bool($1)] })])
    }

    private static func refine(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let profile = try context.arguments.string("profile").map { try ProfileHandlers.find($0, in: container) }
            ?? container.profiles.activeProfile
        guard profile.usesLLM else {
            throw ControlError.invalid("“\(profile.displayName)” keeps exact words. Choose a profile that refines.",
                                       next: "glyvox profiles list")
        }
        let outcome = try await RefinementRun.run(context.arguments.required("text"), profile: profile, container)
        return ControlResult([
            "text": .string(outcome.text), "profile": .string(profile.displayName),
            "provider": .string(outcome.config.kind.rawValue), "model": .string(outcome.config.model),
            "seconds": .number(outcome.seconds),
        ], text: outcome.text)
    }
}

/// One refinement outside a dictation: the pipeline's request, fidelity check, script conversion and
/// dictionary, without insertion or History. Nobody waits to paste it, so a long text gets the time
/// and the parts that a section in Transcribe does (AD-440). It is all refined, or an error says why not.
@MainActor
enum RefinementRun {
    struct Outcome {
        var text: String
        var config: LLMConfig
        var seconds: Double
    }

    static func request(_ text: String, profile: RefinementProfile, _ container: AppContainer) -> RefineRequest {
        var speech = container.settings.asr
        if let binding = profile.speechModel { speech = binding.applying(to: speech) }
        return RefineRequest(transcript: text, profile: profile, baseRules: container.profiles.baseRules,
                             context: .empty, family: .general, dictionary: container.dictionary.entries,
                             chineseScript: speech.effectiveChineseScript, speechLanguages: speech.refinementLanguages(),
                             languageNoteOverrides: container.profiles.languageNotes)
    }

    static func run(_ text: String, profile: RefinementProfile, _ container: AppContainer) async throws -> Outcome {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ControlError.invalid("There is no text to refine.") }
        let config = container.settings.llm
        try checkUsable(config, container)
        let request = request(text, profile: profile, container)
        let started = ContinuousClock.now
        let refined = try await refined(request, by: config, onLLMUsed: container.pipeline.onLLMUsed) { [factory = container.factory] part, config in
            guard let refiner = await factory.refiner(for: config) else { throw RefinerError.invalidResponse }
            return try await refiner.refine(part)
        }
        let converted = ChineseScriptConverter.written(refined, in: request.chineseScript,
                                                       keeping: DictionaryPostProcessor.vocabulary(request.dictionary))
        return Outcome(text: DictionaryPostProcessor.apply(converted, entries: request.dictionary), config: config,
                       seconds: (ContinuousClock.now - started) / .seconds(1))
    }

    /// The checked answer to `request`, asked for in as many parts as the provider needs, each with
    /// its own time limit.
    static func refined(_ request: RefineRequest, by config: LLMConfig, onLLMUsed: ((String, LLMConfig) -> Void)? = nil,
                        with refine: @escaping @Sendable (RefineRequest, LLMConfig) async throws -> RefineResult) async throws -> String {
        var text = ""
        for part in RefinementParts.requests(for: request, by: config.kind) {
            var allowed = config
            allowed.timeoutSeconds = RefinementParts.timeLimit(for: part.transcript, dictation: config.timeoutSeconds)
            if config.kind.isCLI { allowed.timeoutSeconds = max(60, allowed.timeoutSeconds) }
            let result: RefineResult
            do {
                result = try await OperationDeadline.run(seconds: allowed.timeoutSeconds) { [allowed] in try await refine(part, allowed) }
            } catch { throw failure(error, config) }
            if let served = result.servedBy { onLLMUsed?(served, config) }
            let checked = await CheckedRefinement.of(result.text, for: part)
            try Task.checkCancellation()
            if let violation = checked.violation { throw rejection(violation, config) }
            text = RefinementParts.join(text, checked.text)
        }
        return text
    }

    /// Why the provider's answer is not returned. The text that was sent stays as it was.
    static func rejection(_ violation: RefinementFidelity.Violation, _ config: LLMConfig) -> ControlError {
        let did = switch violation {
        case .includesReasoning: "wrote its reasoning into the text"
        case .omitsMost: "left out most of the text"
        case .actsOnSpeech: "acted on the text instead of rewriting it"
        case .addsUnspoken: "added something the text does not say"
        case .undoesCorrection: "did not follow a correction in the text"
        case .changesLanguage: "changed the language of the text"
        // No earlier dictation is compared outside a dictation.
        case .repeatsEarlierDictation: "repeated an earlier dictation"
        }
        return ControlError(.internal, "\(RefinementNames.name(config.kind)) \(did), so the result was discarded.")
    }

    /// What can be said before a request is made. Never asks for Keychain access.
    /// Listing a provider's models needs no model yet.
    static func checkUsable(_ config: LLMConfig, _ container: AppContainer, needsModel: Bool = true) throws(ControlError) {
        let name = RefinementNames.name(config.kind)
        switch config.kind {
        case .none:
            throw ControlError(.setupRequired, "Refinement is off. Choose a provider first.", next: "glyvox refinement providers")
        case .appleIntelligence:
            if AppleIntelligenceRefiner.unavailableReason != nil {
                throw ControlError(.setupRequired, "Apple Intelligence is not available on this Mac.", next: "System Settings > Apple Intelligence & Siri")
            }
        case .claudeCode, .codex:
            if config.cliExecutable == nil {
                throw ControlError(.setupRequired, "The \(name) command was not found.", next: "glyvox refinement set --locate")
            }
        default:
            if config.kind.requiresKey, container.isolatedData || Keychain.presence(config.keyRef) != .saved {
                throw ControlError(.setupRequired, "\(name) has no usable API key.", next: KeyHandlers.setCommand(config.keyRef))
            }
            if !config.kind.isCloud, !RecordingPrerequisites.isValidEndpoint(config.baseURL) {
                throw ControlError(.setupRequired, "The server address is not valid.", next: "glyvox refinement set --base-url <address>")
            }
            if needsModel, config.needsModel { throw missingModel(config) }
        }
    }

    static func missingModel(_ config: LLMConfig) -> ControlError {
        ControlError(.setupRequired, "\(config.providerDisplayName) has no model chosen. Choose one with --model.",
                     next: listModels(config))
    }

    /// Names the server where the provider alone would list another one's models.
    static func listModels(_ config: LLMConfig) -> String {
        let server = config.kind == .openAICompatible ? RefinementServer.all.first { $0.baseURL == config.baseURL }?.id : nil
        return "glyvox refinement models \(server ?? config.kind.rawValue)"
    }

    /// The provider's failure in English, without any text that was sent.
    static func failure(_ error: any Error, _ config: LLMConfig) -> any Error {
        let name = RefinementNames.name(config.kind)
        func problem(_ message: String) -> ControlError { ControlError(.internal, message, next: "glyvox refinement test") }
        switch error {
        case is CancellationError, is ControlError: return error
        // A subscription tool signs in by itself; there is no key to set.
        case RefinerError.http(let status, _) where config.kind.isCLI && (status == 401 || status == 403):
            return ControlError(.setupRequired, "\(name) refused its sign-in (HTTP \(status)). Open it, sign in, then try again.",
                                next: "glyvox refinement test")
        // Its own message can repeat the text that was sent, so it stays out.
        case RefinerError.toolFailed:
            return problem("\(name) ended without an answer. Open it, make sure it is signed in and working, then try again.")
        case RefinerError.http(let status, _) where status == 401 || status == 403:
            return ControlError(.setupRequired, "\(name) refused the API key (HTTP \(status)).", next: KeyHandlers.setCommand(config.keyRef))
        case RefinerError.http(let status, _): return problem("\(name) returned HTTP \(status).")
        case RefinerError.modelNotChosen: return missingModel(config)
        case RefinerError.codexDefaultUnknown:
            return ControlError(.setupRequired, "Can’t read Codex’s default model. Choose a model with --model.", next: listModels(config))
        case RefinerError.modelUnavailable(let model):
            return ControlError(.setupRequired, "\(name) does not offer the model \(model). Choose another one.",
                                next: listModels(config))
        case RefinerError.modelRetired(let model):
            return ControlError(.setupRequired, "\(model) may have been retired. Choose another one.", next: listModels(config))
        case RefinerError.timeout: return problem("\(name) did not answer in time.")
        case RefinerError.offline: return problem("This Mac is offline. Connect to the internet, then try again.")
        case RefinerError.incompleteOutput: return problem("\(name)'s answer was incomplete.")
        case RefinerError.emptyOutput: return problem("\(name) returned no text.")
        case RefinerError.invalidResponse: return problem("\(name) returned an unexpected answer.")
        case let error as URLError where error.code == .timedOut: return problem("\(name) did not answer in time.")
        case is URLError: return problem("\(name) could not be reached.")
        default: return problem("\(name) failed: \(error.localizedDescription)")
        }
    }
}

/// English names, since the app's own follow the interface language.
enum RefinementNames {
    static func name(_ kind: LLMProviderKind) -> String {
        switch kind {
        case .none: "Off"
        case .openAICompatible: EngineNameWord.selfHosted.rawValue
        case .appleIntelligence: EngineNameWord.appleIntelligence.rawValue
        default: kind.title
        }
    }
}
