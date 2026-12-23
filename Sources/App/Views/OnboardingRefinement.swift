import Accessibility
import AppKit
import GlyvoxCore
import SwiftUI

/// Subscription CLIs refinement can use, Claude Code first: it can start while the
/// user is still speaking, which Codex cannot.
enum SubscriptionTools {
    static let all: [LLMProviderKind] = [.claudeCode, .codex]

    /// Looks for the executables only; a login can't be known without asking the tool.
    /// Renders and isolated runs never see this Mac's own tools: renders inject them
    /// with `GLYVOX_RENDER_CLI_TOOLS=claudeCode,codex`.
    static func installed(_ llm: LLMConfig) -> [LLMProviderKind] {
        if RenderMode.isActive || RenderMode.excludesCredentials {
            let injected = RenderMode.value("CLI_TOOLS")?.split(separator: ",").map(String.init) ?? []
            return all.filter { injected.contains($0.rawValue) }
        }
        return all.filter { kind in
            var config = llm
            config.select(kind)
            return config.cliExecutable != nil
        }
    }
}

/// The sample setup sends before it saves a subscription choice (AD-244). Until a good
/// answer arrives the saved refinement stays as it was: a tool that cannot answer would
/// otherwise delay every dictation until it failed.
@MainActor @Observable
final class OnboardingRefinementTrial {
    enum Phase: Equatable {
        case idle
        case checking(LLMProviderKind)
        case failed(LLMProviderKind, RefinementTrial.Failure)
        /// Answered and saved while this step was open.
        case confirmed(LLMProviderKind)
    }

    private(set) var phase: Phase
    @ObservationIgnored private var task: Task<Void, Never>?

    init(phase: Phase = .idle) { self.phase = phase }

    /// One request per press. Nothing repeats it.
    func start(_ kind: LLMProviderKind, in container: AppContainer, using trial: RefinementTrial) {
        if case .checking = phase { return }
        let before = container.settings.llm
        var config = before
        config.select(kind)
        let request = RefinementSample.request(for: container)
        phase = .checking(kind)
        container.refinementTrial = self
        task = Task { [weak self] in
            let next: Phase
            do {
                _ = try await trial.run(config, request: request)
                next = .confirmed(kind)
            } catch {
                next = .failed(kind, error as? RefinementTrial.Failure ?? .unavailable)
            }
            // Cancelling happens on this actor too, so nothing can slip in after this.
            guard let self, !Task.isCancelled else { return }
            task = nil
            // A choice made elsewhere meanwhile, such as in the menu bar, stays.
            guard container.settings.llm == before else { phase = .idle; return }
            if case .confirmed = next { container.settings.chooseRefinement(kind) }
            phase = next
        }
    }

    /// Back to the choice, with nothing saved.
    func cancel() {
        guard case .checking = phase else { return }
        reset()
    }

    func reset() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    /// Tests wait for the request that is running.
    func finished() async { await task?.value }
}

extension OnboardingRefinementTrial.Phase {
    /// `GLYVOX_RENDER_REFINEMENT_TRIAL=checking|confirmed|<failure>` for the first injected tool.
    static var rendered: Self {
        guard let value = RenderMode.value("REFINEMENT_TRIAL") else { return .idle }
        let kind = SubscriptionTools.installed(LLMConfig()).first ?? .claudeCode
        switch value {
        case "checking": return .checking(kind)
        case "confirmed": return .confirmed(kind)
        default: return RefinementTrial.Failure(rawValue: value).map { .failed(kind, $0) } ?? .idle
        }
    }
}

/// Setup's refinement choice, offered after practice so the user has just seen the raw
/// transcript. It recommends one way that works right now: on-device Apple Intelligence,
/// else an installed subscription tool. The other ways sit behind one line. Nothing here
/// asks for a key, a download or a prompt; keys stay in Models.
struct OnboardingRefinementChoice: View {
    @Environment(AppContainer.self) private var container
    let finish: () -> Bool
    @State private var availability = AppleIntelligenceSetup.availability
    @State private var trial = OnboardingRefinementTrial(phase: .rendered)
    @State private var showsOthers = RenderMode.value("SETUP_EXPANDED") == "1"

    private enum Way: Hashable {
        case appleIntelligence
        case tool(LLMProviderKind)
        /// No tool found: says what to prepare.
        case subscription
        case key
    }

    private var llm: LLMConfig { container.settings.llm }
    private var available: Bool { availability == .available }
    /// The speech language Apple Intelligence cannot write, by name. Setup then
    /// explains it and offers the other ways instead of the one-click choice.
    private var unsupportedLanguage: String? { AppleIntelligenceSetup.unsupportedLanguageName(for: container.speechConfig) }
    private var offersAppleIntelligence: Bool { available && unsupportedLanguage == nil }
    /// The saved active profile, not practice's temporary override. A profile that
    /// skips refinement, such as Verbatim, keeps the transcript whatever provider is set.
    private var profile: RefinementProfile { container.profiles.activeProfile }
    private var keepsExactWords: Bool { !profile.usesLLM }
    /// Measured off the main actor, and again whenever Glyvox becomes active.
    private var tools: [LLMProviderKind] { container.setupFacts.values(for: container.setupFactsInputs).subscriptionTools }

    /// Nothing is chosen yet and the profile refines: the only case with offers.
    private var offers: Bool { llm.kind == .none && !keepsExactWords }
    private var phase: OnboardingRefinementTrial.Phase {
        switch trial.phase {
        case .confirmed(let kind): llm.kind == kind && !keepsExactWords ? trial.phase : .idle
        default: offers ? trial.phase : .idle
        }
    }
    private var recommendedTool: LLMProviderKind? { offersAppleIntelligence ? nil : tools.first }

    private var otherWays: [Way] {
        guard offers else { return [] }
        switch phase {
        case .checking, .confirmed: return []
        case .failed(let kind, _):
            return (offersAppleIntelligence ? [Way.appleIntelligence] : []) + tools.filter { $0 != kind }.map(Way.tool) + [.key]
        case .idle:
            let rest = tools.filter { $0 != recommendedTool }
            return (tools.isEmpty ? [Way.subscription] : rest.map(Way.tool)) + [.key]
        }
    }

    /// With nothing to press above them, the other ways are the card.
    private var othersAreTheCard: Bool {
        phase == .idle && !offersAppleIntelligence && tools.isEmpty && availability != .notEnabled
    }

    var body: some View {
        SettingsCard {
            HStack(spacing: Theme.controlSpacing) {
                mark.frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).appFont(.body, weight: .medium).fixedSize(horizontal: false, vertical: true)
                    Text(detail).supportingText().fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.refinement")
                Spacer(minLength: Theme.controlSpacing)
                action
            }
            if !otherWays.isEmpty {
                RowDivider()
                if othersAreTheCard {
                    otherRows
                } else {
                    DisclosureGroup(isExpanded: $showsOthers) {
                        otherRows.padding(.top, Theme.controlSpacing)
                    } label: {
                        Text(othersLabel).accessibilityIdentifier("onboarding.refinement-others")
                    }
                    .settingsDisclosure()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Someone who turns Apple Intelligence on in System Settings comes back to the choice.
            availability = AppleIntelligenceSetup.availability
        }
        .onChange(of: trial.phase) { _, phase in
            switch phase {
            // The card changes while VoiceOver may be elsewhere.
            case .failed, .confirmed: AccessibilityNotification.Announcement("\(title). \(detail)").post()
            case .idle, .checking: break
            }
        }
        // Start Using Glyvox during a check, or closing the window, keeps refinement off.
        .onDisappear { trial.cancel() }
    }

    @ViewBuilder private var mark: some View {
        switch phase {
        case .checking: ProgressView().controlSize(.small).accessibilityHidden(true)
        case .failed: StatusDot(.attention)
        case .confirmed: StatusDot(.ok)
        case .idle:
            Image(systemName: "sparkles")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background { NeumorphicSurface(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), inset: true, depth: 1.5) }
        }
    }

    // MARK: Copy

    private var title: String {
        switch phase {
        case .checking(let kind): return String(localized: "Checking \(kind.shortTitle)…")
        case .confirmed(let kind): return String(localized: "Your words are tidied by \(kind.shortTitle)")
        case .failed(let kind, let failure):
            let name = kind.shortTitle
            switch failure {
            case .signedOut: return String(localized: "\(name) isn’t signed in")
            case .limitReached: return String(localized: "\(name) has reached its usage limit")
            case .offline: return String(localized: "No internet connection")
            case .timedOut: return String(localized: "\(name) took too long to respond")
            case .unavailable: return String(localized: "\(name) isn’t available right now")
            }
        case .idle: break
        }
        if keepsExactWords {
            return profile.name.isEmpty ? String(localized: "This profile keeps your exact words")
                : String(localized: "\(profile.displayName) keeps your exact words")
        }
        switch llm.kind {
        case .none:
            if offersAppleIntelligence { return String(localized: "Tidy your words with Apple Intelligence") }
            if let recommendedTool { return String(localized: "Tidy your words with \(recommendedTool.shortTitle)") }
            return String(localized: "Let AI tidy your words")
        case .appleIntelligence: return String(localized: "Apple Intelligence tidies your words")
        case _ where llm.needsModel:
            return String(localized: "Choose a model to tidy your words with \(llm.providerDisplayName)")
        default: return String(localized: "Your words are tidied by \(llm.providerDisplayName)")
        }
    }

    private var detail: String {
        switch phase {
        case .checking: return String(localized: "This sends a sample, not your words. It can take up to a minute.")
        case .confirmed: return String(localized: "Checked and working. You can change or turn this off in Models.")
        case .failed(let kind, let failure):
            let name = kind.shortTitle
            switch failure {
            case .signedOut:
                let account = kind == .codex ? "ChatGPT" : "Claude"
                return String(localized: "Sign in to \(name) with your \(account) account, then come back and retry.")
            case .limitReached: return String(localized: "Try again later, or use another option.")
            case .offline: return String(localized: "\(name) needs the internet. Connect, then retry.")
            case .timedOut: return String(localized: "Check your connection and retry, or use another option.")
            case .unavailable: return String(localized: "Open \(name), make sure it’s signed in and working, then retry.")
            }
        case .idle: break
        }
        if keepsExactWords {
            switch llm.kind {
            case .none where offersAppleIntelligence:
                return String(localized: "This profile skips tidying. Apple Intelligence can tidy your words in profiles that use refinement, on this Mac with no API key.")
            case .none:
                return String(localized: "This profile skips tidying. To tidy words, set up refinement in Models and use a profile that refines.")
            case .appleIntelligence:
                return String(localized: "This profile skips tidying. Apple Intelligence tidies your words in profiles that use refinement.")
            default:
                return String(localized: "This profile skips tidying. \(llm.providerDisplayName) tidies your words in profiles that use refinement.")
            }
        }
        switch llm.kind {
        case .none:
            if offersAppleIntelligence { return appleIntelligenceDetail }
            if let recommendedTool { return toolDetail(recommendedTool) }
            if available, let unsupportedLanguage {
                return String(localized: "Apple Intelligence can’t write \(unsupportedLanguage) yet. You can set up another way to tidy your words in Models.")
            }
            switch availability {
            case .notEnabled: return String(localized: "Turn on Apple Intelligence in System Settings, then come back here.")
            case .deviceNotEligible: return String(localized: "This Mac can’t run Apple Intelligence. You can use one of these instead.")
            default: return AppleIntelligenceSetup.explanation(availability)
            }
        case .appleIntelligence:
            if !available { return AppleIntelligenceSetup.explanation(availability) }
            if let unsupportedLanguage {
                return String(localized: "Apple Intelligence can’t write \(unsupportedLanguage) yet, so your words may stay as you said them. You can change this in Models.")
            }
            return String(localized: "On this Mac. You can change or turn this off in Models.")
        default: return String(localized: "You can change this in Models.")
        }
    }

    private var appleIntelligenceDetail: String {
        String(localized: "Removes filler words and fixes punctuation. It runs on this Mac, with no API key or download.")
    }

    /// Where the words go, before anything is pressed.
    private func toolDetail(_ kind: LLMProviderKind) -> String {
        let company = kind == .codex ? "OpenAI" : "Anthropic"
        return String(localized: "Your words are sent to \(company) and count toward your usage. A sample is sent first to check it works.")
    }

    /// Names a way that works, never one that was not found.
    private var othersLabel: String {
        if otherWays.contains(.appleIntelligence) { return String(localized: "Or use Apple Intelligence or an API key") }
        for case .tool(let kind) in otherWays { return String(localized: "Or use \(kind.shortTitle) (installed) or an API key") }
        if otherWays.contains(.subscription) { return String(localized: "Or use a Claude or ChatGPT subscription, or an API key") }
        return String(localized: "Or use an API key")
    }

    // MARK: Actions

    @ViewBuilder private var action: some View {
        switch phase {
        case .checking:
            Button("Cancel") { trial.cancel() }
                .buttonStyle(SoftButtonStyle())
                .accessibilityIdentifier("onboarding.refinement-cancel")
        case .failed(let kind, _):
            Button("Retry") { check(kind) }
                .buttonStyle(SoftButtonStyle())
                .accessibilityIdentifier("onboarding.refinement-retry")
        case .confirmed: turnOffButton
        case .idle: idleAction
        }
    }

    @ViewBuilder private var idleAction: some View {
        switch llm.kind {
        case .none where offers:
            if offersAppleIntelligence {
                Button("Use Apple Intelligence") { choose(.appleIntelligence) }
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityIdentifier("onboarding.use-apple-intelligence")
            } else if let recommendedTool {
                Button("Use \(recommendedTool.shortTitle)") { check(recommendedTool) }
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityIdentifier("onboarding.use-\(recommendedTool.rawValue)")
            } else if availability == .notEnabled {
                openSystemSettingsButton
            }
        case .appleIntelligence where !keepsExactWords && availability == .notEnabled: openSystemSettingsButton
        case .none where offersAppleIntelligence:
            Button("Use Apple Intelligence") { choose(.appleIntelligence) }
                .buttonStyle(SoftButtonStyle())
                .accessibilityIdentifier("onboarding.use-apple-intelligence")
        case .appleIntelligence: turnOffButton
        default: openModelsButton
        }
    }

    private var turnOffButton: some View {
        Button("Turn Off") { choose(.none) }
            .buttonStyle(SoftButtonStyle())
            .accessibilityIdentifier("onboarding.refinement-off")
    }

    /// Setup stays open; returning to Glyvox checks availability again.
    private var openSystemSettingsButton: some View {
        Button("Open System Settings") { AppleIntelligenceSetup.openSystemSettings() }
            .buttonStyle(SoftButtonStyle())
            .accessibilityIdentifier("onboarding.open-apple-intelligence-settings")
    }

    private var openModelsButton: some View {
        Button("Open Models") {
            guard finish() else { return }
            container.navigation.openRefinement()
        }
        .buttonStyle(SoftButtonStyle())
        .accessibilityIdentifier("onboarding.refinement-models")
    }

    private var otherRows: some View {
        VStack(spacing: Theme.controlSpacing) {
            ForEach(Array(otherWays.enumerated()), id: \.element) { index, way in
                if index > 0 { RowDivider() }
                row(way)
            }
        }
    }

    @ViewBuilder private func row(_ way: Way) -> some View {
        switch way {
        case .appleIntelligence:
            SettingRow(title: .verbatim(LLMProviderKind.appleIntelligence.shortTitle), detail: appleIntelligenceDetail) {
                Button("Use") { choose(.appleIntelligence) }
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityLabel("Use Apple Intelligence")
                    .accessibilityIdentifier("onboarding.use-apple-intelligence")
            }
        case .tool(let kind):
            SettingRow(title: .verbatim(kind.shortTitle), detail: toolDetail(kind)) {
                Button("Use") { check(kind) }
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityLabel("Use \(kind.shortTitle)")
                    .accessibilityIdentifier("onboarding.use-\(kind.rawValue)")
            }
        case .subscription:
            SettingRow(title: "Claude or ChatGPT subscription",
                       subtitle: "Install and sign in to Claude Code or Codex on this Mac, then come back here.") { EmptyView() }
        case .key:
            SettingRow(title: "API key", subtitle: "Choose a service and add your key in Models. Your words are sent to that service.") {
                openModelsButton
            }
        }
    }

    private func choose(_ kind: LLMProviderKind) {
        trial.reset()
        container.settings.chooseRefinement(kind)
    }

    private func check(_ kind: LLMProviderKind) {
        // Renders and fixtures never start a tool.
        guard !RenderMode.isActive else { return }
        showsOthers = false
        trial.start(kind, in: container, using: RefinementTrial(factory: container.factory))
    }
}
