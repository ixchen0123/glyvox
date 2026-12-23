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
        // A second source can offer the model at another size than the list names.
        let total = speech.isDownloading ? speech.download?.progress?.totalBytes : nil
        let size = total.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .decimal) } ?? entry.downloadSize
        return String(localized: "\(size) download. \(detail)")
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
            SoftPicker("Provider", selection: $speech.cloudChoice, width: 180) {
                ForEach(EndpointPreset.asr) { Text($0.name).tag($0.kind) }
            }
        }
        RowDivider()
        SpeechKeyRows(preset: speech.preset, config: speech.config)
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
                AccessibilitySteps(access: Self.accessibility(container))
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
                    RowDivider()
                    SettingRow(title: "Cancel a recording") { KeyCap(text: "esc") }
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
    private var chosen: ASRConfig { progress.chosenSpeech ?? container.settings.asr }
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
            KeyCapsSentenceView(ShortcutCopy.practiceInstruction(gesture),
                                spokenKeys: OnboardingKeyNames.spoken(container.settings.hotkey), alignment: .center, spacing: 10) {
                OnboardingKeyCaps(hotkey: container.settings.hotkey, lit: monitor.rehearsal.litCaps, size: 28)
            }
            .appFont(.body)
            .padding(.top, 4)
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
            if !progress.deliveredDuringPractice {
                Text("Your dictation is saved in History.").supportingText()
            }
        }
        // A retry would deliver to its original destination, possibly a script.
        DictationRecovery(allowsRetry: false)
        if let issue = container.pipeline.lastIssue {
            Text(issue).supportingText().textSelection(.enabled)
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
        if let issue = languageIssue {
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

    private func retryDownload() {
        container.downloads.start(chosen) { [weak container] in container?.applyOnboardingSpeechIfReady() }
    }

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

    private var languageIssue: String? {
        do { _ = try SpeechLanguagePolicy.resolve(container.speechConfig); return nil }
        catch { return error.localizedDescription }
    }
}

// MARK: Ready

struct OnboardingDoneStep: View {
    @Environment(AppContainer.self) private var container
    let finish: () -> Void

    var body: some View {
        let settings = container.settings
        VStack(spacing: 22) {
            OnboardingKeyCaps(hotkey: settings.hotkey, size: 56)
            Text("Click where you want to type, then use your shortcut.")
                .appFont(.body).multilineTextAlignment(.center)
                .accessibilityIdentifier("onboarding.ready-instruction")
        }
        OnboardingRefinementChoice(finish: finish)
    }
}

/// Setup's refinement choice, offered after practice so the user has just seen the raw
/// transcript. On-device Apple Intelligence is one click; nothing here asks for a key,
/// a download or a prompt. Every other provider stays in Models.
struct OnboardingRefinementChoice: View {
    @Environment(AppContainer.self) private var container
    let finish: () -> Void
    @State private var availability = AppleIntelligenceSetup.availability

    private var llm: LLMConfig { container.settings.llm }
    private var available: Bool { availability == .available }
    /// The speech language Apple Intelligence cannot write, by name. Setup then
    /// explains it and points to Models instead of offering the one-click choice.
    private var unsupportedLanguage: String? { AppleIntelligenceSetup.unsupportedLanguageName(for: container.speechConfig) }
    private var offersAppleIntelligence: Bool { available && unsupportedLanguage == nil }
    /// The saved active profile, not practice's temporary override. A profile that
    /// skips refinement, such as Verbatim, keeps the transcript whatever provider is set.
    private var profile: RefinementProfile { container.profiles.activeProfile }
    private var keepsExactWords: Bool { !profile.usesLLM }

    var body: some View {
        SettingsCard {
            HStack(spacing: Theme.controlSpacing) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background { NeumorphicSurface(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), inset: true, depth: 1.5) }
                VStack(alignment: .leading, spacing: 2) {
                    title.appFont(.body, weight: .medium)
                    detail.supportingText().fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.refinement")
                Spacer(minLength: Theme.controlSpacing)
                action
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Someone who turns Apple Intelligence on in System Settings comes back to the choice.
            availability = AppleIntelligenceSetup.availability
        }
    }

    private var title: Text {
        if keepsExactWords {
            return profile.name.isEmpty ? Text("This profile keeps your exact words") : Text("\(profile.displayName) keeps your exact words")
        }
        return switch llm.kind {
        case .none: offersAppleIntelligence ? Text("Tidy your words with Apple Intelligence") : Text("Let AI tidy your words")
        case .appleIntelligence: Text("Apple Intelligence tidies your words")
        default: Text("Your words are tidied by \(llm.displayName)")
        }
    }

    private var detail: Text {
        if keepsExactWords {
            return switch llm.kind {
            case .none where offersAppleIntelligence:
                Text("This profile skips tidying. Apple Intelligence can tidy profiles that use refinement, on this Mac with no API key.")
            case .none:
                Text("This profile skips tidying. To tidy words, set up refinement in Models and use a profile that refines.")
            case .appleIntelligence:
                Text("This profile skips tidying. Apple Intelligence tidies profiles that use refinement.")
            default:
                Text("This profile skips tidying. \(llm.displayName) tidies profiles that use refinement.")
            }
        }
        return switch llm.kind {
        case .none:
            if offersAppleIntelligence {
                Text("Removes filler words and fixes punctuation. It runs on this Mac, with no API key or download.")
            } else if available, let unsupportedLanguage {
                Text("Apple Intelligence can’t write \(unsupportedLanguage) yet. You can set up another way to tidy your words in Models.")
            } else {
                AppleIntelligenceSetup.explanation(availability)
            }
        case .appleIntelligence:
            if !available {
                AppleIntelligenceSetup.explanation(availability)
            } else if let unsupportedLanguage {
                Text("Apple Intelligence can’t write \(unsupportedLanguage) yet, so your words may stay as you said them. You can change this in Models.")
            } else {
                Text("On this Mac. You can change or turn this off in Models.")
            }
        default: Text("You can change this in Models.")
        }
    }

    @ViewBuilder private var action: some View {
        switch llm.kind {
        case .none where !keepsExactWords && availability == .notEnabled,
             .appleIntelligence where !keepsExactWords && availability == .notEnabled:
            // Setup stays open; returning to Glyvox checks availability again.
            Button("Open System Settings") { AppleIntelligenceSetup.openSystemSettings() }
                .buttonStyle(SoftButtonStyle())
                .accessibilityIdentifier("onboarding.open-apple-intelligence-settings")
        case .none where offersAppleIntelligence:
            Button("Use Apple Intelligence") { container.settings.chooseRefinement(.appleIntelligence) }
                .buttonStyle(SoftButtonStyle())
                .accessibilityIdentifier("onboarding.use-apple-intelligence")
        case .appleIntelligence:
            Button("Turn Off") { container.settings.chooseRefinement(.none) }
                .buttonStyle(SoftButtonStyle())
                .accessibilityIdentifier("onboarding.refinement-off")
        default:
            Button("Open Models") {
                finish()
                container.navigation.page = .models
            }
            .buttonStyle(SoftButtonStyle())
            .accessibilityIdentifier("onboarding.refinement-models")
        }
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

    static func explanation(_ availability: AppleIntelligenceRefiner.Availability) -> Text {
        switch availability {
        case .available: Text("Apple Intelligence is ready on this Mac.")
        case .requiresNewerSystem: Text("Apple Intelligence needs macOS 26 or later. You can set up another way to tidy your words in Models.")
        case .deviceNotEligible: Text("This Mac can’t run Apple Intelligence. You can set up another way to tidy your words in Models.")
        case .notEnabled: Text("Turn on Apple Intelligence in System Settings, then come back here. Or set it up later in Models.")
        case .modelNotReady: Text("Apple Intelligence is still getting ready on this Mac. Try again soon, or set it up later in Models.")
        case .unavailable: Text("Apple Intelligence isn’t available right now. You can set up a way to tidy your words later in Models.")
        }
    }
}
