import GlyvoxCore
import AppKit
import AVFoundation
import SwiftUI

struct HomePage: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var period: Period = .all
    @State private var overview: HistoryStore.Overview = .empty
    @State private var hasLoadedOverview = false
    @State private var recent: [DictationRecord] = []
    @State private var stages: StageStatistics = .empty
    @State private var showsStatus = false
    @State private var historyReadError: String?
    /// False when History failed to read or could not be opened.
    @State private var historyAvailable = true

    enum Period: String, CaseIterable, Identifiable {
        case all, week, today
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return String(localized: "All time")
            case .week: return String(localized: "Last \(7) days")
            case .today: return String(localized: "Today")
            }
        }
        /// The period inside a label such as "Saved %@", cased as that language writes it there.
        var phrase: String {
            switch self {
            case .all: return String(localized: "HomePeriodPhraseAll", defaultValue: "all time",
                                     comment: "Inside “Saved %@” and “%@ dictations · %@”; lower case where the language needs it")
            case .week: return String(localized: "HomePeriodPhraseWeek", defaultValue: "last 7 days",
                                      comment: "Inside “Saved %@” and “%@ dictations · %@”; lower case where the language needs it")
            case .today: return String(localized: "HomePeriodPhraseToday", defaultValue: "today",
                                       comment: "Inside “Saved %@” and “%@ dictations · %@”; lower case where the language needs it")
            }
        }
        var days: Int? {
            switch self {
            case .all: return nil
            case .week: return 7
            case .today: return 1
            }
        }
    }

    var body: some View {
        PageScaffold(.home) {
            // The hero is Home's identity and always leads; a setup problem still
            // opens the readiness card directly beneath it.
            HomeHero(overview: overview, periodPhrase: period.phrase, hotkey: container.settings.hotkey,
                     behavior: container.settings.hotkeyBehavior, triggerDelayMilliseconds: container.settings.triggerDelayMilliseconds,
                     canDictate: setupIssues == 0, content: historyContent)

            DictationRecovery()
            if let historyReadError { StorageNotice(message: historyReadError, actionTitle: "Reload History") { Task { await reload() } } }
            ModelRetirementNotices()
            readinessCard

            if !overview.topApps.isEmpty {
                PageSection(LocalizedStringResource("HomeSummaryHeading", defaultValue: "Summary",
                                                comment: "Home section of dictation statistics, not a text summary")) { summaryCard }
            }

            if !stages.isEmpty {
                PageSection("Dictation timing") { HomeStageCard(stats: stages) }
            }

            PageSection("Recent") {
                Button("View All") { container.navigation.page = .history }
                    .buttonStyle(.link)
            } content: {
                recentCard
            }
        } accessory: {
            SoftPicker("Statistics period", selection: $period,
                       width: SoftPickerWidth.fitting(Period.allCases.map(\.title), minimum: 100)) {
                ForEach(Period.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("home.period")
        }
        // Also when History opens late or a failed save works later (AD-354).
        .task(id: Shown(period: period, revision: container.pipeline.historyRevision)) { await reload() }
        // The time saved appears once older dictations are counted (AD-293).
        .task(id: overview.stats.hasTypedCharacters) {
            guard !overview.stats.hasTypedCharacters, let counting = container.typedCharactersTask else { return }
            await counting.value
            guard !Task.isCancelled else { return }
            await reload()
        }
        .refreshesSetupCredentials(container)
    }

    /// What the numbers on the page were read for.
    private struct Shown: Equatable { let period: Period, revision: Int }

    private var historyContent: HomeHistoryContent {
        HomeHistoryContent(loaded: hasLoadedOverview, available: historyAvailable,
                           hasDictations: !recent.isEmpty || !overview.pulses.isEmpty)
    }

    private var isFirstRun: Bool { historyContent == .firstDictation }

    // MARK: Readiness

    private var readiness: SetupReadiness { container.readiness }
    private var setupIssues: Int { readiness.issueCount }
    private var outputReady: Bool { readiness.outputReady }
    private var microphoneReady: Bool { readiness.microphoneReady }
    private var speechTone: StatusDot.Tone { readiness.speechTone }
    private var refinementTone: StatusDot.Tone { readiness.refinementTone }
    private var speechLanguageIssue: String? { readiness.speechLanguageIssue }

    private var pipelineSummary: String {
        let llm = container.settings.llm
        let speech = container.speechConfig.displayName
        guard llm.kind != .none, container.effectiveProfile.usesLLM else { return String(localized: "\(speech) · no refinement") }
        // The pipeline reads in the interface's direction: the arrow points from speech to
        // refinement, and isolated names keep the separators between them in place.
        return [WritingDirection.isolated(speech), pipelineArrow, WritingDirection.isolated(llm.displayName), "·",
                WritingDirection.isolated(profileSummary)].joined(separator: " ")
    }

    private var pipelineArrow: String { layoutDirection == .rightToLeft ? "←" : "→" }

    /// The chosen profile, noting app rules that choose another one (AD-080).
    private var profileSummary: String {
        let name = container.effectiveProfile.displayName
        let profiles = container.profiles
        guard profiles.choosesProfileByApp, !profiles.appRules.isEmpty, !container.settings.isOnboardingPractice else { return name }
        return String(localized: "\(name), or by app", comment: "Home summary: the chosen profile, unless an app rule chooses another")
    }

    /// Exact identifiers stay available on hover for diagnosis.
    private var pipelineHelp: String {
        let llm = container.settings.llm
        let speech = String(localized: "Speech: \(container.speechConfig.engineLabel)")
        guard llm.kind != .none, container.effectiveProfile.usesLLM else { return speech }
        return speech + "\n" + String(localized: "Refinement: \(llm.kind == .appleIntelligence ? llm.displayName : llm.engineLabel)")
    }

    private var readinessCard: some View {
        let issues = setupIssues
        let expanded = showsStatus || issues > 0 || isFirstRun
        return Card(spacing: Theme.controlSpacing) {
            HStack(spacing: Theme.controlSpacing) {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) { showsStatus.toggle() }
                } label: {
                    HStack(spacing: Theme.controlSpacing) {
                        StatusDot(ok: issues == 0)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(readiness.summary)
                                .appFont(.body, weight: .medium)
                            // A separator stays at the end of the line it follows when the summary wraps.
                            Text(pipelineSummary.replacingOccurrences(of: " · ", with: "\u{00A0}· ")
                                .replacingOccurrences(of: " \(pipelineArrow) ", with: "\u{00A0}\(pipelineArrow) "))
                                .supportingText()
                                .accessibilityIdentifier("home.pipeline-summary")
                                // Long model and host names wrap instead of losing
                                // their middle, at every text size.
                                .fixedSize(horizontal: false, vertical: true)
                                .help(pipelineHelp)
                        }
                        Spacer(minLength: Theme.controlSpacing)
                        if issues == 0 {
                            KeyCapsSentenceView(ShortcutCopy.shortcutHint(container.settings.hotkeyBehavior.gesture(
                                                    triggerDelayMilliseconds: container.settings.triggerDelayMilliseconds)),
                                                spokenKeys: OnboardingKeyNames.spoken(container.settings.hotkey)) {
                                KeyCaps(hotkey: container.settings.hotkey)
                            }
                            .appFont(.detail).foregroundStyle(.secondary)
                            .fixedSize()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(issues == 0)
                .accessibilityHint(issues == 0 ? (expanded ? "Hide setup details" : "Show setup details") : "")
                if readiness.guidedStep != nil {
                    Button("Finish Setup") { container.finishSetup() }
                        .primaryButtonStyle().fixedSize()
                        .disabled(container.pipeline.isBusy)
                        .accessibilityIdentifier("home.finish-setup")
                }
            }

            if expanded {
                RowDivider()
                healthRows
                if Self.invitesFirstDictation(isFirstRun: isFirstRun, issues: issues) {
                    Text(container.settings.outputDestination == .script
                         ? "Use your shortcut. Results go to your script and History."
                         : "Place your cursor, then use your shortcut to dictate.")
                        .supportingText()
                }
            }
        }
    }

    /// Never beside a setup step that is still missing: the shortcut would not dictate yet.
    static func invitesFirstDictation(isFirstRun: Bool, issues: Int) -> Bool { isFirstRun && issues == 0 }

    private var accessibilityDetail: String {
        switch container.permissions.accessibility {
        case .full: String(localized: "Allowed")
        case .someApps: String(localized: AccessibilityInstructions.partialSummary)
        case .none: String(localized: "Allow text insertion in System Settings")
        }
    }

    @ViewBuilder private var healthRows: some View {
        // Pipeline blockers lead: they refuse the shortcut even when setup is complete.
        if readiness.recordingsBlocked {
            HealthRow(ok: false, title: "Waiting recordings", detail: readiness.recordingsDetail) {}
            RowDivider()
        }
        HealthRow(ok: container.hotkeys.isActive, title: "Shortcut", detail: container.hotkeys.statusText) {
            if container.hotkeys.needsAccessibility {
                Button("Set Up…") { container.openAccessibilitySettings() }.buttonStyle(SoftButtonStyle())
            } else if container.hotkeys.needsReopen {
                Button("Reopen Glyvox") { AppRelaunch.request() }.buttonStyle(SoftButtonStyle())
            } else {
                Button("Change") { container.navigation.page = .configuration }.buttonStyle(SoftButtonStyle())
            }
        }
        RowDivider()
        if container.settings.outputDestination == .script {
            HealthRow(tone: readiness.scriptTone, title: "Script output", detail: readiness.scriptDetail) {
                Button("Configure") { container.navigation.page = .configuration }.buttonStyle(SoftButtonStyle())
            }
        } else {
            HealthRow(
                ok: container.permissions.accessibilityGranted,
                title: AccessibilityPage.current.title,
                detail: accessibilityDetail
            ) {
                if !container.permissions.accessibilityGranted {
                    AccessibilityPermissionActions()
                }
            }
        }
        RowDivider()
        HealthRow(ok: microphoneReady, title: "Microphone", detail: readiness.microphoneDetail) {
            if !microphoneReady {
                Button(container.permissions.microphone == .notDetermined ? "Allow Microphone" : "Microphone Settings") {
                    if container.permissions.microphone == .notDetermined {
                        Task { await container.permissions.requestMicrophone() }
                    } else { container.navigation.page = .configuration }
                }.buttonStyle(SoftButtonStyle())
            }
        }
        RowDivider()
        HealthRow(tone: speechTone, title: "Speech", detail: readiness.speechDetail) {
            if speechTone == .attention {
                if container.effectiveProfile.speechModel?.unavailableReason != nil {
                    Button("Profiles") { container.navigation.page = .profiles }
                        .buttonStyle(SoftButtonStyle())
                } else if readiness.speechNeedsModel {
                    Button("Open Models") { container.navigation.page = .models }
                        .buttonStyle(SoftButtonStyle())
                } else if speechLanguageIssue != nil {
                    Button("Language Settings") { container.navigation.page = .models }
                        .buttonStyle(SoftButtonStyle())
                        .accessibilityIdentifier("home.speech-language-action")
                } else if let download = readiness.speechDownload {
                    speechDownloadAction(download)
                } else if container.speechConfig.kind.isLocal, readiness.speechInstalled {
                    Button("Load Model") { container.models.loadSpeechModel() }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(container.pipeline.isBusy || container.engineStatus.state(for: container.speechConfig.engineID) == .loading)
                } else {
                    Button(readiness.speechNeedsKey ? "Add API Key" : container.speechConfig.kind.isLocal ? "Get Model" : "Open Models") {
                        container.navigation.page = .models
                    }.buttonStyle(SoftButtonStyle())
                }
            } else if readiness.speechLoadsOnDemand {
                // Optional: dictation loads it anyway; this only saves the first wait.
                Button("Load Model") { container.models.loadSpeechModel() }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(container.pipeline.isBusy)
                    .help("Load now instead of when you start dictating")
            }
        }
        RowDivider()
        HealthRow(tone: refinementTone, title: "Refinement", detail: readiness.refinementDetail) {
            if refinementTone == .attention {
                Button(readiness.refinementNeedsKey ? "Add API Key" : "Open Models") { container.navigation.openRefinement() }
                    .buttonStyle(SoftButtonStyle())
            } else if container.settings.llm.kind == .none {
                // Off is a valid choice; turning it on starts with a provider, not a profile.
                Button("Open Models") { container.navigation.openRefinement() }
                    .buttonStyle(SoftButtonStyle())
            } else {
                Button("Profiles") { container.navigation.page = .profiles }.buttonStyle(SoftButtonStyle())
            }
        }
        // A profile an app rule chooses can need its own model, key or refinement.
        if let issue = readiness.appRuleIssues.first?.issue {
            RowDivider()
            HealthRow(ok: false, title: "App rules", detail: readiness.appRuleDetail) {
                appRuleAction(issue)
            }
        }
    }

    @ViewBuilder private func speechDownloadAction(_ download: ModelDownloadState) -> some View {
        switch download {
        case .failed(_, canRetry: false):
            Button("Choose Another Model") { container.navigation.page = .models }.buttonStyle(SoftButtonStyle())
        case .failed:
            Button("Retry") { container.downloadSpeechModel() }.buttonStyle(SoftButtonStyle())
        case .paused:
            Button("Resume") { container.downloadSpeechModel() }.buttonStyle(SoftButtonStyle())
        case .active:
            EmptyView()
        }
    }

    /// The setup action Home already offers for the same problem on the Speech
    /// or Refinement row.
    @ViewBuilder private func appRuleAction(_ issue: AppRuleSetupIssue) -> some View {
        switch issue {
        case .speechModelUnavailable:
            Button("Profiles") { container.navigation.page = .profiles }.buttonStyle(SoftButtonStyle())
        case .speechLanguage:
            Button("Language Settings") { container.navigation.page = .models }.buttonStyle(SoftButtonStyle())
        case .speechModelMissing:
            Button("Get Model") { container.navigation.page = .models }.buttonStyle(SoftButtonStyle())
        case .speechModelNotChosen:
            if readiness.appRuleIssues.first?.setup.profile.speechModel == nil {
                Button("Open Models") { container.navigation.page = .models }.buttonStyle(SoftButtonStyle())
            } else {
                Button("Profiles") { container.navigation.page = .profiles }.buttonStyle(SoftButtonStyle())
            }
        case .speechKeyMissing:
            Button("Add API Key") { container.navigation.page = .models }.buttonStyle(SoftButtonStyle())
        case .speechEndpoint, .refinement:
            Button("Open Models") { container.navigation.page = .models }.buttonStyle(SoftButtonStyle())
        case .speechCatalogue:
            EmptyView()
        }
    }

    // MARK: Summary

    private var summaryCard: some View {
        Card(spacing: Theme.controlSpacing) {
            ForEach(overview.topApps, id: \.name) { share in
                AppShareRow(share: share, fraction: overview.stats.words > 0 ? Double(share.words) / Double(overview.stats.words) : 0)
            }
            RowDivider()
            HStack(alignment: .top, spacing: Theme.controlSpacing) {
                SummaryFact(value: overview.streakDays == 1 ? String(localized: "1 day") : String(localized: "\(overview.streakDays.formatted()) days"), label: "Streak")
                SummaryFact(value: overview.stats.dictations.formatted(), label: "Dictations")
                SummaryFact(value: overview.activeDays.formatted(), label: "Active days")
                SummaryFact(value: String(localized: "\(overview.longestWords.formatted()) words"), label: "Longest dictation")
            }
        }
    }

    // MARK: Recent

    private var recentCard: some View {
        Card(spacing: Theme.controlSpacing) {
            if !historyAvailable {
                // An unreadable History is not an empty one.
                EmptyNote("History could not be read.")
            } else if recent.isEmpty {
                EmptyNote("No dictations yet.")
            } else {
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, record in
                    if index > 0 { RowDivider() }
                    RecentRow(record: record)
                }
            }
        }
    }

    private func reload() async {
        // Renders can show the first-run state without touching the user's history.
        if RenderMode.isActive {
            if let error = RenderMode.historyError {
                historyReadError = FailureText.because(String(localized: "History could not be read."), error)
                historyAvailable = false
                hasLoadedOverview = true
                return
            }
            let empty = RenderMode.value("EMPTY_HISTORY") != nil
            overview = empty ? .empty : (try? container.history?.overview(days: period.days, calendarDay: period == .today)) ?? .empty
            stages = empty ? .empty : (try? container.history?.stageStatistics(days: period.days, calendarDay: period == .today)) ?? .empty
            recent = empty ? [] : (try? container.history?.recent(limit: 3)) ?? []
            hasLoadedOverview = true
            return
        }
        guard let history = container.history else {
            historyAvailable = false
            hasLoadedOverview = true
            return
        }
        let days = period.days
        let calendarDay = period == .today
        // Off the main actor: the overview reads every row.
        let result = await Task.detached {
            Result { (try history.overview(days: days, calendarDay: calendarDay), try history.recent(limit: 3),
                      try history.stageStatistics(days: days, calendarDay: calendarDay)) }
        }.value
        guard !Task.isCancelled else { return }
        let next: HistoryStore.Overview
        let latest: [DictationRecord]
        let nextStages: StageStatistics
        switch result {
        case .success(let values):
            (next, latest, nextStages) = values
            historyReadError = nil
            historyAvailable = true
        case .failure(let error):
            historyReadError = FailureText.because(String(localized: "History could not be read."), error)
            historyAvailable = false
            hasLoadedOverview = true
            return
        }
        if hasLoadedOverview {
            recent = latest
            stages = nextStages
            // Reduce Motion: new bars and values appear in place.
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.6)) { overview = next }
        } else {
            // Commit real bars before their entrance. Animating the replacement
            // of the five placeholder bars raced the hero's startup animation.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                recent = latest
                stages = nextStages
                overview = next
                hasLoadedOverview = true
            }
        }
    }
}

struct HealthRow<Trailing: View>: View {
    let tone: StatusDot.Tone
    let title: LocalizedStringResource
    let detail: String
    @ViewBuilder var trailing: Trailing

    init(ok: Bool, title: LocalizedStringResource, detail: String, @ViewBuilder trailing: () -> Trailing) {
        self.init(tone: ok ? .ok : .attention, title: title, detail: detail, trailing: trailing)
    }

    init(tone: StatusDot.Tone, title: LocalizedStringResource, detail: String, @ViewBuilder trailing: () -> Trailing) {
        self.tone = tone
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: Theme.controlSpacing) {
            StatusDot(tone)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).appFont(.body, weight: .medium)
                Text(detail).supportingText()
            }
            Spacer(minLength: Theme.controlSpacing)
            trailing
        }
        .accessibilityElement(children: .contain)
        // Identifiers stay English so fixtures work in every language.
        .accessibilityIdentifier("readiness.\(title.key.lowercased())")
    }
}

/// An app's share of the words dictated in the period.
struct AppShareRow: View {
    let share: HistoryStore.Overview.AppShare
    let fraction: Double
    /// Name and count columns grow with the text size; the track takes what remains.
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(spacing: Theme.controlSpacing) {
            AppIcon(bundleId: share.bundleId, size: 20)
            Text(share.name)
                .appFont(.body, weight: .medium)
                .lineLimit(1)
                .frame(width: 116 * scale, alignment: .leading)
            NeumorphicUsageTrack(fraction: fraction)
            Text("\(share.words.formatted()) words")
                .appFont(.detail).monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 88 * scale, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(share.name), \(share.words) words, \(Int((fraction * 100).rounded())) percent")
        .accessibilityAddTraits(.isStaticText)
    }
}

struct SummaryFact: View {
    let value: String
    let label: LocalizedStringResource
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .appFont(.statistic, weight: .semibold, design: .rounded)
                .monospacedDigit()
                .contentTransition(.numericText())
                // A number and its unit stay on one line in every language.
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).appFont(.annotation).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct RecentRow: View {
    let record: DictationRecord

    var body: some View {
        HStack(alignment: .top, spacing: Theme.controlSpacing) {
            AppIcon(bundleId: record.appBundleId, size: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.finalText).appFont(.body).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .naturalAlignment(for: record.finalText)
                // One run of text, so every separator has the same spacing in each language.
                Text(metadata)
                    .appFont(.supporting)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.controlSpacing)
            Text(timeLabel)
                .appFont(.annotation).monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    /// App, profile and processing time, joined as in History.
    private var metadata: String {
        var parts = record.appName.map { [$0] } ?? []
        parts.append(RefinementProfile.displayName(forSavedName: record.mode))
        parts.append(DurationLabel.milliseconds(record.asrMs + record.llmMs))
        return parts.joined(separator: " · ")
    }

    private var timeLabel: String {
        Calendar.current.isDateInToday(record.createdAt)
            ? ClockTime.time(record.createdAt)
            : record.createdAt.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// The icon of the app a dictation went into, or a neutral tile when it is unknown.
struct AppIcon: View {
    let bundleId: String?
    var size: CGFloat = 20

    var body: some View {
        Group {
            if let image = Self.icon(for: bundleId) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                    .overlay(
                        Image(systemName: "text.cursor")
                            .font(.system(size: size * 0.45, weight: .medium))
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor private static func icon(for bundleId: String?) -> NSImage? {
        guard let bundleId else { return nil }
        if let cached = cache[bundleId] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleId] = image
        return image
    }
}

#if DEBUG
#Preview("Home") {
    HomePage()
        .environment(PreviewData.container)
        .frame(width: 760, height: 1000)
}
#endif
