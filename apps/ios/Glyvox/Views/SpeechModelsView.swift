import GlyvoxCore
import SwiftUI

/// Speech models that suit an iPhone: the recognizer built into iOS, Core ML
/// and small GGUF models that fit the app's memory, and online services with
/// your own key. Sizes and languages come from the same pinned catalogues as
/// the Mac. None of these has been measured on an iPhone yet, so the list
/// makes no accuracy or speed claims.
enum MobileSpeechCatalogue {
    struct Choice: Identifiable {
        let id: String
        let title: String
        let bytes: Int64?
        let languages: [String]
        let config: (ASRConfig) -> ASRConfig
    }

    static func local() -> [Choice] {
        var choices: [Choice] = [
            Choice(id: "apple", title: "Apple Speech", bytes: nil, languages: []) { base in
                var config = base
                config.select(.apple)
                return config
            },
        ]
        for id in ["parakeet-v3-int4", "parakeet-v3", "parakeet-v2", "parakeet-ja"] {
            guard let model = CoreMLSpeechModelCatalog.model(id) else { continue }
            choices.append(Choice(id: "coreml:\(id)", title: model.title, bytes: model.bytes, languages: model.languages) { base in
                var config = base
                config.select(.fluidAudio)
                config.model = id
                return config
            })
        }
        let whisper = "large-v3-v20240930_626MB"
        if let variant = WhisperModelVariant(rawValue: whisper), let artifact = PinnedHubModelCatalog.whisper(variant) {
            let select: (ASRConfig) -> ASRConfig = { base in
                var config = base
                config.select(.whisperKit)
                config.whisperModel = whisper
                return config
            }
            choices.append(Choice(id: "whisper:\(whisper)", title: "Whisper Large v3 Turbo", bytes: artifact.bytes,
                                  languages: SpeechLanguagePolicy.capabilities(for: select(ASRConfig())).supportedLanguages ?? [],
                                  config: select))
        }
        for id in ["sensevoice-small", "whisper-small", "whisper-base"] {
            guard let model = GGUFModelCatalog.model(id) else { continue }
            choices.append(Choice(id: "gguf:\(id)", title: model.title, bytes: model.bytes, languages: model.languages) { base in
                var config = base
                config.select(.transcribeCpp)
                config.model = id
                return config
            })
        }
        return choices
    }

    static func languageSummary(_ codes: [String]) -> String? {
        switch codes.count {
        case 0: return nil
        case 1: return SpeechLanguagePolicy.languageLabel(codes[0])
        default: return String(localized: "\(codes.count) languages")
        }
    }
}

struct SpeechModelsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ModelDownloadStore.self) private var downloads
    @Environment(MobileContainer.self) private var container
    /// What the recording check says about each model's files; none is known before they are measured.
    @State private var files: [String: EngineSetupStatus] = [:]
    /// How much of an unfinished download is on this iPhone.
    @State private var saved: [String: Double] = [:]
    @State private var refresh = 0
    /// Providers whose key is shown: with a saved one, or chosen since the page opened. A row never
    /// closes under someone who is typing a key.
    @State private var keysShown: Set<String> = []
    @State private var deletionIssue: String?

    var body: some View {
        SoftPage {
            SoftSection(title: "On this iPhone") {
                let choices = MobileSpeechCatalogue.local()
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                    if index > 0 { RowDivider() }
                    LocalModelRow(choice: choice, state: LocalModelState(files[choice.id] ?? .checking, isSelected: isSelected(choice)),
                                  saved: saved[choice.id],
                                  deletionBlock: container.deletionBlock(of: choice.config(settings.asr)),
                                  job: downloads.jobs[choice.config(settings.asr).engineID]) { action in
                        perform(action, on: choice)
                    }
                }
            }
            Text("Models download only when you tap Download, and stay on this iPhone. Speed and accuracy have not been measured on iPhone yet.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
            SoftSection(title: "Online with your key") {
                ForEach(Array(EndpointPreset.asr.enumerated()), id: \.element.id) { index, preset in
                    if index > 0 { RowDivider() }
                    CloudSpeechRow(preset: preset, showsKey: keysShown.contains(preset.keyRef))
                }
            }
            Text("Online services receive the audio of each dictation and bill your account.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
        .navigationTitle("Speech Model")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: TaskKey(refresh: refresh, active: downloads.jobs.filter { $0.value.progress != nil }.keys.sorted())) { await measureInstalled() }
        .task { keysShown.formUnion(await Self.savedKeys()) }
        .onChange(of: settings.asr.kind, initial: true) { _, kind in
            if let preset = kind.preset { keysShown.insert(preset.keyRef) }
        }
        .failureAlert("The model could not be deleted.", reason: $deletionIssue)
    }

    /// Asks only whether a key is there. One that cannot be read counts, so its row says so.
    private static func savedKeys() async -> Set<String> {
        let accounts = Set(EndpointPreset.asr.map(\.keyRef))
        return await Task.detached(priority: .userInitiated) { accounts.filter { Keychain.presence($0) != .missing } }.value
    }

    private struct TaskKey: Equatable {
        let refresh: Int
        /// Downloads that run: one that ends changes the files, however it ends.
        let active: [String]
    }

    private func isSelected(_ choice: MobileSpeechCatalogue.Choice) -> Bool {
        choice.config(settings.asr).engineID == settings.asr.engineID
    }

    /// Installation checks touch the file system; never in a view body.
    private func measureInstalled() async {
        let configs = MobileSpeechCatalogue.local().map { ($0.id, $0.config(settings.asr)) }
        let measured = await Task.detached(priority: .utility) { () -> (files: [String: EngineSetupStatus], saved: [String: Double]) in
            let files = configs.map { ($0.0, EngineSetupFacts.localModel($0.1)) }
            let saved = zip(configs, files).filter { $0.1.1 != .ready }.compactMap { config, _ in
                ModelDownloader.savedFraction(of: config.1).map { (config.0, $0) }
            }
            return (Dictionary(uniqueKeysWithValues: files), Dictionary(uniqueKeysWithValues: saved))
        }.value
        guard !Task.isCancelled else { return }
        (files, saved) = measured
        #if DEBUG
        if let shown = DebugFailure.installedModel { files[shown] = .ready }
        #endif
    }

    private func perform(_ action: LocalModelRow.Action, on choice: MobileSpeechCatalogue.Choice) {
        let config = choice.config(settings.asr)
        switch action {
        case .use:
            settings.asr = config
        case .download:
            downloads.start(config) { refresh += 1 }
        case .cancel:
            downloads.cancel(config)
        case .delete:
            Task {
                do { try await container.deleteModel(config) } catch { deletionIssue = FailureText.reason(error) }
                refresh += 1
            }
        case .discard:
            do { try downloads.discard(config) } catch { deletionIssue = FailureText.reason(error) }
            refresh += 1
        }
    }
}

private struct LocalModelRow: View {
    enum Action { case use, download, cancel, delete, discard }

    let choice: MobileSpeechCatalogue.Choice
    let state: LocalModelState
    /// Nil when nothing of the model is on this iPhone.
    let saved: Double?
    /// Why its files have to stay for now; nil when they can go.
    let deletionBlock: ModelDeletionBlock?
    let job: ModelDownloadStore.Job?
    let perform: (Action) -> Void
    @State private var confirmsDiscard = false
    @State private var confirmsDelete = false

    /// A job stays after its download ended, with the reason when it failed.
    private var isDownloading: Bool { job?.progress != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.title)
                        .font(.body.weight(.semibold))
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } trailing: {
                HStack(spacing: 4) {
                    action
                    if state.hasFiles, let bytes = choice.bytes { more(frees: bytes) }
                }
            }
            if let progress = job?.progress {
                DownloadProgress(progress: progress, name: choice.title)
            } else if !state.hasFiles {
                if state == .inUseMissing { IssueNote(text: Text("In use, but not downloaded")) }
                if let failure = job?.failure {
                    IssueNote(text: Text(failure)).fixedSize(horizontal: false, vertical: true)
                }
                if let saved { unfinished(saved) }
            }
        }
        .padding(.vertical, 4)
    }

    /// What can be done with a downloaded model besides using it. One in use says why it stays.
    private func more(frees bytes: Int64) -> some View {
        Menu {
            Button(role: .destructive) { confirmsDelete = true } label: {
                Label("Delete Model", systemImage: "trash")
                // The menu shows a second text as the item's subtitle.
                if let deletionBlock { Text(deletionBlock.reason) }
            }
            .disabled(deletionBlock != nil)
        } label: {
            Image(systemName: "ellipsis")
                .frame(minWidth: MobileTheme.touchTarget, minHeight: MobileTheme.touchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .spokenName("More", of: choice.title)
        .confirmationDialog("Delete \(choice.title)?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { perform(.delete) }
        } message: {
            Text("Frees \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)). You can download it again later.")
        }
        #if DEBUG
        .task { confirmsDelete = DebugLaunch.confirms && DebugFailure.installedModel == choice.id }
        #endif
    }

    private func unfinished(_ fraction: Double) -> some View {
        HStack(spacing: 12) {
            Text("Paused at \(ModelDownloader.Progress.percentage(fraction))")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button { confirmsDiscard = true } label: {
                Image(systemName: "trash")
                    .frame(minWidth: MobileTheme.touchTarget, minHeight: MobileTheme.touchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Delete unfinished download of \(choice.title)")
        }
        .confirmationDialog("Delete the unfinished download of \(choice.title)?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { perform(.discard) }
        } message: {
            Text("The next download starts over.")
        }
    }

    @ViewBuilder private var action: some View {
        if isDownloading {
            Button("Cancel") { perform(.cancel) }
                .buttonStyle(.softCompact)
                .spokenName("Cancel", of: choice.title)
        } else if state == .inUse {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.accentColor)
                .font(.title2)
                .accessibilityLabel(Text("In use"))
        } else if state == .installed || choice.bytes == nil {
            Button("Use") { perform(.use) }
                .buttonStyle(.softCompactProminent)
                .spokenName("Use", of: choice.title)
        } else if saved != nil {
            Button("Resume") { perform(.download) }
                .buttonStyle(.softCompact)
                .spokenName("Resume", of: choice.title)
        } else {
            Button("Download") { perform(.download) }
                .buttonStyle(.softCompact)
                .spokenName("Download", of: choice.title)
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let bytes = choice.bytes {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        } else {
            parts.append(String(localized: "Built into iOS"))
            parts.append(String(localized: "Languages set in iOS"))
        }
        if let languages = MobileSpeechCatalogue.languageSummary(choice.languages) { parts.append(languages) }
        return parts.joined(separator: " · ")
    }
}

/// A model download: how far it is, in a bar and in numbers.
struct DownloadProgress: View {
    let progress: ModelDownloader.Progress
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fraction = progress.fraction {
                ProgressView(value: fraction).spokenName("Download progress", of: name)
            } else {
                ProgressView().spokenName("Download progress", of: name)
            }
            if !detail.isEmpty {
                Text(detail)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The stage, except while bytes arrive: then the numbers say more than a file name.
    private var detail: String {
        progress.phase == .downloading ? progress.detail
            : [progress.currentFile, progress.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct CloudSpeechRow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ServiceConsents.self) private var consents
    @State private var request: ConsentRequest?
    let preset: EndpointPreset.Speech
    /// Off for a provider that is neither chosen nor has a key: the list is long enough.
    let showsKey: Bool

    private var isSelected: Bool { settings.asr.kind == preset.kind }
    private var selected: SpeechModelInfo? { isSelected ? settings.asr.selectedSpeechModel : nil }

    /// The provider's models, with a saved one Glyvox does not list.
    private var models: [SpeechModelInfo] {
        let listed = SpeechModelInfo.offered(for: preset.kind)
        guard let selected, !listed.contains(where: { $0.id == selected.id }) else { return listed }
        return [selected] + listed
    }

    private var detail: String {
        guard isSelected else { return models.count == 1 ? "\(models[0].title) · \(preset.price)" : preset.price }
        return selected.map { "\($0.title) · \($0.price)" } ?? String(localized: "Model needed")
    }

    private func use(_ model: SpeechModelInfo) {
        var chosen = settings.asr
        chosen.select(preset.kind)
        chosen.selectModel(model.id)
        request = consents.asking(OnlineService(chosen)) { settings.asr = chosen }
    }

    /// Glyvox recommends no provider's model, so one that has several is used by choosing one.
    private var modelMenu: some View {
        Menu {
            ForEach(models) { model in
                Button { use(model) } label: {
                    Text(model.title)
                    // The menu shows a second text as the item's subtitle.
                    if let retirement = SpeechModelRetirement.of(preset.kind, model: model.id) { Text(retirement.label) }
                    if model.id == selected?.id { Image(systemName: "checkmark") }
                }
            }
        } label: {
            Text(selected == nil ? String(localized: "Choose Model") : String(localized: "Change Model"))
        }
        .menuStyle(.button)
        .buttonStyle(.softCompact)
        .accessibilityLabel(Text("Choose a model from \(preset.name)"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow {
                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.name)
                        .font(.body.weight(.semibold))
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } trailing: {
                if models.count > 1 { modelMenu }
                if selected != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.title2)
                        .accessibilityLabel(Text("In use"))
                } else if models.count == 1 {
                    Button("Use") { use(models[0]) }
                        .buttonStyle(.softCompact)
                        .spokenName("Use", of: preset.name)
                }
            }
            if isSelected, let service = OnlineService(settings.asr) { ConsentNote(service: service) }
            if let pricing = selected?.vocabularyPricing {
                Text(pricing)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let selected, let retirement = SpeechModelRetirement.of(preset.kind, model: selected.id) {
                Text(retirement.detail(at: .now))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isSelected, settings.asr.isModelUnlisted {
                Text("Not in the model list. If transcription fails, choose another model.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsKey || isSelected {
                APIKeyField(account: preset.keyRef, provider: preset.name, consoleURL: preset.consoleURL)
            }
        }
        .padding(.vertical, 4)
        .asksConsent($request)
    }
}

/// One provider key in the iPhone's Keychain, shown only as saved, missing or unreadable.
struct APIKeyField: View {
    let account: String
    /// Whose key it is, for VoiceOver.
    let provider: String
    var consoleURL: URL? = nil
    /// A server of one's own may need no key, so a missing one is nothing to fix.
    var isOptional = false

    #if DEBUG
    @State private var field = ProviderKeyField(editor: DebugFailure.keyEditor ?? CredentialEditor())
    #else
    @State private var field = ProviderKeyField()
    #endif
    @State private var confirmsRemoval = false

    var body: some View {
        @Bindable var editor = field.editor
        VStack(alignment: .leading, spacing: 8) {
            if field.isEditing {
                TitledField(title: title) {
                    SecureField(title, text: $editor.value, prompt: Text("Paste your key"))
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                issue
                SoftButtonPair {
                    Button("Save") { Task { await field.save() } }
                        .buttonStyle(.softProminent)
                        .disabled(!field.canSave)
                    Button("Cancel") { Task { await field.reload() } }
                        .buttonStyle(.soft)
                        .disabled(editor.isBusy)
                }
            } else {
                // The buttons go below the status when a language or text size needs more room.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { status; Spacer(minLength: 4); actions }
                    VStack(alignment: .leading, spacing: 4) { status; HStack(spacing: 8) { actions } }
                    VStack(alignment: .leading, spacing: 4) { status; actions }
                }
                .frame(maxWidth: .infinity, minHeight: MobileTheme.touchTarget, alignment: .leading)
                .modifier(hidesUntilRead)
                issue
            }
        }
        .task(id: account) {
            await field.show(account)
            #if DEBUG
            guard DebugFailure.current == .keySave else { return }
            if DebugLaunch.confirms { confirmsRemoval = true; return }
            field.edit()
            field.editor.value = "sample-key"
            await field.save()
            #endif
        }
        // The question is about the provider it was asked for.
        .onChange(of: account) { confirmsRemoval = false }
        .confirmationDialog("Remove this API key?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await field.remove() } }
        }
    }

    private var isAbsent: Bool { field.status == .missing || field.status == .checking }
    /// Reading takes a moment, and "No key" that turns into "Key saved" would only flicker.
    private var hidesUntilRead: HiddenPlace { HiddenPlace(isHidden: field.status == .checking) }

    private var title: LocalizedStringKey { isOptional ? "API key (optional)" : "API key" }

    private var status: some View {
        HStack(spacing: 8) {
            Image(systemName: field.status == .saved ? "key.fill" : "key")
                .foregroundStyle(field.status == .saved ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            Text(statusTitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var statusTitle: LocalizedStringKey {
        switch field.status {
        case .saved: "Key saved"
        case .missing, .checking: isOptional ? title : "No key"
        case .unreadable: "Key can’t be read"
        }
    }

    @ViewBuilder private var actions: some View {
        if field.status == .saved {
            Button("Remove", role: .destructive) { confirmsRemoval = true }
                .buttonStyle(.softCompact)
                .disabled(field.editor.isBusy)
                .spokenName("Remove", of: provider)
        }
        if field.status == .unreadable {
            Button("Retry") { Task { await field.reload() } }
                .buttonStyle(.softCompact)
                .spokenName("Retry", of: provider)
        }
        if isAbsent, let consoleURL {
            Link("Get a Key", destination: consoleURL)
                .buttonStyle(.softCompact)
                .spokenName("Get a Key", of: provider)
        }
        Button(isAbsent ? "Add Key" : "Replace") { field.edit() }
            .buttonStyle(.softCompact)
            .disabled(field.editor.isBusy)
            .spokenName(isAbsent ? LocalizedStringResource("Add Key") : LocalizedStringResource("Replace"), of: provider)
    }

    @ViewBuilder private var issue: some View {
        if let issue = field.issue {
            IssueNote(text: Text(issue))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Keeps its place on the page without being seen or read.
private struct HiddenPlace: ViewModifier {
    let isHidden: Bool
    func body(content: Content) -> some View { content.opacity(isHidden ? 0 : 1).accessibilityHidden(isHidden, isEnabled: isHidden) }
}

struct SpeechLanguageView: View {
    @Environment(AppSettings.self) private var settings
    @State private var search = ""

    static func label(for code: String) -> String {
        code.isEmpty ? String(localized: "Automatic") : SpeechLanguagePolicy.languageLabel(code)
    }

    /// Finds a language by its name here or by its own name, so 日本語 and Japanese both work.
    static func matching(_ search: String, in codes: [String]) -> [String] {
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return codes }
        return codes.filter { code in
            let own = Locale(identifier: code).localizedString(forIdentifier: code) ?? ""
            return !code.isEmpty && [label(for: code), own].contains { $0.localizedStandardContains(search) }
        }
    }

    var body: some View {
        let capabilities = SpeechLanguagePolicy.capabilities(for: settings.asr)
        let preferred = SystemLanguages.preferred.compactMap { Locale.Language(identifier: $0).languageCode?.identifier }
        let supported = capabilities.supportedLanguages ?? preferred
        let codes = (preferred.filter(supported.contains) + supported.sorted {
            SpeechLanguagePolicy.languageLabel($0).localizedStandardCompare(SpeechLanguagePolicy.languageLabel($1)) == .orderedAscending
        }).reduce(into: [String]()) { list, code in if !list.contains(code) { list.append(code) } }
        // As many as the Mac lists before it offers a search.
        if codes.count > 12 {
            list(codes, of: capabilities).searchable(text: $search, prompt: "Search languages")
        } else {
            list(codes, of: capabilities)
        }
    }

    private func list(_ codes: [String], of capabilities: SpeechLanguageCapabilities) -> some View {
        let found = Self.matching(search, in: (capabilities.supportsAutomatic == false ? [] : [""]) + codes)
        return List {
            if !found.isEmpty {
                Section {
                    ForEach(found, id: \.self) { row(code: $0) }
                } footer: {
                    Text(capabilities.summary)
                }
            }
        }
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
        .scrollContentBackground(.hidden)
        .background(MobileTheme.background.ignoresSafeArea())
        .navigationTitle("Language")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(code: String) -> some View {
        Button {
            settings.asr.language = code
        } label: {
            HStack {
                Text(Self.label(for: code)).foregroundStyle(.primary)
                Spacer()
                if settings.asr.language == code {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(settings.asr.language == code ? .isSelected : [])
    }
}
