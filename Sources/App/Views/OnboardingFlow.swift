import GlyvoxCore
import Observation

/// What guided setup's window and buttons do. `OnboardingView` shows it, and `SetupSequenceTests`
/// presses the same buttons in random orders (AD-347).
@MainActor @Observable
final class OnboardingFlow {
    let speech: OnboardingSpeechChoice
    /// Applied when setup finishes; nil until the last step has read the current state.
    var opensAtLogin: Bool?
    @ObservationIgnored private var container: AppContainer?

    init(speech: OnboardingSpeechChoice = OnboardingSpeechChoice()) { self.speech = speech }

    private var step: OnboardingProgress.Step { container?.settings.onboarding.step ?? .welcome }

    /// The window appeared, perhaps again after it was closed at any step.
    func open(in container: AppContainer) {
        self.container = container
        speech.configure(container)
        if step == .practice { container.settings.beginOnboardingPractice() }
        container.applyOnboardingSpeechIfReady()
        if !RenderMode.isActive {
            container.permissions.refresh()
            container.microphones.refresh()
        }
        updateDictationPause()
    }

    /// The window went away, whatever closed it.
    func close() {
        container?.hotkeys.rehearsing = false
        container?.settings.endOnboardingPractice()
        opensAtLogin = nil
    }

    /// Takes the container because the button is drawn before `open`.
    func canContinue(in container: AppContainer) -> Bool {
        switch container.settings.onboarding.step {
        case .welcome, .shortcut, .done: true
        case .speech: speech.canContinue
        case .permissions:
            OnboardingPermissionsStep.microphoneGranted(container) && OnboardingPermissionsStep.accessibilityGranted(container)
        case .practice: container.settings.onboarding.deliveredDuringPractice
        }
    }

    func advance() {
        guard let container else { return }
        let progress = container.settings.onboarding
        switch step {
        case .speech:
            container.settings.noteSpeechChoice(waitingInSetup: speech.config)
            container.applyOnboardingSpeechIfReady()
            if progress.chosenSpeech != nil, !speech.isDownloading { startDownload() }
            changeStep(.permissions)
        case .practice:
            container.settings.endOnboardingPractice()
            progress.complete()
        case .done: finish()
        default:
            if let next = step.next { changeStep(next) }
        }
    }

    /// Returns whether setup closed, so nothing leads away from a reason still on screen.
    @discardableResult func finish() -> Bool {
        guard let container else { return false }
        if let opensAtLogin, !container.loginItem.set(opensAtLogin) {
            // The step stays open once with the reason; the switch shows what macOS reports.
            self.opensAtLogin = container.loginItem.isOn
            return false
        }
        container.settings.onboarding.finish()
        container.navigation.page = .home
        return true
    }

    func changeStep(_ next: OnboardingProgress.Step) {
        guard let container, next != step else { return }
        if step == .practice { container.settings.endOnboardingPractice() }
        if next == .practice {
            container.settings.beginOnboardingPractice()
            // Renders and fixtures never load a model; their files are presence markers.
            if container.onboardingSpeechReady && !RenderMode.isActive { container.models.loadSpeechModel() }
        }
        container.settings.onboarding.move(to: next)
    }

    func startDownload() { container?.downloadInSetup(speech.config) }

    func downloadsChanged() {
        speech.refreshInstalled()
        container?.applyOnboardingSpeechIfReady()
        updateDictationPause()
        // Setup shows a failure on every step until the model has arrived.
        container?.downloads.markFailuresSeen()
    }

    /// The model or language changed, perhaps to one that the waiting model understands.
    func speechChanged() {
        container?.applyOnboardingSpeechIfReady()
        updateDictationPause()
    }

    /// Dictation pauses while practicing the keys, and in Try It until the chosen model
    /// has finished downloading, so a press can never start the wrong engine.
    func updateDictationPause() {
        guard let container, !RenderMode.isActive else { return }
        container.hotkeys.rehearsing = step.pausesDictation(speechReady: container.onboardingSpeechReady)
    }
}

/// What Try It asks for above its text field. Nobody is asked to hold the shortcut while it
/// cannot work yet (AD-369).
enum PracticeHint: Equatable {
    case speak
    /// The model is on its way and needs nothing from the person. The time is only there
    /// while the download's speed says something.
    case wait(DownloadText.TimeLeft?)
    /// The notice below asks for something first: a retry, a download or another language.
    case blocked

    /// Nil for `speak`, which draws the shortcut's key caps.
    var text: String? {
        switch self {
        case .speak: nil
        case .wait(nil): String(localized: "You can try this as soon as the speech model is ready.")
        case .wait(.underAMinute): String(localized: "You can try this as soon as the speech model is ready, in less than a minute.")
        case .wait(.minutes(let minutes)):
            String(localized: "You can try this as soon as the speech model is ready, in about \(minutes) min.")
        case .wait(.hours(let hours)):
            String(localized: "You can try this as soon as the speech model is ready, in about \(hours) hr.")
        case .blocked: String(localized: "Finish the step below first, then try this.")
        }
    }

    /// Asks to read aloud only while the shortcut can answer.
    func title(delivered: Bool) -> String {
        if delivered { return String(localized: "It worked!") }
        return self == .speak ? String(localized: "Read this aloud")
            : String(localized: "Try it out", comment: "Title of setup's practice step until the speech model is ready")
    }
}

extension AppContainer {
    /// Set Up Later, or any page opened instead. Practice ends first, because it hides what the
    /// chosen profile needs. Models then explains a model that waited for another language.
    func putOffSetup() {
        settings.endOnboardingPractice()
        if let chosen = settings.pendingOnboardingSpeech, onboardingLanguageIssue != nil {
            languageBlockedModels.insert(chosen.engineID)
        }
        settings.onboarding.dismiss(missingEssentials: missingSetupStep != nil)
    }

    /// Onboarding's speech choice becomes the app default once it can be used. A choice
    /// left behind by Set Up Later never overrides a later selection. A model that does not
    /// support a language chosen meanwhile stays chosen, and Try It asks for another language:
    /// dropping it offered to download the default model instead (AD-347).
    func applyOnboardingSpeechIfReady() {
        let progress = settings.onboarding
        guard progress.isPresented, let chosen = settings.pendingOnboardingSpeech,
              !chosen.kind.isLocal || LocalModels.isInstalled(chosen), onboardingLanguageIssue == nil else { return }
        // It is still the newest choice: every later one ends this wait.
        progress.chooseSpeech(nil)
        guard settings.asr != chosen else { return }
        settings.asr = chosen
        if progress.step == .practice && !RenderMode.isActive { models.loadSpeechModel() }
    }

    /// Setup's Retry and Download buttons, and Continue: this model is the one to use once it is there.
    func downloadInSetup(_ config: ASRConfig) {
        settings.noteSpeechChoice(waitingInSetup: config)
        applyOnboardingSpeechIfReady()
        guard config.kind.isLocal, !LocalModels.isInstalled(config) else { return }
        // `downloads.onInstalled` applies it, also when the download began elsewhere.
        downloads.start(config)
    }

    /// The speech setup Try It is about: the one chosen in setup, also while it still waits.
    var onboardingSpeech: ASRConfig { settings.pendingOnboardingSpeech ?? settings.asr }

    var onboardingLanguageIssue: String? {
        do { _ = try SpeechLanguagePolicy.resolve(onboardingSpeech); return nil }
        catch { return error.localizedDescription }
    }

    var practiceHint: PracticeHint {
        guard onboardingLanguageIssue == nil else { return .blocked }
        guard onboardingSpeechReady else {
            // A stopped or failed download has no progress.
            guard let job = downloads.jobs[onboardingSpeech.engineID], let progress = job.progress, !job.cancelling else { return .blocked }
            // Checking and unpacking follow the transfer, and their time is not known.
            let isMeasured = progress.phase == .downloading && (progress.fraction ?? 0) > 0 && !job.isStalled
            return .wait(isMeasured ? DownloadText.TimeLeft(job.secondsRemaining) : nil)
        }
        guard speechConfig.kind.isLocal else { return .speak }
        // Pressing the shortcut loads a model that is not loaded, but nobody should speak to one that is loading.
        return switch engineStatus.state(for: speechConfig.engineID) {
        case .loading: .wait(nil)
        case .failed: .blocked
        case .ready, .notLoaded: .speak
        }
    }

    /// Whether Try It can use the engine chosen in setup right now.
    var onboardingSpeechReady: Bool {
        settings.pendingOnboardingSpeech == nil
            && (!settings.asr.kind.isLocal || LocalModels.isInstalled(settings.asr))
    }
}
