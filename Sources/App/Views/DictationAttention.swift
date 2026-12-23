import GlyvoxCore
import AppKit

/// Why dictation cannot start right now, in the order to solve it (AD-276). Only states
/// that refuse or never hear the shortcut count: a refinement server that does not
/// answer still delivers the raw transcript, and a model that failed to load is loaded
/// again by the next press.
enum DictationAttention: CaseIterable {
    case accessibility
    /// macOS allows only some apps, and this shortcut needs all of them.
    case partialAccessibility
    case microphonePermission
    case reopen
    case shortcut
    case recordings
    case script
    case outputFile
    case microphone
    case speechModelUnavailable
    case speechLanguage
    case speechModelUnchosen
    case speechEndpoint
    case speechKey
    case speechDownloading
    case speechModelMissing
    case refinement

    /// One sentence short enough for a native menu item in every language.
    var title: String {
        switch self {
        case .accessibility: String(localized: "Accessibility access is off")
        case .partialAccessibility: String(localized: "Shortcut needs full access")
        case .microphonePermission: String(localized: "Microphone access is off")
        case .reopen: String(localized: "Reopen Glyvox to dictate")
        case .shortcut: String(localized: "Shortcut isn’t working")
        case .recordings: String(localized: "Recordings need a retry")
        case .script: String(localized: "Output script can’t run")
        case .outputFile: String(localized: "Output file isn’t available")
        case .microphone: String(localized: "Microphone isn’t available")
        case .speechModelUnavailable: String(localized: "Speech model isn’t available")
        case .speechLanguage: String(localized: "Speech language unsupported")
        case .speechModelUnchosen: String(localized: "No speech model chosen")
        case .speechEndpoint: String(localized: "Speech endpoint isn’t valid")
        case .speechKey: String(localized: "Speech API key is missing")
        case .speechDownloading: String(localized: "Speech model is downloading")
        case .speechModelMissing: String(localized: "Speech model isn’t installed")
        case .refinement: String(localized: "Refinement isn’t set up")
        }
    }

    /// The menu item that already offers the same fix gives way to this one.
    var coversShortcut: Bool {
        switch self {
        case .accessibility, .partialAccessibility, .reopen, .shortcut: true
        default: false
        }
    }
}

extension SetupReadiness {
    /// The first thing that stops dictation. Facts still being checked never count, so
    /// launch shows no warning before the first measurements land. Follows the chosen
    /// profile: a problem only an app rule's profile has leaves other apps working, and
    /// Home's App rules row reports it.
    var attention: DictationAttention? {
        let permissions = container.permissions, hotkeys = container.hotkeys
        let profile = container.effectiveProfile
        let pastes = profile.deliversToCursor(appDefault: container.settings.outputDestination)
        // Recording a shortcut or practicing it pauses the shortcut on purpose.
        let shortcutDown = !hotkeys.isActive && !hotkeys.suspended && !hotkeys.rehearsing
        let shortcutNeedsAccess = shortcutDown && hotkeys.backend == .eventTap && !permissions.accessibilityGranted

        if permissions.accessibility == .none, pastes || shortcutNeedsAccess { return .accessibility }
        if permissions.microphone != .authorized { return .microphonePermission }
        if shortcutNeedsAccess { return .partialAccessibility }
        if shortcutDown { return hotkeys.needsReopen ? .reopen : .shortcut }
        if recordingsBlocked { return .recordings }
        if profile.output == nil, container.settings.outputDestination == .script, scriptTone == .attention { return .script }
        if facts.fileIssue != nil { return .outputFile }
        if !microphoneReady { return .microphone }
        return speechAttention ?? refinementAttention
    }

    private var speechAttention: DictationAttention? {
        if speechDownload?.isActive == true { return .speechDownloading }
        guard speechTone == .attention else { return nil }
        if container.effectiveProfile.speechModel?.unavailableReason != nil { return .speechModelUnavailable }
        if speechLanguageIssue != nil { return .speechLanguage }
        let speech = container.speechConfig
        if speechModelUnchosen { return .speechModelUnchosen }
        if speechEndpointInvalid { return .speechEndpoint }
        if !speech.kind.isLocal { return keys.checkedSpeechKey == speech.keyRef ? .speechKey : nil }
        // The next press loads an installed model again after a failed load.
        return speechInstalled ? nil : .speechModelMissing
    }

    /// Only what `RecordingPrerequisites` refuses to record without.
    private var refinementAttention: DictationAttention? {
        let llm = container.settings.llm
        guard refinementTone == .attention else { return nil }
        if refinementNeedsKey { return keys.checkedRefinementKey == llm.keyRef ? .refinement : nil }
        if llm.kind == .appleIntelligence || refinementEndpointInvalid { return .refinement }
        return llm.kind.isCLI && facts.cliMissing ? .refinement : nil
    }

    func detail(of attention: DictationAttention) -> String {
        switch attention {
        case .accessibility, .partialAccessibility, .reopen, .shortcut:
            container.hotkeys.isActive ? String(localized: "Allow text insertion in System Settings") : container.hotkeys.statusText
        case .recordings: String(localized: "Several recordings are waiting. Retry or discard one to record again.")
        case .script: scriptDetail
        case .outputFile: facts.fileIssue ?? attention.title
        case .microphonePermission, .microphone: microphoneDetail
        case .speechModelUnavailable, .speechLanguage, .speechModelUnchosen, .speechEndpoint, .speechKey, .speechDownloading, .speechModelMissing: speechDetail
        case .refinement: refinementDetail
        }
    }
}

/// Holds the attention the menu-bar icon and menu show. A problem must last a moment
/// before it appears, so a check, wake or reconnecting microphone never flashes the icon;
/// a solved one leaves at once.
@MainActor @Observable
final class DictationAttentionMonitor {
    private(set) var shown: DictationAttention?
    @ObservationIgnored private var latest: DictationAttention?
    @ObservationIgnored private var appearing: Task<Void, Never>?
    @ObservationIgnored private var started = false
    private let settle: @Sendable () async throws -> Void

    init(settle: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }) {
        self.settle = settle
    }

    func update(_ current: DictationAttention?) {
        latest = current
        guard let current else {
            appearing?.cancel()
            appearing = nil
            if shown != nil { shown = nil }
            return
        }
        if shown != nil {
            if shown != current { shown = current }
        } else if appearing == nil {
            appearing = Task { [weak self, settle] in
                do { try await settle() } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.appearing = nil
                self.shown = self.latest
            }
        }
    }

    /// Follows readiness through Observation alone: no timer and no measuring of its own.
    /// Called once from `AppContainer.start()`.
    func start(_ container: AppContainer) {
        guard !started else { return }
        started = true
        update(container.currentAttention)
        observeChanges({ [weak container] in _ = container?.currentAttention }) { [weak self, weak container] in
            guard let self, let container else { return }
            self.update(container.currentAttention)
        }
        // A file, script or key fixed outside Glyvox changes nothing it observes. While a
        // problem shows, switching apps measures again, so the icon recovers by itself.
        observeChanges({ [weak container] in _ = container?.frontmostApp.current }) { [weak self, weak container] in
            guard let self, let container, self.shown != nil else { return }
            Task {
                await container.setupFacts.refresh(container.setupFactsInputs)
                await container.credentialPresence.refresh(container)
            }
        }
    }
}

extension AppContainer {
    /// Guided setup explains the missing step itself while its window is open, and data
    /// maintenance has its own menu.
    var currentAttention: DictationAttention? {
        guard dataAccessIssue == nil, !pipeline.isMaintainingData, !(showsSetupWindow && setupWindowIsOpen) else { return nil }
        return readiness.attention
    }

    /// Recording, processing and their results keep their own icons.
    var menuBarAttention: DictationAttention? {
        pipeline.state == .idle ? attention.shown : nil
    }

    /// The menu-bar icon with the name VoiceOver reads.
    var menuBarImage: NSImage {
        guard let attention = menuBarAttention else { return MenuBarIcon.symbol(menuIcon, label: "Glyvox") }
        return MenuBarIcon.attention(label: String(localized: "Glyvox, needs attention. \(attention.title)",
                                                   comment: "VoiceOver name of the menu-bar icon while dictation cannot start; the reason follows"))
    }

    /// Opens the place that solves `attention`, the same one Home's row leads to.
    func resolve(_ attention: DictationAttention, show: (Page) -> Void) {
        switch attention {
        case .accessibility, .partialAccessibility: openAccessibilitySettings()
        case .microphonePermission:
            if permissions.microphone == .notDetermined { Task { await permissions.requestMicrophone() } }
            else { openPermissionSettings(.microphone) }
        case .reopen: AppRelaunch.request()
        case .shortcut, .script, .microphone: show(.configuration)
        case .recordings: show(.home)
        case .outputFile, .speechModelUnavailable: show(.profiles)
        case .speechLanguage, .speechModelUnchosen, .speechEndpoint, .speechKey, .speechDownloading, .speechModelMissing: show(.models)
        case .refinement:
            show(.models)
            navigation.openRefinement()
        }
    }
}
