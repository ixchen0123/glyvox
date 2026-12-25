import GlyvoxCore
import SwiftUI

extension AppContainer {
    /// The same conditions for the buttons in Settings and for a request from outside it.
    var canStartCleanup: Bool {
        dataAccessIssue == nil && !navigation.isConfirmingCleanup && !cleanup.blocksWork
            && !pipeline.isBusy && !pipeline.isSavingHistory && !downloads.isBusy
    }

    /// Opens Settings on the existing cleanup confirmation and deletes nothing itself.
    /// False when a cleanup cannot start now or another confirmation is open.
    @discardableResult
    func requestCleanup(_ scope: DataCleanupScope) -> Bool {
        guard canStartCleanup, navigation.requestedCleanup == nil else { return false }
        navigation.requestedCleanup = scope
        selectPage(.configuration)
        // Without the menu-bar label's window actions there is no window to open.
        if openWindowAction != nil { showMainWindow() }
        return true
    }
}

struct DataCleanupSettings: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.settingsSearch) private var search
    private var request: DataCleanupRequest { container.cleanupRequest }

    var body: some View {
        @Bindable var request = request
        PageSection("Data & reset") {
            SettingsCard {
                ForEach(Array(DataCleanupScope.allCases.enumerated()), id: \.element.id) { index, scope in
                    if index > 0 { RowDivider() }
                    SettingRow(title: scope == .reset ? "Start fresh" : shortTitle(scope), subtitle: subtitle(scope)) {
                        Button(actionTitle(scope)) { prepare(scope) }
                            .buttonStyle(SoftButtonStyle())
                            .disabled(request.isLoading || !container.canStartCleanup)
                            .accessibilityIdentifier("cleanup.\(scope.rawValue)")
                    }
                }
                if request.isLoading {
                    RowDivider()
                    ProgressView("Checking stored data…").controlSize(.small)
                }
                if let message = failure {
                    RowDivider()
                    NoticeRow(message) {
                        if let scope = request.retryScope(in: container) {
                            Button("Retry") { prepare(scope) }.buttonStyle(SoftButtonStyle())
                        }
                    }
                } else if let scope = container.cleanup.finishedScope, scope != .reset {
                    RowDivider()
                    Text("\(scope.title) completed.").supportingText()
                } else if container.cleanup.stopped != nil {
                    RowDivider()
                    Text("Cleanup stopped. What was not removed yet is still there.").supportingText()
                }
                if container.cleanup.notes.sonioxMayKeepAudio, container.cleanup.finishedScope != nil {
                    RowDivider()
                    RemoteCopyNotice()
                }
            }
        }
        .id(Self.sectionID)
        .onChange(of: container.navigation.requestedCleanup, initial: true) { _, scope in
            guard let scope else { return }
            container.navigation.requestedCleanup = nil
            guard container.canStartCleanup else { return }
            search?.reveal(Self.sectionID)
            prepare(scope)
        }
        .onChange(of: request.isConfirming) { _, confirming in
            if !confirming { container.navigation.isConfirmingCleanup = false }
        }
        .onDisappear { request.cancel(in: container) }
        .alert(confirmationTitle, isPresented: $request.isConfirming) {
            Button("Cancel", role: .cancel) { request.cancel(in: container) }
            Button(request.scope?.title ?? String(localized: "Remove"), role: .destructive) {
                Task { await request.confirm(in: container) }
            }
        } message: { Text(confirmationMessage) }
    }

    private var failure: String? {
        if let error = request.error { return error }
        guard let error = container.cleanup.error else { return nil }
        return container.cleanup.refusedScope == nil ? error
            : FailureText.sentences(error, String(localized: "Nothing on this Mac was deleted."))
    }

    /// Whole phrases, so each language supplies its own ellipsis and question mark.
    private func actionTitle(_ scope: DataCleanupScope) -> String {
        switch scope {
        case .history: String(localized: "Remove History…")
        case .audio: String(localized: "Remove Audio Files…")
        case .historyAndAudio: String(localized: "Remove History and Audio Files…")
        case .reset: String(localized: "Reset App…")
        }
    }
    private var confirmationTitle: String {
        switch request.scope {
        case .history: String(localized: "Remove History?")
        case .audio: String(localized: "Remove Audio Files?")
        case .historyAndAudio: String(localized: "Remove History and Audio Files?")
        case .reset: String(localized: "Reset App?")
        case nil: String(localized: "Remove Data?")
        }
    }
    private func shortTitle(_ scope: DataCleanupScope) -> LocalizedStringResource {
        switch scope {
        case .history: "History"
        case .audio: "Audio files"
        case .historyAndAudio: "History and audio"
        case .reset: "App reset"
        }
    }
    private func subtitle(_ scope: DataCleanupScope) -> LocalizedStringResource {
        switch scope {
        case .history: "Deletes dictations and transcripts; recordings stay"
        case .audio: "Deletes saved audio; transcripts stay"
        case .historyAndAudio: "Deletes dictations, transcripts and audio; settings and models stay"
        case .reset: "Clears app data and setup"
        }
    }
    private var confirmationMessage: String {
        guard let selection = request.scope, let preview = request.preview else { return "" }
        let bytes = selection == .reset ? preview.managedBytes : preview.audioBytes
        let formatter = ByteCountFormatter()
        formatter.allowsNonnumericFormatting = false // "0 KB", not "Zero KB", in English
        let size = formatter.string(fromByteCount: bytes)
        var parts = [selection.explanation]
        if preview.countsAvailable && selection.removesHistory { parts.append(preview.historyCounts) }
        if preview.countsAvailable && selection.removesAudio { parts.append(preview.recordingCount == 1 ? String(localized: "1 recording; approximately \(size) of managed files.") : String(localized: "\(preview.recordingCount) recordings; approximately \(size) of managed files.")) }
        if let note = preview.missingRecordingsNote(for: selection) ?? preview.unfinishedAudioNote(for: selection) { parts.append(note) }
        if !preview.countsAvailable { parts.append(String(localized: "History counts are unavailable. Approximately \(size) of managed files will be removed.")) }
        if selection == .reset {
            parts.append(String(localized: "System Settings may still list old Glyvox permissions. You need to remove those yourself."))
            #if DEBUG
            // For developers only: a Debug build shares its data with the installed app.
            parts.append("Debug build: Glyvox and Debug share local data and provider keys. Preferences for Glyvox, Debug and legacy Transcribar will be reset. Permission target: \(Bundle.main.bundleIdentifier ?? "Glyvox").")
            #endif
        }
        parts.append(String(localized: "External original media and exported copies stay. This cannot be undone."))
        return parts.joined(separator: "\n\n")
    }
    private static let sectionID = "settings.data-cleanup"

    private func prepare(_ scope: DataCleanupScope) {
        Task { await request.ask(scope, in: container) }
    }
}

extension CleanupPreview {
    /// Dictations and transcripts apart: people who only transcribe files have no dictation (AD-365).
    var historyCounts: String {
        guard historyCount > 0 else { return String(localized: "No saved dictations or transcripts.") }
        var parts: [String] = []
        if dictationCount > 0 {
            parts.append(dictationCount == 1 ? String(localized: "1 saved dictation.") : String(localized: "\(dictationCount) saved dictations."))
        }
        if transcriptCount > 0 {
            parts.append(transcriptCount == 1 ? String(localized: "1 saved transcript.") : String(localized: "\(transcriptCount) saved transcripts."))
        }
        // A number stays with what it counts where the question wraps.
        return FailureText.sentences(parts.map(\.nonbreaking))
    }

    /// The size covers more than the recordings it is shown beside: "0 recordings" can still hold audio (AD-365).
    func unfinishedAudioNote(for scope: DataCleanupScope) -> String? {
        guard scope.removesAudio, scope != .reset, countsAvailable, unfinishedAudioBytes > 0 else { return nil }
        return String(localized: "The size includes interrupted recordings and files Transcribe has not finished.")
    }

    /// Remove History says that recordings stay, so it also says when there are none.
    func missingRecordingsNote(for scope: DataCleanupScope) -> String? {
        scope == .history && countsAvailable && recordingCount == 0 ? String(localized: "No saved recordings.") : nil
    }
}

/// The provider may keep audio of a transcript whose IDs could not be read (AD-319). Soniox is
/// the only provider Transcribe uploads files to.
struct RemoteCopyNotice: View {
    /// https://soniox.com/docs/stt/async/limits-and-quotas, checked 2026-12-24.
    private static let daysKept = 30
    private static let console = ASRProviderKind.soniox.preset?.consoleURL
    static var message: String {
        String(localized: "Soniox may still keep the audio of a transcript Glyvox could not read. It deletes stored files after \(daysKept) days. To delete them sooner, open your project at \(console?.host() ?? "soniox.com").")
    }
    var body: some View {
        NoticeRow(Self.message) {
            Button("Open Soniox") { if let url = Self.console { NSWorkspace.shared.open(url) } }
        }
    }
}

struct DataCleanupProgress: View {
    @Environment(AppContainer.self) private var container
    @State private var showsProviderRepair = false
    private func names(_ steps: [String]) -> String {
        let labels = ["pending": String(localized: "recovery data"), "history": String(localized: "saved data"),
                      "transcriptionQueue": String(localized: "queued files"), "meetingDrafts": String(localized: "interrupted recordings"),
                      "cloudCopies": String(localized: "copies at speech providers"),
                      "models": String(localized: "model unload"), "files": String(localized: "app files"),
                      "caches": String(localized: "caches"), "keys": String(localized: "provider keys"),
                      "settings": String(localized: "preferences"), "loginItem": String(localized: "login item"),
                      "permissions": String(localized: "permissions")]
        return steps.compactMap { labels[$0] }
            .joined(separator: String(localized: "ListSeparator", defaultValue: ", ", comment: "Between items in a list"))
    }
    @ViewBuilder private func remaining(_ scope: DataCleanupScope, after completed: [String]) -> some View {
        // Unloading models removes no data.
        let steps = scope.stepIDs.filter { !completed.contains($0) && $0 != "models" }
        if !steps.isEmpty { Text("Still to remove: \(names(steps)).").supportingText() }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.controlSpacing) {
            Text(container.dataAccessIssue != nil ? String(localized: "Data Unavailable") :
                 container.cleanup.finishedScope == .reset ? String(localized: "App Reset Complete")
                 : container.cleanup.needsReopening ? String(localized: "App Reset Stopped")
                 : container.cleanup.pendingScope?.title ?? String(localized: "Removing Data"))
                .appFont(.title)
            if let issue = container.dataAccessIssue {
                Text(issue).textSelection(.enabled)
            } else if container.cleanup.isRunning {
                ProgressView(container.cleanup.currentStep ?? String(localized: "Preparing…")).controlSize(.small)
                Text("Keep Glyvox open until this finishes.").supportingText()
            } else if container.cleanup.finishedScope == .reset {
                Text("App data and setup are cleared. Reopen Glyvox to start again.")
                Text("macOS may keep old Glyvox entries. Remove them with the minus button in System Settings.").supportingText()
            } else if container.cleanup.needsReopening {
                Text("What was already removed stays removed. Quit Glyvox, then open it again.")
                remaining(.reset, after: container.cleanup.stopped?.completedSteps ?? [])
            } else {
                Text(container.cleanup.error ?? String(localized: "Finish or stop the interrupted cleanup before starting new work."))
                    .textSelection(.enabled)
                if !container.cleanup.completedSteps.isEmpty {
                    Text("Completed: \(names(container.cleanup.completedSteps)). Retry continues the same cleanup.").supportingText()
                }
                if let scope = container.cleanup.pendingScope { remaining(scope, after: container.cleanup.completedSteps) }
                let references = container.cleanupRecoveryKeyReferences
                if !references.isEmpty {
                    Button(showsProviderRepair ? "Hide Provider Access" : "Repair Provider Access") {
                        showsProviderRepair.toggle()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityIdentifier("cleanup.repair-provider-access")
                    // APIKeyField loads its saved value when mounted. Recovery
                    // must remain an explicit action, even on a failed journal.
                    if showsProviderRepair {
                        SettingsCard {
                            Text("Save the Soniox key used to upload these files, or allow access to it, then retry cleanup.")
                                .supportingText()
                            ForEach(Array(references.enumerated()), id: \.element) { index, reference in
                                if index > 0 { RowDivider() }
                                if references.count > 1 { Text(reference).supportingText() }
                                APIKeyField(account: reference)
                                    .id(reference)
                                    .accessibilityIdentifier("cleanup.provider-access.\(reference)")
                            }
                        }
                    }
                }
            }
            if container.dataAccessIssue == nil, !container.cleanup.isRunning, container.cleanup.notes.sonioxMayKeepAudio {
                SettingsCard { RemoteCopyNotice() }
            }
            if container.cleanup.needsReopening {
                ForEach(container.cleanup.notes.copiesLeft, id: \.self) { Text($0).supportingText().textSelection(.enabled) }
            }
            if container.dataAccessIssue == nil, container.cleanup.canStop {
                HStack(spacing: Theme.controlSpacing) {
                    Text("Stop Cleanup keeps what is not removed yet. You can remove it later in Settings.").supportingText()
                    Spacer(minLength: 0)
                    Button("Stop Cleanup") { container.stopCleanup() }.buttonStyle(SoftButtonStyle())
                }
            }
            HStack {
                if container.cleanup.pendingScope == .reset || container.cleanup.finishedScope == .reset {
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
                    }.buttonStyle(SoftButtonStyle())
                }
                Spacer()
                if !container.cleanup.isRunning {
                    Button("Quit Glyvox") { NSApp.terminate(nil) }.buttonStyle(SoftButtonStyle())
                    if let scope = container.cleanup.pendingScope {
                        Button("Retry") { Task { await container.performCleanup(scope) } }
                            .primaryButtonStyle()
                    }
                }
            }
        }
        .padding(Theme.pagePadding)
        .frame(width: 510)
        .background { PageSurface() }
        .onChange(of: container.cleanupRecoveryKeyReferences) { _, _ in showsProviderRepair = false }
        .background(DataCleanupSheetWindow(isRunning: container.cleanup.isRunning))
    }
}
