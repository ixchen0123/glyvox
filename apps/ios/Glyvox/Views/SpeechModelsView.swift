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
            choices.append(Choice(id: "whisper:\(whisper)", title: "Whisper Large v3 Turbo",
                                  bytes: artifact.bytes, languages: []) { base in
                var config = base
                config.select(.whisperKit)
                config.whisperModel = whisper
                return config
            })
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
    /// What the recording check says about each model's files; none is known before they are measured.
    @State private var files: [String: EngineSetupStatus] = [:]
    /// How much of an unfinished download is on this iPhone.
    @State private var saved: [String: Double] = [:]
    @State private var refresh = 0

    var body: some View {
        SoftPage {
            SoftSection(title: "On this iPhone") {
                let choices = MobileSpeechCatalogue.local()
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                    if index > 0 { RowDivider() }
                    LocalModelRow(choice: choice, state: LocalModelState(files[choice.id] ?? .checking, isSelected: isSelected(choice)),
                                  saved: saved[choice.id],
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
                    CloudSpeechRow(preset: preset)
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
            try? LocalModels.remove(config)
            refresh += 1
        case .discard:
            try? downloads.discard(config)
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
    let job: ModelDownloadStore.Job?
    let perform: (Action) -> Void
    @State private var confirmsDiscard = false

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
                action
            }
            if let progress = job?.progress {
                if let fraction = progress.fraction {
                    ProgressView(value: fraction)
                        .accessibilityLabel(Text("Download progress"))
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if !state.hasFiles {
                if state == .inUseMissing { IssueNote(text: Text("In use, but not downloaded")) }
                if let failure = job?.failure {
                    Text(failure).font(.footnote).foregroundStyle(.red)
                }
                if let saved { unfinished(saved) }
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            if state == .installed, choice.bytes != nil {
                Button("Delete Model", systemImage: "trash", role: .destructive) { perform(.delete) }
            }
        }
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
        } else if state == .inUse {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.accentColor)
                .font(.title2)
                .accessibilityLabel(Text("In use"))
        } else if state == .installed || choice.bytes == nil {
            Button("Use") { perform(.use) }
                .buttonStyle(.softCompactProminent)
        } else if saved != nil {
            Button("Resume") { perform(.download) }
                .buttonStyle(.softCompact)
        } else {
            Button("Download") { perform(.download) }
                .buttonStyle(.softCompact)
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let bytes = choice.bytes {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        } else {
            parts.append(String(localized: "Built into iOS"))
        }
        if let languages = MobileSpeechCatalogue.languageSummary(choice.languages) { parts.append(languages) }
        return parts.joined(separator: " · ")
    }
}

private struct CloudSpeechRow: View {
    @Environment(AppSettings.self) private var settings
    let preset: EndpointPreset.Speech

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
        settings.asr.select(preset.kind)
        settings.asr.selectModel(model.id)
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
                }
            }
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
            APIKeyField(account: preset.keyRef, consoleURL: preset.consoleURL)
        }
        .padding(.vertical, 4)
    }
}

/// One provider key in the iPhone's Keychain, shown only as saved, missing or unreadable.
struct APIKeyField: View {
    let account: String
    var consoleURL: URL? = nil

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
                SecureField("API key", text: $editor.value)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 12)
                    .frame(minHeight: MobileTheme.touchTarget)
                    .background { NeumorphicSurface(shape: MobileTheme.controlShape, inset: true, depth: 1.5) }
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
                AdaptiveRow {
                    HStack(spacing: 8) {
                        Image(systemName: field.status == .saved ? "key.fill" : "key")
                            .foregroundStyle(field.status == .saved ? Color.accentColor : .secondary)
                            .accessibilityHidden(true)
                        Text(status)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } trailing: {
                    if field.status == .saved {
                        Button("Remove", role: .destructive) { confirmsRemoval = true }
                            .font(.subheadline)
                            .disabled(editor.isBusy)
                    }
                    if field.status == .unreadable {
                        Button("Retry") { Task { await field.reload() } }
                            .font(.subheadline)
                    }
                    Button(isAbsent ? "Add Key" : "Replace") { field.edit() }
                        .font(.subheadline.weight(.semibold))
                        .disabled(editor.isBusy)
                }
                .frame(minHeight: MobileTheme.touchTarget)
                .modifier(hidesUntilRead)
                issue
                if isAbsent, let consoleURL {
                    Link("Get a key", destination: consoleURL)
                        .font(.footnote)
                        .modifier(hidesUntilRead)
                }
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

    private var status: LocalizedStringKey {
        switch field.status {
        case .saved: "Key saved"
        case .missing, .checking: "No key"
        case .unreadable: "Key can’t be read"
        }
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

    static func label(for code: String) -> String {
        code.isEmpty ? String(localized: "Automatic") : SpeechLanguagePolicy.languageLabel(code)
    }

    var body: some View {
        let capabilities = SpeechLanguagePolicy.capabilities(for: settings.asr)
        let preferred = SystemLanguages.preferred.compactMap { Locale.Language(identifier: $0).languageCode?.identifier }
        let supported = capabilities.supportedLanguages ?? preferred
        let codes = (preferred.filter(supported.contains) + supported.sorted {
            SpeechLanguagePolicy.languageLabel($0).localizedStandardCompare(SpeechLanguagePolicy.languageLabel($1)) == .orderedAscending
        }).reduce(into: [String]()) { list, code in if !list.contains(code) { list.append(code) } }
        List {
            Section {
                if capabilities.supportsAutomatic != false {
                    row(code: "")
                }
                ForEach(codes, id: \.self) { row(code: $0) }
            } footer: {
                Text(capabilities.summary)
            }
        }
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
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(settings.asr.language == code ? .isSelected : [])
    }
}
