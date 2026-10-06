import GlyvoxCore
import AppKit
import AVFoundation
import SwiftUI

/// Three real setup tasks, using the same permissions, downloads and dictation
/// pipeline as the rest of the app. No second recording or credential stack.
struct OnboardingView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var practiceText = ""
    @State private var localChoice = "sherpa:senseVoice"
    @State private var cloudChoice: ASRProviderKind = .groq
    @State private var useCloud = false
    @State private var initialized = false
    @State private var speechKeyPresent = false
    @State private var localInstalled = false
    @FocusState private var practiceFocused: Bool

    private var progress: OnboardingProgress { container.settings.onboarding }
    private var busy: Bool { container.pipeline.isBusy }
    private var entry: ModelEntry {
        ModelCatalogue.entries.first { $0.id == localChoice } ?? ModelCatalogue.entries[4]
    }
    private var localConfig: ASRConfig { entry.config(from: container.settings.asr) }
    private var speechConfig: ASRConfig {
        if !useCloud { return localConfig }
        var config = container.settings.asr
        config.select(cloudChoice)
        return config
    }
    private var preset: EndpointPreset.Speech { EndpointPreset.asr.first { $0.kind == cloudChoice }! }
    private var download: ModelDownloadStore.Job? { container.downloads.jobs[localConfig.engineID] }
    private var canContinue: Bool {
        switch progress.step {
        case .permissions:
            return container.permissions.microphone == .authorized && container.permissions.accessibilityGranted
        case .speech:
            return (try? SpeechLanguagePolicy.resolve(speechConfig)) != nil
                && (useCloud ? speechKeyPresent : localInstalled)
        case .practice: return progress.deliveredDuringPractice
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            rail
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, Theme.pageHeaderTopInset)
                    .padding(.bottom, Theme.sectionSpacing)
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
                        switch progress.step {
                        case .permissions: permissions
                        case .speech: speech
                        case .practice: practice
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, Theme.pagePadding)
                }
                footer.padding(.vertical, Theme.pagePadding)
            }
            .padding(.horizontal, Theme.pagePadding)
            .contentIsland()
        }
        .background(SidebarBackground())
        .frame(width: Theme.windowWidth)
        .frame(minHeight: Theme.windowMinHeight, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear { initialize() }
        .onDisappear { container.settings.endOnboardingPractice() }
        .task(id: speechConfig.keyRef) { await refreshKey() }
        .onChange(of: localChoice) { _, _ in refreshInstalled() }
        .onChange(of: download) { _, _ in refreshInstalled() }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didChange).receive(on: DispatchQueue.main)) { _ in
            Task { await refreshKey() }
        }
        .onChange(of: progress.step) { _, step in practiceFocused = step == .practice }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarBrandMark()
                .padding(.horizontal, Theme.sidebarBrandInset)
                .padding(.top, 54)
                .padding(.bottom, 36)
            ForEach(OnboardingProgress.Step.allCases, id: \.rawValue) { step in
                let current = step == progress.step
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(current ? Color.accentColor : Color.primary.opacity(0.06))
                        if step.rawValue < progress.step.rawValue {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                        } else {
                            Text("\(step.rawValue + 1)").font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .foregroundStyle(current ? Color.white : Color.secondary)
                    .frame(width: 24, height: 24)
                    Text(stepLabel(step)).font(.system(size: 13, weight: current ? .semibold : .regular))
                        .foregroundStyle(current ? .primary : .secondary)
                }
                .padding(.horizontal, Theme.sidebarContentInset)
                .padding(.vertical, 12)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(step.rawValue + 1) of 3: \(stepLabel(step))")
                .accessibilityAddTraits(current ? .isSelected : [])
            }
            Spacer()
            Button("Set Up Later") { progress.dismiss() }
                .buttonStyle(.link).font(.system(size: 12))
                .disabled(busy)
                .help("Your progress is saved. Reopen from the Glyvox menu.")
                .padding(.horizontal, Theme.sidebarContentInset)
                .padding(.bottom, Theme.pagePadding)
        }
        .padding(.horizontal, Theme.sidebarContentInset)
        .frame(width: Theme.sidebarWidth, alignment: .leading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 25, weight: .semibold)).tracking(-0.5)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
            SettingsCard {
                permissionRow("Microphone", detail: "Record while you dictate.", ready: container.permissions.microphone == .authorized) {
                    Button(container.permissions.microphone == .notDetermined ? "Allow Microphone" : "Open Settings") {
                        if container.permissions.microphone == .notDetermined {
                            Task { await container.permissions.requestMicrophone() }
                        } else {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                        }
                    }.buttonStyle(SoftButtonStyle())
                }
                RowDivider()
                permissionRow("Accessibility", detail: "Insert your words into other apps.", ready: container.permissions.accessibilityGranted) {
                    Button("Open Settings") { container.openAccessibilitySettings() }.buttonStyle(SoftButtonStyle())
                }
            }
            PageSection("Your microphone") {
                SettingsCard {
                    SettingRow(title: "Input") {
                        MicrophonePicker(width: 240)
                    }
                }
            }
            HStack {
                Text("Already allowed access?").supportingText()
                Button("Check Again") { container.permissions.refresh(); container.microphones.refresh() }
                    .buttonStyle(.link).font(.system(size: 12))
                Spacer()
                AccessibilityPermissionActions()
            }
        }
    }

    private var speech: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            SoftSegmentedPicker("Speech processing", selection: $useCloud,
                                options: [(false, "On This Mac"), (true, "My API Key")]).disabled(busy)
            Text(useCloud ? "Audio goes to your chosen provider. Its usage charges are separate from Glyvox."
                 : "Speech is processed on this Mac. Download a model once to use it offline.")
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, Theme.sectionTitleSpacing)
            if useCloud {
                SettingsCard {
                    SettingRow(title: "Provider") {
                        SoftPicker("Provider", selection: $cloudChoice, width: 180) {
                            ForEach(EndpointPreset.asr) { Text($0.name).tag($0.kind) }
                        }
                    }
                    RowDivider()
                    SpeechKeyRows(preset: preset, config: speechConfig)
                }
                Text("The first dictation will confirm transcription access and billing.").supportingText()
            } else {
                localModel
            }
            SettingsCard {
                SpeechLanguageSettings(configuration: speechConfig)
            }
            .disabled(busy)
            Text(container.settings.hadExistingSetup || progress.hasBeenDismissed
                 ? "Practice uses direct transcription and inserts at the cursor. Your refinement and output settings return when you leave."
                 : "Start with direct transcription. Add AI text refinement in Models later.")
                .supportingText().fixedSize(horizontal: false, vertical: true)
        }
    }

    private var localModel: some View {
        SettingsCard {
            SettingRow(title: "Speech model") {
                SoftPicker("Speech model", selection: $localChoice, width: 225) {
                    ForEach(ModelCatalogue.entries.filter { $0.isDownloadable }) { Text($0.title).tag($0.id) }
                }
            }
            RowDivider()
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.tags.joined(separator: " · ")).font(.system(size: 12, weight: .medium))
                    if case .download(let size) = entry.storage {
                        Text("Download estimate: \(size). Installed size and memory use differ.").supportingText()
                    }
                }
                Spacer()
                if localInstalled {
                    Label("Downloaded", systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                } else if download?.progress != nil {
                    Button("Cancel") { container.downloads.cancel(localConfig) }.buttonStyle(SoftButtonStyle())
                } else {
                    Button(download?.error == nil ? "Download Model" : "Retry Download") {
                        container.downloads.start(localConfig)
                    }.buttonStyle(SoftButtonStyle())
                }
            }
            if let current = download?.progress {
                ModelDownloadProgress(progress: current)
            }
            if let error = download?.error { Text(error).supportingText().textSelection(.enabled) }
        }
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            if !container.license.access.allowsUse {
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Ready to try Glyvox?").font(.system(size: 13, weight: .medium))
                            Text("Start your full-feature trial or activate your license.").supportingText()
                        }
                        Spacer()
                        Button("Trial & License…") { container.showLicense() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            HStack(spacing: 10) {
                Text(container.settings.hotkeyBehavior.instructionVerb(triggerDelayMilliseconds: container.settings.triggerDelayMilliseconds))
                    .font(.system(size: 13))
                KeyCaps(hotkey: container.settings.hotkey)
                Text(container.settings.hotkeyBehavior == .hold ? "and speak. Release to insert." : "and speak. Press again to insert.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            TextEditor(text: $practiceText)
                .font(.system(size: 16))
                .scrollContentBackground(.hidden)
                .padding(Theme.cardPadding)
                .frame(minHeight: 160, idealHeight: 180)
                .background {
                    SoftRaisedSurface(shape: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous), elevation: .card)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                        .opacity(practiceFocused ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    if practiceText.isEmpty {
                        Text("Click here, then try: Let’s get started.")
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                            .padding(22).allowsHitTesting(false)
                    }
                }
                .focused($practiceFocused)
                .accessibilityLabel("Try your first dictation")
                .accessibilityIdentifier("onboarding.practice")
            if progress.deliveredDuringPractice {
                Label("Your first dictation is ready.", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                Text("This uses your real model and settings. Your result also appears in History.").supportingText()
            }
            if let issue = practiceLanguageIssue {
                NoticeRow(issue) {
                    Button("Change Language") { changeStep(.speech) }
                        .disabled(busy)
                        .accessibilityIdentifier("onboarding.change-language")
                }
            } else if container.speechConfig.kind.isLocal {
                modelReadiness
            }
            DictationRecovery()
            if let issue = container.pipeline.lastIssue {
                Text(issue).supportingText().textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var modelReadiness: some View {
        let state = container.engineStatus.state(for: container.speechConfig.engineID)
        HStack {
            switch state {
            case .ready: Label("Model is ready", systemImage: "checkmark.circle").supportingText()
            case .loading:
                ProgressView().controlSize(.small)
                Text("Loading the speech model…").supportingText()
            case .failed(let message): Text(message).supportingText().textSelection(.enabled)
            case .notLoaded: Text("Load the speech model to start speaking.").supportingText()
            }
            Spacer()
            if state != .ready && state != .loading {
                Button(state == .notLoaded ? "Load Model" : "Retry Loading") { container.models.loadSpeechModel() }
                    .buttonStyle(SoftButtonStyle()).disabled(busy)
            }
        }
        .accessibilityIdentifier("onboarding.model-readiness")
    }

    private var practiceLanguageIssue: String? {
        do { _ = try SpeechLanguagePolicy.resolve(container.speechConfig); return nil }
        catch { return error.localizedDescription }
    }

    private var footer: some View {
        HStack {
            if progress.step != .permissions {
                Button("Back") {
                    changeStep(OnboardingProgress.Step(rawValue: progress.step.rawValue - 1)!)
                }.buttonStyle(SoftButtonStyle()).disabled(busy)
                    .accessibilityIdentifier("onboarding.back")
            }
            Spacer()
            Button(progress.step == .practice ? "Start Using Glyvox" : progress.step == .speech ? "Use This Setup" : "Continue") {
                switch progress.step {
                case .permissions: changeStep(.speech)
                case .speech:
                    container.settings.asr = speechConfig
                    container.settings.beginOnboardingPractice()
                    container.models.loadSpeechModel()
                    changeStep(.practice)
                case .practice: progress.complete()
                }
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!canContinue || busy)
            .accessibilityIdentifier("onboarding.continue")
        }
    }

    private func permissionRow<Actions: View>(_ title: String, detail: String, ready: Bool,
                                               @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: Theme.controlSpacing) {
            StatusDot(ok: ready)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(ready ? "Allowed" : detail).supportingText()
            }
            Spacer()
            if !ready { actions() }
        }
    }

    private func initialize() {
        guard !initialized else { return }
        initialized = true
        useCloud = !container.settings.asr.kind.isLocal && container.settings.asr.kind.preset != nil
        cloudChoice = container.settings.asr.kind.preset?.kind ?? .groq
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        let recommendation = ["zh", "en", "ja", "ko"].contains(language) ? "sherpa:senseVoice" : "whisper:turbo"
        localChoice = ModelCatalogue.entries.first {
            $0.isSelected(container.settings.asr) && (progress.step == .practice || LocalModels.isInstalled(container.settings.asr))
        }?.id ?? recommendation
        refreshInstalled()
        if progress.step == .practice { container.settings.beginOnboardingPractice() }
        if !RenderMode.isActive {
            container.permissions.refresh()
            container.microphones.refresh()
        }
    }

    private func refreshInstalled() { localInstalled = LocalModels.isInstalled(localConfig) }

    private func refreshKey() async {
        guard !RenderMode.isActive, !RenderMode.excludesCredentials else { return }
        let account = speechConfig.keyRef
        let present = await Task.detached { Keychain.presence(account) == .saved }.value
        guard account == speechConfig.keyRef else { return }
        speechKeyPresent = present
    }

    private func changeStep(_ step: OnboardingProgress.Step) {
        if progress.step == .practice && step != .practice { container.settings.endOnboardingPractice() }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { progress.move(to: step) }
    }

    private func stepLabel(_ step: OnboardingProgress.Step) -> String {
        switch step { case .permissions: "Permissions"; case .speech: "Speech"; case .practice: "Try It" }
    }
    private var title: String {
        switch progress.step {
        case .permissions: "A little setup. Then just speak."
        case .speech: "Choose where your voice goes."
        case .practice: "Your first words, in place."
        }
    }
    private var subtitle: String {
        switch progress.step {
        case .permissions: "Two permissions let Glyvox hear you and put your words where you need them."
        case .speech: "Use a model on this Mac, or connect your own cloud provider."
        case .practice: "Click the space below and use your shortcut. The same gesture works in your other apps."
        }
    }
}
