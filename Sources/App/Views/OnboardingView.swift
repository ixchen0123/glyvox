import GlyvoxCore
import AppKit
import SwiftUI

/// Guided setup's own window. Finishing or choosing Set Up Later opens the main
/// window in its place; closing it keeps setup for the next time Glyvox opens.
struct SetupWindowView: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        OnboardingView()
            .background(WindowChromeView())
            .onChange(of: container.showsSetupWindow) { _, shown in
                if !shown { container.showMainWindow() }
            }
            .sheet(isPresented: Binding(get: { container.meeting?.isPresented == true && container.showsSetupWindow },
                                        set: { container.meeting?.isPresented = $0 })) {
                MeetingSheet().environment(container)
            }
            .windowAppearance(from: container.settings)
    }
}

/// Six short steps that teach dictation by doing it, using the same permissions,
/// downloads, shortcut and pipeline as the rest of the app. Every step can be left
/// with Set Up Later; only a real dictation in Try It records success.
struct OnboardingView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.textScale) private var textScale
    @State private var speech = OnboardingSpeechChoice()
    @State private var initialized = false
    @State private var shortcutPracticed = false
    @State private var opensAtLogin: Bool?

    private var progress: OnboardingProgress { container.settings.onboarding }
    private var step: OnboardingProgress.Step { progress.step }
    private var busy: Bool { container.pipeline.isBusy }

    var body: some View {
        VStack(spacing: 0) {
            progressHeader
            GeometryReader { viewport in
                ScrollView {
                    VStack(spacing: 30) {
                        Text(title)
                            .accessibilityIdentifier("onboarding.heading")
                            .appFont(.display).scriptAwareTracking(-0.5)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        switch step {
                        case .welcome: OnboardingWelcomeStep()
                        case .speech: OnboardingSpeechStep(speech: speech)
                        case .permissions: OnboardingPermissionsStep()
                        case .shortcut: OnboardingShortcutStep(practiced: $shortcutPracticed)
                        case .practice: OnboardingPracticeStep(speech: speech, changeStep: changeStep)
                        case .done: OnboardingDoneStep(opensAtLogin: $opensAtLogin, finish: finish)
                        }
                    }
                    // The key field and both of its buttons have fixed widths.
                    // Leave room for the translated provider label at Larger.
                    .frame(maxWidth: step == .speech && speech.useCloud ? 680 : 540)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                }
                .id(step)
                .transition(.opacity)
            }
            footer.padding(.vertical, Theme.pagePadding)
        }
        .padding(.horizontal, Theme.pagePadding)
        .contentIsland()
        .padding(.leading, Theme.islandInset)
        .background(SidebarBackground())
        .frame(width: Theme.windowWidth)
        .frame(minHeight: Theme.windowMinHeight, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear {
            initialize()
            updateDictationPause()
        }
        .onDisappear {
            container.hotkeys.rehearsing = false
            container.settings.endOnboardingPractice()
        }
        .task(id: speech.credential) { await speech.refreshKey() }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didChange).receive(on: DispatchQueue.main)) { _ in
            Task { await speech.refreshKey() }
        }
        .onChange(of: container.downloads.jobs) { _, _ in
            speech.refreshInstalled()
            container.applyOnboardingSpeechIfReady()
            updateDictationPause()
            // Setup shows a failure on every step until the model has arrived.
            container.downloads.markFailuresSeen()
        }
        .onChange(of: step) { _, _ in updateDictationPause() }
        .onChange(of: container.settings.asr) { _, _ in updateDictationPause() }
    }

    private var progressHeader: some View {
        HStack(spacing: 0) {
            ForEach(OnboardingProgress.Step.allCases, id: \.self) { item in
                let passed = item.index < step.index
                let current = item == step
                Button { changeStep(item) } label: {
                    Capsule()
                        .fill(current ? Color.accentColor : Color.primary.opacity(passed ? 0.55 : 0.14))
                        .frame(width: current ? 32 : 16, height: 5)
                        .padding(.horizontal, 4)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(UndimmedButtonStyle())
                .disabled(!passed || step == .done || busy)
                .help(item.title)
                .accessibilityLabel("Step \(item.index + 1) of \(OnboardingProgress.Step.allCases.count): \(item.title)")
                .accessibilityValue(passed ? Text("Done") : current ? Text("Current") : Text(verbatim: ""))
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            if step != .done {
                Button("Set Up Later") { progress.dismiss(missingEssentials: container.missingSetupStep != nil) }
                    .buttonStyle(.plain).appFont(.detail).foregroundStyle(.secondary)
                    .disabled(busy)
                    .help("Your progress is saved. Reopen the guide in Settings → Permissions.")
                    .accessibilityIdentifier("onboarding.later")
            }
        }
        .padding(.top, Theme.pageHeaderTopInset)
    }

    private var footer: some View {
        VStack(spacing: 16) {
            if !speech.useCloud, !speech.localInstalled, step == .permissions || step == .shortcut,
               let download = ModelDownloadState(speech.download, saved: nil) {
                downloadStatus(download)
                    // The same height for both, so the button below stays in place.
                    .frame(maxWidth: 440, minHeight: 44 * textScale)
            }
            Button(action: advance) {
                Text(continueTitle).frame(minWidth: 104).padding(.vertical, 5)
            }
            .primaryButtonStyle()
            .keyboardShortcut(.defaultAction)
            .disabled(!canContinue || busy)
            .accessibilityIdentifier("onboarding.continue")
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if let previous = step.previous, step != .done {
                    Button { changeStep(previous) } label: { Label("Back", systemImage: "chevron.backward") }
                        .buttonStyle(.plain).appFont(.body).disabled(busy)
                        .accessibilityIdentifier("onboarding.back")
                }
            }
        }
    }

    @ViewBuilder private func downloadStatus(_ download: ModelDownloadState) -> some View {
        if case .failed(let message, let canRetry) = download {
            VStack(spacing: 8) {
                HealthRow(ok: false, title: "Speech model", detail: message) {
                    if canRetry {
                        Button("Retry") { startDownload() }.buttonStyle(SoftButtonStyle())
                    } else {
                        Button("Choose Another Model") { changeStep(.speech) }.buttonStyle(SoftButtonStyle())
                    }
                }
                if let alternative = ModelDownloadAlternative.offer(insteadOf: speech.localConfig, in: container.downloads) {
                    ModelDownloadAlternativeRow(alternative: alternative) { _ in speech.use(alternative, in: container) }
                        // Under the row's text, past its status dot.
                        .padding(.leading, StatusDot.size + Theme.controlSpacing)
                }
            }
            .disabled(busy)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading \(speech.entry.title)").appFont(.supporting, weight: .medium)
                ModelDownloadStatus(state: download)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.download-progress")
        }
    }

    private func startDownload() {
        container.downloads.start(speech.config) { [weak container] in container?.applyOnboardingSpeechIfReady() }
    }

    private var continueTitle: String {
        switch step {
        case .welcome: String(localized: "Get Started")
        case .speech:
            speech.isDownloading ? String(localized: "Continue While It Downloads")
                : speech.needsDownload ? String(localized: "Download and Continue") : String(localized: "Continue")
        case .done: String(localized: "Start Using Glyvox")
        default: String(localized: "Continue")
        }
    }

    private var canContinue: Bool {
        switch step {
        case .welcome, .shortcut, .done: true
        case .speech: speech.canContinue
        case .permissions:
            OnboardingPermissionsStep.microphoneGranted(container) && OnboardingPermissionsStep.accessibilityGranted(container)
        case .practice: progress.deliveredDuringPractice
        }
    }

    private func advance() {
        switch step {
        case .speech:
            let config = speech.config
            if !config.kind.isLocal || speech.localInstalled {
                container.settings.asr = config
            } else if !speech.isDownloading {
                startDownload()
            }
            progress.chooseSpeech(config)
            changeStep(.permissions)
        case .practice:
            container.settings.endOnboardingPractice()
            animate { _ = progress.complete() }
        case .done: _ = finish()
        default:
            if let next = step.next { changeStep(next) }
        }
    }

    /// Returns whether setup closed, so nothing leads away from a reason still on screen.
    private func finish() -> Bool {
        if let opensAtLogin, !container.loginItem.set(opensAtLogin) {
            // The step stays open once with the reason; the switch shows what macOS reports.
            self.opensAtLogin = container.loginItem.isOn
            return false
        }
        progress.finish()
        container.navigation.page = .home
        return true
    }

    private func initialize() {
        guard !initialized else { return }
        initialized = true
        speech.configure(container)
        if step == .practice { container.settings.beginOnboardingPractice() }
        container.applyOnboardingSpeechIfReady()
        if !RenderMode.isActive {
            container.permissions.refresh()
            container.microphones.refresh()
        }
    }

    /// Dictation pauses while practicing the keys, and in Try It until the chosen model
    /// has finished downloading, so a press can never start the wrong engine.
    private func updateDictationPause() {
        guard !RenderMode.isActive else { return }
        container.hotkeys.rehearsing = step.pausesDictation(speechReady: container.onboardingSpeechReady)
    }

    func changeStep(_ next: OnboardingProgress.Step) {
        guard next != step else { return }
        if step == .practice { container.settings.endOnboardingPractice() }
        if next == .practice {
            container.settings.beginOnboardingPractice()
            // Renders and fixtures never load a model; their files are presence markers.
            if container.onboardingSpeechReady && !RenderMode.isActive { container.models.loadSpeechModel() }
        }
        animate { progress.move(to: next) }
    }

    private func animate(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { change() }
    }

    private var title: String {
        switch step {
        case .welcome: String(localized: "Dictate in any app with Glyvox")
        case .speech: String(localized: "Where should Glyvox process speech?")
        case .permissions: String(localized: "Allow access for dictation")
        case .shortcut: String(localized: "Try your shortcut")
        case .practice: progress.deliveredDuringPractice
            ? String(localized: "It worked!") : String(localized: "Read this aloud")
        case .done: String(localized: "You’re ready to dictate.")
        }
    }
}

/// The speech engine chosen during setup. A local model may still be downloading
/// while the remaining steps continue.
@MainActor @Observable
final class OnboardingSpeechChoice {
    var useCloud = false
    var localChoice = ModelCatalogue.firstRunEntry.id
    /// Nil until the user chooses: setup preselects no provider and no model of one that
    /// has several (AD-289).
    var cloudChoice: ASRProviderKind?
    private var chosenModels: [ASRProviderKind: String] = [:]
    /// OpenRouter's own list once it has loaded; its built-in choices until then.
    private var openRouterModels: [SpeechModelInfo] = []
    private(set) var recommendation = ModelCatalogue.recommendation
    var recommendedID: String { recommendation.model.catalogueID }
    private(set) var localInstalled = false
    private(set) var keyPresent = false
    /// Observed: a page drawn before `configure` must draw again to follow the downloads.
    private weak var container: AppContainer?
    @ObservationIgnored private let isInstalled: (ASRConfig) -> Bool

    init(isInstalled: @escaping (ASRConfig) -> Bool = { LocalModels.isInstalled($0) }, keyPresent: Bool = false) {
        self.isInstalled = isInstalled
        self.keyPresent = keyPresent
    }

    var entry: ModelEntry {
        ModelCatalogue.entries.first { $0.id == localChoice }
            ?? ModelCatalogue.entry(recommendation.model)
    }
    /// Keep the initial choice available after switching to a measured alternative.
    var options: [ModelEntry] {
        let initial = ModelCatalogue.firstRunEntry
        let measured = ([recommendation.model] + recommendation.alternatives).map(ModelCatalogue.entry)
        let suggested = [initial] + measured.filter { $0.id != initial.id }
        return suggested.contains { $0.id == entry.id } ? suggested : [entry] + suggested
    }
    var preset: EndpointPreset.Speech? { cloudChoice?.preset }
    /// The key setup needs now.
    var credential: String? { useCloud ? preset?.keyRef : nil }
    var cloudModel: String {
        get { cloudChoice == nil ? "" : config.speechModelID }
        set { if let cloudChoice, !newValue.isEmpty { chosenModels[cloudChoice] = newValue } }
    }
    /// The provider's models, with a saved one it does not list.
    var cloudModels: [SpeechModelInfo] {
        guard let cloudChoice else { return [] }
        let listed = cloudChoice == .openRouter && !openRouterModels.isEmpty ? openRouterModels : SpeechModelInfo.models(for: cloudChoice)
        guard let selected = config.selectedSpeechModel, !listed.contains(where: { $0.id == selected.id }) else { return listed }
        return [selected] + listed
    }
    private var base: ASRConfig { container?.settings.asr ?? ASRConfig() }
    var localConfig: ASRConfig { entry.config(from: base) }
    var config: ASRConfig {
        if !useCloud { return localConfig }
        var config = base
        if let cloudChoice {
            config.select(cloudChoice)
            if let model = chosenModels[cloudChoice] { config.selectModel(model) }
        }
        return config
    }
    var download: ModelDownloadStore.Job? { container?.downloads.jobs[localConfig.engineID] }
    var isDownloading: Bool { !useCloud && !localInstalled && download?.progress != nil }
    var languageIssue: String? {
        do { _ = try SpeechLanguagePolicy.resolve(config); return nil }
        catch { return error.localizedDescription }
    }
    /// The chosen model cannot be downloaded, and trying again would fail the same way.
    var downloadRefused: Bool {
        !useCloud && !localInstalled && download?.failure != nil && download?.canRetry == false
    }
    var canContinue: Bool {
        languageIssue == nil && !downloadRefused && (!useCloud || preset != nil && !config.needsModel && keyPresent)
    }
    /// The main button starts the chosen model's download and moves on.
    var needsDownload: Bool { !useCloud && !localInstalled && !isDownloading }

    func configure(_ container: AppContainer) {
        self.container = container
        let current = container.settings.onboarding.chosenSpeech ?? container.settings.asr
        recommendation = ModelCatalogue.recommendation
        cloudChoice = current.kind.preset?.kind
        useCloud = cloudChoice != nil || RenderMode.value("SETUP_CLOUD") == "1"
        cloudModel = current.speechModelID
        let keepCurrent = container.settings.onboarding.chosenSpeech != nil || container.settings.hadExistingSetup
            || container.settings.onboarding.step == .practice || isInstalled(current)
        localChoice = ModelCatalogue.entries.first {
            $0.isDownloadable && $0.isSelected(current) && keepCurrent
        }?.id ?? ModelCatalogue.firstRunEntry.id
        refreshInstalled()
    }

    func refreshInstalled() { localInstalled = isInstalled(localConfig) }

    func refreshKey() async {
        keyPresent = false
        guard let account = credential, !RenderMode.isActive, !RenderMode.excludesCredentials else { return }
        let present = await Task.detached { Keychain.presence(account) == .saved }.value
        guard account == credential else { return }
        keyPresent = present
    }

    func loadOpenRouterModels() async {
        guard useCloud, cloudChoice == .openRouter, !RenderMode.isActive, !RenderMode.excludesCredentials else { return }
        if let fetched = try? await OpenRouterSpeechCatalog.fetch(), !fetched.isEmpty { openRouterModels = fetched }
    }
}

extension AppContainer {
    /// Onboarding's speech choice becomes the app default once it can be used. A choice
    /// left behind by Set Up Later never overrides a later selection in Models.
    func applyOnboardingSpeechIfReady() {
        let progress = settings.onboarding
        guard progress.isPresented, let chosen = progress.chosenSpeech,
              !chosen.kind.isLocal || LocalModels.isInstalled(chosen), settings.asr != chosen else { return }
        settings.asr = chosen
        if progress.step == .practice && !RenderMode.isActive { models.loadSpeechModel() }
    }

    /// Whether Try It can use the engine chosen in setup right now.
    var onboardingSpeechReady: Bool {
        let chosen = settings.onboarding.chosenSpeech ?? settings.asr
        return settings.asr == chosen && (!chosen.kind.isLocal || LocalModels.isInstalled(chosen))
    }
}

extension OnboardingProgress.Step {
    var title: String {
        switch self {
        // Short names for progress controls, keyed apart from headings and
        // statuses that share the English word but need other forms.
        case .welcome: String(localized: "OnboardingStepWelcome", defaultValue: "Welcome",
                              comment: "Onboarding step name in the progress indicator")
        case .speech: String(localized: "OnboardingStepSpeech", defaultValue: "Speech",
                             comment: "Onboarding step name in the progress indicator")
        case .permissions: String(localized: "OnboardingStepPermissions", defaultValue: "Permissions",
                                  comment: "Onboarding step name in the progress indicator")
        case .shortcut: String(localized: "OnboardingStepShortcut", defaultValue: "Shortcut",
                                         comment: "Onboarding step name in the progress indicator")
        case .practice: String(localized: "OnboardingStepPractice", defaultValue: "Try It",
                               comment: "Onboarding step name in the progress indicator")
        case .done: String(localized: "OnboardingStepReady", defaultValue: "Ready",
                           comment: "Onboarding step name in the progress indicator")
        }
    }
}
