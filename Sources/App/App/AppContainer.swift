import AppKit
import Observation
import GlyvoxControl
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
        /// Replaces the engine factory and the downloads, for tests that move their own clock.
        var makeFactory: (@MainActor (EngineStatus) -> EngineFactory)?
        var downloads: ModelDownloadStore?
        var modelDownloader: ModelDownloader?
        /// Fixtures never register a shortcut, listen to the keyboard or paste.
        var hotkeys = HotkeySystem.inert
        var inserter: TextInserter?
        /// Fixtures have no sound to mute (AD-457).
        var outputs = OutputSystem.inert
        /// Replaces what macOS says about the network, for the queue.
        var offline: (@Sendable () -> AsyncStream<Bool>)?
    }
    #else
    /// Fixtures compile only into Debug builds. In Release this type has no
    /// values, so the boundary is always nil and the real OS boundary is used.
    enum DictationBoundary {}
    #endif

    static let shared: AppContainer = {
        #if DEBUG
        // Nothing before this opens the person's preferences or data (AD-401).
        return DebugLaunch.open(refuse: { reason in
            DebugLaunch.say(reason)
            exit(64)
        }, make: {
            if LocalE2E.isActive { return LocalE2E.makeContainer() }
            return DebugLaunch.isPreviewHost() ? PreviewData.container : AppContainer()
        })
        #else
        return AppContainer()
        #endif
    }()
    nonisolated static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "app")

    let dataDirectory: URL
    let cleanup: DataCleanupCoordinator
    let dataLease: DataDirectoryLease?
    let isolatedData: Bool
    let experiments: ExperimentalFeatures
    var dataAccessIssue: String? { dataLease?.holdsLease != true ? String(localized: "Another app copy may be changing local data, or the data folder is unavailable. Quit other copies, check folder access, then reopen Glyvox.") : nil }
    let settings: AppSettings
    let interfaceLanguage: InterfaceLanguageStore
    let loginItem: LoginItem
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
    /// Mutes the Mac's other sounds while a dictation records, if Settings says so (AD-457).
    let outputs: OutputMuter
    let engineStatus: EngineStatus
    let factory: EngineFactory
    /// Dictation copies still to delete at cloud speech providers (AD-324).
    let cloudCopies: CloudCopies
    let resetActions: ResetActions
    let cleanupRequest = DataCleanupRequest()
    let models: ModelLifecycle
    let pipeline: DictationPipeline
    /// Recording, importing and the queue. All three are there as soon as History is open, at launch
    /// or later (`setUpTranscription`); without it, none is.
    private(set) var media: MediaJobRunner?
    private(set) var mediaQueue: TranscriptionQueue?
    private(set) var meeting: MeetingController?
    private let mediaRemoteCleanup: MediaJobRunner.RemoteCleanup?
    private let queueOffline: (@Sendable () -> AsyncStream<Bool>)?
    let permissions: SystemPermissions
    @ObservationIgnored private(set) lazy var permissionGuide = PermissionGuide(
        presenter: PermissionGuidePanel(settings: settings),
        check: { [weak self] permission in
            guard let self else { return false }
            self.permissions.refresh()
            return switch permission {
            case .accessibility: self.permissions.accessibilityGranted
            case .microphone: self.permissions.microphone == .authorized
            }
        },
        isPartial: { [weak self] in self?.permissions.accessibility == .someApps },
        onGranted: { [weak self] _ in
            // Back to the page that asked, when one is still open. macOS may refuse to
            // activate an app from the background, so its window also comes forward itself.
            guard let window = NSApp.windows.first(where: { $0.isVisible && Self.isAppWindow($0) }) else { return }
            self?.showMainWindow()
            window.orderFrontRegardless()
        })
    let hotkeys: HotkeyService
    let microphones = MicrophoneStore()
    let downloads: ModelDownloadStore
    /// Everything `downloads` does not track, such as the speaker model. A cleanup waits for it.
    let modelDownloader: ModelDownloader
    /// Models that arrived after the speech language had changed to one they do not support, by
    /// engine ID, until their files go or are downloaded again. Models says why it did not switch to them (AD-280).
    var languageBlockedModels: Set<String> = []
    let credentialPresence = SetupCredentialPresence()
    /// File and system facts behind Home and sidebar readiness, refreshed off the main actor.
    let setupFacts = SetupFacts()
    /// What stops dictation, for the menu-bar icon and its menu (AD-276).
    let attention = DictationAttentionMonitor()
    /// Guided setup's window is on screen; closing it leaves setup unfinished.
    var setupWindowIsOpen = false
    @ObservationIgnored lazy var updates: AppUpdater = {
        var surroundings = AppUpdater.Surroundings()
        surroundings.work = { [weak self] in self?.workDelayingUpdates }
        return AppUpdater(surroundings: surroundings) { [weak self] in self?.pipeline.isBusy ?? false }
    }()
    /// The skill this copy would install, for `glyvox doctor`. Isolated data leaves the person's agents alone.
    @ObservationIgnored lazy var bundledSkill: @Sendable () -> SkillInstaller? = { [isolatedData] in
        isolatedData ? nil : SkillInstaller.bundled()
    }
    let navigation = Navigation()
    let audioExports = AudioExports()
    /// Try It's editor, which receives practice dictations from the pipeline.
    let practiceEditor = PracticeEditorChannel()
    private let escapeKey: EscapeKey
    private var started = false
    @ObservationIgnored private var upkeepStarted = false
    @ObservationIgnored private var copiesStart: Task<Void, Never>?
    /// Once per launch, when History is open; nil again when a cleanup came first (AD-353).
    @ObservationIgnored private(set) var finishedTranscriptsTask: Task<Void, Never>?
    @ObservationIgnored private var watchesHistory = false
    @ObservationIgnored private var startupCompleted = false
    @ObservationIgnored private var shutdownStarted = false
    @ObservationIgnored private var appearanceUpdatesStarted = false
    @ObservationIgnored private var appIconController: AppIconController?
    private var indicator: IndicatorPanelController?
    @ObservationIgnored private var screenPresence: ScreenPresence?
    /// The level meters whose microphones are open. They close at once when the person leaves (AD-339).
    @ObservationIgnored weak var openLevelPreviews: MicrophoneLevelPreviews?
    /// Changes when someone is back, so that visible meters open again.
    private(set) var timesReturned = 0
    private var audioCleanupTask: Task<Void, Never>?
    /// AD-293: counts older dictations once for the time saved; Home waits for it.
    private(set) var typedCharactersTask: Task<Void, Never>?

    init(settings suppliedSettings: AppSettings? = nil, dataDirectory: URL? = nil,
         mediaRemoteCleanup: MediaJobRunner.RemoteCleanup? = nil,
         permissions suppliedPermissions: SystemPermissions? = nil,
         loginService: LoginItem.Service? = nil,
         resetActions suppliedActions: ResetActions? = nil,
         dictationBoundary: DictationBoundary? = nil) {
        permissions = suppliedPermissions ?? SystemPermissions()
        self.mediaRemoteCleanup = mediaRemoteCleanup
        #if DEBUG
        let hotkeySystem = dictationBoundary?.hotkeys ?? .live
        hotkeys = HotkeyService(permissions: permissions, createsEventTaps: !RenderMode.isActive, system: hotkeySystem)
        let inserter = dictationBoundary?.inserter
        queueOffline = dictationBoundary?.offline
        #else
        let hotkeySystem = HotkeySystem.live
        hotkeys = HotkeyService(permissions: permissions)
        let inserter: TextInserter? = nil
        queueOffline = nil
        #endif
        escapeKey = EscapeKey(system: hotkeySystem)
        let dir = dataDirectory ?? AppSettings.supportDirectory
        self.dataDirectory = dir
        isolatedData = suppliedSettings != nil || dataDirectory != nil || RenderMode.isActive || RenderMode.excludesCredentials
        resetActions = isolatedData ? suppliedActions ?? .none : .system
        let lease = try? DataDirectoryLease(directory: dir)
        dataLease = lease
        // A blocked copy cannot inspect or repair the owner's JSON, including
        // its cleanup journal. The blocking sheet permits only Quit.
        let readableDirectory = lease == nil
            ? FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Unavailable-\(UUID())") : dir
        cleanup = DataCleanupCoordinator(directory: readableDirectory)
        let settings = suppliedSettings ?? AppSettings()
        self.settings = settings
        experiments = ExperimentalFeatures(defaults: isolatedData ? nil : .standard)
        interfaceLanguage = InterfaceLanguageStore(storage: isolatedData ? .memory() : .appDomain)
        loginItem = isolatedData
            ? LoginItem(service: loginService ?? .memory(), canRegister: true)
            : LoginItem(service: .system, canRegister: LoginItem.canRegister(Bundle.main.bundleURL))
        engineStatus = EngineStatus()
        let copiesFile = lease == nil ? nil : dir.appendingPathComponent("cloud-copies.json")
        cloudCopies = isolatedData ? CloudCopies(file: copiesFile, credentialReader: { _ in nil }) : CloudCopies(file: copiesFile)
        #if DEBUG
        downloads = dictationBoundary?.downloads ?? ModelDownloadStore()
        modelDownloader = dictationBoundary?.modelDownloader ?? .shared
        if let makeFactory = dictationBoundary?.makeFactory {
            factory = makeFactory(engineStatus)
        } else if LocalE2E.isActive {
            factory = EngineFactory(status: engineStatus, credentialReader: { _ in nil }, cloudCopies: cloudCopies,
                                    transcriberBuilder: dictationBoundary?.transcriberBuilder)
        } else {
            factory = EngineFactory(status: engineStatus, cloudCopies: cloudCopies, transcriberBuilder: dictationBoundary?.transcriberBuilder)
        }
        #else
        downloads = ModelDownloadStore()
        modelDownloader = .shared
        factory = EngineFactory(status: engineStatus, cloudCopies: cloudCopies)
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
            Self.log.error("history unavailable: \(LogText.code(error), privacy: .public)")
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
        let microphone: any AudioRecording = dictationBoundary?.recorder ?? AudioRecorder()
        let fixtureOutputs = dictationBoundary?.outputs ?? .inert
        let requestMicrophoneAccess: @Sendable () async -> Bool
        if let boundary = dictationBoundary { requestMicrophoneAccess = boundary.requestMicrophoneAccess }
        else { requestMicrophoneAccess = { await AudioRecorder.requestMicrophoneAccess() } }
        #else
        let recordingPreflight: (@MainActor @Sendable (ASRConfig, LLMConfig, Bool, MicrophonePreference, Bool) async throws -> Void)? = nil
        let microphone: any AudioRecording = AudioRecorder()
        let fixtureOutputs = OutputSystem.inert
        let requestMicrophoneAccess: @Sendable () async -> Bool = { await AudioRecorder.requestMicrophoneAccess() }
        #endif
        // Isolated data never touches this Mac's sound, and a copy without the data lease has nowhere
        // to write down what it muted.
        outputs = OutputMuter(system: isolatedData ? fixtureOutputs : .live,
                              marks: lease == nil ? .none : .file(dir.appendingPathComponent("muted-outputs.json")))
        let recorder = MutingRecorder(microphone, outputs: outputs, isOn: { MainActor.assumeIsolated { settings.mutesOtherSounds } })
        pipeline = DictationPipeline(
            settings: settings,
            dictionary: dictionary,
            profiles: profiles,
            history: history,
            historyDirectory: dir,
            factory: factory,
            recorder: recorder,
            inserter: inserter,
            recordingPreflight: recordingPreflight,
            requestMicrophoneAccess: requestMicrophoneAccess
        )
        pipeline.practiceTarget = practiceEditor
        // AD-104 counters stay beside History in the data folder.
        pipeline.metrics = isolatedData && dataDirectory == nil ? nil : SpeedMetricsStore(directory: lease == nil ? nil : dir)
        downloads.onInstalled = { [weak self] in
            self?.engineStatus.noteInstalled($0.engineID)
            // Setup may wait for a download that began in Models or by a command, with its window closed.
            self?.applyOnboardingSpeechIfReady()
        }
        pipeline.describeTranscribeWork = { [weak self] in self?.transcribeWork }
        audioExports.isRemovingData = { [cleanup] in cleanup.isRunning }
        navigation.drafts.knownSpeechServers = { [profiles, settings] in SpeechServerKey.known(profiles: profiles, settings: settings) }
        if let history { setUpTranscription(with: history) }
        pipeline.onHistoryOpened = { [weak self] in self?.setUpTranscription(with: $0) }
        // A copy without the data lease names that cause, not a cleanup in progress.
        if cleanup.blocksWork || dataLease == nil { try? pipeline.beginDataMaintenance(reason: dataAccessIssue) }
        // Wired here rather than in `start()` so fixtures exercise the same
        // delivery feedback: the HUD finishes and Try It records real delivery.
        pipeline.onOutputDelivered = { [weak self] in
            // A send or a flag list keeps the recording window until it is shown (AD-104).
            // So does a press during processing, until it is explained (AD-378).
            if self?.pipeline.keepsRecordingWindow != true { self?.indicator?.deliveryCompleted() }
            self?.settings.onboarding.noteDelivery()
        }
    }

    /// The sheet that sets up a transcription downloads its models. Nothing is transcribed, but
    /// dictation and other downloads wait for it all the same (AD-358).
    var isInstallingMediaModels = false {
        didSet { pipeline.isProcessingMedia = isInstallingMediaModels }
    }

    private var transcribeWork: TranscribeWork? {
        if let meeting, meeting.isBusy { return meeting.state == .finishing ? .savingRecording : .recording }
        if isInstallingMediaModels { return .modelDownload }
        guard let media, media.isBusy else { return nil }
        return media.isSummarizing ? .summary : .transcription
    }

    /// What checking for an update or installing one waits for, as a sentence; nil while Glyvox is idle.
    var workDelayingUpdates: String? {
        switch pipeline.transcribeWork {
        case .recording: String(localized: "Glyvox is recording audio.")
        case .savingRecording: String(localized: "Glyvox is saving a recording.")
        case .transcription: String(localized: "Glyvox is transcribing.")
        case .summary: String(localized: "Glyvox is writing a summary.")
        case .modelDownload: String(localized: "Glyvox is downloading a model.")
        case nil where pipeline.isMaintainingData: String(localized: "Glyvox is managing its data.")
        case nil: pipeline.isBusy ? String(localized: "A dictation is still running.") : nil
        }
    }

    /// Called only on a normal app launch, never by offscreen renders or self-tests.
    func startUpdates() {
        updates.start()
        observeChanges({ [weak self] in _ = self?.pipeline.isBusy }) { [weak self] in self?.updates.workChanged() }
    }

    /// Work in Transcribe that a person started goes on when they leave the Mac, on battery too (AD-410).
    /// Displays still go dark, and closing the lid or choosing Sleep still works.
    @ObservationIgnored lazy var keepAwake: AwakeHold = { [isolatedData] in
        guard !isolatedData else { return {} }
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Working in Transcribe")
        return { ProcessInfo.processInfo.endActivity(activity) }
    }

    /// Makes what Transcribe works with, once: at launch, or as soon as History opens later, whichever
    /// way that happens (AD-345). It starts nothing; `startHistoryWork` does.
    private func setUpTranscription(with history: HistoryStore) {
        // Quitting may open History to save the last words, and nothing else begins then.
        guard media == nil, !shutdownStarted else { return }
        let pipeline = pipeline, factory = factory, isIsolated = isolatedData
        let credentialReader: @Sendable (String) async throws -> String? = { reference in
            if isIsolated { return nil }
            return try await factory.mediaCredential(for: reference)
        }
        let media = MediaJobRunner(history: history, directory: dataDirectory, factory: factory,
                                   credentialReader: credentialReader, remoteCleanup: mediaRemoteCleanup,
                                   chineseScript: { [settings] in settings.asr.chineseScript },
                                   dictionary: { [dictionary] in dictionary.entries })
        media.onBusyChanged = { [weak self] busy in
            self?.pipeline.isProcessingMedia = busy
            self?.refreshModelBusyState()
        }
        media.keepAwake = { [weak self] in self?.keepAwake() ?? {} }
        media.onChange = { NotificationCenter.default.post(name: .historyEntriesChanged, object: nil) }
        media.prepareRefinement = { try await pipeline.prepareRefinement?($0) ?? .unmanaged }
        let runner = MediaJobRunner(history: history, directory: dataDirectory, factory: factory,
                                    credentialReader: credentialReader, remoteCleanup: mediaRemoteCleanup,
                                    dictionary: { [dictionary] in dictionary.entries })
        let queue = TranscriptionQueue(history: history, directory: dataDirectory, runner: runner,
            resolve: { try await pipeline.mediaRequest(for: $0) },
            setup: { pipeline.mediaSetup(for: $0) }, allowed: { pipeline.allowsQueuedMedia },
            awaitsAnswer: { !pipeline.isProcessingMedia && !pipeline.isMaintainingData }, offline: queueOffline)
        queue.keepAwake = { [weak self] in self?.keepAwake() ?? {} }
        queue.onChange = { NotificationCenter.default.post(name: .historyEntriesChanged, object: nil) }
        let meeting = MeetingController(directory: dataDirectory, history: history,
            canStart: { !pipeline.isBusy && !pipeline.isSavingHistory && !pipeline.isFinishingDelivery })
        meeting.livePreviewStarter = { [weak self] onText, onIssue in
            guard let self else { return nil }
            return await self.startMeetingLivePreview(onText: onText, onIssue: onIssue)
        }
        meeting.onBusyChanged = { [weak self] busy in
            self?.pipeline.isCapturingMeeting = busy
            self?.refreshModelBusyState()
        }
        meeting.onUnexpectedStop = { [weak self] notice in
            self?.screenPresence?.whenPresent {
                // A dictation begun meanwhile keeps its window; the menu still tells.
                guard let self, !self.pipeline.state.isBusy else { return }
                self.indicator?.present(notice)
            }
        }
        // Fixtures and tests never depend on which apps this Mac has open.
        if isolatedData { meeting.readCallApps = { [] } }
        meeting.onCallAppOpened = { [weak self, weak meeting] in
            self?.screenPresence?.whenPresent {
                // The recording may have ended before anyone came back.
                guard let self, meeting?.state == .recording, !self.pipeline.state.isBusy else { return }
                self.indicator?.present(CallRecordingNotice.text(), isSpoken: false)
            }
        }
        self.media = media
        mediaQueue = queue
        self.meeting = meeting
    }

    /// Call once from the app delegate.
    func start(_ origin: LaunchOrigin = .person) {
        guard !started, !shutdownStarted else { return }
        started = true
        launchOrigin = origin
        // Usage data left by 0.13.0 through 0.26.x: queue, anonymous ID, crash report.
        if !isolatedData { RetiredTelemetryData.remove() }
        outputs.recover()
        Self.log.notice("start: accessibility=\(AccessibilityAccess.current.rawValue, privacy: .public)")

        let panel = IndicatorPanelController(pipeline: pipeline,
            style: { [weak self] in self?.settings.hudStyle ?? .classic },
            flatSurfaces: { [weak self] in self?.settings.effectiveInterfaceStyle == .flat },
            disco: { [weak self] in self?.settings.hudDiscoEnabled ?? false },
            discoIntensity: { [weak self] in self?.settings.hudDiscoIntensity ?? AppSettings.defaultDiscoIntensity },
            timer: { [weak self] in self?.settings.hudTimer ?? HUDTimerOptions() },
            liveText: { [weak self] in self?.settings.liveText ?? LiveTextOptions() },
            microphoneIsOpen: { [weak self] in
                self?.pipeline.microphoneIsOpen == true || self?.meeting?.state == .starting || self?.meeting?.state == .recording
            },
            isAway: { [weak self] in self?.screenPresence?.isAway == true })
        indicator = panel
        watchPresence(ScreenPresence())
        pipeline.reviewBeforePaste = { [weak self] review, samples in
            guard let self else { return .draft(review.proposed) }
            self.indicator?.deliveryCompleted()
            return await DictationReviewPanel.present(review, samples: samples, settings: self.settings, pipeline: self.pipeline)
        }
        pipeline.onRecordingBlocked = { [weak self] in
            guard let self else { return }
            self.permissions.refresh()
            self.navigation.page = .home
            self.showMainWindow()
        }
        wirePipelineStateChanges()

        permissions.accessibilityDidChange = { [weak self] in self?.hotkeys.refreshPermissionState() }
        permissions.startMonitoring()
        registerHotkeys()
        startAppearanceUpdates()
        observeWindows()
        if !isolatedData { settings.openRouterDates.fetch = OpenRouterDates.publicList }
        pipeline.onLLMUsed = { [weak self] instance, config in self?.models.noteLLMUsed(instance, config: config) }
        pipeline.prepareRefinement = { [weak self] config in
            guard let self else { throw CancellationError() }
            return try await self.models.prepareLLMBackend(config: config)
        }
        if !cleanup.blocksWork && dataLease != nil {
            models.start(preloadsSpeech: origin.preloadsModels)
        }
        startHistoryWork()
        startAudioCleanup()
        if cleanup.blocksWork || dataLease == nil {
            navigation.page = .configuration
            if origin.opensWindow { showMainWindow() }
        }
        observeLivePreview()
        setupFacts.startRefreshing(self)
        credentialPresence.startRefreshing(self)
        attention.start(self)
        startupCompleted = true
        // Last, so the first command finds everything it needs.
        controlServer.start()
        // The menu-bar label can appear before the origin is known.
        presentLaunchWindow()
    }

    var hasStarted: Bool { started }

    /// What the app does by itself with saved data: the queue goes on, and older dictations are
    /// counted. Called at launch, and again when History opens later (AD-345). It waits for a cleanup,
    /// also while the person is still asked about one: the queue transcribes, and removes what expired.
    func startHistoryWork() {
        if !watchesHistory {
            watchesHistory = true
            observeChanges({ [weak self] in _ = (self?.history == nil, self?.cleanupRequest.isAsking) }) { [weak self] in
                self?.startHistoryWork()
            }
        }
        guard mayWorkOnHistory else { return }
        mediaQueue?.start()
        startDataUpkeep()
    }

    private var mayWorkOnHistory: Bool {
        !shutdownStarted && dataLease != nil && !cleanup.blocksWork && !cleanupRequest.isAsking
    }

    /// What an earlier launch left of finished transcripts (AD-353). It gives way to a cleanup, which
    /// waits for the transcript at hand, and starts over when that cleanup ended or nobody wanted it.
    private func settleFinishedTranscripts() {
        guard finishedTranscriptsTask == nil, mayWorkOnHistory, let media, let mediaQueue else { return }
        finishedTranscriptsTask = Task { [weak self, copiesStart] in
            await copiesStart?.value
            guard await media.settleFinished(while: { self?.mayWorkOnHistory == true }) else {
                self?.finishedTranscriptsTask = nil
                // Its cleanup may have ended already, and nobody else would ask again.
                if !media.isBusy { self?.settleFinishedTranscripts() }
                return
            }
            mediaQueue.removeFinished()
        }
    }

    /// Each part once per launch, as soon as no cleanup is pending.
    func startDataUpkeep() {
        if !upkeepStarted {
            upkeepStarted = true
            copiesStart = Task { [cloudCopies] in await cloudCopies.start() }
            if !isolatedData { Task.detached(priority: .utility) { ModelDownloader.removeStalePartials() } }
        }
        settleFinishedTranscripts()
        guard typedCharactersTask == nil, let history else { return }
        let log = Self.log
        typedCharactersTask = Task.detached(priority: .utility) {
            do { try await history.countTypedCharacters() } catch is CancellationError {} catch {
                log.error("dictations not counted: \(LogText.code(error), privacy: .public)")
            }
        }
    }

    /// Models stay loaded and unchanged while dictation, a recording or a cleanup works. During a
    /// transcription alone, memory pressure still frees the idle speech models (AD-423).
    func refreshModelBusyState() {
        models.setDictationBusy(pipeline.isBusy || mediaQueue?.activity != nil || cleanup.isRunning,
                                onlyTranscribes: !pipeline.isBusyBesidesMedia && !cleanup.isRunning)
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
            self.repeatForReturn(state)
            self.updateTriggerDelay()
            self.refreshModelBusyState()
            self.updateEscapeKey()
        }
        // Esc also cancels a pending send during its short window (AD-104).
        observeChanges({ [weak self] in _ = self?.pipeline.isSendPending }) { [weak self] in
            self?.updateEscapeKey()
        }
        escapeKey.onPress = { [weak self] in self?.pipeline.pressCancelKey() }
        escapeKey.onRelease = { [weak self] in self?.pipeline.releaseCancelKey() }
        escapeKey.onInterruption = { [weak self] in self?.pipeline.interruptCancelKey() }
        // Someone who holds the shortcut to talk presses Esc together with its modifiers (AD-399).
        hotkeys.onHoldChange = { [weak self] in
            guard let self else { return }
            let held = self.settings.hotkeyBehavior == .hold ? self.hotkeys.heldShortcut : nil
            self.escapeKey.hold(held.flatMap { self.cancelKey(whileHolding: $0) })
        }
        pipeline.cancelKeyIsDown = { [weak self] in self?.escapeKey.isDown == true }
        pipeline.onCancelHintChange = { [weak self] in self?.indicator?.cancelHintChanged() }
        // A recording request is busy before its first state change: between the
        // press and capture the snapshot's speech model (an app rule's, say) loads,
        // and the chosen profile's preload must not replace it meanwhile.
        observeChanges({ [weak self] in
            _ = (self?.pipeline.isBusy, self?.pipeline.pressEndsRecording, self?.mediaQueue?.activity != nil)
        }) { [weak self] in
            guard let self else { return }
            self.updateTriggerDelay()
            self.refreshModelBusyState()
        }
        pipeline.onIgnoredPress = { [weak self] event in self?.indicator?.ignoredPress(event) }
    }

    /// A press that waits out the trigger delay keeps waiting while an earlier dictation ends. Only
    /// once it would stop a recording instead of starting one is it dropped (AD-378).
    private func updateTriggerDelay() {
        hotkeys.updateDelay(cancelPending: pipeline.pressEndsRecording)
    }

    /// Whoever leaves the Mac ends a recording, also one no held key keeps going (AD-330, AD-335).
    func watchPresence(_ presence: ScreenPresence) {
        screenPresence = presence
        presence.onLeave = { [weak self] in
            self?.openLevelPreviews?.stop()
            self?.pipeline.personLeft()
            self?.hotkeys.endHolds()
            self?.escapeKey.leave()
        }
        presence.onReturn = { [weak self] in self?.timesReturned += 1 }
        pipeline.hasPersonLeft = { [weak presence] in presence?.hasLeft == true }
        observeChanges({ [weak self] in _ = self?.pipeline.isRecording }) { [weak self] in
            guard let self else { return }
            self.screenPresence?.keepsDisplaysOn = self.pipeline.isRecording
        }
    }

    /// A message shown while nobody can see the screen shows once more when they are back.
    private func repeatForReturn(_ state: PipelineState) {
        guard let message = state.attentionMessage, let screenPresence, screenPresence.isAway else { return }
        screenPresence.whenPresent { [weak self] in
            // A dictation begun meanwhile keeps its window.
            guard let self, !self.pipeline.state.isBusy else { return }
            self.indicator?.present(message)
        }
    }

    /// Esc cancels only while recording or waiting to send, so it never steals Esc elsewhere.
    private func updateEscapeKey() {
        let isRecording = pipeline.state == .recording
        escapeKey.listen(isRecording || pipeline.isSendPending, isRecording: isRecording)
    }

    private var shortcuts: [Hotkey] { [settings.hotkey] + extraHotkeyBindings.map(\.hotkey) }

    private func cancelKey(whileHolding shortcut: Hotkey) -> Hotkey? {
        hotkeys.cancelKey(whileHolding: shortcut, among: shortcuts)
    }

    /// Whether holding Esc cancels what the dictation shortcut records, for the rows that say so.
    var escapeCancelsDictation: Bool {
        settings.hotkeyBehavior == .toggle || cancelKey(whileHolding: settings.hotkey) != nil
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

    /// Setup's check of a subscription tool while it runs (AD-244).
    @ObservationIgnored weak var refinementTrial: OnboardingRefinementTrial?

    /// Called only after quitting has been approved, before asynchronous cleanup.
    func beginShutdown() {
        shutdownStarted = true
        pipeline.beginQuitting()
        audioExports.stopForQuit()
        // Before its tool is stopped: a failed check would start the tool again to ask about the login.
        refinementTrial?.cancel()
        audioCleanupTask?.cancel()
        typedCharactersTask?.cancel()
        settings.openRouterDates.cancel()
        controlServer.stop()
    }

    /// How long quitting waits for History: before and after everything else is stopped.
    @ObservationIgnored var quitSaveSeconds: (first: TimeInterval, last: TimeInterval) = (5, 2)

    /// How long quitting waits for a stopped audio copy to remove its unfinished file.
    @ObservationIgnored var quitExportSeconds: TimeInterval = 3

    /// How long quitting waits for macOS to turn the sound on again. What takes longer, the next launch does.
    @ObservationIgnored var quitSoundSeconds: TimeInterval = 1

    /// What quitting waits for after `beginShutdown`. False when known words did not reach History.
    @discardableResult func finishShutdown() async -> Bool {
        // Words that are already known reach History before anything they need is stopped (AD-327).
        try? await OperationDeadline.run(seconds: quitSaveSeconds.first) { @MainActor [pipeline] in await pipeline.finishDeliveryForQuit() }
        FileAppendDelivery.stopForQuit()
        await ScriptDelivery.stopForQuit()
        // Stops at a checkpoint; the next launch goes on from there.
        await mediaQueue?.suspendWork()
        // The window's own transcription or summary too: it saves that it is paused, not what the network says.
        if let media {
            media.cancel()
            try? await OperationDeadline.run(seconds: quitSaveSeconds.first) { @MainActor in await media.finished() }
        }
        await meeting?.prepareForQuit()
        await models.shutdown()
        if pipeline.hasWordsToSave {
            // A script or a wait for a busy file has been stopped above, so its text can be saved now.
            try? await OperationDeadline.run(seconds: quitSaveSeconds.last) { @MainActor [pipeline] in await pipeline.finishDeliveryForQuit() }
        }
        let isSaved = !pipeline.hasWordsToSave
        if !isSaved { Self.log.error("Quit before a dictation was saved in History") }
        // Last, so a slow disk never holds up the words.
        await audioExports.finishStopping(seconds: quitExportSeconds)
        try? await OperationDeadline.run(seconds: quitSoundSeconds) { [outputs] in await outputs.finish() }
        return isSaved
    }

    /// Who opened this copy, once `start()` knows. After a command or a login only the launch
    /// windows stay away; opening Glyvox again shows them as usual.
    @ObservationIgnored private var launchOrigin: LaunchOrigin?
    /// Answers the `glyvox` command while Settings allows it (AD-211).
    @ObservationIgnored private(set) lazy var controlServer = ControlServer(container: self)
    /// Saved keys as commands see them. Isolated data never reaches the user's Keychain.
    @ObservationIgnored lazy var controlKeychain: ControlKeychain = isolatedData ? .memory() : .system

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
            _ = self?.settings.interfaceStyle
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

    /// Removes saved audio at launch, every hour and when the choice changes. App tests never
    /// start the app, so they call this with an hour of their own.
    func startAudioCleanup(hour: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(3600)) }) {
        audioCleanupTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pipeline.pruneSavedAudio()
                do { try await hour() } catch { return }
            }
        }
        observeAudioRetention()
    }

    private func observeAudioRetention() {
        observeChanges({ [weak self] in _ = self?.settings.audioRetention }) { [weak self] in
            guard let self else { return }
            Task { await self.pipeline.pruneSavedAudio() }
        }
    }

    /// SwiftUI's window actions, captured by the menu-bar label so AppKit callbacks can use them.
    @ObservationIgnored var openWindowAction: OpenWindowAction?
    @ObservationIgnored var dismissWindowAction: DismissWindowAction?

    /// Guided setup is a window of its own, shown instead of the main window until it
    /// is finished or skipped. Data recovery always needs the main window.
    var showsSetupWindow: Bool {
        settings.onboarding.isPresented && dataAccessIssue == nil && !cleanup.blocksWork
    }

    func showMainWindow(_ open: OpenWindowAction? = nil) {
        NSApp.setActivationPolicy(.regular)
        showOneWindow(open: { (open ?? openWindowAction)?(id: $0) }, isOpen: Self.hasWindow, close: { dismissWindowAction?(id: $0) })
        NSApp.activate()
    }

    /// Guided setup or the main window, never both.
    func showOneWindow(open: (String) -> Void, isOpen: (String) -> Bool, close: (String) -> Void) {
        let (shown, hidden) = showsSetupWindow ? (WindowID.setup, WindowID.main) : (WindowID.main, WindowID.setup)
        open(shown)
        if isOpen(hidden) { close(hidden) }
    }

    /// Dismissing a window that was never opened makes SwiftUI build it offscreen, where
    /// its view graph keeps running: the setup window's welcome demo redrew at 30 fps
    /// behind the main window for as long as the app ran.
    static func hasWindow(_ id: String) -> Bool {
        return NSApp.windows.contains { window in
            guard let identifier = window.identifier?.rawValue else { return false }
            return identifier == id || identifier.hasPrefix(id + "-")
        }
    }

    /// Choosing any destination explicitly has the same effect as Set Up Later.
    /// A closed setup window can still have an active presentation.
    func selectPage(_ page: Page) {
        navigation.page = page
        if showsSetupWindow { putOffSetup() }
    }

    func showOnboarding() {
        guard !pipeline.isBusy else { return }
        settings.onboarding.present()
        showMainWindow()
    }

    // SwiftUI can leave a menu-bar app with no visible window when the first
    // Window scene is suppressed. Route both outcomes through the same action.
    @ObservationIgnored private var presentedLaunchWindow = false

    func presentLaunchWindow() {
        guard let launchOrigin, !presentedLaunchWindow, openWindowAction != nil, !RenderMode.isActive,
              !RenderMode.excludesCredentials || RenderMode.e2eFirstRun else { return }
        presentedLaunchWindow = true
        guard launchOrigin.opensWindow else { return }
        prepareLaunchSetup()
        showMainWindow()
    }

    func prepareLaunchSetup() {
        guard dataAccessIssue == nil, !cleanup.blocksWork else { return }
        let progress = settings.onboarding
        let missing = progress.launchDependsOnEssentials ? missingSetupStep : nil
        if progress.launchDependsOnEssentials, missing == nil { progress.noteNothingMissing() }
        guard !dictatesWithPartialAccess else { return }
        if progress.shouldPresentOnLaunch(missingEssentials: missing != nil) {
            progress.presentOnLaunch(at: missing)
        }
    }

    /// macOS 27.3 can allow only some apps. Someone who already dictates that way lacks
    /// nothing else, so launch opens the main window, where Home says what the access limits
    /// and how to change it. Launch only: the missing access still counts as a setup step,
    /// and losing it altogether opens setup again.
    private var dictatesWithPartialAccess: Bool {
        guard permissions.accessibility == .someApps, permissions.microphone == .authorized,
              missingSetupStep == .permissions else { return false }
        if settings.onboarding.isComplete { return true }
        do { return try history?.hasDeliveredDictation() ?? false } catch {
            Self.log.error("launch: cannot read earlier dictations: \(LogText.code(error), privacy: .public)")
            return false
        }
    }

    /// The first setup step whose result dictation still needs: a usable speech model,
    /// then the permissions. Launch and Set Up Later only; views read `SetupReadiness`.
    /// A profile's own missing model is Home's to report: setup changes the app default.
    /// A locked keychain is not a missing key.
    var missingSetupStep: OnboardingProgress.Step? {
        let ready = { (speech: ASRConfig) in
            speech.kind.isLocal ? LocalModels.isInstalled(speech)
                : speech.kind.preset == nil || !speech.needsModel
                    && (RenderMode.excludesCredentials || self.controlKeychain.state(speech.keyRef) != .missing)
        }
        if !ready(speechConfig), !ready(settings.asr) { return .speech }
        let needsAccessibility = settings.outputDestination == .cursor && !permissions.accessibilityGranted
        return permissions.microphone != .authorized || needsAccessibility ? .permissions : nil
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

    /// Opens the system page for `permission` with the guide panel beside it. Dragging
    /// needs no prompt, and macOS's own Accessibility alert would cover the page being
    /// explained. `listsApp` asks macOS to list Glyvox itself, for anyone who cannot drag.
    func openPermissionSettings(_ permission: PermissionGuide.Permission, listsApp: Bool = NSWorkspace.shared.isVoiceOverEnabled) {
        if permission == .accessibility, listsApp { permissions.requestAccessibility() }
        permissionGuide.start(permission)
    }

    func openAccessibilitySettings() { openPermissionSettings(.accessibility) }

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
            return self.settings.hotkeyBehavior != .toggle || !self.pipeline.pressEndsRecording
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
            self.escapeKey.yield(to: self.shortcuts)
            self.hotkeys.applyExtras(self.extraHotkeyBindings)
            self.hotkeys.apply(self.settings.hotkey, triggerDelayMilliseconds: self.settings.triggerDelayMilliseconds)
        }
    }

    /// Profile shortcuts with a key, then the Edit shortcut (AD-104).
    var extraHotkeyBindings: [HotkeyBinding] {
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
