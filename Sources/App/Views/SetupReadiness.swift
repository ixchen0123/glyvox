import GlyvoxCore
import AppKit
import SwiftUI

/// Whether the current speech and refinement keys are saved. Home and the sidebar
/// read the same values, so they never disagree about setup.
@MainActor @Observable
final class SetupCredentialPresence {
    private(set) var speechKeyPresent = false
    private(set) var refinementKeyPresent = false
    /// Speech keys of profiles that app rules choose (AD-080), by reference.
    /// A reference not yet checked is absent, which readiness shows as checking.
    private(set) var ruleSpeechKeys: [String: Bool] = [:]
    /// What the last checks found, by reference. A key not checked yet, or one a newly
    /// chosen model needs, is absent: unknown rather than missing (AD-276).
    private(set) var found: [String: Keychain.Presence] = [:]
    @ObservationIgnored private var changeObserver: NSObjectProtocol?

    /// Presence only: never reads a key value or prompts. Isolated data never consults
    /// the user's Keychain.
    func refresh(_ container: AppContainer) async {
        guard !container.isolatedData, !RenderMode.isActive, !RenderMode.excludesCredentials else { return }
        let speech = container.speechConfig.keyRef
        let refinement = container.settings.llm.keyRef
        let rules = container.appRuleSpeechKeyRefs
        let found = await Task.detached {
            Dictionary(uniqueKeysWithValues: Set([speech, refinement] + rules).map { ($0, Keychain.presence($0)) })
        }.value
        guard !Task.isCancelled else { return }
        self.found.merge(found) { $1 }
        if container.speechConfig.keyRef == speech { speechKeyPresent = found[speech] == .saved }
        if container.settings.llm.keyRef == refinement { refinementKeyPresent = found[refinement] == .saved }
        if container.appRuleSpeechKeyRefs == rules {
            ruleSpeechKeys = Dictionary(uniqueKeysWithValues: rules.map { ($0, found[$0] == .saved) })
        }
    }

    #if DEBUG
    /// Tests and fixtures state what a check found; they never read the Keychain.
    func setPreview(speech: Bool, refinement: Bool, for container: AppContainer) {
        (speechKeyPresent, refinementKeyPresent) = (speech, refinement)
        setPreview(speech ? .saved : .missing, for: container.speechConfig.keyRef)
        setPreview(refinement ? .saved : .missing, for: container.settings.llm.keyRef)
    }

    func setPreview(_ presence: Keychain.Presence, for ref: String) { found[ref] = presence }
    #endif

    /// Keeps presence current without an open window, for the menu-bar icon. Called once
    /// from `AppContainer.start()`.
    func startRefreshing(_ container: AppContainer) {
        guard changeObserver == nil, !container.isolatedData else { return }
        observeChanges({ [weak container] in
            _ = (container?.speechConfig.keyRef, container?.settings.llm.keyRef, container?.appRuleSpeechKeyRefs)
        }) { [weak self, weak container] in
            guard let self, let container else { return }
            Task { await self.refresh(container) }
        }
        changeObserver = NotificationCenter.default.addObserver(
            forName: Keychain.didChange, object: nil, queue: .main
        ) { [weak self, weak container] _ in
            MainActor.assumeIsolated {
                guard let self, let container else { return }
                Task { await self.refresh(container) }
            }
        }
        Task { await refresh(container) }
    }
}

/// File-system and system-service facts behind readiness: whether the speech
/// model's files are installed, whether the output script is usable, whether
/// Apple Intelligence is available and whether the selected CLI exists. They are
/// measured off the main actor whenever their inputs change, after a download
/// finishes and when Glyvox becomes active, so Home and sidebar redraws never
/// stat files, search PATH or query the system language model.
@MainActor @Observable
final class SetupFacts {
    struct Inputs: Equatable, Sendable {
        var speech: ASRConfig
        /// Nil unless output goes to a script.
        var scriptPath: String?
        var llm: LLMConfig
        /// Other local speech models that app rules choose (AD-080).
        var ruleSpeech: [ASRConfig] = []
        /// File templates of the chosen profile and those app rules choose.
        var files: [String] = []
    }

    struct Values: Equatable, Sendable {
        var speechInstalled = false
        /// How much of a missing speech model an earlier download left on disk.
        var speechSavedFraction: Double?
        var scriptIssue: String?
        var appleIntelligenceIssue: String?
        var cliMissing = false
        /// Installed subscription CLIs, looked for only while refinement is off so
        /// setup and Home can offer them. Empty until measured, never "checking".
        var subscriptionTools: [LLMProviderKind] = []
        /// Installed state of each measured `Inputs.ruleSpeech` model; an
        /// unmeasured model is absent and `pending` holds `.ruleSpeech`.
        var ruleSpeech: [RuleSpeech] = []
        /// Each measured `Inputs.files` template; an unmeasured one is absent.
        var files: [OutputFile] = []
        /// Facts not yet measured for the current inputs. Readiness shows them as
        /// being checked instead of measuring on the main actor.
        var pending: Set<Fact> = []

        func ruleSpeechInstalled(_ config: ASRConfig) -> Bool? {
            ruleSpeech.first { $0.config == config }?.installed
        }
    }

    struct RuleSpeech: Equatable, Sendable {
        var config: ASRConfig
        var installed: Bool
    }

    struct OutputFile: Equatable, Sendable {
        var path: String
        /// Why it cannot take text; the recording check refuses then.
        var issue: String?
    }

    enum Fact: Hashable, Sendable { case speech, script, appleIntelligence, cli, ruleSpeech }

    /// Recent measurements, newest first, keyed by their inputs. Switching back
    /// to an earlier model or script shows its last-known facts until the
    /// refresh for those inputs lands.
    private(set) var measurements: [(inputs: Inputs, values: Values)] = []
    private static let measurementLimit = 8
    @ObservationIgnored private var refreshID = UUID()
    @ObservationIgnored private var downloadSignature: [String: Bool] = [:]
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    private let measurer: @Sendable (Inputs) -> Values
    private let measuresDuringRenders: Bool

    /// Fixtures inject the measurement and turn off the render shortcut below.
    init(measurer: @escaping @Sendable (Inputs) -> Values = { SetupFacts.measure($0) }, measuresDuringRenders: Bool = true) {
        self.measurer = measurer
        self.measuresDuringRenders = measuresDuringRenders
    }

    /// The current values, never measured here: view bodies call this on every
    /// redraw. Facts whose inputs have no measurement yet are `pending` until
    /// the off-main refresh (started whenever the inputs change) lands.
    func values(for inputs: Inputs) -> Values {
        if let exact = measurements.first(where: { $0.inputs == inputs }) { return exact.values }
        // Debug renders and fixtures draw once without starting refreshes.
        if measuresDuringRenders, RenderMode.isActive { return measurer(inputs) }
        var values = Values()
        func known<T>(_ fact: Fact, _ relevant: (Inputs) -> Bool, _ value: (Values) -> T) -> T? {
            guard let match = measurements.first(where: { relevant($0.inputs) }) else {
                values.pending.insert(fact)
                return nil
            }
            return value(match.values)
        }
        if !inputs.speech.kind.isLocal {
            values.speechInstalled = true
        } else if let installed = known(.speech, { $0.speech == inputs.speech }, \.speechInstalled) {
            values.speechInstalled = installed
            values.speechSavedFraction = known(.speech, { $0.speech == inputs.speech }, \.speechSavedFraction) ?? nil
        }
        if inputs.scriptPath != nil {
            values.scriptIssue = known(.script, { $0.scriptPath == inputs.scriptPath }, \.scriptIssue) ?? nil
        }
        if inputs.llm.kind == .appleIntelligence {
            values.appleIntelligenceIssue = known(.appleIntelligence, { $0.llm.kind == .appleIntelligence }, \.appleIntelligenceIssue) ?? nil
        }
        if inputs.llm.kind.isCLI {
            let kind = inputs.llm.kind
            values.cliMissing = known(.cli, { $0.llm.kind == kind && $0.llm.cliPaths[kind.rawValue] == inputs.llm.cliPaths[kind.rawValue] },
                                      \.cliMissing) ?? false
        }
        if inputs.llm.kind == .none {
            values.subscriptionTools = measurements.first {
                $0.inputs.llm.kind == .none && $0.inputs.llm.cliPaths == inputs.llm.cliPaths
            }?.values.subscriptionTools ?? []
        }
        for config in inputs.ruleSpeech {
            let installed = measurements.lazy.compactMap { measurement -> Bool? in
                if measurement.inputs.speech == config { return measurement.values.speechInstalled }
                return measurement.values.ruleSpeechInstalled(config)
            }.first
            if let installed { values.ruleSpeech.append(RuleSpeech(config: config, installed: installed)) }
            else { values.pending.insert(.ruleSpeech) }
        }
        values.files = inputs.files.compactMap { path in
            measurements.lazy.compactMap { $0.values.files.first { $0.path == path } }.first
        }
        return values
    }

    /// Measures off the main actor; a newer refresh rejects an older result.
    func refresh(_ inputs: Inputs) async {
        let token = UUID()
        refreshID = token
        let measurer = measurer
        let values = await Task.detached(priority: .userInitiated) { measurer(inputs) }.value
        guard refreshID == token else { return }
        if measurements.first?.inputs == inputs, measurements.first?.values == values { return }
        measurements = [(inputs, values)] + measurements.filter { $0.inputs != inputs }.prefix(Self.measurementLimit - 1)
    }

    #if DEBUG
    /// Tests state what a measurement found; they never read the real model folder.
    func setPreview(_ values: Values, for inputs: Inputs) {
        measurements = [(inputs, values)] + measurements.filter { $0.inputs != inputs }.prefix(Self.measurementLimit - 1)
    }
    #endif

    nonisolated static func measure(_ inputs: Inputs) -> Values {
        var values = Values()
        values.speechInstalled = !inputs.speech.kind.isLocal || LocalModels.isInstalled(inputs.speech)
        if !values.speechInstalled { values.speechSavedFraction = ModelDownloader.savedFraction(of: inputs.speech) }
        values.scriptIssue = inputs.scriptPath.flatMap { ScriptDelivery.unavailableReason(path: $0) }
        values.files = inputs.files.map { OutputFile(path: $0, issue: FileAppendDelivery.templateIssue($0)) }
        if inputs.llm.kind == .appleIntelligence { values.appleIntelligenceIssue = AppleIntelligenceRefiner.unavailableReason }
        values.cliMissing = inputs.llm.kind.isCLI && inputs.llm.cliExecutable == nil
        if inputs.llm.kind == .none { values.subscriptionTools = SubscriptionTools.installed(inputs.llm) }
        values.ruleSpeech = inputs.ruleSpeech.map { RuleSpeech(config: $0, installed: LocalModels.isInstalled($0)) }
        return values
    }

    /// Starts refreshing for `container`. Called once from `AppContainer.start()`.
    func startRefreshing(_ container: AppContainer) {
        guard activationObserver == nil else { return }
        observeChanges({ [weak container] in
            guard let container else { return }
            _ = container.setupFactsInputs
            // Finished, failed or cancelled downloads change installed files.
            _ = container.downloads.jobs
        }) { [weak self, weak container] in
            guard let self, let container else { return }
            let signature = container.downloads.jobs.mapValues { $0.progress == nil }
            let inputs = container.setupFactsInputs
            guard measurements.first?.inputs != inputs || signature != downloadSignature else { return }
            downloadSignature = signature
            Task { await self.refresh(inputs) }
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self, weak container] _ in
            // Files and system settings may have changed while Glyvox was inactive.
            MainActor.assumeIsolated {
                guard let self, let container else { return }
                Task { await self.refresh(container.setupFactsInputs) }
            }
        }
        Task { await refresh(container.setupFactsInputs) }
    }
}

/// Whether the chosen profile's speech model can show live text (AD-084),
/// from `SetupFacts` only: Settings redraws never stat the model folder.
enum ModelPreviewReadiness: Equatable {
    case ready
    /// The model's files are still being measured.
    case checking
    case unavailable(String)

    /// `facts` must be the values for inputs whose `speech` is `speech`.
    static func of(_ speech: ASRConfig, facts: SetupFacts.Values) -> ModelPreviewReadiness {
        // Apple Speech previews through its own analyzer; it has no model folder to measure.
        if ModelSpeechPreview.appleSpeechLocale(for: speech) != nil { return .ready }
        // Cloud models stream to their provider (AD-123); the key was checked by setup.
        if CloudStreaming.supports(speech) { return .ready }
        if !ModelSpeechPreview.supports(speech) || !facts.pending.contains(.speech),
           let reason = ModelSpeechPreview.unavailableReason(for: speech, installed: facts.speechInstalled) {
            return .unavailable(reason)
        }
        return facts.pending.contains(.speech) ? .checking : .ready
    }
}

extension AppContainer {
    /// Live-text readiness of the model `setupFactsInputs.speech` names.
    var modelPreviewReadiness: ModelPreviewReadiness {
        ModelPreviewReadiness.of(speechConfig, facts: setupFacts.values(for: setupFactsInputs))
    }

    var setupFactsInputs: SetupFacts.Inputs {
        SetupFacts.Inputs(speech: speechConfig,
                          scriptPath: settings.outputDestination == .script ? settings.outputScriptPath : nil,
                          llm: settings.llm,
                          ruleSpeech: AppRuleReadiness.localSpeechConfigs(appRuleSetups).filter { $0 != speechConfig },
                          files: outputFiles)
    }

    /// Every file a dictation could add to now, whichever app is in front, so switching
    /// apps measures nothing new.
    private var outputFiles: [String] {
        var chosen = [effectiveProfile]
        if profiles.choosesProfileByApp, !settings.isOnboardingPractice {
            chosen += profiles.appRules.compactMap { rule in profiles.profiles.first { $0.id == rule.profileID } }
        }
        var paths: [String] = []
        for case let output? in chosen.map(\.output) where output.kind == .file && !paths.contains(output.filePath) {
            paths.append(output.filePath)
        }
        return paths
    }

    /// Profiles app rules choose whose setup differs from the chosen one's (AD-080).
    var appRuleSetups: [AppRuleSetup] { AppRuleReadiness.setups(profiles: profiles, settings: settings) }
    var appRuleSpeechKeyRefs: [String] { AppRuleReadiness.speechKeyRefs(appRuleSetups) }
}

/// The one readiness model behind Home's setup card and hero and the sidebar
/// footer. Everything it reads is in memory: file and system checks come from
/// `SetupFacts`, and a fact still being measured shows as Checking (busy, not a
/// setup step) rather than being measured during a redraw.
@MainActor
struct SetupReadiness {
    let container: AppContainer
    var keys: SetupCredentialPresence { container.credentialPresence }
    var facts: SetupFacts.Values { container.setupFacts.values(for: container.setupFactsInputs) }

    /// Setup rows plus the kept-recording bound the pipeline enforces,
    /// so Home never says Ready while the shortcut would be refused.
    var issueCount: Int { setupIssueCount + blockers.count }

    /// A download is under way, not wrong, but nothing can be dictated until it ends.
    var setupIssueCount: Int {
        [container.hotkeys.isActive, outputReady, microphoneReady, speechTone != .attention && speechDownload?.isActive != true,
         refinementTone != .attention,
         appRuleIssues.isEmpty]
            .filter { !$0 }.count
    }

    var summary: String {
        let issues = issueCount
        if issues == 0 { return String(localized: "Ready to dictate") }
        if blockers.isEmpty {
            if issues == 1 { return String(localized: "1 setup step needs attention") }
            return String(localized: "\(issues) setup steps need attention")
        }
        if issues == 1, let blocker = blockers.first {
            switch blocker {
            case .waitingRecordings: return String(localized: "Some recordings need a retry")
            }
        }
        return String(localized: "\(issues) items need attention")
    }

    /// The sidebar footer names the kind of work Home is waiting on.
    var footerTitle: LocalizedStringResource {
        guard setupIssueCount == 0, blockers.count == 1, let blocker = blockers.first else { return "Finish Setup" }
        switch blocker {
        case .waitingRecordings: return "Recordings to Retry"
        }
    }

    /// Where guided setup would fix something that is missing, or nil when it cannot help: with a
    /// script, refinement, an unplugged microphone, or a model that a profile chose for itself.
    /// Like `missingSetupStep`, which measures at launch, but from what is already known.
    var guidedStep: OnboardingProgress.Step? {
        if guideOffersSpeech { return .speech }
        let needsAccessibility = container.settings.outputDestination == .cursor && !container.permissions.accessibilityGranted
        return container.permissions.microphone != .authorized || needsAccessibility ? .permissions : nil
    }

    private var guideOffersSpeech: Bool {
        guard container.effectiveProfile.speechModel == nil else { return false }
        let speech = container.speechConfig
        guard speech.kind.isLocal else {
            return speech.kind.preset != nil && speechEndpointIssue == nil
                && (speechNeedsModel || keys.found[speech.keyRef] == .missing)
        }
        let facts = self.facts
        return !facts.pending.contains(.speech) && !facts.speechInstalled
            && LocalModels.catalogueError(for: speech) == nil && speechDownload?.isActive != true
    }

    // MARK: Pipeline blockers

    var blockers: [DictationBlocker] {
        DictationBlocker.current(canKeepAnotherRecording: canKeepAnotherRecording)
    }

    var recordingsBlocked: Bool { blockers.contains(.waitingRecordings) }

    /// The pipeline's own bound. Debug renders fill it with `GLYVOX_RENDER_PENDING_RECORDINGS`.
    private var canKeepAnotherRecording: Bool {
        if let count = RenderMode.value("PENDING_RECORDINGS").flatMap(Int.init) {
            return count < DictationPipeline.maximumPendingRecordings
        }
        return container.pipeline.canKeepAnotherRecording
    }

    var recordingsDetail: String {
        String(localized: "Retry or discard a waiting recording above to record again")
    }

    /// A script still being checked is not counted as a setup step.
    var outputReady: Bool {
        container.settings.outputDestination == .script
            ? facts.scriptIssue == nil
            : container.permissions.accessibilityGranted
    }

    var scriptTone: StatusDot.Tone {
        facts.pending.contains(.script) ? .busy : facts.scriptIssue == nil ? .ok : .attention
    }

    /// Home's Script output row: the problem, or the script's file name.
    var scriptDetail: String {
        if facts.pending.contains(.script) { return String(localized: "Checking script…") }
        return facts.scriptIssue ?? URL(fileURLWithPath: container.settings.outputScriptPath).lastPathComponent
    }

    /// The selected speech model's files are on disk, or it needs none.
    /// False while they are still being checked.
    var speechInstalled: Bool { facts.speechInstalled }

    var microphoneReady: Bool {
        guard container.permissions.microphone == .authorized,
              let device = container.microphones.selected(container.settings.microphone) else { return false }
        let channel = container.settings.microphone.channelIndex ?? 0
        return channel >= 0 && channel < device.inputChannelCount
    }

    var microphoneDetail: String {
        if container.permissions.microphone != .authorized { return String(localized: "Microphone permission needed") }
        guard let device = container.microphones.selected(container.settings.microphone) else { return String(localized: "Selected microphone is unavailable") }
        return microphoneReady ? device.name : String(localized: "Selected input channel is unavailable")
    }

    var speechKeyPresent: Bool { keys.speechKeyPresent }

    /// The recording check's own judgement, answered from memory.
    var engineFacts: EngineSetupFacts {
        let facts = self.facts, keys = self.keys, chosen = container.speechConfig
        return EngineSetupFacts(
            installed: { $0 == chosen ? (facts.pending.contains(.speech) ? nil : facts.speechInstalled) : facts.ruleSpeechInstalled($0) },
            key: { ref in
                switch keys.found[ref] {
                case .saved: .saved
                case .missing: .missing
                case .unavailable: .locked
                case nil: nil
                }
            },
            appleIntelligence: {
                facts.pending.contains(.appleIntelligence) ? nil : facts.appleIntelligenceIssue.map { .unavailable($0) } ?? .available
            },
            cliInstalled: { _ in facts.pending.contains(.cli) ? nil : !facts.cliMissing })
    }

    /// A malformed address is refused before recording; a server that does not answer is not.
    private var speechEndpointIssue: EngineSetupIssue? {
        engineFacts.speech(container.speechConfig).issue == .speechEndpoint ? .speechEndpoint : nil
    }

    private var refinementEndpointIssue: EngineSetupIssue? {
        engineFacts.refinement(container.settings.llm).issue == .refinementEndpoint ? .refinementEndpoint : nil
    }

    /// The unfinished download of the model dictation uses. Nil when another problem comes
    /// first, since downloading would not solve it.
    var speechDownload: ModelDownloadState? {
        let asr = container.speechConfig, facts = self.facts
        guard asr.kind.isLocal, !facts.speechInstalled, LocalModels.catalogueError(for: asr) == nil,
              container.effectiveProfile.speechModel?.unavailableReason == nil, speechLanguageIssue == nil else { return nil }
        return ModelDownloadState(container.downloads.jobs[asr.engineID], saved: facts.speechSavedFraction)
    }

    /// The online provider has no usable key. A bad address comes first, as in `speechDetail`.
    var speechNeedsKey: Bool {
        let kind = container.speechConfig.kind
        return !kind.isLocal && kind.preset != nil && speechEndpointIssue == nil && !speechKeyPresent
    }

    /// A provider without a model blocks dictation as a missing key does (AD-289).
    var speechNeedsModel: Bool { container.speechConfig.needsModel }

    var speechDetail: String {
        if let reason = container.effectiveProfile.speechModel?.unavailableReason { return reason }
        if speechNeedsModel { return String(localized: "Model needed") }
        if let issue = speechLanguageIssue { return issue }
        let asr = container.speechConfig
        if !asr.kind.isLocal {
            if let issue = speechEndpointIssue { return issue.message }
            guard asr.kind.preset != nil else { return String(localized: "Custom endpoint") }
            return speechKeyPresent ? String(localized: "API key saved") : String(localized: "API key missing or locked")
        }
        if let download = speechDownload { return download.text }
        if facts.pending.contains(.speech) { return String(localized: "Checking model files…") }
        if !facts.speechInstalled {
            // A damaged bundled catalogue cannot be fixed by downloading.
            return LocalModels.catalogueError(for: asr)?.localizedDescription ?? String(localized: "Model not installed")
        }
        if speechLoadsOnDemand { return String(localized: "Loads when you dictate") }
        return container.engineStatus.state(for: asr.engineID).label
    }

    /// An installed local model that is not in memory is ready: starting
    /// dictation loads it. Only missing files, keys, bindings, languages or a
    /// failed load need attention.
    var speechTone: StatusDot.Tone {
        if container.effectiveProfile.speechModel?.unavailableReason != nil || speechNeedsModel || speechLanguageIssue != nil { return .attention }
        let asr = container.speechConfig
        if !asr.kind.isLocal { return speechEndpointIssue != nil ? .attention : asr.kind.preset == nil || speechKeyPresent ? .ok : .attention }
        if let download = speechDownload { return download.isActive ? .busy : .attention }
        if facts.pending.contains(.speech) { return .busy }
        guard facts.speechInstalled else { return .attention }
        switch container.engineStatus.state(for: asr.engineID) {
        case .ready, .notLoaded: return .ok
        case .loading: return .busy
        case .failed: return .attention
        }
    }

    var speechLoadsOnDemand: Bool {
        let asr = container.speechConfig
        return asr.kind.isLocal && container.engineStatus.state(for: asr.engineID) == .notLoaded
            && speechTone == .ok
    }

    var speechLanguageIssue: String? {
        do { _ = try SpeechLanguagePolicy.resolve(container.speechConfig); return nil }
        catch { return error.localizedDescription }
    }

    // MARK: Profiles chosen by app (AD-080)

    /// Rules whose profile would refuse dictation into their app, in rule order.
    /// Facts still being measured are not issues.
    var appRuleIssues: [(setup: AppRuleSetup, issue: AppRuleSetupIssue)] {
        let setups = container.appRuleSetups
        guard !setups.isEmpty else { return [] }
        let facts = self.facts
        let speech = container.speechConfig
        let ruleFacts = AppRuleSetupFacts(
            installed: { $0 == speech ? (facts.pending.contains(.speech) ? nil : facts.speechInstalled) : facts.ruleSpeechInstalled($0) },
            keyPresent: { [keys] ref in keys.ruleSpeechKeys[ref] },
            refinementKeyPresent: keys.refinementKeyPresent,
            appleIntelligenceIssue: facts.appleIntelligenceIssue,
            appleIntelligencePending: facts.pending.contains(.appleIntelligence),
            cliMissing: facts.cliMissing,
            cliPending: facts.pending.contains(.cli))
        return setups.compactMap { setup in
            guard case .issue(let issue) = AppRuleReadiness.status(of: setup, llm: container.settings.llm, facts: ruleFacts) else { return nil }
            return (setup, issue)
        }
    }

    /// Home's App rules row: the first blocked rule, naming its app and profile.
    var appRuleDetail: String {
        let issues = appRuleIssues
        guard let first = issues.first else { return "" }
        let app = AppRuleTitle.title(first.setup.rule)
        let profile = first.setup.profile.displayName
        let detail: String
        switch first.issue {
        case .speechModelUnavailable: detail = String(localized: "\(app) uses \(profile), whose speech model is no longer available")
        case .speechCatalogue(let message): detail = String(localized: "\(app) uses \(profile). \(message)")
        case .speechLanguage: detail = String(localized: "\(app) uses \(profile), whose speech model doesn't support the selected language")
        case .speechModelMissing: detail = String(localized: "\(app) uses \(profile), whose speech model isn't installed")
        case .speechModelNotChosen: detail = String(localized: "\(app) uses \(profile), whose speech model hasn't been chosen")
        case .speechEndpoint: detail = String(localized: "\(app) uses \(profile), whose speech endpoint needs checking")
        case .speechKeyMissing: detail = String(localized: "\(app) uses \(profile), whose speech API key is missing or locked")
        case .refinement: detail = String(localized: "\(app) uses \(profile), which refines, but refinement isn't set up")
        }
        switch issues.count {
        case 1: return detail
        case 2: return FailureText.sentences(detail, String(localized: "1 more app rule needs setup."))
        default: return FailureText.sentences(detail, String(localized: "\(issues.count - 1) more app rules need setup."))
        }
    }

    var refinementNeedsKey: Bool {
        container.effectiveProfile.usesLLM && container.settings.llm.kind.requiresKey && !keys.refinementKeyPresent
    }

    /// A provider without a model blocks dictation as a missing key does (AD-284).
    var refinementNeedsModel: Bool { container.effectiveProfile.usesLLM && container.settings.llm.needsModel }

    /// Off is a valid choice, not a problem; a missing key, model, CLI or server is.
    var refinementTone: StatusDot.Tone {
        let llm = container.settings.llm
        if llm.kind == .none || !container.effectiveProfile.usesLLM { return .inactive }
        if llm.kind == .appleIntelligence {
            if facts.pending.contains(.appleIntelligence) { return .busy }
            return facts.appleIntelligenceIssue == nil ? .ok : .attention
        }
        if refinementNeedsKey || refinementNeedsModel || facts.cliMissing || refinementEndpointIssue != nil { return .attention }
        if facts.pending.contains(.cli) { return .busy }
        switch container.models.llmStatus.state {
        case .unreachable, .failed: return .attention
        case .loading, .unknown: return .busy
        default: return .ok
        }
    }

    var refinementDetail: String {
        let llm = container.settings.llm
        guard llm.kind != .none, container.effectiveProfile.usesLLM else {
            if container.effectiveProfile.usesLLM, let tool = facts.subscriptionTools.first {
                return String(localized: "Off · \(tool.shortTitle) is installed and can be used")
            }
            return String(localized: "Off · raw text")
        }
        if llm.kind == .appleIntelligence {
            if facts.pending.contains(.appleIntelligence) { return String(localized: "Checking Apple Intelligence…") }
            return facts.appleIntelligenceIssue ?? String(localized: "On-device · \(container.effectiveProfile.displayName)")
        }
        if let issue = refinementEndpointIssue { return issue.message }
        let state = refinementNeedsKey ? String(localized: "API key needed")
            : refinementNeedsModel ? String(localized: "Model needed") : container.models.llmStatus.label
        return "\(state) · \(container.effectiveProfile.displayName)"
    }
}

extension AppContainer {
    var readiness: SetupReadiness { SetupReadiness(container: self) }

    /// Home's Finish Setup.
    func finishSetup() {
        if resumeSetup() { showMainWindow() }
    }

    /// Continues guided setup where it was left, but no later than what is missing. Like Open
    /// Guide, it keeps the answer Set Up Later gave, so launches stay quiet.
    func resumeSetup() -> Bool {
        guard !pipeline.isBusy, let missing = readiness.guidedStep else { return false }
        let progress = settings.onboarding
        let wasFinished = progress.step == .done
        progress.present()
        if wasFinished || progress.step.index > missing.index { progress.move(to: missing) }
        return true
    }
}

/// A rule's app or family name, as the Profiles rule list shows it.
enum AppRuleTitle {
    @MainActor
    static func title(_ rule: AppProfileRule) -> String {
        switch rule.match {
        case .family(let family): family.ruleTitle
        case .app(let bundleID): InstalledApplications.entry(for: bundleID).name ?? rule.appName ?? bundleID
        }
    }
}

extension View {
    /// Keeps the shared key presence current for the selected speech and refinement keys.
    func refreshesSetupCredentials(_ container: AppContainer) -> some View {
        task(id: "\(container.speechConfig.keyRef)\n\(container.settings.llm.keyRef)\n\(container.appRuleSpeechKeyRefs.joined(separator: ","))") {
            await container.credentialPresence.refresh(container)
        }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didChange).receive(on: DispatchQueue.main)) { _ in
            Task { await container.credentialPresence.refresh(container) }
        }
    }
}
