import GlyvoxCore
import SwiftUI
import UniformTypeIdentifiers

struct MediaDocumentCard<RecordingControls: View>: View {
    @Environment(AppContainer.self) private var container
    let document: TranscriptDocument
    let preview: String
    let recordingControls: RecordingControls
    let open: () -> Void
    var body: some View {
        Card(spacing: Theme.controlSpacing) {
            HStack {
                Text(document.title).appFont(.body, weight: .medium).lineLimit(1)
                Spacer()
                MediaDocumentStatus(document: document)
            }
            if !preview.isEmpty { Text(String(preview.prefix(500))).appFont(.body).lineLimit(4) }
            else if document.transcriptionComplete { Text("No speech detected.").supportingText() }
            MediaDocumentActions(document: document, open: open)
            recordingControls
        }
    }
}

/// Shared by the visual card and History's lightweight accessibility representation.
struct MediaDocumentStatus: View {
    @Environment(AppContainer.self) private var container
    let document: TranscriptDocument
    var body: some View {
        Text(container.media?.isBusy == true && container.media?.document?.id == document.id
             ? container.media?.activity ?? String(localized: "Processing")
             : document.stage == .completed ? String(localized: "Completed") : String(localized: "Ready to Resume")).supportingText()
    }
}
struct MediaDocumentActions: View {
    @Environment(AppContainer.self) private var container
    let document: TranscriptDocument
    let open: () -> Void
    var showsOpen = true
    @State private var actionIssue: String?
    private var active: Bool { container.media?.isBusy == true && container.media?.document?.id == document.id }
    var body: some View {
        if active {
            HStack {
                ProgressView(value: container.media?.progress).controlSize(.small)
                Button(container.media?.isSummarizing == true ? "Cancel" : "Pause") { container.media?.cancel() }.buttonStyle(SoftButtonStyle())
            }
        }
        if let actionIssue { Text(actionIssue).supportingText().textSelection(.enabled) }
        if let issue = document.issue { Text(issue).supportingText().lineLimit(3) }
        HStack {
            if let selection = document.configuration.dictation {
                Text(selection.model).supportingText()
            } else { Text(document.configuration.engine == .local ? "On This Mac" : "Soniox").supportingText() }
            Spacer()
            if document.stage != .completed && !active && document.recordingID != nil {
                MediaResumeButton(document: document)
                    .buttonStyle(SoftButtonStyle()).disabled(container.pipeline.isBusy)
            }
            if document.stage != .completed && !active && document.recordingID != nil && document.configuration.identifySpeakers && document.configuration.engine == .local {
                Button("Without Speakers") { container.media?.resume(id: document.id, withoutSpeakers: true) }
                    .buttonStyle(SoftButtonStyle()).disabled(container.pipeline.isBusy)
                    .help("Continue transcription without speaker detection")
            }
            if document.transcriptionComplete && document.stage != .completed && !active && document.remoteFileID == nil {
                Button("Keep Transcript") {
                    do { try container.media?.keepTranscript(id: document.id) }
                    catch { actionIssue = error.localizedDescription }
                }.buttonStyle(SoftButtonStyle()).disabled(container.pipeline.isBusy)
            }
            if showsOpen { Button("Open Transcript", action: open).buttonStyle(SoftButtonStyle()) }
        }
    }
}

struct MediaDocumentEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var document: TranscriptDocument
    @State private var playback = makeHistoryPlayback()
    @State private var audioURL: URL?
    @State private var duration: Double?
    @State private var page = 0
    @State private var dirty = false
    @State private var issue: String?
    @State private var confirmDelete = false
    @State private var showOriginal = false
    @State private var confirmClose = false
    @State private var summaryTemplate: MeetingSummaryTemplate?
    /// Loaded on appear and after saving; never read from the store in a view body.
    @State private var recentSpeakerNames: [String] = []
    @FocusState private var titleFocused: Bool
    init(initial: TranscriptDocument) { _document = State(initialValue: initial) }
    private static let pageSize = 100
    private var speakerIDs: [String] { Array(Set(document.turns.compactMap(\.speaker) + Array(document.speakerNames.keys))).sorted() }
    private var editable: Bool { !container.pipeline.isBusy && document.stage == .completed }
    private var processing: Bool { container.media?.document?.id == document.id && container.media?.isBusy == true }
    private var pageCount: Int { (document.turns.count + Self.pageSize - 1) / Self.pageSize }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding([.top, .horizontal], Theme.pagePadding)
                .padding(.bottom, Theme.controlSpacing)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
                    if let issue {
                        InlineNotice(issue) { Button("Dismiss") { self.issue = nil } }
                    }
                    if document.stage != .completed || processing {
                        Card(spacing: Theme.controlSpacing) { MediaDocumentActions(document: document, open: {}, showsOpen: false) }
                    } else if document.configuration.dictation != nil, let notice = document.issue {
                        Text(notice).supportingText().textSelection(.enabled)
                    }
                    if let summary = document.summary {
                        PageSection("Summary") {
                            if let template = document.summaryTemplate { Text(template.title).supportingText() }
                        } content: {
                            Card { Text(summary).appFont(.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).naturalAlignment(for: summary) }
                        }
                    }
                    if document.transcriptionComplete && document.configuration.dictation == nil { speakers }
                    transcript
                }
                .padding(.horizontal, Theme.pagePadding)
                .padding(.vertical, Theme.cardPadding)
            }
            footer
                .padding([.bottom, .horizontal], Theme.pagePadding)
                .padding(.top, Theme.controlSpacing)
        }
        .frame(width: 680, height: 580)
        .background { PageSurface(fallback: Theme.islandBackground) }
        .interactiveDismissDisabled(dirty)
        .onChange(of: document.title) { _, _ in dirty = true }
        .onChange(of: container.pipeline.isBusy) { _, busy in if busy { playback.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: .historyEntriesChanged)) { _ in
            guard !dirty, let saved = try? container.history?.document(id: document.id) else { return }
            document = saved
        }
        .onAppear {
            NotificationCenter.default.post(name: .mediaEditorOpened, object: nil)
            if let saved = try? container.history?.document(id: document.id) { document = saved }
            if let id = document.recordingID, let asset = try? container.history?.recording(id: id) {
                audioURL = container.history?.audioURL(for: asset); duration = asset.duration
            }
            loadRecentSpeakerNames()
        }
        // A sheet otherwise opens with the title as first responder and a blinking caret.
        .task { titleFocused = false }
        .onDisappear { playback.stop() }
        .confirmationDialog("Delete this transcript?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Transcript", role: .destructive) {
                Task {
                    do {
                        guard !container.pipeline.isBusy else { throw MediaError.busy }
                        try await container.media?.cleanRemote(documentID: document.id)
                        try container.history?.deleteDocument(id: document.id)
                        NotificationCenter.default.post(name: .historyEntriesChanged, object: nil); dismiss()
                    } catch { issue = error.localizedDescription }
                }
            }
        } message: { Text("The recording stays in Transcribe.") }
        .confirmationDialog("Summarize this transcript?", isPresented: Binding(get: { summaryTemplate != nil }, set: { if !$0 { summaryTemplate = nil } }),
                            titleVisibility: .visible, presenting: summaryTemplate) { template in
            Button(Self.createTitle(template)) {
                container.media?.summarize(id: document.id, configuration: container.settings.llm, template: template)
                dismiss()
            }
        } message: { _ in
            Text(document.summary == nil
                 ? String(localized: "Uses your selected refinement provider and may send transcript text to that service. Provider charges may apply. The original transcript is kept.")
                 : String(localized: "Uses your selected refinement provider and may send transcript text to that service. Provider charges may apply. Replaces the current summary; the original transcript is kept."))
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
        }
    }
    private var metadata: String {
        var parts = [document.createdAt.formatted(date: .abbreviated, time: .shortened)]
        if let duration { parts.append(HistoryRecordingControls.time(duration)) }
        parts.append(document.configuration.engine == .local ? document.configuration.selectedModelTitle : "Soniox")
        if document.configuration.dictation != nil { parts.append(MediaProcessingCopy.plain) }
        if document.configuration.usesSegmentTiming { parts.append(String(localized: "Segment timestamps")) }
        return parts.joined(separator: " · ")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.controlSpacing) {
            HStack(alignment: .top, spacing: Theme.controlSpacing) {
                VStack(alignment: .leading, spacing: 3) {
                    TextField("Title", text: $document.title)
                        .appFont(.title).textFieldStyle(.plain)
                        .focused($titleFocused).onSubmit { titleFocused = false }
                        .disabled(!editable).help("Rename transcript")
                        .accessibilityLabel("Transcript title")
                    Text(metadata).supportingText().lineLimit(1)
                }
                Button("Close") { if dirty { confirmClose = true } else { dismiss() } }
                    .buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                if audioURL != nil, document.recordingID != nil {
                    Button { togglePlayback() } label: {
                        Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 11)).frame(width: SoftControl.height, height: SoftControl.height)
                    }
                    .buttonStyle(SoftIconButtonStyle())
                    .help(playback.isPlaying ? "Pause recording" : "Play recording")
                    .accessibilityLabel(playback.isPlaying ? "Pause Recording" : "Play Recording")
                    if playback.recordingID != nil { MediaEditorClock(playback: playback) }
                }
                SoftSegmentedPicker("Transcript version", selection: $showOriginal, options: [(false, String(localized: "Edited")), (true, String(localized: "Original"))])
                Spacer(minLength: 0)
                Button("Copy") { copy() }.buttonStyle(SoftButtonStyle())
                SoftMenuButton(title: "Export") {
                    ForEach(document.configuration.dictation == nil ? TranscriptExport.Format.allCases : [.txt, .json], id: \.self) { format in Button(format.rawValue.uppercased() + "…") { export(format) } }
                } label: {
                    Text("Export  \(Image(systemName: "chevron.down"))")
                }
            }
        }
    }

    private var speakers: some View {
        PageSection("Speakers") {
            Button("Add Speaker") {
                let id = String((speakerIDs.compactMap(Int.init).max() ?? 0) + 1)
                document.setSpeakerName(TranscriptDocument.defaultSpeakerName(id), for: id); dirty = true
            }.buttonStyle(SoftButtonStyle()).disabled(!editable)
        } content: {
            if !speakerIDs.isEmpty {
                SettingsCard {
                    ForEach(speakerIDs, id: \.self) { id in
                        if id != speakerIDs.first { RowDivider() }
                        SettingRow(title: Self.speakerLabel(id)) {
                            HStack(spacing: 8) {
                                // One name per speaker ID renames every passage assigned to it.
                                TextField("Name", text: Binding(get: { document.speakerNames[id] ?? "" }, set: { document.setSpeakerName($0, for: id); dirty = true }))
                                    .softField().frame(width: Theme.fieldWidth).disabled(!editable)
                                    .accessibilityLabel(Text(Self.speakerNameLabel(id)))
                                recentNamesMenu(for: id)
                            }
                        }
                    }
                }
            }
            Text("Speaker labels are estimates. Assign each passage below to correct them. Saved names stay on this Mac as suggestions.")
                .supportingText().padding(.leading, Theme.sectionTitleLeadingInset)
        }
    }

    // Numeric speaker IDs format as numbers, in the interface's digits.
    private static func speakerLabel(_ id: String) -> LocalizedStringResource {
        if let number = Int(id) { return "Speaker \(number)" }
        return "Speaker \(id)"
    }

    private static func speakerNameLabel(_ id: String) -> LocalizedStringResource {
        if let number = Int(id) { return "Speaker \(number) name" }
        return "Speaker \(id) name"
    }

    private static func recentNamesLabel(_ id: String) -> LocalizedStringResource {
        if let number = Int(id) { return "Recent names for Speaker \(number)" }
        return "Recent names for Speaker \(id)"
    }

    private func recentNamesMenu(for id: String) -> some View {
        let suggestions = document.speakerNameSuggestions(recentSpeakerNames, for: id)
        return SoftMenuButton(title: Self.recentNamesLabel(id)) {
            ForEach(suggestions, id: \.self) { name in
                Button(name) { document.setSpeakerName(name, for: id); dirty = true }
            }
            if suggestions.isEmpty { Button("No Other Recent Names") {}.disabled(true) }
            if !recentSpeakerNames.isEmpty {
                Divider()
                Button("Forget Recent Names") { forgetRecentSpeakerNames() }
            }
        } label: {
            Text("Recent  \(Image(systemName: "chevron.down"))")
        }
        .disabled(!editable || recentSpeakerNames.isEmpty)
        .help(recentSpeakerNames.isEmpty ? String(localized: "Names you save appear here in later transcripts") : String(localized: "Use a recent name"))
    }

    private var transcript: some View {
        PageSection("Transcript") {
            if pageCount > 1 {
                HStack(spacing: 8) {
                    Text("Page \(page + 1) of \(pageCount)").supportingText().monospacedDigit()
                    Button { page -= 1 } label: { Image(systemName: "chevron.backward").frame(width: 12) }
                        .disabled(page == 0).accessibilityLabel("Previous Page")
                    Button { page += 1 } label: { Image(systemName: "chevron.forward").frame(width: 12) }
                        .disabled(page + 1 >= pageCount).accessibilityLabel("Next Page")
                }.buttonStyle(SoftButtonStyle())
            }
        } content: {
            if document.turns.isEmpty {
                Card { EmptyNote(document.transcriptionComplete ? "No speech was detected." : "Transcription has not finished yet.") }
            } else {
                Card(spacing: Theme.controlSpacing) {
                    let indices = Array(document.turns.indices.dropFirst(page * Self.pageSize).prefix(Self.pageSize))
                    ForEach(indices, id: \.self) { index in
                        if index != indices.first { RowDivider() }
                        turn(index)
                    }
                }
            }
        }
    }

    private func turn(_ index: Int) -> some View {
        let turn = document.turns[index]
        return VStack(alignment: .leading, spacing: 6) {
            if document.configuration.dictation == nil {
                HStack(spacing: 10) {
                    if showOriginal {
                        Text(document.speakerName(turn.originalSpeaker)).appFont(.detail, weight: .semibold)
                    } else {
                        Menu {
                            Button("Unknown Speaker") { document.turns[index].speaker = nil; dirty = true }
                            ForEach(speakerIDs, id: \.self) { id in
                                Button(document.speakerName(id)) { document.turns[index].speaker = id; dirty = true }
                            }
                        } label: {
                            Text("\(document.speakerName(turn.speaker)) \(Image(systemName: "chevron.down"))")
                                .appFont(.detail, weight: .semibold).contentShape(Rectangle())
                                .accessibilityLabel(Text(verbatim: document.speakerName(turn.speaker)))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(!editable)
                        .help("Assign speaker")
                    }
                    Button(HistoryRecordingControls.time(turn.start)) { seek(turn.start) }
                        .buttonStyle(.plain).appFont(.supporting).monospacedDigit().foregroundStyle(.secondary)
                        .disabled(audioURL == nil || !editable)
                        .help("Play from this timestamp")
                    Spacer(minLength: 0)
                    if turn.overlapping { Text("Overlapping speech").supportingText() }
                }
            }
            if showOriginal {
                Text(turn.originalText).appFont(.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .naturalAlignment(for: turn.originalText)
            } else {
                TextField("Transcript", text: Binding(get: { document.turns[index].text }, set: { document.turns[index].editedText = $0; dirty = true }), axis: .vertical)
                    .appFont(.body).textFieldStyle(.plain).disabled(!editable)
                    .accessibilityLabel(document.configuration.dictation == nil ? Text("Transcript at \(HistoryRecordingControls.time(turn.start))") : Text("Transcript"))
            }
        }
    }

    private var footer: some View {
        HStack(spacing: Theme.controlSpacing) {
            Button("Delete Transcript…", role: .destructive) { confirmDelete = true }
                .buttonStyle(SoftButtonStyle()).disabled(container.pipeline.isBusy)
            Spacer(minLength: 0)
            if dirty { Text("Unsaved changes").supportingText() }
            if container.settings.llm.kind != .none {
                SoftMenuButton(title: "Summarize") {
                    ForEach(MeetingSummaryTemplate.allCases) { template in
                        // Checked: the last template chosen, kept across transcripts and launches.
                        Toggle(Self.menuTitle(template), isOn: Binding(get: { container.settings.meetingSummaryTemplate == template },
                                                                        set: { _ in container.settings.meetingSummaryTemplate = template; summaryTemplate = template }))
                    }
                } label: {
                    Text("Summarize  \(Image(systemName: "chevron.down"))")
                }
                .disabled(!editable || dirty)
                .help(dirty ? "Save changes before summarizing" : "Create a summary with your refinement provider")
            }
            Button("Save Changes") { save() }.primaryButtonStyle().disabled(!dirty || !editable)
                .keyboardShortcut("s", modifiers: .command)
        }
    }

    private func togglePlayback() {
        guard let audioURL, let id = document.recordingID else { return }
        do { try playback.toggle(id: id, url: audioURL) } catch { issue = error.localizedDescription }
    }
    private func save() {
        do {
            guard let history = container.history else { throw MediaError.unavailable }
            document = try history.updateDocument(document); dirty = false
            NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
        } catch { issue = error.localizedDescription; return }
        // Suggestions are secondary: the transcript is already saved.
        do { try container.history?.rememberSpeakerNames(document.rememberableSpeakerNames) }
        catch { issue = String(localized: "Changes were saved, but speaker names could not be remembered:") + " " + error.localizedDescription }
        loadRecentSpeakerNames()
    }
    private func loadRecentSpeakerNames() {
        recentSpeakerNames = (try? container.history?.recentSpeakerNames()) ?? []
    }
    private func forgetRecentSpeakerNames() {
        do { try container.history?.forgetSpeakerNames(); recentSpeakerNames = [] }
        catch { issue = error.localizedDescription }
    }
    /// Whole phrases, so each language supplies its own ellipsis.
    private static func menuTitle(_ template: MeetingSummaryTemplate) -> String {
        switch template {
        case .brief: String(localized: "Brief Summary…")
        case .actionItems: String(localized: "Action Items…")
        case .decisions: String(localized: "Decisions & Follow-ups…")
        case .minutes: String(localized: "Meeting Minutes…")
        }
    }
    private static func createTitle(_ template: MeetingSummaryTemplate) -> String {
        switch template {
        case .brief: String(localized: "Create Brief Summary")
        case .actionItems: String(localized: "Create Action Items")
        case .decisions: String(localized: "Create Decisions & Follow-ups")
        case .minutes: String(localized: "Create Meeting Minutes")
        }
    }
    private func seek(_ time: Double) {
        guard let audioURL, let id = document.recordingID else { return }
        do {
            if playback.recordingID != id || !playback.isPlaying { try playback.toggle(id: id, url: audioURL) }
            playback.seek(to: time)
        } catch { issue = error.localizedDescription }
    }
    private func copy() {
        NSPasteboard.general.clearContents()
        let edited = document.configuration.dictation != nil ? document.text :
            document.turns.map { "\(document.speakerName($0.speaker)): \($0.text)" }.joined(separator: "\n\n")
        NSPasteboard.general.setString(showOriginal ? document.originalText : edited, forType: .string)
    }
    private func export(_ format: TranscriptExport.Format) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .plainText]
        panel.nameFieldStringValue = document.title.replacingOccurrences(of: "/", with: "-") + "." + format.rawValue
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let managed = container.dataDirectory.standardizedFileURL.resolvingSymlinksInPath().path
                let target = url.standardizedFileURL.resolvingSymlinksInPath().path
                guard target != managed, !target.hasPrefix(managed + "/") else { throw CocoaError(.fileWriteNoPermission) }
                try TranscriptExport.data(document, format: format, original: showOriginal).write(to: url, options: .atomic)
            } catch { issue = error.localizedDescription }
        }
    }
}
extension Notification.Name { static let mediaEditorOpened = Notification.Name("Glyvox.mediaEditorOpened") }

/// Only the clock observes playback time, so editing rows do not refresh while audio plays.
private struct MediaEditorClock: View {
    let playback: RecordingPlayback
    var body: some View {
        Text(verbatim: WritingDirection.leftToRight(String(localized: "\(HistoryRecordingControls.time(playback.currentTime)) / \(HistoryRecordingControls.time(playback.duration))")))
            .appFont(.supporting).monospacedDigit().foregroundStyle(.secondary).fixedSize()
    }
}
