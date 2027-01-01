import Foundation
import GlyvoxControl
import GlyvoxCore

/// The ready-made addresses of a refinement server on this Mac or network.
struct RefinementServer {
    let id: String
    let name: String
    let preset: EndpointPreset
    var baseURL: String { preset.baseURL }

    static let all = EndpointPreset.llm.map { preset in
        let id = preset.keyRef.replacingOccurrences(of: "llm.", with: "")
        let name = switch id {
        case "lmstudio": "LM Studio"
        case "ollama": "Ollama"
        default: "Custom server"
        }
        return RefinementServer(id: id == "lmstudio" ? "lm-studio" : id == "custom" ? "custom-server" : id, name: name, preset: preset)
    }

    /// The account of this server's key. `custom-server` is the address in the settings when that is none
    /// of the ready-made ones.
    func keyRef(in config: LLMConfig) -> String {
        let isOwn = id == "custom-server" && RecordingPrerequisites.isValidEndpoint(config.baseURL)
            && !Self.all.contains { config.isSameServer(as: $0.baseURL) }
        return isOwn ? config.apiKeyRef : config.keyRef(ofServer: baseURL)
    }
}

/// `refinement`: the provider that cleans up dictation, its model and its options.
@MainActor
enum RefinementHandlers {
    static let handlers: [String: ControlOperation] = [
        "refinement show": show,
        "refinement providers": providers,
        "refinement models": models,
        "refinement set": set,
        "refinement test": test,
        "refinement off": off,
        "refinement load": load,
        "refinement unload": unload,
    ]

    // MARK: Reading

    private static func show(_ context: ControlContext) async throws -> ControlResult {
        await ControlResult(describe(context.container))
    }

    private static func describe(_ container: AppContainer) async -> [String: JSONValue] {
        let config = container.settings.llm
        let managed = config.kind == .openAICompatible
        if managed { await container.models.refreshLLMStatus() }
        let ability = await Ability.of(config)
        let loaded: Bool? = switch container.models.llmStatus.state {
        case .loaded where managed: true
        case .notLoaded where managed, .loading where managed: false
        default: nil
        }
        let routing: JSONValue = config.kind == .openRouter
            ? ["provider": .string(config.openRouterRouting.providerID.isEmpty ? "auto" : config.openRouterRouting.providerID),
               "allowFallbacks": .bool(config.openRouterRouting.allowFallbacks)] : .null
        let key = await keyState(config, container)
        return [
            "provider": .string(config.kind.rawValue), "name": .string(RefinementNames.name(config.kind)),
            "model": .optional(config.kind == .none ? nil : config.model),
            "needsModel": .bool(config.needsModel),
            "effort": .optional((ability.efforts.isEmpty ? nil : config.thinkingEffort.supported(in: ability.efforts))?.rawValue),
            "efforts": .strings(ability.efforts.map(\.rawValue)),
            "fastMode": .bool(config.fastMode && ability.fastMode), "fastModeSupported": .bool(ability.fastMode),
            "temperature": .optional(takesTemperature(config.kind) ? config.temperature : nil),
            "timeoutSeconds": .number(config.timeoutSeconds), "minimumWords": .int(config.minWordsForLLM),
            "baseURL": .optional(managed ? config.baseURL : nil), "routing": routing,
            "command": .optional(config.kind.isCLI ? config.cliExecutable : nil),
            "loaded": .optional(loaded),
            "ready": .bool(isReady(container)),
            "keySaved": .optional(key),
        ]
    }

    /// Nil for a provider that takes no key.
    private static func keyState(_ config: LLMConfig, _ container: AppContainer) async -> Bool? {
        let account = config.keyRef, keychain = container.controlKeychain
        guard !account.isEmpty else { return nil }
        return await Task.detached { keychain.state(account) == .saved }.value
    }

    private static func isReady(_ container: AppContainer) -> Bool {
        (try? RefinementRun.checkUsable(container.settings.llm, container)) != nil
    }

    private static func takesTemperature(_ kind: LLMProviderKind) -> Bool {
        !kind.isCLI && kind != .anthropic && kind != .appleIntelligence && kind != .none
    }

    private static func providers(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let active = container.settings.llm.kind
        var rows: [JSONValue] = []
        for kind in LLMProviderKind.allCases where kind != .none {
            var config = container.settings.llm
            config.select(kind)
            let key = await keyState(config, container)
            var problem: ControlError?
            do { try RefinementRun.checkUsable(config, container, needsModel: false) } catch { problem = error }
            rows.append([
                "id": .string(kind.rawValue), "name": .string(RefinementNames.name(kind)), "active": .bool(kind == active),
                "location": .string(kind.isCloud || kind.isCLI ? "cloud" : "local"), "needsKey": .bool(kind.requiresKey),
                "keySaved": .optional(key), "available": .bool(problem == nil), "reason": .optional(problem?.message),
                "servers": kind == .openAICompatible
                    ? .array(RefinementServer.all.map { ["id": .string($0.id), "name": .string($0.name), "baseURL": .string($0.baseURL)] }) : .null,
            ])
        }
        return ControlResult(["providers": .array(rows)])
    }

    private static func models(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        var config = container.settings.llm
        if let query = context.arguments.string("provider") { try choose(query, &config) }
        try RefinementRun.checkUsable(config, container, needsModel: false)
        var rows: [JSONValue] = []
        if let tool = config.kind.cliTool, let executable = config.cliExecutable {
            do {
                rows = try await CLIModelCatalog.shared.models(tool: tool, executable: executable, refresh: true).filter { !$0.hidden }.map {
                    ["id": .string($0.id), "name": .string($0.title), "fastMode": .bool($0.supportsFastMode),
                     "efforts": .strings(($0.dictationEfforts ?? tool.effortSuggestions).map(\.rawValue))]
                }
            } catch { throw RefinementRun.failure(error, config) }
        } else if config.kind != .appleIntelligence {
            do {
                // Isolated data never looks at the user's Keychain, even for an optional key.
                let ids = if container.isolatedData, let base = config.endpoint { try await ModelCatalog.fetch(baseURL: base, apiKey: nil) } else {
                    try await ModelCatalog.refinementModels(for: config)
                }
                rows = ids.map { id in
                    ["id": .string(id), "name": .string(id), "fastMode": .bool(FastMode.isAvailable(for: config.kind, model: id)),
                     "efforts": .strings(ReasoningSupport.efforts(for: config.kind, model: id).map(\.rawValue))]
                }
            } catch { throw RefinementRun.failure(error, config) }
        }
        return ControlResult(["provider": .string(config.kind.rawValue), "models": .array(rows)])
    }

    /// What the chosen model accepts. A command-line provider answers through its own catalogue.
    private struct Ability {
        var efforts: [ThinkingEffort] = []
        var fastMode = false

        static func of(_ config: LLMConfig) async -> Ability {
            if let tool = config.kind.cliTool {
                let listed = if let executable = config.cliExecutable {
                    (try? await CLIModelCatalog.shared.models(tool: tool, executable: executable)) ?? []
                } else { [CLIModelInfo]() }
                let model = CLIModelInfo.selected(config.model, in: listed)
                return Ability(efforts: model?.dictationEfforts ?? tool.effortSuggestions, fastMode: model?.supportsFastMode ?? false)
            }
            return Ability(efforts: ReasoningSupport.efforts(for: config.kind, model: config.model),
                           fastMode: FastMode.isAvailable(for: config.kind, model: config.model))
        }
    }

    // MARK: Changing

    /// Selects a provider by its ID or name, or one of the ready-made local servers.
    private static func choose(_ query: String, _ config: inout LLMConfig) throws(ControlError) {
        let servers = RefinementServer.all.map { (id: $0.id, name: $0.name, kind: LLMProviderKind.openAICompatible, server: Optional($0)) }
        let kinds = LLMProviderKind.allCases.map { (id: $0.rawValue, name: RefinementNames.name($0), kind: $0, server: RefinementServer?.none) }
        let choice = try ControlMatch.one(query, in: kinds + servers, kind: "provider", next: "glyvox refinement providers",
                                          id: \.id, names: { [$0.name] }, describe: { ["id": .string($0.id), "name": .string($0.name)] })
        config.select(choice.kind)
        if let server = choice.server { config.select(server.preset) }
    }

    private static func set(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container, arguments = context.arguments
        guard context.spec.options.contains(where: { arguments.has($0.key) }) else {
            throw ControlError.invalid("Say what to change.", next: "glyvox help refinement set")
        }
        let before = container.settings.llm
        var config = before
        if let query = arguments.string("provider") { try choose(query, &config) }
        let kind = config.kind, name = RefinementNames.name(kind)
        func refuse(_ option: String) -> ControlError { .invalid("\(name) has no \(option) setting.", next: "glyvox refinement show") }

        if let address = arguments.string("base-url") {
            guard kind == .openAICompatible else { throw refuse("server address") }
            guard RecordingPrerequisites.isValidEndpoint(address) else { throw ControlError.invalid("“\(address)” is not an http or https address.") }
            config.changeServer(to: address)
        }
        if let model = arguments.string("model")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard kind != .none, kind != .appleIntelligence else { throw refuse("model") }
            guard !model.isEmpty || kind.isCLI else { throw ControlError.invalid("Give a model ID.", next: "glyvox refinement models") }
            config.model = model
        }
        // Glyvox picks no model for a provider (AD-284); one used before is remembered.
        if arguments.has("provider") || arguments.has("base-url"), config.needsModel { throw RefinementRun.missingModel(config) }
        if arguments.has("routing") || arguments.has("allow-fallbacks") {
            guard kind == .openRouter else { throw refuse("routing") }
            var routing = config.openRouterRouting
            if let provider = arguments.string("routing") { routing.providerID = ControlMatch.key(provider) == "auto" ? "" : provider }
            if let allowed = arguments.bool("allow-fallbacks") { routing.allowFallbacks = allowed }
            config.openRouterRouting = routing
        }
        if let temperature = arguments.double("temperature") {
            guard takesTemperature(kind) else { throw refuse("temperature") }
            config.temperature = temperature
        }
        if let seconds = arguments.double("timeout") { config.timeoutSeconds = seconds }
        if let words = arguments.int("minimum-words") { config.minWordsForLLM = words }
        if arguments.flag("locate") {
            guard let tool = kind.cliTool else { throw refuse("command") }
            config.cliPaths[kind.rawValue] = tool.locate() ?? ""
        }
        if arguments.has("effort") || arguments.has("fast-mode") {
            let ability = await Ability.of(config)
            if let effort = arguments.string("effort").flatMap(ThinkingEffort.init(rawValue:)) {
                guard ability.efforts.contains(effort) else {
                    throw ControlError(.invalidArgument, ability.efforts.isEmpty
                        ? "This model has no thinking effort setting."
                        : "This model takes these efforts: \(ability.efforts.map(\.rawValue).joined(separator: ", ")).",
                        details: ["efforts": .strings(ability.efforts.map(\.rawValue))])
                }
                config.thinkingEffort = effort
            }
            if let fast = arguments.bool("fast-mode") {
                guard !fast || ability.fastMode else { throw ControlError.invalid("This model has no fast mode.", next: "glyvox refinement models") }
                config.fastMode = fast
            }
            // Asking the command-line tool took a moment; never undo a change made meanwhile.
            guard container.settings.llm == before else { throw ControlError(.busy, "The refinement settings just changed. Try again.") }
        }
        try context.checkDataIsOpen()
        container.settings.llm = config
        if arguments.has("base-url"), config.keyRef != before.keyRef { await KeyHandlers.mentionMissingKey(config.keyRef, context) }
        return await ControlResult(describe(container))
    }

    private static func off(_ context: ControlContext) async throws -> ControlResult {
        context.container.settings.llm.select(.none)
        return ControlResult(["provider": .string(LLMProviderKind.none.rawValue)])
    }

    private static func test(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let active = container.profiles.activeProfile
        guard let profile = active.usesLLM ? active : RefinementProfile.defaults.first(where: { $0.id == RefinementProfile.cleanID }) else {
            throw ControlError(.internal, "The Clean profile is missing.")
        }
        let text = context.arguments.string("text") ?? RefinementSample.transcript(for: container.speechConfig)
        let outcome = try await RefinementRun.run(text, profile: profile, container)
        return ControlResult([
            "ok": true, "text": .string(outcome.text), "provider": .string(outcome.config.kind.rawValue),
            "model": .string(outcome.config.model), "seconds": .number(outcome.seconds),
        ])
    }

    // MARK: LM Studio

    private static func load(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let config = try managedConfig(container)
        context.progress("Loading \(config.model)")
        do { try await container.models.prepareLLM(config: config) } catch { throw RefinementRun.failure(error, config) }
        return try await managedState(container, wanted: true)
    }

    private static func unload(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        _ = try managedConfig(container)
        guard !container.models.dictationBusy else { throw ControlError(.busy, "A dictation is using the model.") }
        container.models.unloadLLM()
        return try await managedState(container, wanted: false)
    }

    private static func managedConfig(_ container: AppContainer) throws(ControlError) -> LLMConfig {
        let config = container.settings.llm
        guard config.kind == .openAICompatible else {
            throw ControlError(.unsupported, "Only a model in LM Studio is loaded and unloaded. The provider is \(RefinementNames.name(config.kind)).",
                               next: "glyvox refinement set --provider lm-studio")
        }
        guard !config.needsModel else { throw RefinementRun.missingModel(config) }
        return config
    }

    /// Loading and unloading go through LM Studio, which reports a change a moment later.
    private static func managedState(_ container: AppContainer, wanted: Bool) async throws -> ControlResult {
        let model = container.settings.llm.model
        for _ in 0..<20 {
            await container.models.refreshLLMStatus()
            switch container.models.llmStatus.state {
            case .loaded where wanted: return ControlResult(["loaded": true, "model": .string(model)])
            case .notLoaded where !wanted: return ControlResult(["loaded": false, "model": .string(model)])
            case .unreachable:
                throw ControlError(.setupRequired, "LM Studio's server is not running.", next: "Start the server in LM Studio")
            case .remote, .ready:
                throw ControlError(.unsupported, "This server does not let Glyvox load or unload models.")
            default: break
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw ControlError(.internal, wanted ? "LM Studio did not load the model." : "LM Studio did not unload the model.",
                           next: "glyvox refinement show")
    }
}
