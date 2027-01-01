import Foundation
import GlyvoxControl
import GlyvoxCore

/// `models`: the speech models on this Mac and online.
@MainActor
enum ModelHandlers {
    static let handlers: [String: ControlOperation] = [
        "models list": list,
        "models show": show,
        "models download": download,
        "models cancel": cancel,
        "models delete": delete,
        "models load": load,
        "models unload": unload,
        "models use": use,
        "models test": test,
        "models pin": { try await pin($0, true) },
        "models unpin": { try await pin($0, false) },
    ]

    private typealias Choice = SpeechModelResolver.Choice

    /// What Apple Speech is called on the command line; its catalogue ID says less.
    private static let appleSpeech = "apple-speech", speakers = "speakers"

    // MARK: Reading

    private static func find(_ context: ControlContext) throws -> Choice {
        try resolve(context.arguments.required("model"), context.container)
    }

    private static func resolve(_ query: String, _ container: AppContainer) throws(ControlError) -> Choice {
        let resolver = SpeechModelResolver(container)
        if ControlMatch.key(query) == appleSpeech, let apple = resolver.choices.first(where: { $0.config.kind == .apple }) { return apple }
        return try resolver.resolve(query)
    }

    private static func selects(_ choice: Choice, _ config: ASRConfig) -> Bool {
        choice.entry?.isSelected(config) ?? (choice.config.kind == config.kind && !config.needsModel && choice.config.speechModelID == config.speechModelID)
    }

    private static func isUsed(_ choice: Choice, _ container: AppContainer) -> Bool {
        container.speechModelUse { selects(choice, $0) } != nil
    }

    /// Whether a file that is running or waiting in the queue will use the model.
    static func isQueued(_ choice: SpeechModelResolver.Choice, _ container: AppContainer) -> Bool {
        container.queueUses { selects(choice, $0) }
    }

    private struct Files { var installed: Bool; var bytes: Int?; var update: ModelFileUpdate? }

    /// Installed state and size on disk, read off the main actor.
    private static func files(_ choices: [Choice]) async -> [Files] {
        let configs = choices.map { $0.config.kind.isLocal ? $0.config : nil }
        return await Task.detached {
            configs.map { config in
                guard let config, LocalModels.isInstalled(config) else { return Files(installed: false, bytes: nil) }
                return Files(installed: true, bytes: LocalModels.folder(for: config).map(size), update: ModelFileUpdate(of: config))
            }
        }.value
    }

    private nonisolated static func size(of folder: URL) -> Int {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
        return walk.reduce(0) { total, item in
            guard let values = try? (item as? URL)?.resourceValues(forKeys: keys), values.isRegularFile == true else { return total }
            return total + (values.fileSize ?? 0)
        }
    }

    private static func describe(_ choice: Choice, _ files: Files, _ container: AppContainer) -> JSONValue {
        let config = choice.config, local = config.kind.isLocal
        let languages = SpeechLanguagePolicy.capabilities(for: config)
        let downloadSize: String? = if case .download(let label) = choice.entry?.storage { label } else { nil }
        let tier: String? = switch choice.entry?.tier {
        case .verified: "verified"
        case .experimental: "experimental"
        case nil: nil
        }
        return [
            "id": .string(choice.id), "name": .string(config.displayName),
            "location": .string(local ? "local" : "cloud"), "provider": .string(config.kind.rawValue),
            "installed": local ? .bool(files.installed) : .null,
            "updateAvailable": local ? .bool(files.update != nil) : .null,
            "loaded": local ? .bool(container.engineStatus.state(for: config.engineID) == .ready) : .null,
            "downloading": .bool(container.downloads.jobs[config.engineID]?.progress != nil),
            "inUse": .bool(isUsed(choice, container)), "pinned": .bool(container.settings.pinnedSpeechModels.contains(choice.id)),
            "downloadSize": .optional(downloadSize), "sizeBytes": .optional(files.bytes),
            "languages": languages.supportedLanguages.map(JSONValue.strings) ?? .null,
            "detectsLanguage": .optional(languages.supportsAutomatic), "tier": .optional(tier),
        ]
    }

    private static func result(_ choice: Choice, _ context: ControlContext) async -> ControlResult {
        let files = await files([choice])[0]
        return ControlResult(["model": describe(choice, files, context.container)])
    }

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container, arguments = context.arguments
        var choices = SpeechModelResolver(container).choices
        if let location = arguments.string("location") { choices = choices.filter { $0.config.kind.isLocal == (location == "local") } }
        if let provider = arguments.string("provider").map(ControlMatch.key) {
            choices = choices.filter { providerNames($0).contains(provider) }
            guard !choices.isEmpty else { throw ControlError.notFound("provider", arguments.string("provider") ?? "", next: "glyvox models list") }
        }
        if let search = arguments.string("search").map(ControlMatch.key) {
            choices = choices.filter { searchText($0).contains(search) }
        }
        let measured = await files(choices)
        let rows = zip(choices, measured).filter { choice, files in
            if arguments.flag("installed") { return files.installed }
            guard let entry = choice.entry, !arguments.flag("all") else { return true }
            let plain = !entry.retired && entry.tier != .experimental
            return plain || files.installed || isUsed(choice, container) || container.settings.pinnedSpeechModels.contains(choice.id)
        }
        return ControlResult([
            "default": .optional(SpeechModelResolver.chosenID(of: container.settings.asr)),
            "active": .optional(SpeechModelResolver.chosenID(of: container.speechConfig)),
            "recommended": .string(ModelCatalogue.recommendation.model.catalogueID),
            "models": .array(rows.map { describe($0, $1, container) }),
        ])
    }

    private static func providerNames(_ choice: Choice) -> [String] {
        [choice.config.kind.rawValue, choice.config.kind.preset?.name, choice.entry?.vendor, choice.entry?.provider]
            .compactMap { $0 }.map(ControlMatch.key)
    }

    private static func searchText(_ choice: Choice) -> String {
        let codes = SpeechLanguagePolicy.capabilities(for: choice.config).supportedLanguages ?? []
        let english = Locale(identifier: "en")
        let languages = codes.flatMap { [english.localizedString(forLanguageCode: $0), SpeechLanguagePolicy.languageName($0)] }.compactMap { $0 }
        return ControlMatch.key(([choice.id, choice.config.displayName] + languages).joined(separator: "\n")) + "\n" + providerNames(choice).joined(separator: "\n")
    }

    private static func show(_ context: ControlContext) async throws -> ControlResult {
        try await result(find(context), context)
    }

    private static func pin(_ context: ControlContext, _ pinned: Bool) async throws -> ControlResult {
        let choice = try find(context)
        context.container.settings.setSpeechModel(choice.id, pinned: pinned)
        return await result(choice, context)
    }

    // MARK: Files

    private static func download(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container, arguments = context.arguments
        let query = try arguments.required("model")
        if ControlMatch.key(query) == speakers {
            guard !arguments.has("language"), !arguments.flag("use"), !arguments.flag("update") else {
                throw ControlError.invalid("speakers takes none of --use, --language and --update.")
            }
            return try await downloadSpeakers(context)
        }
        var choice = try resolve(query, container)
        guard choice.config.kind.isLocal else {
            throw ControlError.invalid("“\(choice.config.displayName)” runs online and has nothing to download.", next: "glyvox models use \(choice.id)")
        }
        if let language = arguments.string("language") {
            guard choice.config.kind == .apple else { throw ControlError.invalid("Only apple-speech is downloaded per language.") }
            var config = choice.config
            config.appleLocale = try await appleLocale(language)
            choice = Choice(id: choice.id, config: config, entry: choice.entry)
        }
        // Apple Speech counts as installed wherever macOS has it; its language may still be missing.
        let isApple = choice.config.kind == .apple
        if isApple, !LocalModels.isInstalled(choice.config) {
            throw ControlError(.unsupported, "Apple Speech needs macOS 26 or later.")
        }
        let files = await files([choice])[0], updates = arguments.flag("update"), name = choice.config.displayName
        if updates {
            guard !isApple else { throw ControlError.invalid("macOS updates Apple Speech by itself.") }
            guard files.installed else {
                throw ControlError(.setupRequired, "“\(name)” is not installed.", next: "glyvox models download \(choice.id)")
            }
        }
        let chosen = arguments.flag("use") ? container.settings.noteSpeechChoice() : nil
        var notice: String?
        if isApple || !files.installed || updates && files.update != nil {
            let config = choice.config
            if updates { container.downloadNewerFiles(of: config) } else { container.downloads.start(config) }
            let follow = Task { @MainActor () throws -> String? in
                try await wait(for: config, in: container, report: context)
                return finish(choice, chosen: chosen, container)
            }
            if !arguments.flag("detach") {
                do {
                    notice = try await withTaskCancellationHandler { try await follow.value } onCancel: { [cancellation = context.cancellation] in
                        // A closed connection leaves the download running in the app.
                        if cancellation.reason != .disconnected { Task { @MainActor in container.downloads.cancel(config) } }
                    }
                }
                await container.setupFacts.refresh(container.setupFactsInputs)
            }
        } else {
            notice = finish(choice, chosen: chosen, container)
            // Never downloaded without being asked for: a script that only makes sure of a model stays quick.
            let update = files.update.map { "A newer version of \(name) made fewer mistakes in Glyvox’s tests (\($0.sizeLabel)). To download it: glyvox models download \(choice.id) --update" }
                ?? (updates ? "Glyvox has no newer version of \(name)." : nil)
            notice = [notice, update].compactMap { $0 }.joined(separator: " ")
            if notice?.isEmpty == true { notice = nil }
        }
        var outcome = await result(choice, context)
        if let notice {
            context.notice(notice)
            outcome.data["notice"] = .string(notice)
        }
        return outcome
    }

    /// Follows one download in the app's own list until it ends.
    private static func wait(for config: ASRConfig, in container: AppContainer, report context: ControlContext) async throws {
        let id = config.engineID
        var cancelling = false, isWaiting = false
        while let job = container.downloads.jobs[id] {
            cancelling = cancelling || job.cancelling
            guard let progress = job.progress else {
                guard let problem = job.error else { return }
                let again = "glyvox models download \(SpeechModelResolver.id(of: config))" + (job.isUpdate ? " --update" : "")
                let kept = job.isUpdate ? " The installed version keeps working." : ""
                // Stopped in Models or by another command, which may be over between two looks.
                if cancelling || job.isCancelled { throw ControlError(.cancelled, "The download was cancelled.\(kept)", next: again) }
                throw ControlError(.internal, "The download failed: \(problem)\(kept)", next: job.canRetry ? again : "glyvox models list")
            }
            if progress.phase == .waiting, !isWaiting {
                isWaiting = true
                context.progress("Downloaded. Waiting until Glyvox is idle to install it")
            }
            context.progress(fraction: progress.fraction)
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Makes a finished download the default when `--use` asked for it. Returns why it is not, if so.
    private static func finish(_ choice: Choice, chosen: SpeechChoice?, _ container: AppContainer) -> String? {
        var notice: String?
        if let chosen {
            let isNewest = container.settings.isNewest(chosen)
            var wanted = container.settings.asr
            container.useDownloaded(chosen) { config in
                select(choice, &config)
                if choice.config.kind == .apple { config.appleLocale = choice.config.appleLocale }
                wanted = config
            }
            if !selects(choice, container.settings.asr) {
                let name = choice.config.displayName
                notice = isNewest
                    ? "\(name) is downloaded but not the default. \(languageProblem(wanted)?.message ?? "It cannot be used now.") "
                        + "To switch, give a language it supports: glyvox models use \(choice.id) --language <code>"
                    : "\(name) is downloaded but not the default, because another model was chosen meanwhile. To switch: glyvox models use \(choice.id)"
            }
        }
        if container.speechConfig.engineID == choice.config.engineID { container.models.loadSpeechModel() }
        return notice
    }

    private static func downloadSpeakers(_ context: ControlContext) async throws -> ControlResult {
        guard context.container.experiments[.speakerIdentification] else {
            throw ControlError(.setupRequired, "Identify speakers is an experiment that is turned off.",
                               next: "glyvox experiments set \(ExperimentalFeature.speakerIdentification.rawValue) on")
        }
        let installed = await Task.detached { LocalSpeakerDiarizer.isInstalled }.value
        if !installed {
            let work = Task { [downloader = context.container.modelDownloader] in
                try await downloader.downloadSpeakerModel { [report = context.report] in
                    report(.progress(nil, fraction: $0.fraction, data: nil))
                }
            }
            if !context.arguments.flag("detach") {
                do {
                    try await withTaskCancellationHandler { try await work.value } onCancel: { [cancellation = context.cancellation] in
                        if cancellation.reason != .disconnected { work.cancel() }
                    }
                } catch let error where !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                    let canRetry = (error as? ModelDownloader.DownloadError)?.retryCanHelp ?? true
                    throw ControlError(.internal, "The download failed: \(error.localizedDescription)",
                                       next: canRetry ? "glyvox models download speakers" : nil)
                } catch { throw ControlError(.cancelled, "The download was cancelled.", next: "glyvox models download speakers") }
            }
        }
        let ready = await Task.detached { LocalSpeakerDiarizer.isInstalled }.value
        return ControlResult(["model": ["id": .string(speakers), "name": "Speaker identification", "location": "local",
                                        "installed": .bool(ready), "downloading": .bool(!ready)]])
    }

    private static func cancel(_ context: ControlContext) async throws -> ControlResult {
        let choice = try find(context)
        guard context.container.downloads.jobs[choice.config.engineID]?.progress != nil else {
            throw ControlError.invalid("“\(choice.config.displayName)” is not downloading.", next: "glyvox models list")
        }
        context.container.downloads.cancel(choice.config)
        for _ in 0..<40 where context.container.downloads.jobs[choice.config.engineID]?.progress != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        return await result(choice, context)
    }

    private static func delete(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let choice = try find(context)
        let config = choice.config, name = config.displayName
        guard config.kind.isLocal, LocalModels.folder(for: config) != nil else {
            throw ControlError.invalid("“\(name)” has no downloaded files.", next: "glyvox models list --installed")
        }
        let files = await files([choice])[0]
        let partial = await Task.detached {
            LocalModels.folder(for: config).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                || ModelDownloader.savedFraction(of: config) != nil
        }.value
        guard files.installed || partial else { throw ControlError.invalid("“\(name)” is not installed.", next: "glyvox models list --installed") }
        func refusal(_ block: SpeechModelDeletionBlock) -> ControlError {
            switch block {
            case .inUse(.appRule(let profile)):
                ControlError.invalid("“\(name)” is used by the profile “\(profile)”.", next: "glyvox profiles edit \(ReadinessChecks.quoted(profile)) --speech-model default")
            case .inUse: ControlError.invalid("“\(name)” is the model dictation uses. Choose another first.", next: "glyvox models use <model>")
            case .downloading: ControlError(.busy, "“\(name)” is downloading.", next: "glyvox models cancel \(choice.id)")
            case .busy: ControlError(.busy, "Glyvox is using speech models. Try again when it is done.")
            case .queued: ControlError(.busy, "“\(name)” is needed by a transcription job that has not finished.", next: "glyvox jobs list")
            }
        }
        if let block = container.deletionBlock(of: config) { throw refusal(block) }
        if !context.isDryRun {
            do { try await container.deleteSpeechModel(config) } catch let block as SpeechModelDeletionBlock { throw refusal(block) } catch {
                throw ControlError(.internal, "The files could not be deleted: \(error.localizedDescription)")
            }
            await container.setupFacts.refresh(container.setupFactsInputs)
        }
        return ControlResult(["removed": [["id": .string(choice.id), "name": .string(name), "sizeBytes": .optional(files.bytes)]]])
    }

    // MARK: Memory

    private static func load(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let choice = try find(context)
        try await checkInstalled(choice)
        guard !container.models.dictationBusy else { throw ControlError(.busy, "Glyvox is transcribing. Try again when it is done.") }
        context.progress("Loading \(choice.config.displayName)")
        do { try await container.factory.prepare(choice.config, installsLanguage: true) } catch is CancellationError { throw CancellationError() } catch {
            throw ControlError(.internal, "The model did not load: \(error.localizedDescription)", next: "glyvox doctor")
        }
        return await result(choice, context)
    }

    private static func unload(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        func isLoaded(_ choice: Choice) -> Bool {
            choice.config.kind.isLocal && container.engineStatus.state(for: choice.config.engineID) == .ready
        }
        let loaded = if context.arguments.has("model") { try [find(context)].filter(isLoaded) } else {
            SpeechModelResolver(container).choices.filter(isLoaded)
        }
        guard !container.models.dictationBusy else { throw ControlError(.busy, "Glyvox is transcribing. Try again when it is done.") }
        // The engine factory keeps one speech model in memory, so this frees exactly that one.
        if !loaded.isEmpty { await container.factory.unloadAll() }
        return ControlResult(["unloaded": .array(loaded.filter { !isLoaded($0) }.map(\.summary))])
    }

    private static func checkInstalled(_ choice: Choice) async throws {
        guard choice.config.kind.isLocal else {
            throw ControlError.invalid("“\(choice.config.displayName)” runs online and is never loaded.", next: "glyvox models list --location local")
        }
        guard await files([choice])[0].installed else {
            throw ControlError(.setupRequired, "“\(choice.config.displayName)” is not installed.", next: "glyvox models download \(choice.id)")
        }
    }

    // MARK: Choosing

    private static func use(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container, arguments = context.arguments
        let choice = try find(context)
        if choice.config.kind.isLocal { try await checkInstalled(choice) }
        var config = container.settings.asr
        select(choice, &config)
        if let address = arguments.string("base-url") {
            guard config.kind == .openAICompatible else {
                throw ControlError.invalid("--base-url is for your own server.", next: "glyvox models use custom/<model> --base-url \(address)")
            }
            guard RecordingPrerequisites.isValidEndpoint(address) else { throw ControlError.invalid("“\(address)” is not an http or https address.") }
            config.baseURL = address
            let saved = container.settings.asr
            // A server in use keeps its key, wherever an earlier version saved it.
            if saved.kind != .openAICompatible || saved.baseURL != address, usesProviderKey(config) {
                config.apiKeyRef = customKey
                context.notice("If your server needs a key, save it with: \(KeyHandlers.setCommand(customKey))")
            }
        }
        if let language = arguments.string("language") { config.language = try speechLanguage(language) }
        if let locale = arguments.string("apple-locale") { config.appleLocale = try await appleLocale(locale) }
        if let script = arguments.string("chinese-script").flatMap(ChineseScript.init(rawValue:)) { config.chineseScript = script }
        if let problem = languageProblem(config) {
            // The window lets the two disagree and says so; only a language given here is refused.
            if arguments.has("language") { throw problem }
            context.notice(problem.message)
        }
        container.settings.chooseSpeech(config)
        var outcome = await result(choice, context)
        outcome.data["language"] = .string(config.language.isEmpty ? "auto" : config.language)
        outcome.data["appleLocale"] = .string(config.appleLocale)
        outcome.data["chineseScript"] = .string(config.chineseScript.rawValue)
        let profile = container.profiles.activeProfile
        outcome.data["overriddenByProfile"] = .optional(profile.speechModel == nil ? nil : profile.displayName)
        return outcome
    }

    /// The key of the person's own speech server.
    private static let customKey = "asr.custom"

    /// Whether the server would get the key of a provider it does not belong to. Switching to a server
    /// keeps the key of the provider used before.
    private static func usesProviderKey(_ config: ASRConfig) -> Bool {
        func origin(_ address: String) -> [String?] {
            let url = URL(string: address)
            return [url?.scheme?.lowercased(), url?.host?.lowercased()]
        }
        return EndpointPreset.asr.contains { $0.keyRef == config.apiKeyRef && origin($0.baseURL) != origin(config.baseURL) }
    }

    private static func select(_ choice: Choice, _ config: inout ASRConfig) {
        if let entry = choice.entry { return entry.select(&config) }
        config.select(choice.config.kind)
        if choice.config.kind == .openAICompatible { config.model = choice.config.model } else { config.selectModel(choice.config.model) }
    }

    /// The stored form of a language: its canonical code, or empty for automatic detection.
    static func speechLanguage(_ text: String) throws(ControlError) -> String {
        do { return try SpeechLanguagePolicy.canonicalLanguage(text) ?? "" } catch {
            throw .invalid("“\(text)” is not a language code. Use a code such as en, ja or zh, or auto.")
        }
    }

    static func languageProblem(_ config: ASRConfig) -> ControlError? {
        do { _ = try SpeechLanguagePolicy.resolve(config); return nil } catch {
            let capabilities = SpeechLanguagePolicy.capabilities(for: config)
            let language = config.language.isEmpty ? "automatic language detection" : "the speech language “\(config.language)”"
            return ControlError(.invalidArgument, "\(config.displayName) does not support \(language).", next: "glyvox settings set speech.language <language>",
                                details: ["languages": capabilities.supportedLanguages.map(JSONValue.strings) ?? .null])
        }
    }

    /// The supported Apple Speech locale equal to `text`, as macOS writes it.
    static func appleLocale(_ text: String) async throws(ControlError) -> String {
        func key(_ value: String) -> String { ControlMatch.key(value).replacingOccurrences(of: "_", with: "-") }
        let supported: [String]
        do { supported = try await AppleSpeechTranscriber.answeredLocaleIdentifiers() } catch {
            throw ControlError(.internal, "macOS did not say which languages Apple Speech has. Try again.")
        }
        guard let found = supported.first(where: { key($0) == key(text) }) else {
            throw ControlError(.invalidArgument, supported.isEmpty ? "Apple Speech is not available on this Mac."
                               : "Apple Speech has no language “\(text)”.",
                               details: ["languages": .strings(supported.map { $0.replacingOccurrences(of: "_", with: "-") })])
        }
        return found.replacingOccurrences(of: "_", with: "-")
    }

    // MARK: Connection

    private static func test(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let choice = try context.arguments.has("model") ? find(context)
            : Choice(id: SpeechModelResolver.id(of: container.speechConfig), config: container.speechConfig, entry: nil)
        let config = choice.config, name = config.displayName
        guard !config.kind.isLocal else { throw ControlError.invalid("“\(name)” runs on this Mac and needs no connection.", next: "glyvox models list --location cloud") }
        guard config.kind.preset != nil else { throw ControlError(.unsupported, "Glyvox cannot test your own speech server without sending audio.") }
        guard !config.needsModel else { throw ControlError(.setupRequired, "\(name) has no model chosen.", next: SpeechModelResolver.chooseCommand(config)) }
        let keychain = container.controlKeychain, account = config.keyRef, isolated = container.isolatedData
        let setKey = KeyHandlers.setCommand(account)
        let key = try await Task.detached { try keychain.read(account) }.valueOr(ControlError(.setupRequired, "The \(name) key is locked.", next: "Settings > Models"))
        guard let key, !key.isEmpty, !isolated else { throw ControlError(.setupRequired, "\(name) has no usable API key.", next: setKey) }
        let started = ContinuousClock.now
        do { _ = try await SpeechConnectionChecker().check(config: config, apiKey: key) } catch let error as SpeechConnectionError {
            throw switch error {
            case .missingKey, .invalidKey: ControlError(.setupRequired, "The provider rejected the API key.", next: setKey)
            case .permissionDenied: ControlError(.setupRequired, "The key may not run this check. Look at its permissions in the provider's console.", next: setKey)
            case .unsupportedProvider: ControlError(.unsupported, "Glyvox cannot test this provider.")
            case .invalidResponse: ControlError(.internal, "The provider returned an unexpected answer.")
            case .rateLimited: ControlError(.internal, "The provider's rate or quota limit was reached.")
            case .timedOut: ControlError(.internal, "The provider did not answer in time.")
            case .network: ControlError(.internal, "The provider could not be reached.")
            case .modelUnavailable, .openRouterModelUnlisted: ControlError(.notFound, "The key works, but the provider does not list this model.", next: "glyvox models list --location cloud")
            case .server(let status): ControlError(.internal, "The provider returned HTTP \(status).")
            }
        }
        return ControlResult(["ok": true, "model": .string(choice.id), "seconds": .number((ContinuousClock.now - started) / .seconds(1))])
    }
}

private extension Task {
    /// The value, or `replacement` for any failure, so no system message reaches a person in another language.
    func valueOr(_ replacement: ControlError) async throws(ControlError) -> Success {
        switch await result {
        case .success(let value): return value
        case .failure: throw replacement
        }
    }
}
