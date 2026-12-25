import GlyvoxCore
import SwiftUI

/// The presentation and its source are one value; a sheet cannot open before its file arrives.
struct MediaImportRequest: Identifiable {
    enum Source { case file(URL), recording(RecordingAsset) }
    let id = UUID()
    let source: Source
    static func file(_ url: URL) -> Self { Self(source: .file(url)) }
    static func recording(_ asset: RecordingAsset) -> Self { Self(source: .recording(asset)) }
    var title: String {
        switch source {
        case .file(let url): return url.lastPathComponent
        case .recording(let asset): return ClockTime.dateTime(asset.createdAt) + " · " + HistoryRecordingControls.time(asset.duration)
        }
    }
}

extension MediaConfiguration {
    /// Resolve once more at submission, including stale sheet state or a switch to Text only.
    func forImport(textOnly: Bool, allowSpeakers: Bool) -> Self {
        var result = self
        result.identifySpeakers = allowSpeakers && !textOnly && identifySpeakers
        result.expectedSpeakerCount = result.localSpeakerCount
        return result
    }
}

struct MediaImportSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    let request: MediaImportRequest
    @State private var textOnly: Bool
    @State private var refine = false
    @State private var configuration = MediaConfiguration(identifySpeakers: RenderMode.value("MEDIA_SPEAKERS") == "1")
    @State private var installing = false
    @State private var installTask: Task<Void, Never>?
    @State private var progress: Double?
    @State private var issue: String?
    @State private var speechInstalled = false
    @State private var checking = true
    @State private var readinessID = UUID()
    @State private var speakerInstalled = LocalSpeakerDiarizer.isInstalled
    @State private var appleLocales: [String] = []

    /// `withTimestamps` is the choice the sheet last started with.
    init(request: MediaImportRequest, withTimestamps: Bool) {
        self.request = request
        _textOnly = State(initialValue: !withTimestamps && RenderMode.value("MEDIA_TIMED") != "1")
        // `GLYVOX_RENDER_MEDIA_SONIOX=<model>`, or empty for one not chosen yet.
        if let model = RenderMode.value("MEDIA_SONIOX") {
            var configuration = MediaConfiguration(engine: .soniox, identifySpeakers: false)
            configuration.sonioxModel = model
            _configuration = State(initialValue: configuration)
        }
    }

    private var speech: ASRConfig { textOnly ? container.speechConfig : configuration.asr }
    private var local: Bool { textOnly ? speech.runsOnThisMac : configuration.engine == .local }
    private var dictationLanguage: String {
        if speech.kind == .apple { return SpeechLanguage.name(speech.effectiveAppleLocale) }
        guard let code = try? SpeechLanguagePolicy.resolve(speech).language else {
            return String(localized: "Detect Automatically")
        }
        return SpeechLanguagePolicy.languageLabel(code)
    }
    private var allowSpeakers: Bool { container.experiments[.speakerIdentification] }
    private var jobConfiguration: MediaConfiguration {
        configuration.forImport(textOnly: textOnly, allowSpeakers: allowSpeakers)
    }
    private var engine: Binding<MediaConfiguration.Engine> {
        Binding(get: { configuration.engine }, set: { engine in
            configuration.engine = engine
            guard engine == .soniox, configuration.sonioxModel == nil else { return }
            // The model last chosen for Soniox, or none.
            var speech = container.settings.asr
            speech.select(.soniox)
            configuration.sonioxModel = speech.speechModelID
        })
    }
    private var model: Binding<String> {
        Binding(get: { configuration.selectedModelID }, set: { id in
            configuration.selectModelChoice(id)
            // A first choice here is remembered; one that dictation uses is never changed from here.
            let settings = container.settings
            if configuration.engine == .soniox, settings.asr.kind != .soniox,
               settings.asr.modelByProvider[ASRProviderKind.soniox.rawValue] == nil {
                settings.asr.modelByProvider[ASRProviderKind.soniox.rawValue] = configuration.sonioxModel
            }
        })
    }
    private var wantsSpeakers: Bool { jobConfiguration.identifySpeakers }
    private var canRefine: Bool { container.effectiveProfile.usesLLM && container.settings.llm.kind != .none }
    private var refining: Bool { textOnly && refine && canRefine }
    private var capabilities: SpeechLanguageCapabilities { SpeechLanguagePolicy.capabilities(for: configuration.asr) }
    private var validationIssue: String? {
        do {
            if textOnly {
                if let reason = container.effectiveProfile.speechModel?.unavailableReason { return reason }
                if speech.needsModel { return RecordingPrerequisites.missingSpeechModel }
                _ = try SpeechLanguagePolicy.resolve(speech)
                if refining, container.settings.llm.needsModel { return RecordingPrerequisites.missingRefinementModel }
            } else {
                if configuration.asr.needsModel { return String(localized: "Choose a model to continue.") }
                try jobConfiguration.validate()
            }
            return nil
        } catch { return error.localizedDescription }
    }
    private var needsModels: Bool {
        local && ((speech.kind.isLocal && !speechInstalled) || (wantsSpeakers && !speakerInstalled))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            Text("Transcribe Recording").appFont(.title)
            Text(request.title).appFont(.body).lineLimit(2)
                .accessibilityIdentifier("media.source")
            SoftSegmentedPicker("Process audio", selection: $textOnly, options: [
                (true, MediaProcessingCopy.plain), (false, MediaProcessingCopy.timed)
            ])
            .disabled(installing)
            .accessibilityIdentifier("media.output")
            SettingsCard {
                if textOnly {
                    SettingRow(title: "Dictation", detail: container.effectiveProfile.displayName + " · " + dictationLanguage) {
                        Text(speech.displayName).appFont(.body).multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if canRefine {
                        RowDivider()
                        SettingRow(title: "Refine transcript", detail: container.settings.llm.displayName) {
                            Toggle("Refine transcript", isOn: $refine).labelsHidden().toggleStyle(.softSwitch)
                                .accessibilityIdentifier("media.refine")
                        }
                    }
                } else {
                    SettingRow(title: "Process audio") {
                        SoftPicker("Process audio", selection: engine, width: 220) {
                            Text("On this Mac").tag(MediaConfiguration.Engine.local)
                            if !container.isolatedData || configuration.engine == .soniox { Text("Soniox · Cloud").tag(MediaConfiguration.Engine.soniox) }
                        }
                    }
                    RowDivider()
                    SettingRow(title: "Model") {
                        SoftPicker("Transcription model", selection: model, width: 220) {
                            // Glyvox recommends no online model, so nothing is chosen until the person does.
                            if configuration.asr.needsModel { Text("Choose a Model").tag(configuration.selectedModelID) }
                            ForEach(local ? MediaConfiguration.modelChoices(keeping: configuration.selectedModelID) : configuration.sonioxChoices) { model in
                                Text(model.title).tag(model.id)
                            }
                        }.accessibilityIdentifier("media.model")
                    }
                    RowDivider()
                    languageRow
                    if allowSpeakers {
                        RowDivider()
                        SettingRow(title: "Identify speakers") {
                            Toggle("Identify Speakers", isOn: $configuration.identifySpeakers).labelsHidden().toggleStyle(.softSwitch)
                        }
                    }
                    if local && wantsSpeakers {
                        RowDivider()
                        SettingRow(title: "Number of speakers", detail: Self.speakerCountHint(configuration.localSpeakerCount)) {
                            SoftPicker("Number of speakers", selection: Binding(
                                get: { configuration.localSpeakerCount ?? 0 },
                                set: { configuration.expectedSpeakerCount = $0 == 0 ? nil : $0 }
                            ), width: 220) {
                                Text("Detect Automatically").tag(0)
                                ForEach(MediaConfiguration.speakerCountRange, id: \.self) { count in
                                    Text(verbatim: String(count)).tag(count)
                                }
                            }.accessibilityIdentifier("media.speakerCount")
                        }
                    }
                }
            }.disabled(installing)
            VStack(alignment: .leading, spacing: 5) {
                if textOnly {
                    Text(MediaProcessingCopy.plainHint)
                    if local && speech.engineID == "transcribe-cpp:cohere-transcribe-2.0-nano" {
                        Text(MediaProcessingCopy.nanoTime)
                    } else if local && speech.kind == .whisperKit && speech.whisperModel == MediaConfiguration.supportedWhisperModel {
                        Text(MediaProcessingCopy.whisperTime)
                    }
                    Text(MediaProcessingCopy.longFile)
                    if refining {
                        Text(container.settings.llm.runsOnThisMac ? MediaProcessingCopy.localRefine : MediaProcessingCopy.refineHint)
                    }
                } else {
                    ForEach(Self.timedNotes(for: configuration, speakers: allowSpeakers ? wantsSpeakers : nil), id: \.self) { Text($0) }
                }
            }.supportingText().fixedSize(horizontal: false, vertical: true)
            if local {
                if checking { ProgressView("Checking models…").controlSize(.small) }
                else if needsModels {
                    HStack {
                        Text(!speechInstalled ? "Download the selected speech model to continue." : "Download speaker detection to continue.").supportingText()
                        Spacer()
                        if installing { ProgressView(value: progress).frame(width: 60) }
                        Button(installing ? "Cancel Download" : "Download") {
                            if installing { installTask?.cancel() } else { installModels() }
                        }.buttonStyle(SoftButtonStyle()).disabled(validationIssue != nil || container.pipeline.isBusy && !installing)
                    }
                }
            } else if textOnly {
                Text(MediaProcessingCopy.remote).supportingText()
            }
            if let issue = issue ?? validationIssue { Text(issue).supportingText().foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Text("Saved in Transcribe · Up to 2 hours").supportingText()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(SoftButtonStyle()).disabled(installing)
                Button(local ? "Transcribe" : "Upload and Transcribe") {
                    guard !container.pipeline.isBusy else { return }
                    let job = textOnly ? container.pipeline.mediaDictation(refine: refining) : nil
                    let configuration = jobConfiguration
                    container.settings.transcribesWithTimestamps = !textOnly
                    switch request.source {
                    case .recording(let asset): container.media?.transcribeRecording(asset, configuration: configuration, dictation: job)
                    case .file(let url): container.media?.importFile(url, configuration: configuration, dictation: job)
                    }
                    container.navigation.page = .meetings
                    dismiss()
                }
                .primaryButtonStyle()
                .accessibilityIdentifier("media.transcribe")
                .disabled(container.media == nil || (container.isolatedData && (!speech.kind.isLocal || !local || refining)) || container.pipeline.isBusy || installing || checking || needsModels || validationIssue != nil)
            }
        }
        .padding(Theme.pagePadding).frame(width: 520)
        .background { PageSurface() }
        .allowsQuitting()
        .interactiveDismissDisabled(installing)
        .task(id: speech.engineID) { await checkModels() }
        .onChange(of: textOnly) { _, _ in issue = nil }
    }

    /// What to know before a transcript with timestamps, in at most two lines. `speakers` is nil
    /// while identifying them is turned off as an experiment.
    static func timedNotes(for configuration: MediaConfiguration, speakers: Bool?) -> [String] {
        let local = configuration.engine == .local
        var notes: [String] = []
        if let speakers {
            if local { notes.append(MediaProcessingCopy.timedHint(speakers: speakers)) }
        } else {
            notes.append(String(localized: "To identify speakers, go to Settings → Experimental features."))
        }
        if !local {
            notes.append(String(localized: "Uploads audio to Soniox using your saved API key. Provider charges apply."))
        } else if configuration.usesSegmentTiming {
            notes.append(String(localized: "Audio stays on this Mac. Timestamps mark speech segments."))
        } else {
            notes.append(String(localized: "Audio stays on this Mac. Word timestamps are included."))
        }
        return notes
    }

    /// Only a number someone chose can be wrong.
    static func speakerCountHint(_ count: Int?) -> String? {
        count == nil ? nil : String(localized: "Count only people who spoke")
    }

    @ViewBuilder private var languageRow: some View {
        if configuration.engine == .local && configuration.selectedLocalModel == .apple {
            SettingRow(title: "Language") {
                SoftPicker("Speech language", selection: Binding(get: { configuration.appleLocale ?? ASRConfig.systemAppleLocale() }, set: { configuration.appleLocale = $0; configuration.language = "" }), width: 220) {
                    ForEach(SpeechLanguage.appleLocales(supported: appleLocales, including: configuration.appleLocale ?? ASRConfig.systemAppleLocale()), id: \.self) { locale in
                        Text(SpeechLanguage.name(locale)).tag(locale)
                    }
                }
            }
        } else {
            SettingRow(title: "Language") {
                SoftPicker("Speech language", selection: $configuration.language, width: 220) {
                    Text(capabilities.supportsAutomatic == false ? "Choose a Language" : "Detect Automatically").tag("")
                    ForEach(capabilities.supportedLanguages ?? ["en", "zh", "yue"], id: \.self) { code in
                        Text(SpeechLanguagePolicy.languageLabel(code)).tag(code)
                    }
                }
            }
        }
    }
    private func checkModels() async {
        let token = UUID(); readinessID = token
        checking = true
        defer { if readinessID == token { checking = false } }
        let config = speech
        // Without an answer the menu keeps its list, which always holds the chosen language.
        async let locales = try? await config.kind == .apple ? AppleSpeechTranscriber.answeredLocaleIdentifiers() : []
        let ready = await AppContainer.speechFilesAreReady(config)
        if let found = await locales, config.kind == .apple { appleLocales = found }
        guard !Task.isCancelled, readinessID == token, config.engineID == speech.engineID else { return }
        speechInstalled = ready
        speakerInstalled = LocalSpeakerDiarizer.isInstalled
    }
    private func installModels() {
        guard !container.pipeline.isBusy else { return }
        installing = true; issue = nil; progress = nil; container.isInstallingMediaModels = true
        let config = speech
        installTask = Task {
            defer { installing = false; container.isInstallingMediaModels = false }
            do {
                if !speechInstalled {
                    if config.kind == .apple { try await AppleSpeechTranscriber(locale: config.effectiveAppleLocale).prepare() }
                    else { try await ModelDownloader.shared.download(config) { value in Task { @MainActor in progress = value.fraction } } }
                }
                try Task.checkCancellation()
                if wantsSpeakers && !LocalSpeakerDiarizer.isInstalled {
                    progress = nil
                    try await ModelDownloader.shared.downloadSpeakerModel { value in Task { @MainActor in progress = value.fraction } }
                }
                await checkModels()
            } catch {
                issue = error is CancellationError ? String(localized: "Download paused. Choose Download to continue.") : FailureText.reason(error)
                // A cancelled download must not cancel its readiness refresh or strand the sheet.
                await Task { await checkModels() }.value
            }
        }
    }
}
