import AppKit
import GlyvoxCore
import SwiftUI

/// Provider selection lives in the Models section heading. Show only the
/// settings required by the selected provider here.
struct RefinementSettings: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.textScale) private var textScale
    @State private var testResult = ""
    @State private var testTask: Task<Void, Never>?
    @State private var testID = UUID()
    @State private var showsAdvanced = RenderMode.value("DETAILS") == "1"
    private var llm: LLMConfig { container.settings.llm }

    var body: some View {
        @Bindable var settings = container.settings
        VStack(alignment: .leading, spacing: Theme.controlSpacing) {
            SettingsCard {
                switch llm.kind {
                case .none:
                    SettingRow(title: "Refinement is off", subtitle: container.speechConfig.withoutRefinementNote) {
                        EmptyView()
                    }
                case .appleIntelligence:
                    let unsupported = AppleIntelligenceSetup.unsupportedLanguageName(for: container.speechConfig)
                    SettingRow(title: "On-device refinement", detail: AppleIntelligenceRefiner.unavailableReason
                               ?? unsupported.map { String(localized: "Can’t write \($0) yet; your words may stay as you said them") }
                               ?? String(localized: "Ready · no key or server needed")) {
                        StatusDot(ok: AppleIntelligenceRefiner.unavailableReason == nil && unsupported == nil)
                    }
                    RowDivider()
                    testRow
                case .openAICompatible:
                    localServerRows
                case .claudeCode, .codex:
                    cliRows
                default:
                    cloudRows
                }
            }

            if llm.kind != .none {
            DisclosureGroup("Advanced", isExpanded: $showsAdvanced) {
                SettingsCard {
                    if llm.kind != .anthropic && !llm.kind.isCLI && llm.kind != .appleIntelligence {
                    SettingRow(title: "Temperature") {
                        HStack {
                            SoftSlider(title: "Temperature", value: $settings.llm.temperature, range: 0...1, step: 0.1).frame(width: 160)
                            Text(NumberText.decimal(settings.llm.temperature)).monospacedDigit().frame(width: 28 * textScale)
                                .accessibilityHidden(true)
                        }
                    }
                    RowDivider()
                    }
                    SettingRow(title: "Timeout", subtitle: "Use raw text on timeout") {
                        SettingsNumberStepper(title: "Timeout", value: Binding(
                            get: { llm.shownTimeout },
                            set: { settings.llm.timeoutSeconds = Double($0) }
                        ), in: llm.timeoutRange, unit: "s")
                    }
                    RowDivider()
                    SettingRow(title: "Skip refinement under") {
                        SettingsNumberStepper(title: "Skip refinement under", value: $settings.llm.minWordsForLLM, in: 0...20, unit: "words")
                    }
                }
                .padding(.top, 8)
            }
            .settingsDisclosure()
            }
        }
        .onChange(of: llm) { _, _ in cancelTest() }
        .onDisappear { cancelTest() }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didChange).receive(on: DispatchQueue.main)) { note in
            if note.object as? String == llm.keyRef { cancelTest() }
        }
    }

    // MARK: - Provider rows

    @ViewBuilder
    private var localServerRows: some View {
        @Bindable var settings = container.settings
        SettingRow(title: "Model status", detail: llm.needsModel ? String(localized: "Choose a model below") : statusSubtitle) {
            HStack(spacing: 8) {
                StatusDot(llm.needsModel ? .attention : statusTone)
                switch container.models.llmStatus.state {
                case _ where llm.needsModel:
                    EmptyView()
                case .loaded:
                    Button("Unload") { container.models.unloadLLM() }.buttonStyle(SoftButtonStyle())
                case .notLoaded, .failed:
                    Button("Load") { container.models.loadLLM() }.buttonStyle(SoftButtonStyle())
                case .loading:
                    ProgressView().controlSize(.small)
                default:
                    EmptyView()
                }
            }
        }
        RowDivider()
        SettingRow(title: "Server") {
            SoftPicker("Server", selection: Binding<String>(
                get: { EndpointPreset.llm.first { $0.baseURL == settings.llm.baseURL }?.name ?? String(localized: "Custom") },
                set: { name in
                    guard let p = EndpointPreset.llm.first(where: { $0.name == name }) else { return }
                    settings.llm.select(p)
                }
            ), width: Theme.fieldWidth) {
                ForEach(EndpointPreset.llm) { Text($0.name).tag($0.name) }
            }
        }
        RowDivider()
        ServerAddressRow(field: .refinementAddress)
        RowDivider()
        // The key belongs to the server at this address, so it waits for one.
        if RecordingPrerequisites.isValidEndpoint(llm.baseURL) {
            SettingRow(title: "API key", subtitle: "Usually optional locally") {
                APIKeyField(account: llm.keyRef)
            }
            RowDivider()
        }
        RefinementModelRow()
        RowDivider()
        testRow
    }

    @ViewBuilder
    private var cloudRows: some View {
        SettingRow(title: "\(llm.kind.title) API key", detail: llm.kind == .openRouter ? String(localized: "Shared with speech") : String(localized: "Stored in your Keychain")) {
            APIKeyField(account: llm.keyRef, console: llm.kind.keyConsoleURL)
        }
        RowDivider()
        RefinementModelRow()
        if llm.kind == .openRouter {
            RowDivider()
            OpenRouterProviderSettings()
        }
        RowDivider()
        testRow
    }

    /// A CLI already installed and logged in on this Mac: nothing to configure but
    /// where it lives and which model it should ask for.
    @ViewBuilder
    private var cliRows: some View {
        SettingRow(title: "Command", detail: cliSubtitle) {
            HStack(spacing: 8) {
                StatusDot(ok: llm.cliExecutable != nil)
                Button("Locate Again") {
                    var config = container.settings.llm
                    config.cliPaths[config.kind.rawValue] = config.kind.cliTool?.locate() ?? ""
                    container.settings.llm = config
                }
                .buttonStyle(SoftButtonStyle())
            }
        }
        RowDivider()
        RefinementModelRow()
        RowDivider()
        testRow
    }

    private var cliSubtitle: String {
        guard let path = llm.cliExecutable else {
            return String(localized: "Install \(llm.kind.cliTool?.executableName ?? "CLI"), then Locate Again")
        }
        return path
    }

    private var testRow: some View {
        SettingRow(title: "Connection", detail: testResult.isEmpty ? nil : testResult) {
            if testTask != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { cancelTest() }.buttonStyle(SoftButtonStyle())
                }
            } else {
                Button("Test") {
                    let token = UUID()
                    testID = token
                    testTask = Task { await test(token: token) }
                }.buttonStyle(SoftButtonStyle())
            }
        }
    }

    private var statusSubtitle: String {
        let label = container.models.llmStatus.label
        switch container.models.llmStatus.state {
        case .loaded, .notLoaded, .loading:
            return label + (container.settings.unloadLLMOnQuit ? String(localized: " · unloads on quit") : "")
        default:
            return label
        }
    }

    private var statusTone: StatusDot.Tone {
        switch container.models.llmStatus.state {
        case .loaded: return .ok
        case .loading: return .busy
        case .failed, .unreachable: return .attention
        default: return .inactive
        }
    }

    private func cancelTest() {
        testID = UUID()
        testTask?.cancel()
        testTask = nil
        testResult = ""
    }

    private func test(token: UUID) async {
        let config = llm
        testResult = ""
        defer { if testID == token { testTask = nil } }
        guard !RenderMode.excludesCredentials || !config.kind.requiresKey else { return }
        let candidate = await container.factory.refiner(for: config)
        guard testID == token, !Task.isCancelled else { return }
        guard let refiner = candidate else {
            testResult = String(localized: "Refinement is off")
            return
        }
        do {
            let answer = try await RefinementTrial.answer(from: refiner, to: RefinementSample.request(for: container))
            let r = answer.result
            guard testID == token, !Task.isCancelled else { return }
            let host = config.kind == .openRouter
                ? " · " + (r.servedBy.map { String(localized: "Served by \($0)") } ?? String(localized: "Provider not reported"))
                : ""
            testResult = String(localized: "OK in \(r.latencyMs) ms\(host): \(answer.text.prefix(60))")
        } catch {
            guard testID == token, !Task.isCancelled else { return }
            testResult = String(localized: "Failed. \(FailureText.reason(error))")
        }
    }
}

extension RefinementSample {
    /// The sample as the active profile would refine it, without context or Vocabulary.
    @MainActor static func request(for container: AppContainer) -> RefineRequest {
        RefineRequest(
            transcript: transcript(for: container.speechConfig),
            profile: container.profiles.activeProfile,
            baseRules: container.profiles.baseRules,
            context: .empty, family: .general, dictionary: [],
            chineseScript: container.speechConfig.effectiveChineseScript,
            speechLanguages: container.speechConfig.refinementLanguages(),
            languageNoteOverrides: container.profiles.languageNotes
        )
    }
}

extension CredentialEditor {
    /// A typed key waits to be saved. An emptied field does not count: only Save removes a key.
    var hasUnsavedKey: Bool { canSave && !key.isEmpty }

    /// Return in the field.
    func saveOnReturn() async {
        guard hasUnsavedKey else { return }
        await save()
    }
}

/// Whether an API key field on the page holds a key that is not saved.
struct UnsavedAPIKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Checks put an editor of their own in place of the one that uses the Keychain.
private struct CredentialEditorKey: EnvironmentKey {
    static let defaultValue: CredentialEditor? = nil
}

extension EnvironmentValues {
    var credentialEditor: CredentialEditor? {
        get { self[CredentialEditorKey.self] }
        set { self[CredentialEditorKey.self] = newValue }
    }
}

/// The saved key of a provider or a server of one's own.
///
/// It stays the same field when `account` changes. With an `id` for each account it was replaced while the
/// keyboard was on its way here from Base URL, and the key typed next was lost (AD-469).
struct APIKeyField: View {
    let account: String
    var console: URL? = nil
    @Environment(\.credentialEditor) private var replacement
    @State private var ownEditor = CredentialEditor()
    @FocusState private var isEditing: Bool
    private var editor: CredentialEditor { replacement ?? ownEditor }

    private var needsAccess: Bool { editor.needsAccess || rendersLocked }
    private var message: String? { editor.message ?? (rendersLocked ? CredentialEditor.accessMessage : nil) }
    private var rendersLocked: Bool { RenderMode.isActive && RenderMode.value("KEYCHAIN") == "locked" }

    var body: some View {
        @Bindable var editor = editor
        VStack(alignment: .trailing, spacing: Theme.controlSpacing) {
            HStack(spacing: 8) {
                SecureField("Enter API key", text: $editor.value)
                    .focused($isEditing)
                    .softField(focused: isEditing).fieldWidth().disabled(editor.isBusy)
                    .accessibilityLabel("API key")
                    .onSubmit {
                        guard !RenderMode.excludesCredentials else { return }
                        Task { await editor.saveOnReturn() }
                    }
                Button("Save") {
                    guard !RenderMode.excludesCredentials else { return }
                    Task { await editor.save() }
                }
                    .buttonStyle(SoftButtonStyle()).fixedSize().disabled(!editor.canSave)
            }
            if let message {
                Text(message).supportingText().multilineTextAlignment(.trailing)
                    .frame(maxWidth: Theme.fieldWidth, alignment: .trailing)
            }
            // Below the field: beside it, the link left long provider names too little width.
            if needsAccess || console != nil {
                HStack(spacing: Theme.controlSpacing) {
                    if let console {
                        Button("Get a Key") { NSWorkspace.shared.open(console) }
                            .buttonStyle(.link).appFont(.detail).fixedSize()
                    }
                    if needsAccess {
                        Button("Allow Access") {
                            guard !RenderMode.excludesCredentials else { return }
                            Task { await editor.authorize() }
                        }
                        .buttonStyle(SoftButtonStyle()).fixedSize().disabled(editor.isBusy)
                    }
                }
            }
        }
        .preference(key: UnsavedAPIKey.self, value: editor.hasUnsavedKey)
        .disabled(!RenderMode.offersKeyedProviders)
        .task(id: account) {
            guard replacement != nil || (!RenderMode.isActive && !RenderMode.excludesCredentials) else { return }
            // The field is off while the key of another server is read, which takes the keyboard from it.
            let wasEditing = isEditing
            await editor.load(account: account)
            if wasEditing, !Task.isCancelled { isEditing = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didChange).receive(on: DispatchQueue.main)) { note in
            guard !RenderMode.excludesCredentials,
                  note.object as? String == account, !editor.isBusy, !editor.canSave else { return }
            Task { await editor.load(account: account) }
        }
        .onDisappear { editor.cancel() }
    }
}

/// Model picker for refinement: asks the selected provider what it serves.
struct RefinementModelRow: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.serverModelLists) private var lists
    @State private var models: [String] = []
    @State private var cliModels: [CLIModelInfo] = []
    /// `models` is the provider's own answer, not a suggestion.
    @State private var listed = false
    @State private var status = ""
    @State private var loading = false
    @State private var customModel = false
    @State private var refreshID = UUID()

    private var llm: LLMConfig { container.settings.llm }
    private var tool: CLIRefiner.Tool? { llm.kind.cliTool }
    /// The levels this provider accepts for the chosen model: the installed CLI's
    /// own catalogue, otherwise the provider's documented per-model controls.
    private var availableEfforts: [ThinkingEffort] {
        guard tool != nil else { return ReasoningSupport.efforts(for: llm.kind, model: llm.model) }
        return CLIModelInfo.selected(llm.model, in: cliModels)?.dictationEfforts ?? tool?.effortSuggestions ?? ThinkingEffort.standard
    }
    private var selectedEffort: ThinkingEffort {
        llm.thinkingEffort.supported(in: availableEfforts) ?? .off
    }
    private var effortSubtitle: String? {
        if availableEfforts.isEmpty { return nil }
        if !availableEfforts.contains(.off), selectedEffort == availableEfforts.first {
            return String(localized: "This model always reasons; the lowest level is fastest")
        }
        if llm.thinkingEffort != selectedEffort {
            return String(localized: "Saved \(llm.thinkingEffort.title.lowercased()) maps to \(selectedEffort.title.lowercased())")
        }
        return String(localized: "Lower is faster and uses fewer tokens")
    }
    /// Local servers have no faster tier to ask for; every other provider shows
    /// the row, or Not supported for the chosen model (AD-168).
    private var showsFastMode: Bool { llm.kind != .openAICompatible }
    private var fastModeAvailable: Bool {
        guard tool != nil else { return FastMode.isAvailable(for: llm.kind, model: llm.model) }
        return CLIModelInfo.selected(llm.model, in: cliModels)?.supportsFastMode ?? false
    }
    /// What the faster tier costs, which is the decision the switch asks for.
    private var fastModeSubtitle: String? {
        guard fastModeAvailable else { return nil }
        switch llm.kind {
        case .anthropic: return String(localized: "Faster answers at twice the price")
        case .openAI: return String(localized: "Faster answers at a higher price")
        case .gemini: return String(localized: "Faster answers at up to twice the price; paid Tier 2 and 3 only")
        case .openRouter: return String(localized: "Uses a faster provider when one serves this model, at its price")
        case .claudeCode: return String(localized: "Faster answers, billed to usage credits instead of your plan")
        case .codex: return String(localized: "Faster answers; uses more of your plan")
        default: return nil
        }
    }

    var body: some View {
        @Bindable var settings = container.settings
        Group {
            SettingRow(title: "Model", detail: modelDetail) {
                HStack(spacing: 6) {
                    if models.isEmpty || customModel || isNewServer || drafts.isTyping(.refinementModel, in: settings) {
                        ServerTextField(tool == nil ? String(localized: "Model ID or alias") : String(localized: "Empty uses the default"),
                                        field: .refinementModel)
                            .fieldWidth()
                            .accessibilityLabel("Model ID or alias")
                    } else {
                        SoftPicker("Model", selection: $settings.llm.model, width: Theme.fieldWidth) {
                            if tool != nil {
                                Text("Default set by \(llm.kind.shortTitle)").tag("")
                            } else if llm.model.isEmpty {
                                Text("Choose a Model").tag("")
                            }
                            ForEach(models, id: \.self) { id in
                                Text(modelTitle(id)).tag(id)
                            }
                            if !settings.llm.model.isEmpty, !models.contains(settings.llm.model) {
                                // The row's description says when it is missing from the list.
                                Text(settings.llm.model).tag(settings.llm.model)
                            }
                        }
                    }
                    if !models.isEmpty && !isNewServer {
                        Button { customModel.toggle() } label: {
                            Image(systemName: customModel ? "list.bullet" : "pencil")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .help(customModel ? "Choose from the model list" : "Use a model ID supported by the provider")
                        .accessibilityLabel(customModel ? "Choose a listed model" : "Enter a custom model")
                    }
                    RefreshButton(loading: loading, help: "Reload the model list from the provider") {
                        drafts.finish(.refinementAddress, in: settings)
                        refreshID = UUID()
                    }
                }
            }
            RowDivider()
            SettingRow(title: "Thinking effort", detail: effortSubtitle) {
                if availableEfforts.isEmpty {
                    Text("Not supported").foregroundStyle(.secondary)
                } else {
                    SoftPicker("Thinking effort", selection: Binding(
                        get: { selectedEffort },
                        set: { settings.llm.thinkingEffort = $0 }
                    ), width: 170) {
                        ForEach(availableEfforts) { Text($0.title).tag($0) }
                    }
                }
            }
            if showsFastMode {
                RowDivider()
                SettingRow(title: "Fast mode", detail: fastModeSubtitle) {
                    if fastModeAvailable {
                        Toggle("Fast mode", isOn: $settings.llm.fastMode)
                            .labelsHidden().toggleStyle(.softSwitch)
                            .accessibilityIdentifier("settings.refinementFastMode")
                    } else {
                        Text("Not supported").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: "\(taskKey)|\(refreshID)") { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didChange).receive(on: DispatchQueue.main)) { note in
            if note.object as? String == llm.keyRef { refreshID = UUID() }
        }
    }

    /// The provider's list has arrived without the chosen model. It is reported, never replaced:
    /// a list can lag, and the choice is the user's (AD-284).
    private var isUnlisted: Bool { listed && !models.isEmpty && !llm.model.isEmpty && !models.contains(llm.model) }

    private var drafts: EditingDrafts { container.navigation.drafts }
    /// The list is the saved server's, not that of the address being typed.
    private var isNewServer: Bool { drafts.isTyping(.refinementAddress, in: container.settings) }

    private var modelDetail: String? {
        if isNewServer { return nil }
        if !status.isEmpty { return status }
        if let retirement = RefinementModelRetirement.of(llm.kind, model: llm.model) { return retirement.detail(at: .now) }
        if let notice = container.settings.openRouterDates.notice(for: llm, at: .now) { return notice.detail }
        if isUnlisted { return String(localized: "Not in the provider’s list. If refinement fails, choose another model.") }
        return llm.needsModel ? String(localized: "Choose a model to use refinement") : nil
    }

    private func modelTitle(_ id: String) -> String {
        guard let info = cliModels.first(where: { $0.id == id }) else { return id }
        return info.title + (info.hidden ? String(localized: " (hidden)") : "")
    }

    private var taskKey: String { "\(llm.kind.rawValue)|\(llm.baseURL)|\(llm.keyRef)|\(llm.cliExecutable ?? "")" }

    private func refresh() async {
        // `GLYVOX_RENDER_MODELS=<id>,<id>` stands in for the provider's list.
        if let ids = RenderMode.value("MODELS")?.split(separator: ",").map(String.init) { (models, listed) = (ids, true) }
        guard !RenderMode.isActive else { return }
        guard !RenderMode.excludesCredentials || llm.kind.isCLI else { return }
        let key = taskKey
        let config = llm
        loading = true
        models = config.kind.cliTool?.modelSuggestions ?? []
        listed = false
        cliModels = []
        status = String(localized: "Loading models…")
        defer { if key == taskKey, !Task.isCancelled { loading = false } }
        do {
            let ids: [String]
            var info: [CLIModelInfo] = []
            if let tool = config.kind.cliTool {
                guard let executable = config.cliExecutable else { throw RefinerError.invalidResponse }
                info = try await CLIModelCatalog.shared.models(tool: tool, executable: executable, refresh: true)
                ids = info.map(\.id)
            } else {
                ids = try await lists.refinement(config)
            }
            guard key == taskKey, !Task.isCancelled else { return }
            models = ids
            listed = true
            cliModels = info
            status = ids.isEmpty ? String(localized: "No models listed; enter a model ID.") : ""
        } catch {
            guard key == taskKey, !Task.isCancelled else { return }
            status = config.kind.isCLI
                ? String(localized: "Models unavailable; enter a model ID.")
                : Self.shortMessage(for: error)
        }
    }

    /// Endpoints answer with a page of JSON; the row only has space for the point of it.
    static func shortMessage(for error: Error) -> String {
        if let error = error as? Keychain.AccessError { return error.localizedDescription }
        if case RefinerError.http(let status, _) = error {
            switch status {
            case 401, 403: return String(localized: "Add a valid API key to list models.")
            case 404: return String(localized: "Endpoint not found; check the base URL.")
            case 429: return String(localized: "Rate limited by the provider; try again shortly.")
            default: return String(localized: "The provider couldn’t list its models (HTTP \(status)); enter a model ID.")
            }
        }
        if error is RefinerError { return String(localized: "The provider couldn’t list its models; enter a model ID.") }
        return String(localized: "Could not reach the provider; enter a model ID.")
    }
}

extension LLMConfig {
    /// Claude Code and Codex get at least a minute, whatever is saved, so the field offers and shows
    /// the seconds in use. The saved number stays for the other providers (AD-345).
    var timeoutRange: ClosedRange<Int> { kind.isCLI ? 60...120 : 3...120 }
    var shownTimeout: Int { max(Int(timeoutSeconds), timeoutRange.lowerBound) }
}
