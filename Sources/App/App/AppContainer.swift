import AppKit
import Observation
import GlyvoxCore
import SwiftUI
import os

/// Owns every long-lived object. One instance for the process; `start()` is
/// called from `applicationDidFinishLaunching` so event taps, Carbon hotkeys
/// and panels are created only once the app is fully up.
@MainActor
@Observable
final class AppContainer {
    #if DEBUG
    /// Replaces dictation's OS boundary for fixtures: capture, speech engine,
    /// recording preflight and microphone access. Nil uses the real boundary.
    struct DictationBoundary {
        var recorder: any AudioRecording
        var transcriberBuilder: @Sendable (ASRConfig) -> any Transcriber
        var recordingPreflight: @MainActor @Sendable (ASRConfig, LLMConfig, Bool, MicrophonePreference, Bool) async throws -> Void
        var requestMicrophoneAccess: @Sendable () async -> Bool
    }
    #else
    /// Fixtures compile only into Debug builds. In Release this type has no
    /// values, so the boundary is always nil and the real OS boundary is used.
    enum DictationBoundary {}
    #endif

    static let shared: AppContainer = {
        #if DEBUG
        // UI automation may relaunch a crashed copied bundle without its arguments.
        // Such a launch must stop before opening the user's real preferences/data.
        if Bundle.main.bundleIdentifier?.hasSuffix(".e2e") == true, !LocalE2E.isActive {
            print("E2E bundle requires --e2e-local; refusing normal startup")
            exit(64)
        }
        if LocalE2E.isActive { return LocalE2E.makeContainer() }
        #endif
        return AppContainer()
    }()
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "app")

    let dataDirectory: URL
    let cleanup: DataCleanupCoordinator
    let dataLease: DataDirectoryLease?
    let isolatedData: Bool
    var dataAccessIssue: String? { dataLease?.holdsLease != true ? String(localized: "Another app copy may be changing local data, or the data folder is unavailable. Quit other copies, check folder access, then reopen Glyvox.") : nil }
    let settings: AppSettings
    let interfaceLanguage: InterfaceLanguageStore
    let dictionary: DictionaryStore
    let profiles: ProfileStore
    var effectiveProfile: RefinementProfile { settings.effectiveProfile(profiles.activeProfile) }
    var speechConfig: ASRConfig { settings.speechConfig(for: profiles.activeProfile) }
    /// The app the next dictation would go to, for automatic profile labels.
    let frontmostApp = FrontmostApplication()
    /// The profile a dictation into the frontmost app would use (AD-080). Labels
    /// only: the pipeline resolves the captured destination at recording start.
    var upcomingProfile: ProfileSelection {
        settings.isOnboardingPractice ? ProfileSelection(profile: profiles.activeProfile, rule: nil)
            : profiles.selection(forApp: frontmostApp.current?.bundleID)
    }
    var history: HistoryStore? { pipeline.historyStore }
    let engineStatus: EngineStatus
    let factory: EngineFactory
    let models: ModelLifecycle
    let pipeline: DictationPipeline
    let media: MediaJobRunner?
    let meeting: MeetingController?
    let license: LicenseStore
    /// Opt-in anonymous usage data and crash reports (official builds only).
    let telemetry: Telemetry
    let permissions: SystemPermissions
    let hotkeys: HotkeyService
    let microphones = MicrophoneStore()
    let downloads = ModelDownloadStore()
    let credentialPresence = SetupCredentialPresence()
    /// File and system facts behind Home and sidebar readiness, refreshed off the main actor.
    let setupFacts = SetupFacts()
    @ObservationIgnored lazy var updates = AppUpdater { [weak self] in
        self?.pipeline.isBusy ?? false
    }
    let navigation = Navigation()
    /// Try It's editor, which receives practice dictations from the pipeline.
    let practiceEditor = PracticeEditorChannel()
    private let escapeHotkey = CarbonHotkey()
    private var started = false
    @ObservationIgnored private var startupCompleted = false
    @ObservationIgnored private var shutdownStarted = false
    @ObservationIgnored private var appearanceUpdatesStarted = false
    @ObservationIgnored private var appIconController: AppIconController?
    private var indicator: IndicatorPanelController?
    private var audioCleanupTask: Task<Void, Never>?

    init(settings suppliedSettings: AppSettings? = nil, dataDirectory: URL? = nil, license suppliedLicense: LicenseStore? = nil,
         mediaRemoteCleanup: MediaJobRunner.RemoteCleanup? = nil,
         recordingAccessCheck: (@MainActor @Sendable () async throws -> Void)? = nil,
         permissions suppliedPermissions: SystemPermissions? = nil,
         dictationBoundary: DictationBoundary? = nil) {
        permissions = suppliedPermissions ?? SystemPermissions()
        hotkeys = HotkeyService(permissions: permissions)
        let dir = dataDirectory ?? AppSettings.supportDirectory
        self.dataDirectory = dir
        isolatedData = suppliedSettings != nil || dataDirectory != nil || RenderMode.isActive || RenderMode.excludesCredentials
        let lease = try? DataDirectoryLease(directory: dir)
        dataLease = lease
        // A blocked copy cannot inspect or repair the owner's JSON, including
        // its cleanup journal. The blocking sheet permits only Quit.
        let readableDirectory = lease == nil
            ? FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Unavailable-\(UUID())") : dir
        cleanup = DataCleanupCoordinator(directory: readableDirectory)
        let settings = suppliedSettings ?? AppSettings()
        self.settings = settings
        interfaceLanguage = InterfaceLanguageStore(storage: isolatedData ? .memory() : .appDomain)
        let license = suppliedLicense ?? AppLicense.make(isolated: suppliedSettings != nil || RenderMode.isActive || RenderMode.excludesCredentials)
        self.license = license
        let telemetry = TelemetryService.make(settings: settings, isolated: isolatedData)
        #if DEBUG
        // `GLYVOX_RENDER_TELEMETRY=official-undecided|official-granted|community`
        // shows the consent UI in renders. Debug builds still never send.
        telemetry.previewShowsChoice = RenderMode.value("TELEMETRY")?.hasPrefix("official-") == true
        #endif
        self.telemetry = telemetry
        engineStatus = EngineStatus()
        #if DEBUG
        if LocalE2E.isActive {
            factory = EngineFactory(status: engineStatus, credentialReader: { _ in nil },
                                    transcriberBuilder: dictationBoundary?.transcriberBuilder)
        } else {
            factory = EngineFactory(status: engineStatus, transcriberBuilder: dictationBoundary?.transcriberBuilder)
        }
        #else
        factory = EngineFactory(status: engineStatus)
        #endif
        dictionary = DictionaryStore(directory: readableDirectory)
        profiles = ProfileStore(directory: readableDirectory)
        models = ModelLifecycle(settings: settings, factory: factory, engineStatus: engineStatus, profiles: profiles)

        let history: HistoryStore?
        do {
            guard dataLease != nil else { throw CleanupError.otherInstance }
            history = try HistoryStore(directory: dir)
        } catch {
            history = nil
            Self.log.error("history unavailable: \(error.localizedDescription, privacy: .public)")
        }

        #if DEBUG
        var recordingPreflight: (@MainActor @Sendable (ASRConfig, LLMConfig, Bool, MicrophonePreference, Bool) async throws -> Void)? = nil
        if LocalE2E.isActive {
            recordingPreflight = { asr, llm, refinementEnabled, microphone, insertionEnabled in
                try LocalE2E.checkRecording(asr: asr, llm: llm, refinementEnabled: refinementEnabled,
                                            microphone: microphone, insertionEnabled: insertionEnabled)
            }
        }
        if let boundary = dictationBoundary { recordingPreflight = boundary.recordingPreflight }
        let recorder: any AudioRecording = dictationBoundary?.recorder ?? AudioRecorder()
        let requestMicrophoneAccess: @Sendable () async -> Bool
        if let boundary = dictationBoundary { requestMicrophoneAccess = boundary.requestMicrophoneAccess }
        else { requestMicrophoneAccess = { await AudioRecorder.requestMicrophoneAccess() } }
        #else
        let recordingPreflight: (@MainActor @Sendable (ASRConfig, LLMConfig, Bool, MicrophonePreference, Bool) async throws -> Void)? = nil
        let recorder: any AudioRecording = AudioRecorder()
        let requestMicrophoneAccess: @Sendable () async -> Bool = { await AudioRecorder.requestMicrophoneAccess() }
        #endif
        pipeline = DictationPipeline(
            settings: settings,
            dictionary: dictionary,
            profiles: profiles,
            history: history,
            historyDirectory: dir,
            factory: factory,
            recorder: recorder,
            recordingPreflight: recordingPreflight,
            accessCheck: recordingAccessCheck ?? { try await license.requireAccess() },
            requestMicrophoneAccess: requestMicrophoneAccess
        )
        pipeline.practiceTarget = practiceEditor
        pipeline.telemetry = telemetry
        // AD-104 counters stay beside History in the data folder.
        pipeline.metrics = isolatedData && dataDirectory == nil ? nil : SpeedMetricsStore(directory: lease == nil ? nil : dir)
        settings.onboarding.telemetry = telemetry
        license.telemetry = telemetry
        downloads.telemetry = telemetry
        downloads.telemetryModelID = { TelemetryService.catalogueID(for: $0) }
        let mediaFactory = factory
        let mediaIsolated = isolatedData
        let mediaCredentialReader: @Sendable (String) async throws -> String? = { reference in
            if mediaIsolated { return nil }
            return try await mediaFactory.mediaCredential(for: reference)
        }
        if let history {
            media = MediaJobRunner(history: history, directory: dir, factory: factory,
                                  credentialReader: mediaCredentialReader,
                                  remoteCleanup: mediaRemoteCleanup,
                                  accessCheck: { try await license.requireAccess() })
        } else { media = nil }
        if let history {
            let pipeline = pipeline
            meeting = MeetingController(directory: dir, history: history,
                canStart: { !pipeline.isBusy && !pipeline.isSavingHistory && !pipeline.isFinishingDelivery },
                accessCheck: { try await license.requireAccess() })
        } else { meeting = nil }
        meeting?.livePreviewStarter = { [weak self] onText, onIssue in
            guard let self else { return nil }
            return await self.startMeetingLivePreview(onText: onText, onIssue: onIssue)
        }
        meeting?.onBusyChanged = { [weak pipeline, weak models, weak cleanup] busy in
            pipeline?.isCapturingMeeting = busy
            models?.setDictationBusy(pipeline?.isBusy == true || cleanup?.isRunning == true)
        }
        media?.onBusyChanged = { [weak pipeline, weak models, weak cleanup] busy in
            pipeline?.isProcessingMedia = busy
            models?.setDictationBusy(pipeline?.isBusy == true || cleanup?.isRunning == true)
        }
        media?.onChange = { NotificationCenter.default.post(name: .historyEntriesChanged, object: nil) }
        media?.telemetry = telemetry
        // A copy without the data lease names that cause, not a cleanup in progress.
        if cleanup.blocksWork || dataLease == nil { try? pipeline.beginDataMaintenance(reason: dataAccessIssue) }
        // Wired here rather than in `start()` so fixtures exercise the same
        // delivery feedback: the HUD finishes and Try It records real delivery.
        pipeline.onOutputDelivered = { [weak self] in
            // A send or a flag list keeps the recording window until it is shown (AD-104).
            if self?.pipeline.holdsRecordingWindow != true { self?.indicator?.deliveryCompleted() }
            self?.settings.onboarding.noteDelivery()
        }
    }

    /// Call once from the app delegate.
    func start() {
        guard !started, !shutdownStarted else { return }
        started = true
        telemetry.start()
        Task {
            await license.load()
            // Sent only after an earlier yes; otherwise this records nothing.
            telemetry.record(TelemetryService.launchEvent(license: license.access))
            await license.refresh()
        }
        Self.log.notice("start: accessibilityTrusted=\(AppContextReader.isAccessibilityTrusted, privacy: .public)")

        let panel = IndicatorPanelController(pipeline: pipeline,
            style: { [weak self] in self?.settings.hudStyle ?? .classic },
            disco: { [weak self] in self?.settings.hudDiscoEnabled ?? false },
            discoIntensity: { [weak self] in self?.settings.hudDiscoIntensity ?? AppSettings.defaultDiscoIntensity },
            timer: { [weak self] in self?.settings.hudTimer ?? HUDTimerOptions() },
            liveText: { [weak self] in self?.settings.liveText ?? LiveTextOptions() })
        indicator = panel
        pipeline.onRecordingBlocked = { [weak self] in
            guard let self else { return }
            self.permissions.refresh()
            // A launch read that is still running is not a missing license.
            let access = self.license.access
            if !access.allowsUse && access != .loading { self.license.isPresented = true }
            self.navigation.page = .home
            self.showMainWindow()
        }
        wirePipelineStateChanges()
        escapeHotkey.onPress = { [weak self] in
            guard let self else { return }
            if self.pipeline.isSendPending { self.pipeline.cancelPendingSend() } else { self.pipeline.cancel() }
        }

        permissions.accessibilityDidChange = { [weak self] in self?.hotkeys.refreshPermissionState() }
        permissions.startMonitoring()
        registerHotkeys()
        startAppearanceUpdates()
        observeWindows()
        pipeline.onLLMUsed = { [weak self] instance, config in self?.models.noteLLMUsed(instance, config: config) }
        pipeline.prepareRefinement = { [weak self] config in
            guard let self else { throw CancellationError() }
            return try await self.models.prepareLLMBackend(config: config)
        }
        if !cleanup.blocksWork && dataLease != nil { models.start() }
        audioCleanupTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pipeline.pruneSavedAudio()
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            }
        }
        if cleanup.blocksWork || dataLease == nil { navigation.page = .configuration; showMainWindow() }
        observeAudioRetention()
        observeLivePreview()
        setupFacts.startRefreshing(self)
        startupCompleted = true
    }

    /// Shared wiring also lets silent fixtures exercise cancellation during
    /// maintenance without starting panels, permission monitoring or capture.
    func wirePipelineStateChanges() {
        pipeline.onStateChange = { [weak self] state in
            guard let self else { return }
            // Failure and notice text can quote provider responses; keep it out of the public log.
            let (name, detail): (String, String) = switch state {
            case .failed(let message): ("failed", message)
            case .notice(let message, _): ("notice", message)
            default: (String(describing: state), "")
            }
            AppContainer.log.notice("pipeline state: \(name, privacy: .public) \(detail, privacy: .private)")
            self.indicator?.update(for: state)
            self.hotkeys.cancelPendingPress()
            self.models.setDictationBusy(self.pipeline.isBusy || self.cleanup.isRunning)
            self.updateEscapeHotkey()
        }
        // Esc also cancels a pending send during its short window (AD-104).
        observeChanges({ [weak self] in _ = self?.pipeline.isSendPending }) { [weak self] in
            self?.updateEscapeHotkey()
        }
        // A recording request is busy before its first state change: between the
        // press and capture the snapshot's speech model (an app rule's, say) loads,
        // and the chosen profile's preload must not replace it meanwhile.
        observeChanges({ [weak self] in _ = self?.pipeline.isBusy }) { [weak self] in
            guard let self else { return }
            self.models.setDictationBusy(self.pipeline.isBusy || self.cleanup.isRunning)
        }
    }

    /// Esc cancels only while recording or waiting to send, so it never steals Esc elsewhere.
    private func updateEscapeHotkey() {
        if pipeline.state == .recording || pipeline.isSendPending { escapeHotkey.register(.escape) } else { escapeHotkey.unregister() }
    }

    /// Background intents can arrive during launch. Wait for the delegate's normal
    /// startup instead of creating panels or event taps before the app is ready.
    func prepareForAutomation() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while !startupCompleted, !shutdownStarted {
            try Task.checkCancellation()
            guard clock.now < deadline else {
                throw RecordingPrerequisiteError(String(localized: "Glyvox startup timed out. Open Glyvox, then try this action again."))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard !shutdownStarted else {
            throw RecordingPrerequisiteError(String(localized: "Glyvox is quitting. Reopen it before running this action."))
        }
    }

    /// Called only after quitting has been approved, before asynchronous cleanup.
    func beginShutdown() {
        shutdownStarted = true
        audioCleanupTask?.cancel()
    }

    /// Meetings follow Settings > Live preview with the same source (AD-084).
    /// Display only: the saved meeting transcript comes from the normal job. The
    /// preview keeps the dictation's vocabulary hints so it can reuse the warm
    /// recognizer; the saved transcript may spell terms differently.
    private func startMeetingLivePreview(onText: @escaping @Sendable (String) -> Void,
                                         onIssue: @escaping @Sendable (String) -> Void) async -> (any SpeechPreviewSession)? {
        guard settings.livePreviewEnabled else { return nil }
        switch settings.livePreviewSource {
        case .appleSpeech:
            return SpeechPreview.start(locale: settings.livePreviewLocale, onText: onText, onIssue: onIssue)
        case .speechModel:
            let asr = pipeline.speechConfig
            if let locale = ModelSpeechPreview.appleSpeechLocale(for: asr) {
                return SpeechPreview.start(locale: locale, onText: onText, onIssue: onIssue)
            }
            let hints: TranscriptionHints
            do {
                hints = TranscriptionHints(language: try SpeechLanguagePolicy.resolve(asr).language,
                                           vocabulary: DictionaryPostProcessor.vocabulary(dictionary.entries),
                                           chineseScript: asr.effectiveChineseScript,
                                           biasOnDeviceSpeech: settings.vocabularyBiasesOnDeviceSpeech)
            } catch {
                onIssue(error.localizedDescription)
                return nil
            }
            return await ModelSpeechPreview.startForMeeting(asr: asr, hints: hints, factory: factory,
                                                            onText: onText, onIssue: onIssue)
        }
    }

    private func observeLivePreview() {
        observeChanges({ [weak self] in
            _ = self?.settings.livePreviewEnabled
            _ = self?.settings.hudStyle
            _ = self?.settings.hudDiscoEnabled
            _ = self?.settings.hudDiscoIntensity
            _ = self?.settings.hudTimer
            _ = self?.settings.liveText
        }) { [weak self] in
            guard let self else { return }
            if !self.settings.livePreviewEnabled || self.settings.hudStyle == .none {
                self.pipeline.disableLivePreview()
            }
            self.indicator?.update(for: self.pipeline.state, isStateChange: false)
        }
    }

    private func observeAudioRetention() {
        observeChanges({ [weak self] in _ = self?.settings.audioRetention }) { [weak self] in
            guard let self else { return }
            Task { await self.pipeline.pruneSavedAudio() }
        }
    }

    /// SwiftUI's window opener, captured by the menu-bar label so AppKit callbacks can use it.
    @ObservationIgnored var openWindowAction: OpenWindowAction?

    func showMainWindow(_ open: OpenWindowAction? = nil) {
        NSApp.setActivationPolicy(.regular)
        (open ?? openWindowAction)?(id: "main")
        NSApp.activate()
    }

    func showOnboarding() {
        guard !pipeline.isBusy else { return }
        settings.onboarding.present()
        showMainWindow()
    }

    func showLicense() {
        guard !pipeline.isMaintainingData else { return }
        license.isPresented = true
        showMainWindow()
    }

    /// A menu-bar (accessory) app has no menu bar of its own, so while a window is open
    /// the menu bar kept showing the previous app. Become a regular app (menu bar and Dock
    /// icon) while any normal window is open, and go back to menu-bar only when the last closes.
    private func observeWindows() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard Self.isAppWindow(window) else { return }
                if NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate()
                }
            }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let closing = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard Self.isAppWindow(closing) else { return }
                let othersOpen = NSApp.windows.contains { $0 !== closing && $0.isVisible && Self.isAppWindow($0) }
                if !othersOpen { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    /// Titled document-style windows; excludes the HUD panel and menu-bar extras.
    private static func isAppWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.styleMask.contains(.titled)
    }

    /// Interactive previews share theme handling without starting dictation services.
    func startAppearanceUpdates() {
        guard !appearanceUpdatesStarted else { return }
        appearanceUpdatesStarted = true
        applyAppearance()
        appIconController = AppIconController(settings: settings)
        observeAppearance()
    }

    private func applyAppearance() {
        switch settings.appearance {
        case .auto: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func observeAppearance() {
        observeChanges({ [weak self] in _ = self?.settings.appearance }) { [weak self] in self?.applyAppearance() }
    }

    func openAccessibilitySettings() {
        permissions.requestAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    var menuIcon: String {
        switch pipeline.state {
        case .idle: return "mic"
        case .recording: return "mic.fill"
        case .preparingModel, .transcribing, .refining: return "waveform"
        case .inserting: return "text.cursor"
        case .failed: return "mic.slash"
        case .notice: return "exclamationmark.circle"
        }
    }

    private func registerHotkeys() {
        var pressedBehavior: HotkeyBehavior?
        hotkeys.shouldDelayPress = { [weak self] in
            guard let self else { return true }
            return self.settings.hotkeyBehavior != .toggle || !self.pipeline.isBusy
        }
        hotkeys.onPress = { [weak self] in
            guard let self else { return }
            pressedBehavior = self.settings.hotkeyBehavior
            let request = RecordingRequest(triggerUsesShift: self.settings.hotkey.usesShift)
            switch self.settings.hotkeyBehavior {
            case .hold: self.pipeline.startRecording(request)
            case .toggle: self.pipeline.toggle(request)
            }
        }
        hotkeys.onRelease = { [weak self] in
            let behavior = pressedBehavior
            pressedBehavior = nil
            guard let self, behavior == .hold else { return }
            self.pipeline.stopAndProcess()
        }
        // Profile and Edit shortcuts follow the same Hold or Toggle behavior (AD-104).
        var extraBehavior: HotkeyBehavior?
        hotkeys.onExtraPress = { [weak self] action in
            guard let self else { return }
            extraBehavior = self.settings.hotkeyBehavior
            let request = self.recordingRequest(for: action)
            switch self.settings.hotkeyBehavior {
            case .hold: self.pipeline.startRecording(request)
            case .toggle: self.pipeline.toggle(request)
            }
        }
        hotkeys.onExtraRelease = { [weak self] _ in
            let behavior = extraBehavior
            extraBehavior = nil
            guard let self, behavior == .hold else { return }
            self.pipeline.stopAndProcess()
        }
        hotkeys.apply(settings.hotkey, triggerDelayMilliseconds: settings.triggerDelayMilliseconds)
        hotkeys.applyExtras(extraHotkeyBindings)
        observeHotkeyChanges()
    }

    /// Cancel pending holds when the shortcut, behavior or threshold changes.
    private func observeHotkeyChanges() {
        observeChanges({ [weak self] in
            _ = self?.settings.hotkey
            _ = self?.settings.hotkeyBehavior
            _ = self?.settings.triggerDelayMilliseconds
            _ = self?.settings.profileHotkeys
            _ = self?.settings.editHotkey
        }) { [weak self] in
            guard let self else { return }
            self.hotkeys.applyExtras(self.extraHotkeyBindings)
            self.hotkeys.apply(self.settings.hotkey, triggerDelayMilliseconds: self.settings.triggerDelayMilliseconds)
        }
    }

    /// Profile shortcuts with a key, then the Edit shortcut (AD-104).
    private var extraHotkeyBindings: [HotkeyBinding] {
        var bindings = settings.profileHotkeys.compactMap { entry in
            entry.hotkey.map { HotkeyBinding(action: .profile(entry.profileID), hotkey: $0) }
        }
        if let edit = settings.editHotkey { bindings.append(HotkeyBinding(action: .edit, hotkey: edit)) }
        return bindings
    }

    private func recordingRequest(for action: HotkeyAction) -> RecordingRequest {
        switch action {
        case .profile(let id):
            let hotkey = settings.profileHotkeys.first { $0.profileID == id }?.hotkey
            return RecordingRequest(profileID: id, triggerUsesShift: hotkey?.usesShift ?? false)
        case .edit:
            return RecordingRequest(intent: .editSelection, triggerUsesShift: settings.editHotkey?.usesShift ?? false)
        }
    }
}
