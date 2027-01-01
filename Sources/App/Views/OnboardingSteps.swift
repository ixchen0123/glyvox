import GlyvoxCore
import AppKit
import AVFoundation
import SwiftUI

// MARK: Welcome

struct OnboardingWelcomeStep: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        OnboardingWelcomeDemo(hotkey: container.settings.hotkey, behavior: container.settings.hotkeyBehavior)
    }
}

// MARK: Speech

struct OnboardingSpeechStep: View {
    @Environment(AppContainer.self) private var container
    @Bindable var speech: OnboardingSpeechChoice

    private var busy: Bool { container.pipeline.isBusy }

    @State private var moreOptions = RenderMode.value("SETUP_EXPANDED") == "1"
    /// How much of the chosen model an earlier download left on disk.
    @State private var saved: Double?

    var body: some View {
        VStack(spacing: 18) {
            SoftSegmentedPicker("Speech", selection: $speech.useCloud, options: [
                (false, String(localized: "On this Mac")), (true, String(localized: "Online service"))
            ], width: 288)
            Text(speech.useCloud
                 ? String(localized: "Audio goes to the provider. Usage fees may apply.")
                 : String(localized: "Your voice never leaves this Mac."))
                .appFont(.body).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if speech.useCloud {
                Text("This is only for speech recognition. In the last step, a Claude or ChatGPT subscription can tidy your words.")
                    .supportingText()
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding.speech-only")
            }

            SettingsCard {
                if speech.useCloud { cloud } else { local }
                RowDivider()
                DisclosureGroup(isExpanded: $moreOptions) {
                    VStack(spacing: Theme.controlSpacing) {
                        if !speech.useCloud {
                            SettingRow(title: "Speech model") {
                                SoftPicker("Speech model", selection: $speech.localChoice, width: 230) {
                                    ForEach(speech.options) { Text($0.title).tag($0.id) }
                                    Divider()
                                    ForEach(otherModels) { Text($0.title).tag($0.id) }
                                }
                            }
                            RowDivider()
                        }
                        SpeechLanguageSettings(configuration: speech.config)
                    }
                    .padding(.top, Theme.controlSpacing)
                } label: {
                    Text(speech.useCloud ? String(localized: "Language") : String(localized: "Model and language"))
                }
                .settingsDisclosure()
            }
        }
        .disabled(busy)
        .onChange(of: speech.localChoice) { _, _ in speech.refreshInstalled() }
        .onChange(of: speech.languageIssue, initial: true) { _, issue in
            if issue != nil { moreOptions = true }
        }
        // Another model is the only way on.
        .onChange(of: speech.downloadRefused, initial: true) { _, refused in
            if refused { moreOptions = true }
        }
        .task(id: "\(speech.localConfig.engineID)|\(speech.isDownloading)") {
            saved = nil
            guard !speech.isDownloading, !RenderMode.isActive else { return }
            let config = speech.localConfig
            let fraction = await Task.detached { ModelDownloader.savedFraction(of: config) }.value
            if !Task.isCancelled { saved = fraction }
        }
    }

    private var otherModels: [ModelEntry] {
        let suggested = Set(speech.options.map(\.id))
        return ModelCatalogue.entries.filter { $0.isDownloadable && !$0.retired && !suggested.contains($0.id) }
    }

    @ViewBuilder private var local: some View {
        let entry = speech.entry
        HStack(spacing: 14) {
            ModelBrandIcon(brand: entry.brand)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).appFont(.heading)
                Text(tradeoff(entry)).supportingText().fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.speech-option.\(entry.id)")
            Spacer(minLength: 0)
            if speech.localInstalled {
                Label("Downloaded", systemImage: "checkmark.circle.fill")
                    .appFont(.detail).foregroundStyle(.secondary).fixedSize()
            } else if speech.isDownloading {
                Button("Cancel") { container.downloads.cancel(speech.localConfig) }
                    .buttonStyle(SoftButtonStyle())
            }
        }
        if entry.id == speech.recommendedID, speech.recommendation.reason == .limitedMemory {
            Text("Recommended because this Mac has \(memoryLabel) of memory, leaving room for your other apps.")
                .supportingText().fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("onboarding.memory-note")
        }
        // The main button retries.
        if !speech.localInstalled, let download = ModelDownloadState(speech.download, saved: saved) {
            ModelDownloadStatus(state: download)
            if download.isFailed, let alternative = ModelDownloadAlternative.offer(insteadOf: speech.localConfig, in: container.downloads) {
                ModelDownloadAlternativeRow(alternative: alternative) { _ in speech.use(alternative, in: container) }
                    .padding(.leading, ModelDownloadStatus.failureTextInset)
            }
        }
    }

    /// Download size and the plain-language trade-off between the choices. The
    /// copy follows the label the recommendation rule gives each option
    /// (`LocalSpeechRecommendation.rules`), so a claim appears only where it
    /// was measured.
    private func tradeoff(_ entry: ModelEntry) -> String {
        let reason = speech.recommendation.reason
        let role: LocalModelShortlist.Role? = entry.id == speech.recommendedID
            ? .recommended : ModelCatalogue.shortlist.picks.first { $0.id == entry.id }?.role
        let qwen = LocalSpeechRecommendation.Model.qwen3Large.catalogueID
        let detail: String
        // Measured Qwen3-ASR 1.7B peaks while transcribing: about 2.4 GB on mixed
        // Chinese-English phrases (eval/mixed-asr), about 3 GB on FLEURS
        // (eval/eja-asr, eval/intl-asr). Keep the website's figures aligned.
        switch (entry.id, role) {
        case (qwen, .recommended?) where reason == .mixedChineseEnglish, (qwen, .mixedChineseEnglish?):
            detail = String(localized: "Most accurate when you mix Chinese and English. Uses about \(MemoryAmount.gigabytes(2.4)) of memory.")
        case (qwen, .recommended?) where reason == .systemLanguage && ModelCatalogue.recommendationChoice.isMostAccurate:
            detail = String(localized: "Most accurate for \(systemLanguageName) in Glyvox's tests. Uses about \(MemoryAmount.gigabytes(3)) of memory.")
        case (qwen, .moreAccurate?):
            detail = String(localized: "More accurate for \(systemLanguageName), but uses about \(MemoryAmount.gigabytes(3)) of memory.")
        case (qwen, .multilingual?):
            detail = String(localized: "Also recognizes \(29) other languages. Uses about \(MemoryAmount.gigabytes(3)) of memory.")
        case (LocalSpeechRecommendation.Model.parakeetEnglish.catalogueID, .recommended?):
            detail = String(localized: "Accurate, fast and light on memory. English only.")
        case (LocalSpeechRecommendation.Model.whisperTurbo.catalogueID, _) where role != .recommended || reason == .limitedMemory:
            // Its first load compiles for the Neural Engine: 79 s in eval/eja-asr.
            detail = String(localized: "Light on memory and recognizes many languages. Its first start can take a minute.")
        default:
            detail = entry.note
        }
        // The size helps to decide on a download. Afterwards it could only contradict the
        // progress, because a second source offers the model at another size.
        if speech.localInstalled || speech.isDownloading { return detail }
        return String(localized: "\(entry.downloadSize) download. \(detail)")
    }

    /// The system language the recommendation was made for, in the interface language.
    private var systemLanguageName: String {
        let code = ModelCatalogue.systemLanguage.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        return code.map(SpeechLanguagePolicy.languageName) ?? ""
    }

    private var memoryLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: ModelCatalogue.physicalMemory), countStyle: .memory)
    }

    @ViewBuilder private var cloud: some View {
        SettingRow(title: "Provider") {
            SoftPicker("Provider", selection: $speech.cloudChoice, width: 230) {
                if speech.cloudChoice == nil { Text("Choose a Provider").tag(ASRProviderKind?.none) }
                ForEach(EndpointPreset.asr) { Text($0.name).tag(Optional($0.kind)) }
            }
            .accessibilityIdentifier("onboarding.speech-provider")
        }
        .task(id: speech.cloudChoice) { await speech.loadOpenRouterModels() }
        if let preset = speech.preset {
            RowDivider()
            SettingRow(title: "Model") {
                let models = speech.cloudModels
                if models.count == 1 {
                    Text(models[0].title).appFont(.body)
                } else {
                    SoftPicker("Speech model", selection: $speech.cloudModel, width: 230) {
                        if speech.cloudModel.isEmpty { Text("Choose a Model").tag("") }
                        ForEach(models) { Text($0.title).tag($0.id) }
                    }
                    .accessibilityIdentifier("onboarding.speech-model")
                }
            }
            RowDivider()
            SpeechKeyRows(preset: preset, config: speech.config)
        }
    }
}

private extension ModelEntry {
    var downloadSize: String {
        if case .download(let size) = storage { return size }
        return String(localized: "language files")
    }
}

// MARK: Permissions

struct OnboardingPermissionsStep: View {
    @Environment(AppContainer.self) private var container
    /// The panel beside System Settings never takes focus, so with VoiceOver the steps stay here.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var previews = MicrophoneLevelPreviews()
    @State private var heard = false
    @State private var showingHelp = false

    /// Renders can show either state without changing this Mac's permissions.
    private static var forced: String? { RenderMode.value("ONBOARDING_PERMISSIONS") }
    static func microphoneGranted(_ container: AppContainer) -> Bool {
        forced.map { $0 != "missing" } ?? (container.permissions.microphone == .authorized)
    }
    static func accessibility(_ container: AppContainer) -> AccessibilityAccess {
        forced.map { $0 == "granted" ? .full : $0 == "partial" ? .someApps : .none } ?? container.permissions.accessibility
    }
    static func accessibilityGranted(_ container: AppContainer) -> Bool { accessibility(container) == .full }

    private var micGranted: Bool { Self.microphoneGranted(container) }
    private var axGranted: Bool { Self.accessibilityGranted(container) }
    private var device: Microphone? {
        container.settings.microphone.resolve(in: container.microphones.devices,
                                              systemDefaultID: container.microphones.systemDefaultID)
    }
    private var level: Float {
        if RenderMode.isActive { return micGranted ? 0.45 : 0 }
        return device.flatMap { previews.levels[$0.uid] } ?? 0
    }

    var body: some View {
        SettingsCard {
            header("Microphone", detail: "So Glyvox can hear you while you dictate.", ready: micGranted) {
                Button(container.permissions.microphone == .notDetermined ? "Allow Microphone" : "Open System Settings") {
                    if container.permissions.microphone == .notDetermined {
                        Task { await container.permissions.requestMicrophone() }
                    } else {
                        container.openPermissionSettings(.microphone)
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .accessibilityIdentifier("onboarding.allow-microphone")
            }
            if micGranted {
                RowDivider()
                SettingRow(title: "Input") { MicrophonePicker(width: 220) }
                OnboardingVoiceWell(level: level)
                if let error = device.flatMap({ previews.errors[$0.uid] }) {
                    Text(error).supportingText().textSelection(.enabled)
                } else {
                    Label(heard ? "Glyvox can hear you." : "Say something. The bars should move.",
                          systemImage: heard ? "checkmark.circle.fill" : "mic")
                        .supportingText()
                        .accessibilityIdentifier("onboarding.microphone-check")
                }
            }
            RowDivider()
            header(AccessibilityPage.current.title, detail: Self.accessibility(container) == .someApps
                   ? LocalizedStringResource("Some apps only") : AccessibilityInstructions.purpose, ready: axGranted) {
                Button("Open System Settings") { container.openAccessibilitySettings() }
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityIdentifier("onboarding.open-accessibility")
            }
            if !axGranted, AppInstallLocation.runsFromTemporaryCopy {
                RowDivider()
                NoticeRow("Glyvox is running from the disk image or a temporary copy. Quit it, drag it into Applications, then open it from there.") {}
            }
            if !axGranted {
                AccessibilitySteps(access: Self.accessibility(container), showsSteps: voiceOver)
                Button("Get Help") { showingHelp = true }
                    .buttonStyle(.link).appFont(.detail)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .sheet(isPresented: $showingHelp) { AccessibilityPermissionHelp() }
        .modifier(MicrophonePreviewLifecycle(previews: previews, selectedOnly: true,
                                             enabled: !RenderMode.isActive && !showingHelp))
        .onChange(of: container.settings.microphone) { _, _ in heard = false }
        .onChange(of: level) { _, value in if value > 0.12 { heard = true } }
    }

    private func header<Action: View>(_ title: LocalizedStringResource, detail: LocalizedStringResource, ready: Bool,
                                      @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: Theme.controlSpacing) {
            StatusDot(ok: ready)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).appFont(.body, weight: .medium)
                (ready ? Text("Allowed") : Text(detail)).supportingText()
            }
            Spacer()
            if !ready { action() }
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: Shortcut

struct OnboardingShortcutStep: View {
    @Environment(AppContainer.self) private var container
    @Binding var practiced: Bool
    @State private var customize = RenderMode.value("SETUP_EXPANDED") == "1"
    @State private var monitor = HotkeyRehearsalMonitor()

    private var hotkey: Hotkey { container.settings.hotkey }
    private var behavior: HotkeyBehavior { container.settings.hotkeyBehavior }
    private var gesture: HotkeyGesture {
        behavior.gesture(triggerDelayMilliseconds: container.settings.triggerDelayMilliseconds)
    }

    var body: some View {
        @Bindable var settings = container.settings
        VStack(spacing: 16) {
            OnboardingKeyCaps(hotkey: hotkey, lit: monitor.rehearsal.litCaps, size: hotkey.keyCaps.count > 4 ? 56 : 84)
                .accessibilityIdentifier("onboarding.keycaps")
                .padding(.bottom, 10)
            Group {
                if practiced {
                    Label(behavior == .hold ? "That’s it. Hold to talk, let go to insert." : "That’s it. Press to start, press again to insert.",
                          systemImage: "checkmark.circle.fill")
                } else {
                    Text(ShortcutCopy.rehearsalPrompt(gesture, keyNames: OnboardingKeyNames.spoken(hotkey),
                                                      together: hotkey.keyCaps.count > 1))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .appFont(.body, weight: .medium)
            .foregroundStyle(practiced ? .secondary : .primary)
            .accessibilityIdentifier("onboarding.shortcut-status")
            Text("This step doesn’t record audio.").supportingText()
        }
        VStack(spacing: 14) {
            Button {
                customize.toggle()
            } label: {
                Label("Customize Shortcut", systemImage: customize ? "chevron.up" : "chevron.down")
            }
            .buttonStyle(.plain).appFont(.detail).foregroundStyle(.secondary)
            .accessibilityIdentifier("onboarding.customize")
            .accessibilityValue(customize ? Text("Expanded") : Text("Collapsed"))
            if customize {
                SettingsCard {
                    SettingRow(title: "Shortcut") {
                        HotkeyRecorderView()
                    }
                    RowDivider()
                    SettingRow(title: "How it works") {
                        SoftSegmentedPicker("Shortcut behavior", selection: $settings.hotkeyBehavior,
                                            options: [(.hold, String(localized: "Hold to talk")),
                                                      (.toggle, String(localized: "Toggle"))], width: 200)
                    }
                    if container.escapeCancelsDictation {
                        RowDivider()
                        SettingRow(title: "Hold to cancel a recording") { KeyCap(text: "esc") }
                    }
                }
            }
            if FnKeyUsage.conflicts(with: hotkey) {
                RowDivider()
                NoticeRow("macOS also uses the fn key. Set “Press 🌐 key to” to Do Nothing so it starts Glyvox instead.") {
                    Button("Open Keyboard Settings") { FnKeyUsage.openSettings() }
                        .buttonStyle(SoftButtonStyle())
                }
            }
        }
        .onAppear { monitor.start(container) }
        .onDisappear { monitor.stop() }
        .onChange(of: hotkey) { _, _ in practiced = false; monitor.start(container) }
        .onChange(of: monitor.rehearsal.completedPresses) { _, count in if count > 0 { practiced = true } }
    }
}

/// Local key monitoring for practice. Real dictation is paused separately through
/// `HotkeyService.rehearsing`; this only lights the caps and counts full presses.
@MainActor @Observable
final class HotkeyRehearsalMonitor {
    private(set) var rehearsal = HotkeyRehearsal(hotkey: .controlOption)
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var resign: NSObjectProtocol?
    /// Practice consumes the shortcut's own key so it cannot also press a focused button.
    @ObservationIgnored private var consumesKey = true

    func start(_ container: AppContainer, consumesKey: Bool = true) {
        stop()
        self.consumesKey = consumesKey
        rehearsal = HotkeyRehearsal(hotkey: container.settings.hotkey)
        let handler: (NSEvent) -> NSEvent? = { [weak self, weak container] event in
            // While the recorder captures a new shortcut, its own monitor owns the keys.
            guard let self, let container, !container.hotkeys.suspended else { return event }
            let kind: HotkeyPressState.Event = switch event.type {
            case .keyDown: .keyDown
            case .keyUp: .keyUp
            default: .flagsChanged
            }
            let flags = UInt64(event.modifierFlags.rawValue)
            self.rehearsal.handle(kind, keyCode: event.keyCode, flags: flags,
                                  isRepeat: kind == .keyDown && event.isARepeat)
            let ownKey = kind != .flagsChanged && !self.rehearsal.hotkey.isModifierOnly
                && event.keyCode == self.rehearsal.hotkey.keyCode
            return ownKey && self.consumesKey ? nil : event
        }
        monitors = [NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp], handler: handler)].compactMap { $0 }
        resign = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rehearsal.reset() }
        }
    }

    func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let resign { NotificationCenter.default.removeObserver(resign) }
        resign = nil
        rehearsal.reset()
    }
}

/// macOS can claim the fn (🌐) key for emoji, input sources or its own dictation.
enum FnKeyUsage {
    static func conflicts(with hotkey: Hotkey) -> Bool {
        let usesFn = hotkey.modifiers & Hotkey.maskSecondaryFn != 0 || (hotkey.isModifierOnly && hotkey.keyCode == 63)
        guard usesFn else { return false }
        // 0 is Do Nothing. A missing value means the system default, which acts on fn.
        let usage = UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int
        return usage != 0
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }
}

// MARK: Try It

/// Try It's editor as the pipeline's practice destination. Glyvox never pastes
/// into its own windows, so a practice dictation arrives here explicitly and only
/// that real delivery completes the step. Typed text never goes through it.
@MainActor
final class PracticeEditorChannel: PracticeDeliveryTarget {
    /// Appends a dictation to the editor's text; nil while Try It is not shown.
    var insert: ((String) -> Void)?
    var isFocused = false
    /// The OS boundary. Fixtures inject it: their offscreen app is never active.
    var isAppActive: () -> Bool = { NSApp.isActive }

    var acceptsDictation: Bool { insert != nil && isFocused && isAppActive() }

    func insertDictation(_ text: String) -> Bool {
        guard let insert else { return false }
        insert(text)
        return true
    }
}

struct OnboardingPracticeStep: View {
    @Environment(AppContainer.self) private var container
    let speech: OnboardingSpeechChoice
    let changeStep: (OnboardingProgress.Step) -> Void
    @State private var practiceText = ""
    @State private var monitor = HotkeyRehearsalMonitor()
    @State private var shortcutCheck = ShortcutDeliveryCheck()
    @FocusState private var focused: Bool

    private var progress: OnboardingProgress { container.settings.onboarding }
    private var busy: Bool { container.pipeline.isBusy }
    private var gesture: HotkeyGesture {
        container.settings.hotkeyBehavior.gesture(triggerDelayMilliseconds: container.settings.triggerDelayMilliseconds)
    }
    private var chosen: ASRConfig { container.onboardingSpeech }
    private var pendingDownload: ModelDownloadState? {
        guard chosen.kind.isLocal, !LocalModels.isInstalled(chosen) else { return nil }
        return ModelDownloadState(container.downloads.jobs[chosen.engineID], saved: nil)
    }
    /// In the language the chosen speech setup recognizes (`PracticeSentence`),
    /// which is the interface language unless the user dictates another one.
    private var sentence: String {
        PracticeSentence.sentence(for: chosen, interfaceLanguage: Bundle.main.preferredLocalizations.first ?? "en",
                                  localized: String(localized: "We have a meeting tomorrow at three. I’ll send everyone the notes today."))
    }

    var body: some View {
        VStack(spacing: 18) {
            Text(progress.practiceDeliveries == 0 ? "“\(sentence)”"
                 : "Try a message you might send today. Speak naturally, with pauses if you like.")
                .multilineTextAlignment(.center)
                .appFont(size: progress.practiceDeliveries == 0 ? 19 : TextStyle.emphasis.size, weight: .medium)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("onboarding.script")
            instruction
                .appFont(.body)
                .padding(.top, 4)
                .accessibilityIdentifier("onboarding.practice-instruction")
        }
        // The line changes by itself, so VoiceOver says when it is time to speak, but never into
        // a recording that waited for the model.
        .onChange(of: container.practiceHint) { _, hint in
            guard hint == .speak, !busy else { return }
            AccessibilityNotification.Announcement(KeyCapsSentence(ShortcutCopy.practiceInstruction(gesture)).spelled(spokenKeys)).post()
        }

        practiceBox

        VStack(spacing: 10) {
            if shortcutCheck.needsReopen, !progress.deliveredDuringPractice {
                NoticeRow("If it still doesn’t respond, reopen Glyvox. Setup continues where you left off.") {
                    Button("Reopen Glyvox") { AppRelaunch.request() }
                        .accessibilityIdentifier("onboarding.reopen")
                }
            }
            status
            if !progress.deliveredDuringPractice, container.practiceHint == .speak {
                Text("Your dictation is saved in History.").supportingText()
            }
        }
        // A retry would deliver to its original destination, possibly a script.
        DictationRecovery(allowsRetry: false)
        if let issue = container.pipeline.lastIssue {
            Text(issue).supportingText().textSelection(.enabled)
        }
    }

    private var spokenKeys: String { OnboardingKeyNames.spoken(container.settings.hotkey) }

    @ViewBuilder private var instruction: some View {
        if let text = container.practiceHint.text {
            Text(text).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        } else {
            KeyCapsSentenceView(ShortcutCopy.practiceInstruction(gesture), spokenKeys: spokenKeys, alignment: .center, spacing: 10) {
                OnboardingKeyCaps(hotkey: container.settings.hotkey, lit: monitor.rehearsal.litCaps, size: 28)
            }
        }
    }

    private var practiceBox: some View {
        TextEditor(text: $practiceText)
            .appFont(.statistic)
            .scrollContentBackground(.hidden)
            .padding(Theme.cardPadding)
            .frame(height: 128)
            .background { NeumorphicSurface(shape: SoftControl.shape, inset: true, depth: 2) }
            .overlay {
                SoftControl.shape
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    .opacity(focused ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                if practiceText.isEmpty {
                    Text(focused ? String(localized: "Your words will appear here.") : String(localized: "Click here first."))
                        .appFont(.heading, weight: .regular).foregroundStyle(.secondary)
                        .padding(22).allowsHitTesting(false)
                }
            }
            .focused($focused)
            .accessibilityLabel("Practice dictation")
            .accessibilityIdentifier("onboarding.practice")
            .onAppear {
                if RenderMode.isActive, progress.deliveredDuringPractice { practiceText = sentence }
                focused = true
                shortcutCheck.start(delivered: container.hotkeys.deliveredPresses)
                monitor.start(container, consumesKey: false)
                let text = $practiceText
                container.practiceEditor.insert = { dictation in
                    let separator = text.wrappedValue.isEmpty || text.wrappedValue.last?.isWhitespace == true ? "" : " "
                    text.wrappedValue += separator + dictation
                }
            }
            .onDisappear {
                monitor.stop()
                container.practiceEditor.insert = nil
                container.practiceEditor.isFocused = false
            }
            .onChange(of: focused, initial: true) { _, value in container.practiceEditor.isFocused = value }
            .onChange(of: container.settings.hotkey) { _, _ in monitor.start(container, consumesKey: false) }
            // A newer press cancels the check before it, so quick presses count as one.
            .task(id: monitor.rehearsal.completedPresses) {
                let hotkeys = container.hotkeys
                // Carbon takes the key before this window sees it, and a delay ignores short presses.
                guard monitor.rehearsal.completedPresses > 0, hotkeys.backend == .eventTap,
                      hotkeys.triggerDelayMilliseconds == 0 else { return }
                // The monitor's own thread reports to the main one a moment later.
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                shortcutCheck.pressed(delivered: hotkeys.deliveredPresses)
            }
    }

    @ViewBuilder private var status: some View {
        let download = pendingDownload
        if let issue = container.onboardingLanguageIssue {
            NoticeRow(issue) {
                Button("Change Language") { changeStep(.speech) }
                    .disabled(busy)
                    .accessibilityIdentifier("onboarding.change-language")
            }
        } else if case .failed(let message, let canRetry) = download {
            NoticeRow(message) {
                if canRetry {
                    Button("Retry") { retryDownload() }.disabled(busy)
                } else {
                    Button("Choose Another Model") { changeStep(.speech) }.disabled(busy)
                }
            }
            if let alternative = ModelDownloadAlternative.offer(insteadOf: chosen, in: container.downloads) {
                ModelDownloadAlternativeRow(alternative: alternative) { _ in speech.use(alternative, in: container) }
                    .disabled(busy)
            }
        } else if let download {
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading \(speech.entry.title)").supportingText()
                ModelDownloadStatus(state: download)
            }
            .accessibilityIdentifier("onboarding.practice-download")
        } else if chosen.kind.isLocal && !LocalModels.isInstalled(chosen) {
            NoticeRow("The speech model isn’t downloaded yet.") {
                Button("Download") { retryDownload() }.disabled(busy)
            }
        } else if container.speechConfig.kind.isLocal {
            modelReadiness
        }
    }

    private func retryDownload() { container.downloadInSetup(chosen) }

    @ViewBuilder private var modelReadiness: some View {
        let state = container.engineStatus.state(for: container.speechConfig.engineID)
        HStack {
            switch state {
            case .ready:
                Label("Model is ready", systemImage: "checkmark.circle").supportingText()
                    .frame(maxWidth: .infinity)
            case .loading:
                ProgressView().controlSize(.small)
                Text("Loading the speech model…").supportingText()
            case .failed(let message): Text(message).supportingText().textSelection(.enabled)
            case .notLoaded: Text("Load the speech model to start speaking.").supportingText()
            }
            if state != .ready && state != .loading {
                Spacer()
                Button(state == .notLoaded ? "Load Model" : "Retry Loading") { container.models.loadSpeechModel() }
                    .buttonStyle(SoftButtonStyle()).disabled(busy)
            }
        }
        .accessibilityIdentifier("onboarding.model-readiness")
    }
}

// MARK: Ready

extension ShortcutCopy {
    /// The last step's reminder, under the key caps.
    static func readyInstruction(_ gesture: HotkeyGesture) -> String {
        switch gesture {
        case .hold: String(localized: "Click where you want to type, hold your shortcut and speak.")
        case .press: String(localized: "Click where you want to type, press your shortcut and speak.")
        case .holdThenPress:
            String(localized: "Click where you want to type, hold your shortcut to start, then speak.",
                   comment: "Toggle with a trigger delay: hold to start, press to stop")
        }
    }
}

struct OnboardingDoneStep: View {
    @Environment(AppContainer.self) private var container
    @Binding var opensAtLogin: Bool?
    let finish: () -> Bool

    var body: some View {
        let settings = container.settings
        VStack(spacing: 16) {
            OnboardingKeyCaps(hotkey: settings.hotkey, size: 56)
            VStack(spacing: 8) {
                Text(ShortcutCopy.readyInstruction(settings.hotkeyBehavior.gesture(triggerDelayMilliseconds: settings.triggerDelayMilliseconds)))
                    .appFont(.body).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding.ready-instruction")
                Text("After you close this window, Glyvox stays in the menu bar.")
                    .supportingText().multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Close together, so both choices fit above the button at the default text size.
        VStack(spacing: 16) {
            OnboardingRefinementChoice(finish: finish)
            SettingsCard {
                LoginItemRow(item: container.loginItem, choice: Binding(get: { opensAtLogin ?? false }, set: { opensAtLogin = $0 }))
            }
        }
        .onAppear {
            container.loginItem.refresh()
            guard opensAtLogin == nil else { return }
            opensAtLogin = container.loginItem.suggestion(firstSetup: settings.onboarding.isFirstSetup)
        }
        // Someone who changes it in System Settings comes back to that answer.
        .onChange(of: container.loginItem.state) { opensAtLogin = container.loginItem.isOn }
    }
}

/// Apple Intelligence availability for setup, from the same system check refinement
/// uses. Renders and fixtures inject it with `GLYVOX_RENDER_APPLE_INTELLIGENCE`.
enum AppleIntelligenceSetup {
    static var availability: AppleIntelligenceRefiner.Availability {
        RenderMode.value("APPLE_INTELLIGENCE").flatMap(AppleIntelligenceRefiner.Availability.init(rawValue:))
            ?? AppleIntelligenceRefiner.availability
    }

    /// Apple Intelligence & Siri in System Settings, or System Settings itself when
    /// that pane is unavailable. Opening a pane requests no permission.
    static func openSystemSettings() {
        guard !RenderMode.isActive else { return }
        let pane = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!
        if !NSWorkspace.shared.open(pane), let settings = URL(string: "x-apple.systempreferences:") {
            NSWorkspace.shared.open(settings)
        }
    }

    /// Renders inject the unsupported language's code with
    /// `GLYVOX_RENDER_APPLE_INTELLIGENCE_UNSUPPORTED`; otherwise they report none.
    static func unsupportedLanguageName(for config: ASRConfig) -> String? {
        if RenderMode.isActive {
            return RenderMode.value("APPLE_INTELLIGENCE_UNSUPPORTED").map(SpeechLanguagePolicy.languageName)
        }
        return AppleIntelligenceRefiner.unsupportedLanguageName(for: config)
    }

    static func explanation(_ availability: AppleIntelligenceRefiner.Availability) -> String {
        switch availability {
        case .available: String(localized: "Apple Intelligence is ready on this Mac.")
        case .requiresNewerSystem: String(localized: "Apple Intelligence needs macOS 26 or later. You can set up another way to tidy your words in Models.")
        case .deviceNotEligible: String(localized: "This Mac can’t run Apple Intelligence. You can set up another way to tidy your words in Models.")
        case .notEnabled: String(localized: "Turn on Apple Intelligence in System Settings, then come back here. Or set it up later in Models.")
        case .modelNotReady: String(localized: "Apple Intelligence is still getting ready on this Mac. Try again soon, or set it up later in Models.")
        case .unavailable: String(localized: "Apple Intelligence isn’t available right now. You can set up a way to tidy your words later in Models.")
        }
    }
}
