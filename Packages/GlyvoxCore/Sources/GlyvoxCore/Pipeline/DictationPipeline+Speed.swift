#if os(macOS)
// The macOS dictation pipeline (cursor insertion, shortcuts, HUD); iOS uses MobileDictation.

import Foundation

/// What a shortcut asks a recording to do (AD-104).
public enum DictationIntent: String, Sendable, Equatable, Codable {
    /// Ordinary dictation.
    case dictate
    /// Rewrite the current selection with the spoken instruction.
    case editSelection
}

/// How a recording was started. The main shortcut, menu and App Intents use
/// the default; profile shortcuts and the Edit shortcut fill it in.
public struct RecordingRequest: Sendable, Equatable {
    public var intent: DictationIntent
    /// A profile shortcut's profile, used instead of what app rules choose.
    public var profileID: UUID?
    /// The shortcut itself contains Shift, so Shift cannot lock a send.
    public var triggerUsesShift: Bool
    /// Started by another program, so the recording window shows even when the
    /// user chose None.
    public var showsWindow: Bool

    public init(intent: DictationIntent = .dictate, profileID: UUID? = nil, triggerUsesShift: Bool = false,
                showsWindow: Bool = false) {
        self.intent = intent
        self.profileID = profileID
        self.triggerUsesShift = triggerUsesShift
        self.showsWindow = showsWindow
    }
}

/// Why Return is pressed after a dictation (AD-104), as History stores it.
public enum SendRequest: String, Sendable, Codable, Equatable {
    /// The user pressed Shift while recording.
    case shift
    /// The profile sends prompts to AI automatically.
    case auto
}

/// Send and flag settings, captured at recording start (AD-104).
struct SpeedOptions: Sendable, Equatable {
    var sendWithShift = false
    var flagHandling: FlagHandling = .showAndWait
    var identifiersHoldSend = true
    var sendsWhenUnconfirmed = false
    var showsFlagsAfterDictation = false
    var reviewBeforePasting = false
    /// Apps whose own rule chooses this profile: the user allowed it to send there (AD-360).
    var ownRuleApps: [String] = []

    func hasOwnRule(for bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return ownRuleApps.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }
}

/// What happens after a delivered dictation that asked to send (AD-104).
enum SendDecision: Equatable {
    /// Nothing to send.
    case none
    /// Press Return once the cancel window, counted from the release, has passed.
    case send(window: Double)
    /// Flagged words hold the send; the text stays pasted.
    case hold([DictationFlag])
    /// The destination cannot send this way; the reason is shown.
    case blocked(String)
}

extension DictationPipeline {
    /// Cancel windows by how far a send can be undone, counted from the release
    /// and overlapping processing: a message to a person cannot be taken back.
    static let personSendWindow = 1.0
    static let aiSendWindow = 0.5

    /// Browsers hold mail and chat to people beside AI sites, so a profile never
    /// sends automatically in one; a Shift lock still can.
    static let browserBundlePrefixes = [
        "com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac", "org.mozilla.firefox",
        "company.thebrowser.Browser", "company.thebrowser.dia", "com.brave.Browser", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "com.kagi.kagimacOS", "app.zen-browser.zen", "org.chromium.Chromium",
        "com.duckduckgo.macos.browser", "ai.perplexity.comet", "com.openai.atlas",
        // Bundle IDs from each browser's Homebrew cask, read on 2026-12-25.
        "com.browseros.BrowserOS", "com.mirror-browser", "com.sigmaos.sigmaos", "org.mozilla.nightly", "net.waterfox.waterfox",
        "io.gitlab.librewolf-community", "net.librewolf.librewolf", "io.ungoogled-software.ungoogled-chromium", "net.imput.helium", "org.torproject.torbrowser", "net.mullvad.mullvadbrowser",
        "com.naver.Whale", "ru.yandex.desktop.yandex-browser",
    ]

    /// Email and chat apps `AppFamily` does not list. A profile never sends automatically in
    /// them, even with a rule; Shift, prompts and rules for app families are unaffected (AD-360).
    static let otherPeopleAppPrefixes = [
        "com.tdesktop.Telegram", "com.automattic.beeper.desktop", "im.riot.app", "com.viber.osx", "us.zoom.xos",
        "com.electron.lark", "com.larksuite.larkApp", "com.alibaba.DingTalkMac",
        "org.mozilla.thunderbird", "com.mimestream.Mimestream", "com.superhuman.", "notion.mail.id",
    ]

    /// A Safari or Chrome web app has its own bundle ID and counts as an app, but it can hold
    /// anything, mail included: a profile sends in one only under that app's own rule.
    static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        if bundleID.hasPrefix("com.apple.Safari.WebApp") || bundleID.hasPrefix("com.google.Chrome.app.") { return false }
        return browserBundlePrefixes.contains { bundleID.hasPrefix($0) }
    }

    /// Known browsers, email and chat apps, where an automatic send could reach a person.
    static func neverSendsAutomatically(in bundleID: String?) -> Bool {
        if isBrowser(bundleID) { return true }
        if [.email, .workChat, .personalChat].contains(AppFamily.classify(bundleID: bundleID)) { return true }
        return bundleID.map { id in otherPeopleAppPrefixes.contains { id.hasPrefix($0) } } ?? false
    }

    func speedOptions(for profile: RefinementProfile) -> SpeedOptions {
        SpeedOptions(sendWithShift: settings.sendWithShift, flagHandling: settings.flagHandling,
                     identifiersHoldSend: settings.identifiersHoldSend,
                     sendsWhenUnconfirmed: settings.sendsWhenUnconfirmed,
                     showsFlagsAfterDictation: settings.showsFlagsAfterDictation,
                     reviewBeforePasting: profile.reviewBeforePasting,
                     ownRuleApps: profile.sendsAutomatically ? ownRuleApps(choosing: profile.id) : [])
    }

    /// Apps with their own rule for this profile while rules are on. A rule for a whole family
    /// names no app, so it allows nothing.
    private func ownRuleApps(choosing profileID: UUID) -> [String] {
        guard profiles.choosesProfileByApp else { return [] }
        return profiles.appRules.compactMap { rule in
            guard rule.profileID == profileID, case .app(let bundleID) = rule.match else { return nil }
            return bundleID
        }
    }

    /// The Edit shortcut always refines: a profile that skips refinement edits
    /// with Clean's instructions. Its own destination and send never apply.
    func editProfile(from profile: RefinementProfile) -> RefinementProfile {
        var edit = profile
        if !profile.usesLLM {
            edit = profiles.profiles.first { $0.id == RefinementProfile.cleanID }
                ?? RefinementProfile.defaultProfile(id: RefinementProfile.cleanID) ?? profile
            edit.speechModel = profile.speechModel
            edit.usesLLM = true
        }
        edit.output = nil
        edit.sendsAutomatically = false
        edit.reviewBeforePasting = false
        return edit
    }

    /// Decides the send for one delivered dictation. Pure, so every rule is tested.
    static func sendDecision(request: SendRequest?, delivered: TextDeliveryStatus, bundleID: String?,
                             flags: [DictationFlag], options: SpeedOptions, allowsReturn: Bool = true) -> SendDecision {
        guard let request, delivered != .notDelivered else { return .none }
        let unconfirmed = String(localized: "Pasted, not sent: this app can't confirm the paste.", bundle: .module)
        switch request {
        case .auto:
            // A message to a person cannot be taken back: only apps known to be for AI, or ones
            // the user chose, get Return. Any other app gets the paste alone (AD-360).
            guard !neverSendsAutomatically(in: bundleID) else { return .none }
            guard SpeedMetricsSnapshot.isAIDestination(bundleID) || options.hasOwnRule(for: bundleID) else {
                return .blocked(String(localized: "Pasted, not sent.", bundle: .module))
            }
            guard delivered == .delivered else { return .blocked(unconfirmed) }
        case .shift:
            if AppFamily.classify(bundleID: bundleID) == .email {
                return .blocked(String(localized: "Pasted, not sent: email apps don't send with Return.", bundle: .module))
            }
            if delivered == .sentUnverified, !options.sendsWhenUnconfirmed {
                return .blocked(unconfirmed)
            }
        }
        guard allowsReturn else {
            return .blocked(delivered == .delivered ? String(localized: "Pasted, not sent.", bundle: .module) : unconfirmed)
        }
        let holding = HighRiskFlags.holdingSend(flags)
        guard holding.isEmpty else { return .hold(holding) }
        return .send(window: request == .auto ? aiSendWindow : personSendWindow)
    }

    /// The recording window's text for flagged words, at most `maximumShown`.
    static func flagList(_ flags: [DictationFlag]) -> String {
        let shown = flags.prefix(HighRiskFlags.maximumShown).map { String(localized: "“\($0.snippet)”", bundle: .module) }
        let list = ListFormatter.localizedString(byJoining: Array(shown))
        let more = flags.count - shown.count
        return more > 0 ? String(localized: "\(list) and \(more) more", bundle: .module) : list
    }

    public static func heldNotice(_ flags: [DictationFlag], handling: FlagHandling) -> String {
        switch handling {
        case .showAndWait:
            String(localized: "Not sent. Check \(flagList(flags)), then press Return.", bundle: .module)
        case .pasteOnly:
            String(localized: "Pasted, not sent. Check the text, then press Return.", bundle: .module)
        }
    }

    /// The recording window's label while the Edit shortcut records.
    public static func editBadge(characters: Int) -> String {
        String(localized: "Edit · \(characters) characters", bundle: .module)
    }

    static func flagNotice(_ flags: [DictationFlag]) -> String {
        String(localized: "Check \(flagList(flags)).", bundle: .module)
    }

    // MARK: - Shift lock

    /// Watches Shift while recording. Each press toggles the lock; a Shift held
    /// when recording began counts only after it is released once.
    func startShiftMonitor(token: UUID, snapshot: RecordingSnapshot) {
        stopShiftMonitor()
        sendLocked = false
        guard snapshot.speed.sendWithShift, snapshot.request.intent == .dictate,
              !snapshot.request.triggerUsesShift, snapshot.output.target == .cursor,
              insertionEnabled, !settings.isOnboardingPractice else { return }
        var wasDown = modifierFlags() & Hotkey.maskShift != 0
        shiftMonitor = Task { @MainActor [weak self, clock] in
            while !Task.isCancelled {
                guard let self, self.isCurrent(token), self.isRecording else { return }
                let down = self.modifierFlags() & Hotkey.maskShift != 0
                if down && !wasDown {
                    self.sendLocked.toggle()
                    // What Shift changed is shown in the hint's place.
                    self.hideCancelHint()
                }
                wasDown = down
                await clock.sleep(0.03)
            }
        }
    }

    func stopShiftMonitor() {
        shiftMonitor?.cancel()
        shiftMonitor = nil
    }

    /// Esc keeps the pasted text and presses nothing, until the moment Return is pressed.
    public func cancelPendingSend() {
        guard isSendPending else { return }
        sendCancelled = true
    }

    /// Waits out the cancel window, then presses Return once in the original field. The send stays
    /// pending while Return waits for held keys, and stops being so in the step that presses it, so
    /// a cancel either stops Return or finds nothing to stop. Nil when it was cancelled.
    func performSend(window: Double, target: InsertionTarget?, stopRequested: TimeInterval?, token: UUID) async -> Bool? {
        isSendPending = true
        sendCancelled = unsentSession == token
        defer { isSendPending = false }
        let deadline = (stopRequested ?? clock.uptime()) + window
        // Esc that is still held from the recording decides first: held long enough it stops the
        // send, let go before it does not.
        while clock.uptime() < deadline || cancelHold != nil {
            guard !sendCancelled, isCurrent(token) else { return nil }
            await clock.sleep(0.02)
        }
        guard !sendCancelled, isCurrent(token) else { return nil }
        if let pressReturn {
            isSendPending = false
            return await pressReturn(target)
        }
        let isWithdrawn = { self.sendCancelled || !self.isCurrent(token) }
        let pressed = await inserter.pressReturn(target: target, isWithdrawn: isWithdrawn, willPress: { self.isSendPending = false })
        return !pressed && isWithdrawn() ? nil : pressed
    }

    // MARK: - Metrics

    /// A shortcut press arrived while an earlier dictation was still processing.
    func noteIgnoredPressMetric() {
        guard let metrics else { return }
        Task { await metrics.noteIgnoredPress() }
    }

    func noteAcceptedPress() {
        guard let metrics else { return }
        Task { await metrics.noteAcceptedPress() }
    }

    func noteCaptureMetric(ms: Int, microphone: MicrophonePreference) {
        guard let metrics else { return }
        Task.detached(priority: .utility) {
            let transport = SpeedMetricsStore.transport(for: microphone)
            await metrics.noteCapture(ms: ms, transport: transport)
        }
    }
}

#endif
