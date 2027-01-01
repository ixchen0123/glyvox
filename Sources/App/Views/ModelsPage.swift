import GlyvoxCore
import SwiftUI

struct ModelsPage: View {
    @Environment(AppContainer.self) private var container
    @State private var query = ""
    /// AD-108: one speech table, browsing local or cloud models. Opens on this Mac.
    @State private var category: Category = .local
    @State private var localProvider: String?
    @State private var cloudProvider: ASRProviderKind?
    /// Experimental models stay one click away; searching always includes them.
    @State private var showsExperimental = false
    @State private var installedIDs: Set<String> = []
    @State private var initialized = false
    @State private var openRouterModels: [SpeechModelInfo] = []
    @State private var openRouterLoading = false
    @State private var openRouterCatalogError: String?
    @State private var openRouterRefreshID = UUID()
    /// AD-122: the language sheet a row's tag opened.
    @State private var infoSheet: ModelInfo?

    enum Category: String, CaseIterable, Identifiable {
        case local, cloud
        var id: String { rawValue }
        var title: String {
            switch self {
            case .local: return String(localized: "On this Mac")
            case .cloud: return String(localized: "Cloud")
            }
        }
    }

    /// Choosing a provider lists all of its models; All keeps the compact set
    /// unless the full list is shown.
    private var showsFullLocalList: Bool { container.settings.showsAllLocalModels || localProvider != nil }

    private var localModels: [ModelEntry] {
        let provider = showsFullLocalList ? localProvider : nil
        return ModelCatalogue.entries.filter {
            (provider == nil || $0.provider == provider) &&
                matches([$0.title, $0.provider, $0.vendor, $0.note] + $0.tags + ($0.languages?.names ?? []))
        }
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// AD-071: the compact recommended set plus the user's models, or, when
    /// showing all models or searching, Recommended, then Verified (with
    /// built-in) rows, then the Experimental disclosure and, when open or
    /// searching, its rows. Pinned models come first outside search (AD-124).
    /// Each item is one list cell.
    private var localItems: [LocalModelItem] {
        ModelCatalogue.localItems(localModels, shortlist: ModelCatalogue.shortlist, inUse: inUseIDs,
                                  pinned: container.settings.pinnedSpeechModels,
                                  showsAll: showsFullLocalList,
                                  expanded: showsExperimental, searching: isSearching)
    }

    /// Entries the user relies on stay listed in the compact set and in a
    /// collapsed Experimental group: the app default, the active profile's
    /// model, running downloads, installed files and unfinished ones (checked on a worker).
    private var inUseIDs: Set<String> {
        let asr = container.settings.asr
        let speech = container.speechConfig
        var ids = installedIDs
        for entry in ModelCatalogue.entries {
            if entry.isSelected(asr) || entry.isSelected(speech)
                || container.downloads.jobs[entry.config(from: asr).engineID] != nil {
                ids.insert(entry.id)
            }
        }
        return ids
    }

    /// Built-in Apple Speech is always available, so it only counts when in use.
    private func refreshInstalled() async {
        let asr = container.settings.asr
        let candidates = ModelCatalogue.entries.filter(\.isDownloadable).map { ($0.id, $0.config(from: asr)) }
        let installed = await Task.detached(priority: .utility) {
            Set(candidates.filter { LocalModels.isInstalled($0.1) || ModelDownloader.savedFraction(of: $0.1) != nil }.map(\.0))
        }.value
        guard !Task.isCancelled else { return }
        installedIDs = installed
    }

    /// Shows or hides the full local catalogue; the choice is remembered.
    private var showAllModelsButton: some View {
        let showsAll = container.settings.showsAllLocalModels
        return Button {
            container.settings.showsAllLocalModels.toggle()
        } label: {
            if showsAll {
                Text("Show Recommended Only")
            } else {
                Text("Show All Models (\(ModelCatalogue.offered(ModelCatalogue.entries, inUse: inUseIDs.union(container.settings.pinnedSpeechModels)).count))")
            }
        }
        .buttonStyle(SoftButtonStyle())
        .help(showsAll ? String(localized: "List only the recommended models and the models you use.")
              : String(localized: "List every local model, with provider filters and experimental models."))
        .accessibilityIdentifier("models.show-all")
    }

    private var localProviders: [String] {
        Array(Set(ModelCatalogue.entries.map(\.provider))).sorted()
    }

    private struct CloudEntry: Identifiable {
        let preset: EndpointPreset.Speech
        let model: SpeechModelInfo
        var id: String { "\(preset.id)/\(model.id)" }
    }

    /// Pinned models first outside search (AD-124), then provider order.
    private var visibleCloudModels: [CloudEntry] {
        ModelCatalogue.pinnedFirst(matchingCloudModels, pinned: container.settings.pinnedSpeechModels,
                                   searching: isSearching, id: \.id)
    }

    private var matchingCloudModels: [CloudEntry] {
        EndpointPreset.asr.filter { cloudProvider == nil || $0.kind == cloudProvider }.flatMap { preset in
            speechModels(for: preset).filter { model in
                var config = ASRConfig()
                config.select(preset.kind)
                config.selectModel(model.id)
                let languages = ModelLanguageInfo.make(id: "\(preset.id)/\(model.id)", title: model.title, config: config)
                return matches([preset.name, model.id, model.title, model.quality, model.qualityDetail] + languages.names)
            }.map { CloudEntry(preset: preset, model: $0) }
        }
    }

    /// The app default and the active profile's own model both count as in use.
    private var showsOpenRouter: Bool {
        OpenRouterSpeechCatalog.isNeeded(browsing: cloudProvider, inUse: [container.settings.asr.kind, container.speechConfig.kind])
    }

    /// The model in use is not one its provider lists. Dictation still sends it as saved (AD-289).
    private var selectedModelUnlisted: Bool {
        let asr = container.settings.asr
        guard cloudProvider == nil || cloudProvider == asr.kind else { return false }
        guard asr.kind == .openRouter else { return asr.isModelUnlisted }
        return openRouterCatalogError == nil && !openRouterModels.isEmpty && !openRouterModels.contains { $0.id == asr.model }
    }

    /// The provider's models, led by the one saved for it when it is not among them.
    private func speechModels(for preset: EndpointPreset.Speech) -> [SpeechModelInfo] {
        var models = preset.kind == .openRouter && !openRouterModels.isEmpty ? openRouterModels : SpeechModelInfo.offered(for: preset.kind)
        var config = container.settings.asr
        config.select(preset.kind)
        if let saved = config.selectedSpeechModel, !models.contains(where: { $0.id == saved.id }) { models.insert(saved, at: 0) }
        return models
    }

    /// Where the table opens. Results of a search stay at the top.
    private func rowInUse(_ ids: [String], id: String?) -> ModelTableOpening.Row? {
        guard !isSearching, let id else { return nil }
        return .init(id: id, position: ids.firstIndex(of: id))
    }

    private func matches(_ values: [String]) -> Bool {
        TextSearch(query).map { values.contains(where: $0.matches) } ?? true
    }

    var body: some View {
        ScrollViewReader { proxy in
            page.onChange(of: container.navigation.scrollsToRefinement, initial: true) { _, requested in
                guard requested else { return }
                container.navigation.scrollsToRefinement = false
                Task {
                    // Installed models add rows above; measure them before jumping.
                    await refreshInstalled()
                    // One turn for that layout. Never animated: see SettingsSearchScaffold.
                    try? await Task.sleep(for: .milliseconds(50))
                    var jump = Transaction()
                    jump.disablesAnimations = true
                    withTransaction(jump) { proxy.scrollTo(Self.refinementSection, anchor: .top) }
                }
            }
        }
    }

    private static let refinementSection = "models.refinement"

    @ViewBuilder private var page: some View {
        @Bindable var settings = container.settings
        PageScaffold(.models) {
            if container.profiles.activeProfile.speechModel != nil {
                SettingsCard {
                    SettingRow(title: "\(container.profiles.activeProfile.displayName) uses its own speech model",
                               subtitle: "Selections here change the app default") {
                        Button("Profiles") { container.navigation.page = .profiles }
                            .buttonStyle(SoftButtonStyle())
                    }
                }
            }
            PageSection("Speech models", trailing: {
                HStack(spacing: Theme.sectionTitleSpacing) {
                    if category == .cloud, showsOpenRouter {
                        RefreshButton(loading: openRouterLoading, help: "Refresh OpenRouter speech models") {
                            openRouterRefreshID = UUID()
                        }
                    }
                    if RenderMode.offersKeyedProviders {
                        SoftPicker("Speech model location", selection: $category, width: 140) {
                            ForEach(Category.allCases) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("models.category")
                    }
                    switch category {
                    case .local:
                        SoftPicker("Local speech provider", selection: $localProvider, width: 160) {
                            Text("All").tag(String?.none)
                            ForEach(localProviders, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    case .cloud:
                        SoftPicker("Cloud speech provider", selection: $cloudProvider, width: 160) {
                            Text("All").tag(ASRProviderKind?.none)
                            ForEach(EndpointPreset.asr) { Text($0.name).tag(Optional($0.kind)) }
                        }
                    }
                }
            }) {
                switch category {
                case .local: localModelsTable
                case .cloud: cloudModels
                }
            }
            // Finished or cancelled downloads change which files are installed.
            .task(id: container.downloads.jobs.keys.sorted()) { await refreshInstalled() }
            .onChange(of: container.downloads.unseenFailures, initial: true) { _, _ in container.downloads.markFailuresSeen() }

            if RenderMode.offersKeyedProviders { customSpeechSettings }

            PageSection("Speech options") {
                SettingsCard {
                    SpeechLanguageSettings()
                }
            }

            PageSection("Refinement", trailing: {
                SoftPicker("Refinement provider", selection: Binding(
                    get: { settings.llm.kind },
                    set: { settings.llm.select($0) }
                ), width: 200) {
                    ForEach(LLMProviderKind.allCases.filter { RenderMode.offersKeyedProviders || !$0.requiresKey }) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
            }) {
                RefinementSettings()
            }
            .id(Self.refinementSection)

            if settings.livePreviewEnabled && settings.livePreviewSource == .appleSpeech { SpeechPreviewSettings() }

            PageSection("Memory") {
                SettingsCard {
                    SettingRow(title: "Unload idle speech model", subtitle: "Frees memory between dictations") {
                        SoftPicker("Unload idle speech model", selection: $settings.idleUnloadMinutes, width: 140) {
                            ForEach([5, 10, 30], id: \.self) { minutes in
                                Text("After \(minutes) min").tag(minutes)
                            }
                            Text("Never").tag(0)
                        }
                    }
                    if settings.llm.kind == .openAICompatible {
                        RowDivider()
                        SettingRow(title: "Unload LM Studio model on quit") {
                            Toggle("Unload LM Studio model when quitting", isOn: $settings.unloadLLMOnQuit).labelsHidden().toggleStyle(.softSwitch)
                        }
                    }
                }
            }

        } accessory: {
            SearchField(text: $query, placeholder: "Search models")
        }
        .environment(\.showModelInfo, ShowModelInfoAction { infoSheet = $0 })
        .sheet(item: $infoSheet) { ModelInfoSheet(info: $0) }
        .onAppear {
            if !initialized {
                if RenderMode.offersKeyedProviders,
                   let value = RenderMode.value("FILTER").flatMap(Category.init(rawValue:)) {
                    category = value
                }
                localProvider = RenderMode.value("LOCAL_PROVIDER")
                showsExperimental = RenderMode.value("SHOW_EXPERIMENTAL") == "1"
                // Renders of the full table: SHOW_ALL_MODELS=1, or the Experimental group.
                if RenderMode.isActive, let value = RenderMode.value("SHOW_ALL_MODELS") ?? (showsExperimental ? "1" : nil) {
                    settings.showsAllLocalModels = value == "1"
                }
                cloudProvider = RenderMode.value("CLOUD_PROVIDER").flatMap(ASRProviderKind.init(rawValue:))
                query = RenderMode.value("MODEL_QUERY") ?? ""
                initialized = true
            }
            Task { await container.models.refreshLLMStatus() }
        }
    }

    @ViewBuilder
    private var localModelsTable: some View {
        @Bindable var settings = container.settings
        let items = localItems
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            ModelTable(cost: .storage, rowCount: items.count,
                       capped: showsFullLocalList || isSearching,
                       inUse: rowInUse(items.map(\.id), id: ModelCatalogue.entries.first { $0.isSelected(settings.asr) }?.id)) {
                if items.isEmpty {
                    EmptyNote("No local models match your search.")
                        .padding(Theme.cardPadding)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    VStack(spacing: 0) {
                        if index > 0 { RowDivider() }
                        switch item {
                        case let .model(entry, header, role):
                            if let header { LocalModelGroupHeader(header: header) }
                            ModelRow(entry: entry, role: role, listed: {
                                items.compactMap { if case .model(let entry, _, _) = $0 { entry } else { nil } }
                            })
                        case let .experimental(count, kept, expanded, searching):
                            ExperimentalModelsDisclosure(count: count, kept: kept, expanded: expanded, searching: searching) {
                                showsExperimental.toggle()
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .modelTableRow()
                }
            }
            .id("\(settings.showsAllLocalModels)|\(localProvider ?? "all")|\(query)")
            HStack(alignment: .center, spacing: Theme.controlSpacing) {
                EmptyNote("Relative ratings; results vary by Mac, language and audio.")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !isSearching, localProvider == nil { showAllModelsButton }
            }
        }
    }

    private var cloudModels: some View {
        let visible = visibleCloudModels
        return Group {
            VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
                if showsOpenRouter && (openRouterCatalogError != nil || openRouterLoading) || selectedModelUnlisted {
                    VStack(alignment: .leading, spacing: 4) {
                        if showsOpenRouter, let openRouterCatalogError {
                            Text(openRouterCatalogError)
                        } else if showsOpenRouter, openRouterLoading {
                            Text("Loading speech models…")
                        }
                        if selectedModelUnlisted {
                            Label {
                                Text(verbatim: "\(container.settings.asr.modelDisplayName): \(ASRConfig.unlistedModelNote)")
                            } icon: { Image(systemName: "exclamationmark.triangle") }
                                .foregroundStyle(.orange)
                                .accessibilityIdentifier("models.unlisted")
                        }
                    }
                    .appFont(.detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                let asr = container.settings.asr
                ModelTable(cost: .pricing, rowCount: visible.count,
                           inUse: rowInUse(visible.map(\.id), id: asr.kind.preset.map { "\($0.id)/\(asr.speechModelID)" })) {
                    if visible.isEmpty {
                        EmptyNote("No cloud models match your search.")
                            .padding(Theme.cardPadding)
                    }
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, entry in
                        VStack(spacing: 0) {
                            if index > 0 { RowDivider() }
                            CloudModelRow(preset: entry.preset, model: entry.model)
                        }
                        .accessibilityElement(children: .contain)
                        .modelTableRow()
                    }
                }
                .id("\(cloudProvider?.rawValue ?? "all")|\(query)")
                if let preset = cloudProvider?.preset ?? container.settings.asr.kind.preset {
                    cloudSettings(for: preset)
                }
            }
        }
        .task(id: "\(showsOpenRouter)|\(openRouterRefreshID)") {
            if showsOpenRouter { await refreshOpenRouterModels() }
        }
    }

    private func cloudSettings(for preset: EndpointPreset.Speech) -> some View {
        var config = container.settings.asr
        // Inspect the browsed provider's saved setup without selecting it.
        config.select(preset.kind)
        let selected = speechModels(for: preset).first { $0.id == config.model } ?? config.selectedSpeechModel
        return VStack(spacing: Theme.sectionTitleSpacing) {
            if let selected { CloudModelDetails(preset: preset, model: selected) }
            SettingsCard { SpeechKeyRows(preset: preset, config: config) }
        }
        .id(preset.id)
    }

    private func refreshOpenRouterModels() async {
        guard !RenderMode.isActive else { return }
        openRouterLoading = true
        openRouterCatalogError = nil
        defer { openRouterLoading = false }
        do {
            let fetched = try await OpenRouterSpeechCatalog.fetch()
            guard !Task.isCancelled else { return }
            if fetched.isEmpty {
                openRouterCatalogError = String(localized: "OpenRouter returned no speech models. Showing curated choices.")
            } else {
                openRouterModels = fetched
                container.settings.openRouterDates.learned(from: fetched)
            }
        } catch {
            guard !Task.isCancelled else { return }
            openRouterCatalogError = openRouterModels.isEmpty
                ? String(localized: "Catalog unavailable; showing saved choices. Try Refresh.")
                : String(localized: "Refresh failed; showing the last list.")
        }
    }

    @ViewBuilder
    private var customSpeechSettings: some View {
        @Bindable var settings = container.settings
        let isInUse = settings.asr.kind == .openAICompatible
        // A profile can have a server of its own, and its key has no other field.
        let sharedKeys = SharedServerKey.all(profiles: container.profiles, settings: settings)
        let keys = SpeechServerKey.all(profiles: container.profiles, settings: settings)
        // The app default's comes first, unless that server gets a provider's key or has no address yet.
        let own = isInUse && settings.asr.providerOfSharedKey == nil ? keys.first { $0.account == settings.asr.keyRef } : nil
        let others = keys.filter { $0 != own }
        if !sharedKeys.isEmpty || !keys.isEmpty {
            PageSection("Custom speech endpoint") {
                SettingsCard {
                    ForEach(sharedKeys) { key in
                        NoticeRow("\(key.server) uses the API key saved for \(key.provider.name).") {
                            Button("Use a Separate Key") { key.separate(profiles: container.profiles, settings: settings) }
                        }
                        if isInUse || !others.isEmpty || key != sharedKeys.last { RowDivider() }
                    }
                    if isInUse {
                        // Above its key, as for refinement: a new key saved first would go to the server before.
                        ServerAddressRow(field: .speechAddress)
                        RowDivider()
                        if let own {
                            speechServerKeyRow(own, isOnly: keys.count == 1 && own.servers.count == 1)
                            RowDivider()
                        }
                        ModelField(title: "Model", model: $settings.asr.model, baseURL: settings.asr.baseURL, apiKeyRef: settings.asr.apiKeyRef, speechOnly: true)
                    }
                    ForEach(others) { key in
                        if isInUse || key != others.first { RowDivider() }
                        speechServerKeyRow(key)
                    }
                }
            }
        }
    }

    /// Names the servers unless Base URL right above already does.
    private func speechServerKeyRow(_ key: SpeechServerKey, isOnly: Bool = false) -> some View {
        SettingRow(title: "API key", detail: isOnly ? String(localized: "Audio is sent to your configured endpoint")
                   : key.servers.formatted(.list(type: .and, width: .narrow))) {
            APIKeyField(account: key.account).id(key.account)
        }
    }
}

extension ASRConfig {
    static var unlistedModelNote: String {
        String(localized: "Not in the model list. If transcription fails, choose another model.")
    }
}

struct CloudModelDetails: View {
    let preset: EndpointPreset.Speech
    let model: SpeechModelInfo
    /// Renders open it.
    @State var expanded = false

    var body: some View {
        Card(spacing: Theme.controlSpacing) {
            DisclosureGroup("Pricing and performance", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    if preset.kind != .openRouter { Text(model.qualityDetail) }
                    Text(model.billing)
                    Text(model.speedDetail)
                    if model.realtimeSpeedFactor != nil {
                        Text("Provider benchmarks: speed = audio ÷ processing time; accuracy = 1 − WER. Your results may vary.")
                    }
                    if let checked = model.checkedText(.abbreviated) {
                        Text("Provider data · \(checked) · excludes add-ons and discounts")
                    }
                    if preset.kind == .openRouter { Text("Availability and prices vary. See current provider pricing.") }
                    HStack(spacing: 16) {
                        Link(preset.kind == .openRouter ? "OpenRouter model page" : "Official model documentation", destination: model.documentationURL)
                        Link(preset.kind == .openRouter ? "Speech model catalog" : "Official pricing", destination: preset.pricingURL)
                    }.foregroundStyle(Color.accentColor)
                }
                .supportingText()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.sectionTitleSpacing)
            }
            .settingsDisclosure()
        }
        .onAppear {
            if RenderMode.isActive,
               RenderMode.value("DETAILS") == "1" { expanded = true }
        }
    }
}

/// The same key row as refinement, plus a connection test of the saved key.
struct SpeechKeyRows: View {
    let preset: EndpointPreset.Speech
    let config: ASRConfig
    @State private var message: String?
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()

    private var keySubtitle: String {
        switch preset.kind {
        case .elevenLabs: return String(localized: "Needs User Read permission")
        case .openRouter: return String(localized: "Shared with OpenRouter refinement")
        default: return String(localized: "Stored in your Keychain")
        }
    }

    var body: some View {
        SettingRow(title: "\(preset.name) API key", detail: keySubtitle) {
            APIKeyField(account: preset.keyRef, console: preset.consoleURL)
        }
        RowDivider()
        SettingRow(title: "Connection", detail: message) {
            if task != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { cancel(); message = String(localized: "Connection test cancelled.") }
                        .buttonStyle(SoftButtonStyle())
                }
            } else {
                Button("Test") { test() }
                    .buttonStyle(SoftButtonStyle())
                    .help("Checks API access without sending audio. Transcription permissions and billing are not tested.")
            }
        }
        .task(id: preset.keyRef) {
            // Offscreen verification never reads the user's credentials.
            switch RenderMode.value("CONNECTION") {
            case "testing": task = Task { try? await Task.sleep(for: .seconds(60)) }
            case "success": message = "Connected. API key accepted."
            case "error": message = SpeechConnectionError.permissionDenied.localizedDescription
            default: break
            }
        }
        .onChange(of: config.engineID) { _, _ in cancel(); message = nil }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didChange).receive(on: DispatchQueue.main)) { note in
            guard note.object as? String == preset.keyRef else { return }
            cancel()
            message = nil
        }
        .onDisappear { cancel() }
    }

    private func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
    }

    private func test() {
        guard !RenderMode.excludesCredentials else { return }
        cancel()
        let token = generation
        let account = preset.keyRef
        let config = config
        message = nil
        task = Task { @MainActor in
            defer { if generation == token { task = nil } }
            do {
                let key = try await Task.detached { try Keychain.read(account) }.value ?? ""
                guard generation == token, !Task.isCancelled else { return }
                guard !key.isEmpty else {
                    message = String(localized: "Save an API key first.")
                    return
                }
                let result = try await SpeechConnectionChecker().check(config: config, apiKey: key)
                guard generation == token, !Task.isCancelled else { return }
                message = result.message
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                message = FailureText.reason(error)
            }
        }
    }
}

/// Apple Speech locale choices from the OS instead of typed codes.
enum SpeechLanguage {
    /// Apple Speech locales the OS supports, the user's languages first and then
    /// by name. The saved value keeps its own spelling (zh_TW or zh-TW) so the
    /// picker still selects it; a supported duplicate of it is dropped.
    static func appleLocales(supported: [String], including current: String) -> [String] {
        let key = { (code: String) in Locale(identifier: code).identifier(.bcp47).lowercased() }
        let currentKey = key(current)
        var codes = supported.filter { key($0) != currentKey }
        if !current.isEmpty { codes.append(current) }
        let preferred = SystemLanguages.preferred.compactMap { Locale.Language(identifier: $0).languageCode?.identifier }
        func rank(_ code: String) -> Int {
            preferred.firstIndex(of: Locale.Language(identifier: code).languageCode?.identifier ?? "") ?? preferred.count
        }
        return codes.sorted { lhs, rhs in
            let (left, right) = (rank(lhs), rank(rhs))
            if left != right { return left < right }
            return name(lhs).localizedStandardCompare(name(rhs)) == .orderedAscending
        }
    }

    /// A standalone picker label: "Français (France)", capitalized only at its start.
    static func name(_ code: String) -> String {
        SpeechLanguagePolicy.startingWithCapital(Locale.current.localizedString(forIdentifier: code) ?? code)
    }
}
