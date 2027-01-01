import Foundation
import GlyvoxControl
import GlyvoxCore

/// Home's readiness in the command's own words: a stable ID, an English sentence, and
/// the command or page that fixes it. The decisions are `SetupReadiness`'s, so Home and
/// the command never disagree.
@MainActor
struct ReadinessChecks {
    enum State: String { case ok, warning, problem }

    struct Check {
        var id: String
        var state: State
        var message: String
        var next: String?

        var json: JSONValue {
            ["id": .string(id), "state": .string(state.rawValue), "message": .string(message), "next": .optional(next)]
        }
    }

    let container: AppContainer
    private var readiness: SetupReadiness { container.readiness }

    static let accessibilityPage = AccessibilityPage.current.path
    private var isPartial: Bool { container.permissions.accessibility == .someApps }
    static let microphonePage = "System Settings > Privacy & Security > Microphone"

    /// Measures what views normally keep current, since no window may be open.
    static func refresh(_ container: AppContainer) async {
        container.permissions.refresh()
        container.microphones.refresh()
        // Isolated data never consults the user's Keychain.
        if !container.isolatedData { await container.credentialPresence.refresh(container) }
        await container.setupFacts.refresh(container.setupFactsInputs)
    }

    var all: [Check] {
        [data, shortcut, output, microphone, speech, refinement] + rules + recordings
    }

    private var data: Check {
        if container.dataAccessIssue != nil {
            return Check(id: "data", state: .problem, message: "Another copy of Glyvox holds the data folder, or the folder is unavailable.",
                         next: "Quit other copies, then reopen Glyvox")
        }
        if container.cleanup.needsReopening {
            return Check(id: "data", state: .problem, message: "Glyvox was reset and has to be opened again.", next: "Quit Glyvox, then open it")
        }
        if container.cleanup.blocksWork {
            return Check(id: "data", state: .problem, message: "A data cleanup has not finished.", next: "Settings > Data & reset")
        }
        let blocked = [container.profiles.unreadableOriginal ? "profiles" : nil, container.dictionary.unreadableOriginal ? "vocabulary" : nil].compactMap(\.self)
        if !blocked.isEmpty {
            // Reading a file again replaces what was changed meanwhile, which only the person may decide (AD-358).
            let asks = container.profiles.unreadableOriginal && container.profiles.hasUnsavedChanges ? "Profiles"
                : container.dictionary.unreadableOriginal && container.dictionary.hasUnsavedChanges ? "Vocabulary" : nil
            return Check(id: "data", state: .problem,
                         message: "Could not be read, so nothing is saved over it: \(blocked.joined(separator: ", ")). Check the data folder's permissions.",
                         next: asks.map { "\($0) > Reload" } ?? "glyvox doctor --retry")
        }
        let unsaved = GeneralHandlers.unsaved(container)
        if !unsaved.isEmpty {
            return Check(id: "data", state: .problem, message: "Not saved to disk: \(unsaved.joined(separator: ", ")). Check free space and folder access.",
                         next: "glyvox doctor --retry")
        }
        let setAside = [container.profiles.setAsideNotice.map { _ in "profiles" }, container.dictionary.setAsideNotice.map { _ in "vocabulary" }]
            .compactMap(\.self)
        if !setAside.isEmpty {
            return Check(id: "data", state: .warning,
                         message: "Could not be read and was kept under another name in the data folder: \(setAside.joined(separator: ", ")).")
        }
        return Check(id: "data", state: .ok, message: "Local data is available.")
    }

    private var shortcut: Check {
        guard !container.hotkeys.isActive else { return Check(id: "shortcut", state: .ok, message: "The shortcut is active.") }
        if !container.permissions.accessibilityGranted {
            return Check(id: "shortcut", state: .problem, message: isPartial
                ? "This shortcut needs access to all apps; macOS allows only some." : "The shortcut needs full access in System Settings.", next: Self.accessibilityPage)
        }
        return Check(id: "shortcut", state: .problem, message: "The shortcut is not active. Another app may be using it.",
                     next: "Settings > Keyboard shortcuts")
    }

    private var output: Check {
        if container.settings.outputDestination == .script {
            return switch readiness.scriptTone {
            case .busy: Check(id: "output", state: .warning, message: "The output script is still being checked.", next: "glyvox doctor")
            case .ok: Check(id: "output", state: .ok, message: "The output script is usable.")
            default: Check(id: "output", state: .problem, message: "The output script cannot run.", next: "Settings > Output and automation")
            }
        }
        if isPartial {
            return Check(id: "output", state: .warning, message: "Text can be inserted only in the apps macOS lets Glyvox control.",
                         next: Self.accessibilityPage)
        }
        return readiness.outputReady
            ? Check(id: "output", state: .ok, message: "Text can be inserted at the cursor.")
            : Check(id: "output", state: .problem, message: "Text insertion is not allowed in System Settings.", next: Self.accessibilityPage)
    }

    private var microphone: Check {
        guard container.permissions.microphone == .authorized else {
            return Check(id: "microphone", state: .problem, message: "Glyvox has no microphone permission.", next: Self.microphonePage)
        }
        guard let device = container.microphones.selected(container.settings.microphone) else {
            return Check(id: "microphone", state: .problem, message: "The chosen microphone is not connected.", next: "glyvox microphones list")
        }
        return readiness.microphoneReady
            ? Check(id: "microphone", state: .ok, message: "\(device.name) is ready.")
            : Check(id: "microphone", state: .problem, message: "The chosen input channel is not available.", next: "glyvox microphones list")
    }

    private var speech: Check {
        let config = container.speechConfig
        let id = SpeechModelResolver.id(of: config)
        let name = config.displayName
        func problem(_ message: String, _ next: String) -> Check { Check(id: "speech", state: .problem, message: message, next: next) }
        if container.effectiveProfile.speechModel?.unavailableReason != nil {
            return problem("The active profile's speech model is no longer available.",
                           "glyvox profiles edit \(Self.quoted(container.effectiveProfile.displayName)) --speech-model default")
        }
        if config.needsModel { return problem("\(name) has no model chosen.", SpeechModelResolver.chooseCommand(config)) }
        if readiness.speechLanguageIssue != nil {
            return problem("\(name) cannot use the chosen speech language.", "glyvox models show \(id)")
        }
        if readiness.speechDownload?.isActive == true {
            return problem("\(name) is still downloading.", "glyvox models show \(id)")
        }
        switch readiness.speechTone {
        case .ok:
            return Check(id: "speech", state: .ok, message: readiness.speechLoadsOnDemand ? "\(name) is installed and loads when needed." : "\(name) is ready.")
        case .busy:
            return Check(id: "speech", state: .warning, message: "\(name) is still being checked or loaded.", next: "glyvox doctor")
        default:
            if !config.kind.isLocal { return problem("\(name) has no usable API key.", KeyHandlers.setCommand(config.keyRef)) }
            if readiness.speechInstalled { return problem("\(name) failed to load.", "glyvox models load \(id)") }
            if LocalModels.catalogueError(for: config) != nil { return problem("\(name)'s bundled catalogue is damaged.", "Reinstall Glyvox") }
            return problem("\(name) is not installed.", "glyvox models download \(id)")
        }
    }

    private var refinement: Check {
        let llm = container.settings.llm
        func problem(_ message: String, _ next: String) -> Check { Check(id: "refinement", state: .problem, message: message, next: next) }
        guard llm.kind != .none else { return Check(id: "refinement", state: .ok, message: "Refinement is off.") }
        guard container.effectiveProfile.usesLLM else {
            return Check(id: "refinement", state: .ok, message: "The active profile keeps exact words.")
        }
        switch readiness.refinementTone {
        case .busy:
            return Check(id: "refinement", state: .warning, message: "\(llm.displayName) is still being checked.", next: "glyvox refinement test")
        case .attention:
            if llm.kind == .appleIntelligence { return problem("Apple Intelligence is not available.", "System Settings > Apple Intelligence & Siri") }
            if readiness.refinementNeedsKey { return problem("\(llm.displayName) has no usable API key.", KeyHandlers.setCommand(llm.keyRef)) }
            if readiness.refinementNeedsModel {
                return problem("\(llm.displayName) has no model chosen.", "glyvox refinement models")
            }
            if llm.kind.isCLI, llm.cliExecutable == nil { return problem("The \(llm.kind.title) command was not found.", "glyvox refinement show") }
            return problem("\(llm.displayName) does not answer.", "glyvox refinement test")
        default:
            return Check(id: "refinement", state: .ok, message: "\(llm.displayName) is ready.")
        }
    }

    private var rules: [Check] {
        guard container.profiles.choosesProfileByApp else { return [] }
        let issues = readiness.appRuleIssues
        guard !issues.isEmpty else { return [Check(id: "app-rules", state: .ok, message: "Every profile chosen by app is ready.")] }
        return issues.map { setup, issue in
            let profile = setup.profile.displayName
            let model = SpeechModelResolver.id(of: setup.speech)
            let (problem, next): (String, String) = switch issue {
            case .speechModelUnavailable: ("its speech model is no longer available", "glyvox profiles edit \(Self.quoted(profile)) --speech-model default")
            case .speechCatalogue: ("its speech model's bundled catalogue is damaged", "Reinstall Glyvox")
            case .speechLanguage: ("its speech model cannot use the chosen language", "glyvox models show \(model)")
            case .speechModelMissing: ("its speech model is not installed", "glyvox models download \(model)")
            case .speechModelNotChosen: ("its speech provider has no model chosen", SpeechModelResolver.chooseCommand(setup.speech))
            case .speechEndpoint: ("its speech server address is not valid", "glyvox open models")
            case .speechKeyMissing: ("its speech provider has no usable API key", KeyHandlers.setCommand(setup.speech.keyRef))
            case .refinement: ("its refinement is not ready", "glyvox refinement show")
            }
            return Check(id: "app-rules", state: .problem, message: "Profile “\(profile)”, chosen by app: \(problem).", next: next)
        }
    }

    private var recordings: [Check] {
        readiness.recordingsBlocked
            ? [Check(id: "recordings", state: .problem, message: "Recordings waiting for a retry leave no room for another.", next: "glyvox open home")]
            : []
    }

    /// Updating Glyvox leaves the copies in Claude Code and Codex as they were (AD-362). Naming the
    /// agent keeps the command from adding the skill to one that never had it.
    static func outdatedSkills(_ installer: @escaping @Sendable () -> SkillInstaller?) async -> [Check] {
        let agents = await Task.detached {
            guard let installer = installer() else { return [String]() }
            return ["claude", "codex"].filter { if case .outdated = installer.status(agent: $0) { true } else { false } }
        }.value
        return agents.map { agent in
            Check(id: "agent-skill", state: .warning,
                  message: "The Glyvox skill in \(agent == "claude" ? "Claude Code" : "Codex") is an older version.",
                  next: "glyvox skill install --agent \(agent)")
        }
    }

    /// Dictation works, and only a person knows whose key it is, so `doctor` warns and the app offers
    /// the change (AD-455).
    var sharedServerKeys: [Check] {
        SharedServerKey.all(profiles: container.profiles, settings: container.settings).map { key in
            Check(id: "speech-key", state: .warning,
                  message: "Your own speech server, \(key.server), uses the API key saved for \(key.provider.name). Use a Separate Key in Models stops that.",
                  next: "glyvox open models")
        }
    }

    /// Retiring models still work, so `doctor` warns about them and `ready` ignores them (AD-269, AD-342).
    func retirements(at now: Date = .now) -> [Check] {
        speechRetirements + openRouterSpeechDates(at: now) + refinementRetirement(at: now) + openRouterDate(at: now)
    }

    private func refinementRetirement(at now: Date) -> [Check] {
        guard let retirement = RefinementModelRetirement.inUse(profiles: container.profiles, settings: container.settings) else { return [] }
        let model = retirement.title, date = retirement.date.formatted(.iso8601.year().month().day())
        if let replacement = retirement.replacementTitle {
            return [Check(id: "refinement-retirement", state: .ok,
                          message: "The provider answers for \(model), used for refinement, with \(replacement) from \(date). Nothing needs to change.",
                          next: nil)]
        }
        let message = retirement.hasPassed(at: now)
            ? "\(model), used for refinement, may have been retired on \(date). If so, dictation uses the raw text."
            : "\(model), used for refinement, is due to stop working on \(date). Dictation then uses the raw text."
        return [Check(id: "refinement-retirement", state: .warning, message: message, next: RefinementRun.listModels(container.settings.llm))]
    }

    /// What OpenRouter answered after an earlier dictation. `doctor` asks nothing itself.
    private func openRouterDate(at now: Date) -> [Check] {
        guard let notice = container.settings.openRouterNotice(profiles: container.profiles, at: now) else { return [] }
        let date = notice.lastDay.formatted(.iso8601.year().month().day())
        return [Check(id: "refinement-retirement", state: .warning,
                      message: "OpenRouter may remove \(notice.title), used for refinement, after \(date). Dictation would then use the raw text.",
                      next: RefinementRun.listModels(container.settings.llm))]
    }

    private func openRouterSpeechDates(at now: Date) -> [Check] {
        container.settings.openRouterSpeechNotices(profiles: container.profiles, at: now).map { found in
            let date = found.notice.lastDay.formatted(.iso8601.year().month().day())
            return Check(id: "speech-retirement", state: .warning,
                         message: "OpenRouter may remove \(found.notice.title), used by \(Self.users(found.use)), after \(date).",
                         next: "glyvox models list --location cloud")
        }
    }

    private static func users(_ use: SpeechModelRetirementNotice.Use) -> String {
        switch use {
        case .appDefault: "the app default"
        case .profiles(let names): names.map { "“\($0)”" }.joined(separator: ", ")
        }
    }

    private var speechRetirements: [Check] {
        SpeechModelRetirementNotice.current(profiles: container.profiles, settings: container.settings).map { notice in
            let retirement = notice.retirement
            let users = Self.users(notice.use)
            let date = retirement.date.formatted(.iso8601.year().month().day())
            if let replacement = retirement.replacement {
                return Check(id: "speech-retirement", state: .ok,
                             message: "The provider replaces \(retirement.title), used by \(users), with \(replacement.title) on \(date). Nothing needs to change, and \(replacement.model) can be chosen now.",
                             next: nil)
            }
            let successor = retirement.successor.map { " The provider's replacement, \($0.title) (\($0.model)), can be chosen now." } ?? ""
            return Check(id: "speech-retirement", state: .warning,
                         message: "\(retirement.title), used by \(users), \(retirement.isAnnounced ? "is due" : "is expected") to stop working on \(date).\(successor)",
                         next: "glyvox models list --location cloud")
        }
    }

    static func quoted(_ name: String) -> String {
        name.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) } ? name
            : "'" + name.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
