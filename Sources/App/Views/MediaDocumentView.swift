import GlyvoxCore
import SwiftUI
import UniformTypeIdentifiers

extension TranscriptDocument {
    // Use the host view's existing audio check. A user may have cleared the
    // edited text of a passage even when recognition succeeded.
    func noSpeechMessage(audioAvailable: Bool, fallback: LocalizedStringResource = "No speech detected.") -> String {
        guard configuration.dictation != nil, stage == .completed, transcriptionComplete,
              turns.isEmpty, words.isEmpty, recordingID?.isEmpty == false, audioAvailable else {
            return String(localized: fallback)
        }
        return String(localized: "No speech detected. If the recording is quiet, try “\(MediaProcessingCopy.timed)” with a local model.")
    }
}

struct MediaDocumentCard<RecordingControls: View>: View {
    @Environment(AppContainer.self) private var container
    let document: TranscriptDocument
    let title: String
    let preview: String
    let audioAvailable: Bool
    let recordingControls: RecordingControls
    let open: () -> Void
    var body: some View {
        Card(spacing: Theme.controlSpacing) {
            HStack {
                Text(title).appFont(.body, weight: .medium).lineLimit(1)
                Spacer()
                MediaDocumentStatus(document: document)
            }
            if !preview.isEmpty { Text(String(preview.prefix(500))).appFont(.body).lineLimit(4) }
            else if document.transcriptionComplete {
                Text(document.noSpeechMessage(audioAvailable: audioAvailable)).supportingText()
            }
            MediaDocumentActions(document: document, open: open)
            recordingControls
        }
    }
}

/// Shared by the visual card and History's lightweight accessibility representation.
struct MediaDocumentStatus: View {
    @Environment(AppContainer.self) private var container
    let document: TranscriptDocument
    private var status: String {
        if container.media?.isBusy == true && container.media?.document?.id == document.id {
            return container.media?.activity ?? String(localized: "Processing")
        }
        if container.queueOwns(document) { return container.queueActivity(document)?.label ?? String(localized: "In queue") }
        if container.navigation.drafts.isEdited(transcript: document.id) { return String(localized: "Unsaved changes") }
        if document.stage == .completed { return String(localized: "Completed") }
        return document.stage == .failed ? document.stage.title : String(localized: "Paused")
    }
    var body: some View { Text(status).supportingText() }
}
struct MediaDocumentActions: View {
    @Environment(AppContainer.self) private var container
    let document: TranscriptDocument
    let open: () -> Void
    var showsOpen = true
    @State private var actionIssue: String?
    @State private var audioAvailable: Bool?
    @State private var refresh = 0
    private struct AudioCheck: Equatable {
        let recordingID: String?
        let refresh: Int
    }
    private var active: Bool { container.media?.isBusy == true && container.media?.document?.id == document.id }
    @ViewBuilder private func time(_ seconds: Double?) -> some View {
        if let text = TranscriptionProgressText.time(seconds) { Text(verbatim: text).monospacedDigit().supportingText().fixedSize() }
    }
    var body: some View {
        // Its own card in Transcribe cancels, resumes and retries a queued file.
        let queued = container.queueOwns(document)
        if active {
            HStack {
                ProgressView(value: container.media?.isRefining == true ? nil : container.media?.progress).controlSize(.small)
                    .accessibilityLabel(Text(verbatim: container.media?.activity ?? ""))
                time(container.media?.secondsRemaining)
                Button(container.media?.isSummarizing == true ? "Cancel" : "Pause") { container.media?.cancel() }.buttonStyle(SoftButtonStyle())
            }
        }
        if let actionIssue { Text(actionIssue).supportingText().textSelection(.enabled) }
        if queued, let activity = container.queueActivity(document) {
            HStack {
                ProgressView(value: activity.progress).controlSize(.small).accessibilityLabel(Text(verbatim: activity.label))
                time(activity.secondsRemaining)
            }
        }
        let needsAudio = document.stage != .completed && !active && !queued
        let recordingID = needsAudio ? document.recordingID : nil
        if needsAudio && (recordingID == nil || audioAvailable == false) {
            HStack {
                Text("Audio file unavailable").supportingText()
                if recordingID != nil {
                    Button("Refresh") { refresh += 1 }.buttonStyle(SoftButtonStyle())
                }
            }
        } else if !queued, let issue = document.issue, !needsAudio || audioAvailable == true {
            Text(issue).supportingText().lineLimit(3)
        }
        if !active, !queued, let notice = document.gapNotice { Text(notice).supportingText() }
        HStack {
            if let selection = document.configuration.dictation {
                Text(selection.model).supportingText()
            } else { Text(document.configuration.engine == .local ? "On this Mac" : "Soniox").supportingText() }
            Spacer()
            if recordingID != nil && audioAvailable == true {
                MediaResumeButton(document: document)
                    .buttonStyle(SoftButtonStyle()).disabled(container.pipeline.isBusy)
                    .help("Ready to Resume")
                if container.experiments[.speakerIdentification] && document.configuration.identifySpeakers && document.configuration.engine == .local {
                    Button("Without Speakers") { container.media?.resume(id: document.id, withoutSpeakers: true) }
                        .buttonStyle(SoftButtonStyle()).disabled(container.pipeline.isBusy)
                        .help("Continue transcription without speaker detection")
                }
            }
            if document.transcriptionComplete && document.stage != .completed && !active && !queued && document.remoteFileID == nil {
                Button("Keep Transcript") {
                    do { try container.media?.keepTranscript(id: document.id) }
                    catch { actionIssue = FailureText.sentences(String(localized: "Changes could not be saved."), FailureText.reason(error)) }
                }.buttonStyle(SoftButtonStyle()).disabled(container.pipeline.isBusy)
            }
            if queued, !showsOpen { MediaDocumentStatus(document: document) }
            if showsOpen { Button("Open Transcript", action: open).buttonStyle(SoftButtonStyle()) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .historyEntriesChanged)) { _ in
            if recordingID != nil { refresh += 1 }
        }
        .task(id: AudioCheck(recordingID: recordingID, refresh: refresh)) {
            guard let recordingID, let history = container.history else { audioAvailable = nil; return }
            // The file may have moved since History loaded. Keep disk access out of body.
            let available = await Task.detached {
                guard let asset = try? history.recording(id: recordingID) else { return false }
                return history.audioURL(for: asset) != nil
            }.value
            if !Task.isCancelled { audioAvailable = available }
        }
    }
}

/// Shared by the name fields and every visible passage, including paginated transcripts.
struct SpeakerRoster {
    let ids: [String]
    private let labels: [String: String]
    private let counts: [String: Int]

    init(_ document: TranscriptDocument) {
        guard document.configuration.dictation == nil else {
            ids = []
            labels = [:]
            counts = [:]
            return
        }
        var totals: [String: Int] = [:]
        var all = Set(document.editableSpeakerIDs)
        for turn in document.turns {
            if let id = turn.speaker { totals[id, default: 0] += 1 }
            // Do not recycle a detected ID after moving its last passage.
            if let id = turn.originalSpeaker, !id.isEmpty, id != SpeakerInterval.unassigned { all.insert(id) }
        }
        counts = totals
        ids = all.sorted()
        labels = Dictionary(uniqueKeysWithValues: ids.map { id in
            let label = TranscriptDocument.defaultSpeakerName(id)
            let name = document.givenSpeakerName(id)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (id, name.map { "\(label) · \($0)" } ?? label)
        })
    }

    func label(_ id: String?) -> String {
        id.flatMap { labels[$0] } ?? TranscriptDocument.unknownSpeakerName
    }

    func batchCount(for id: String) -> Int? {
        guard ids.count > 1, labels[id] != nil, let count = counts[id], count > 1 else { return nil }
        return count
    }

    var nextID: String? {
        let used = Set(ids.compactMap(Int.init))
        let highest = max(0, used.max() ?? 0)
        if highest < Int.max { return String(highest + 1) }
        return (1...Int.max).first { !used.contains($0) }.map { String($0) }
    }
}

/// A single in-memory undo. Never restore the entire document over later edits.
struct SpeakerReassignment {
    let source: String
    let destination: String
    private var affected: Set<Int>
    var count: Int { affected.count }

    static func apply(from source: String, to destination: String, expectedCount: Int,
                      in document: inout TranscriptDocument) -> Self? {
        guard document.stage == .completed, document.transcriptionComplete, document.configuration.dictation == nil,
              source != destination else { return nil }
        let roster = SpeakerRoster(document)
        guard roster.batchCount(for: source) == expectedCount, roster.ids.contains(destination) else { return nil }
        var affected = Set<Int>()
        for i in document.turns.indices where document.turns[i].speaker == source {
            affected.insert(document.turns[i].id)
            document.turns[i].speaker = destination
        }
        return Self(source: source, destination: destination, affected: affected)
    }

    mutating func exclude(_ turnID: Int) {
        // Even a subsequent manual change back to the batch target takes precedence.
        affected.remove(turnID)
    }

    func undo(in document: inout TranscriptDocument) {
        for i in document.turns.indices where affected.contains(document.turns[i].id)
            && document.turns[i].speaker == destination {
            document.turns[i].speaker = source
        }
    }
}

struct MediaDocumentEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    /// The version on disk. Changes wait in `drafts`, which outlive this view.
    @State private var saved: TranscriptDocument
    @State private var playback = makeHistoryPlayback()
    /// Tells whether somebody named the recording. Nil once its audio is gone.
    @State private var asset: RecordingAsset?
    @State private var titleField = TranscriptTitleField()
    @State private var audioURL: URL?
    @State private var duration: Double?
    @State private var page = 0
    /// It was read from History once; an example in a render never was.
    @State private var wasFound = false
    @State private var isDeleted = false
    /// A field that loses the focus reports its text again, which must not bring back what was given up.
    @State private var isClosing = false
    @State private var issue: String?
    @State private var confirmDelete = false
    @State private var deletionMessage = ""
    @State private var showOriginal = false
    @State private var confirmClose = false
    @State private var summaryTemplate: MeetingSummaryTemplate?
    /// Loaded on appear and after saving; never read from the store in a view body.
    @State private var recentSpeakerNames: [String] = []
    @FocusState private var titleFocused: Bool
    init(initial: TranscriptDocument) { _saved = State(initialValue: initial) }
    private var drafts: EditingDrafts { container.navigation.drafts }
    private var draft: TranscriptDraft? { drafts.transcripts[saved.id] }
    private var document: TranscriptDocument { draft?.document ?? saved }
    private var dirty: Bool { draft != nil }
    private static let pageSize = 100
    private var canAssign: Bool {
        editable && !processing && !showOriginal && document.transcriptionComplete && document.configuration.dictation == nil
    }
    private var editable: Bool { !container.pipeline.isBusy && document.stage == .completed && !container.queueOwns(document) }
    private var processing: Bool { container.media?.document?.id == document.id && container.media?.isBusy == true }
    private var pageCount: Int { (document.passages.count + Self.pageSize - 1) / Self.pageSize }

    var body: some View {
        let roster = SpeakerRoster(document)
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding([.top, .horizontal], Theme.pagePadding)
                .padding(.bottom, Theme.controlSpacing)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
                    if isDeleted, let message = TranscriptDraftError.deleted.errorDescription {
                        InlineNotice(message) { Button("Copy") { copy() } }
                    } else if let conflicts = draft?.conflicts, let first = conflicts.first {
                        InlineNotice("The saved version of “\(conflicts.count == 1 ? name(of: first) : RecordingTitle.localized.text(saved.title, asset: asset))” changed while you were editing. Saving replaces it.") {
                            Button("Load Saved Version") { drafts.loadSavedTranscript(saved.id) }
                        }
                    }
                    if let issue {
                        InlineNotice(issue) { Button("Dismiss") { self.issue = nil } }
                    }
                    if document.stage != .completed || processing {
                        Card(spacing: Theme.controlSpacing) { MediaDocumentActions(document: document, open: {}, showsOpen: false) }
                    } else if document.configuration.dictation != nil, let notice = document.issue {
                        Text(notice).supportingText().textSelection(.enabled)
                    }
                    if !processing, let notice = document.gapNotice { Text(notice).supportingText().textSelection(.enabled) }
                    if let summary = document.summary {
                        PageSection("Summary") {
                            if let template = document.summaryTemplate { Text(template.title).supportingText() }
                        } content: {
                            Card { Text(summary).appFont(.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).naturalAlignment(for: summary) }
                        }
                    }
                    if document.transcriptionComplete && document.configuration.dictation == nil { speakers(roster) }
                    transcript(roster)
                }
                .padding(.horizontal, Theme.pagePadding)
                .padding(.vertical, Theme.cardPadding)
            }
            if let reassignment = draft?.reassignment, !showOriginal {
                undoRow(reassignment)
                    .padding(.horizontal, Theme.pagePadding)
            }
            footer
                .padding([.bottom, .horizontal], Theme.pagePadding)
                .padding(.top, Theme.controlSpacing)
        }
        .frame(width: 680, height: RenderMode.value("HEIGHT").flatMap(Double.init) ?? 580)
        .background { PageSurface() }
        .allowsQuitting()
        .interactiveDismissDisabled(dirty)
        .onChange(of: container.pipeline.isBusy) { _, busy in if busy { playback.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: .historyEntriesChanged)) { _ in readSaved() }
        .onAppear {
            NotificationCenter.default.post(name: .mediaEditorOpened, object: nil)
            readSaved()
            #if DEBUG
            if RenderMode.isActive, RenderMode.value("MEDIA_REASSIGN") == "1", !dirty {
                edit { $1 = SpeakerReassignment.apply(from: "2", to: "1", expectedCount: 2, in: &$0) }
            }
            #endif
            if let id = document.recordingID, let asset = try? container.history?.recording(id: id) {
                self.asset = asset
                audioURL = container.history?.audioURL(for: asset); duration = asset.duration
            }
            loadRecentSpeakerNames()
        }
        // A sheet otherwise opens with the title as first responder and a blinking caret.
        .task { titleFocused = false }
        .onDisappear {
            playback.stop()
            // Nothing lists a deleted transcript, so its text could not be reached again.
            if isDeleted { drafts.discardTranscript(saved.id) }
        }
        .confirmationDialog("Delete this transcript?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Transcript", role: .destructive) {
                Task {
                    do {
                        try await container.deleteTranscript(document)
                        close()
                    } catch { issue = FailureText.sentences(String(localized: "The transcript could not be deleted."), FailureText.reason(error)) }
                }
            }
        } message: { Text(verbatim: deletionMessage) }
        .confirmationDialog("Summarize this transcript?", isPresented: Binding(get: { summaryTemplate != nil }, set: { if !$0 { summaryTemplate = nil } }),
                            titleVisibility: .visible, presenting: summaryTemplate) { template in
            Button(Self.createTitle(template)) {
                container.media?.summarize(id: document.id, configuration: container.settings.llm, template: template)
                close()
            }
        } message: { _ in
            Text(document.summary == nil
                 ? String(localized: "Uses your selected refinement provider and may send transcript text to that service. Provider charges may apply. The original transcript is kept.")
                 : String(localized: "Uses your selected refinement provider and may send transcript text to that service. Provider charges may apply. Replaces the current summary; the original transcript is kept."))
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) {
                drafts.discardTranscript(saved.id)
                close()
            }
        }
    }
    private func close() {
        isClosing = true
        dismiss()
    }
    /// After a change made elsewhere. What was typed here stays on top of it.
    private func readSaved() {
        guard !isClosing, let history = container.history else { return }
        do {
            guard let found = try history.document(id: saved.id) else {
                guard wasFound else { return }
                isDeleted = true
                if !dirty { close() }
                return
            }
            wasFound = true
            saved = found
            drafts.followTranscript(found)
        } catch {} // Saving reads it again and says what is wrong.
    }
    private func edit(_ change: (inout TranscriptDocument, inout SpeakerReassignment?) -> Void) {
        guard !isClosing else { return }
        drafts.changeTranscript(saved, change)
    }
    /// A field that gets the focus reports its text again, and a command may change the shown text.
    /// Only typing is an unsaved change.
    private func typed(_ text: @autoclosure @escaping @MainActor () -> String, change: @escaping @MainActor (inout TranscriptDocument, String) -> Void) -> Binding<String> {
        Binding(get: { text() }, set: { new in
            guard new != text() else { return }
            edit { document, _ in change(&document, new) }
        })
    }
    private var title: String { titleField.text(document, saved: saved, asset: asset) }
    private var typedTitle: Binding<String> {
        typed(title) { [saved, asset] document, new in document.title = titleField.type(new, saved: saved, asset: asset) }
    }
    /// What a changed place is called in the editor.
    private func name(of place: TranscriptDraft.Place) -> String {
        switch place {
        case .title: String(localized: "Transcript title")
        case .speakerName(let id): String(localized: Self.speakerNameLabel(id))
        case .text(let id), .speaker(let id):
            document.configuration.dictation == nil
                ? String(localized: "Transcript at \(HistoryRecordingControls.time(document.turns.first { $0.id == id }?.start ?? 0))")
                : String(localized: "Transcript")
        }
    }

    private var metadata: String {
        var parts = [ClockTime.dateTime(document.createdAt)]
        if let duration { parts.append(HistoryRecordingControls.time(duration)) }
        parts.append(document.configuration.selectedModelTitle)
        if document.configuration.dictation != nil { parts.append(MediaProcessingCopy.plain) }
        if document.configuration.usesSegmentTiming { parts.append(String(localized: "Segment timestamps")) }
        return parts.joined(separator: " · ")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.controlSpacing) {
            HStack(alignment: .top, spacing: Theme.controlSpacing) {
                VStack(alignment: .leading, spacing: 3) {
                    TextField("Title", text: typedTitle)
                        .appFont(.title).textFieldStyle(.plain)
                        .focused($titleFocused).onSubmit { titleFocused = false }
                        .disabled(!editable).help("Rename transcript")
                        .accessibilityLabel("Transcript title")
                    Text(metadata).supportingText().lineLimit(1)
                }
                Button("Close") { if dirty { confirmClose = true } else { close() } }
                    .buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                if audioURL != nil, document.recordingID != nil {
                    Button { togglePlayback() } label: {
                        Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 11)).frame(width: SoftControl.height, height: SoftControl.height)
                    }
                    .buttonStyle(SoftIconButtonStyle())
                    .help(playback.isPlaying ? "Pause playback" : "Play recording")
                    .accessibilityLabel(playback.isPlaying ? "Pause Playback" : "Play Recording")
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

    private func speakers(_ roster: SpeakerRoster) -> some View {
        let speakerIDs = roster.ids
        return PageSection("Speakers") {
            Button("Add Speaker") {
                guard canAssign, let id = roster.nextID else { return }
                // An empty name lists the speaker and leaves its label to the interface language.
                edit { document, _ in document.setSpeakerName("", for: id) }
            }.buttonStyle(SoftButtonStyle()).disabled(!canAssign)
        } content: {
            if !speakerIDs.isEmpty {
                SettingsCard {
                    ForEach(speakerIDs, id: \.self) { id in
                        if id != speakerIDs.first { RowDivider() }
                        SettingRow(title: Self.speakerLabel(id)) {
                            HStack(spacing: 8) {
                                // One name per speaker ID renames every passage assigned to it.
                                TextField("Name", text: typed(document.speakerNames[id] ?? "") { $0.setSpeakerName($1, for: id) })
                                    .softField().frame(width: Theme.fieldWidth).disabled(!editable)
                                    .accessibilityLabel(Text(Self.speakerNameLabel(id)))
                                recentNamesMenu(for: id)
                            }
                        }
                    }
                }
            }
            Text("Speaker labels are estimates. Click a speaker below to reassign one or all of their passages. Saved names stay on this Mac as suggestions.")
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
                Button(name) { edit { document, _ in document.setSpeakerName(name, for: id) } }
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

    private func transcript(_ roster: SpeakerRoster) -> some View {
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
                Card {
                    if document.transcriptionComplete {
                        EmptyNote(document.noSpeechMessage(audioAvailable: audioURL != nil, fallback: "No speech was detected."))
                    } else {
                        EmptyNote("Transcription has not finished yet.")
                    }
                }
            } else {
                Card(spacing: Theme.controlSpacing) {
                    let passages = Array(document.passages.dropFirst(page * Self.pageSize).prefix(Self.pageSize))
                    ForEach(passages, id: \.self) { passage in
                        if passage != passages.first { RowDivider() }
                        switch passage {
                        case .turn(let index): turn(index, roster: roster)
                        case .gap(let gap): self.gap(gap)
                        }
                    }
                }
            }
        }
    }

    /// Plays from that time. With nothing to play it is plain text, since a disabled button is too
    /// faint to read (AD-345).
    @ViewBuilder private func timestamp(_ time: String, at start: Double?) -> some View {
        if let start, audioURL != nil, editable {
            Button(time) { seek(start) }
                .buttonStyle(.plain).appFont(.supporting).monospacedDigit().foregroundStyle(.secondary)
                .fixedSize().help("Play from this timestamp")
        } else {
            Text(verbatim: time).appFont(.supporting).monospacedDigit().foregroundStyle(.secondary).fixedSize()
        }
    }

    /// Where speech is missing. It can be played, never edited: it is not text.
    private func gap(_ gap: TranscriptGap) -> some View {
        HStack(spacing: 10) {
            Text("Couldn’t transcribe this part").supportingText()
            timestamp(gap.timeRange, at: document.isMissingFromFile(gap) ? nil : gap.start)
            Spacer(minLength: 0)
        }
    }

    private func turn(_ index: Int, roster: SpeakerRoster) -> some View {
        let turn = document.turns[index]
        return VStack(alignment: .leading, spacing: 6) {
            if document.configuration.dictation == nil {
                HStack(spacing: 10) {
                    if showOriginal {
                        Text(verbatim: roster.label(turn.originalSpeaker))
                            .appFont(.detail, weight: .semibold).lineLimit(1)
                    } else {
                        speakerMenu(index, roster: roster)
                    }
                    timestamp(HistoryRecordingControls.time(turn.start), at: turn.start)
                    Spacer(minLength: 0)
                    if turn.overlapping { Text("Overlapping speech").supportingText().layoutPriority(1) }
                }
            }
            if showOriginal {
                Text(turn.originalText).appFont(.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .naturalAlignment(for: turn.originalText)
            } else {
                TextField("Transcript", text: typed(document.turns[index].text) { $0.turns[index].editedText = $1 }, axis: .vertical)
                    .appFont(.body).textFieldStyle(.plain).disabled(!editable)
                    .accessibilityLabel(document.configuration.dictation == nil ? Text("Transcript at \(HistoryRecordingControls.time(turn.start))") : Text("Transcript"))
            }
        }
    }

    private func speakerMenu(_ index: Int, roster: SpeakerRoster) -> some View {
        let current = document.turns[index].speaker
        let label = roster.label(current)
        return Menu {
            Button("Unknown Speaker") { assign(index, to: nil) }
            ForEach(roster.ids, id: \.self) { id in
                Button(roster.label(id)) { assign(index, to: id) }
            }
            if canAssign, let source = current, let count = roster.batchCount(for: source) {
                Divider()
                let from = TranscriptDocument.defaultSpeakerName(source)
                Menu(String(localized: "Assign all \(count) passages from \(from) to")) {
                    ForEach(roster.ids, id: \.self) { id in
                        if id != source {
                            Button(roster.label(id)) {
                                guard canAssign, document.turns.indices.contains(index),
                                      document.turns[index].speaker == source else { return }
                                edit { document, reassignment in
                                    reassignment = SpeakerReassignment.apply(from: source, to: id, expectedCount: count, in: &document) ?? reassignment
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: label).lineLimit(1)
                Image(systemName: "chevron.down")
            }
            .appFont(.detail, weight: .semibold)
            .contentShape(Rectangle())
            .accessibilityLabel(Text(verbatim: label))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).disabled(!canAssign)
        .help("Assign speaker")
    }

    private func assign(_ index: Int, to id: String?) {
        guard canAssign, document.turns.indices.contains(index), document.turns[index].speaker != id else { return }
        edit { document, reassignment in
            reassignment?.exclude(document.turns[index].id)
            if reassignment?.count == 0 { reassignment = nil }
            document.turns[index].speaker = id
        }
    }

    private func undoRow(_ change: SpeakerReassignment) -> some View {
        let from = TranscriptDocument.defaultSpeakerName(change.source)
        let to = TranscriptDocument.defaultSpeakerName(change.destination)
        return HStack(spacing: Theme.controlSpacing) {
            Text(String(localized: "Reassigned from \(from) to \(to) (\(change.count))")).supportingText()
            Spacer(minLength: 0)
            Button("Undo") {
                guard canAssign else { return }
                edit { document, reassignment in
                    reassignment?.undo(in: &document)
                    reassignment = nil
                }
            }
            .buttonStyle(SoftButtonStyle()).disabled(!canAssign)
        }
    }

    /// Says that the recording stays only while there is one, and names the page that lists it.
    nonisolated static func deletionMessage(recordingID: String?, in history: HistoryStore?) -> String {
        guard let history, let recordingID, let asset = try? history.recording(id: recordingID),
              history.audioURL(for: asset) != nil else { return String(localized: "This cannot be undone.") }
        return asset.source == .dictation
            ? String(localized: "The recording stays in History. This cannot be undone.")
            : String(localized: "The recording stays in Transcribe. This cannot be undone.")
    }
    /// Looked up when Delete is pressed: the recording can be deleted while this window is open.
    private func askToDelete() {
        let recordingID = document.recordingID, history = container.history
        Task {
            deletionMessage = await Task.detached { Self.deletionMessage(recordingID: recordingID, in: history) }.value
            confirmDelete = true
        }
    }

    private var footer: some View {
        HStack(spacing: Theme.controlSpacing) {
            Button("Delete Transcript…", role: .destructive, action: askToDelete)
                .buttonStyle(SoftButtonStyle()).disabled(container.pipeline.isBusy || container.queueOwns(document))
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
                .disabled(!editable || dirty || container.settings.llm.needsModel)
                .help(dirty ? String(localized: "Save changes before summarizing")
                      : container.settings.llm.needsModel ? RecordingPrerequisites.missingRefinementModel
                      : String(localized: "Create a summary with your refinement provider"))
            }
            Button("Save Changes") { save() }.primaryButtonStyle().disabled(!dirty || !editable || isDeleted)
                .keyboardShortcut("s", modifiers: .command)
        }
    }

    private func togglePlayback() {
        guard let audioURL, let id = document.recordingID else { return }
        do { try playback.toggle(id: id, url: audioURL) } catch { issue = Self.playbackFailure(error) }
    }
    private func save() {
        do {
            guard let history = container.history else { throw MediaError.unavailable }
            // Nil: someone else changed the same place just now, and a notice says so from here on.
            guard let result = try drafts.saveTranscript(saved.id, to: history) else { return readSaved() }
            saved = result
            NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
        } catch TranscriptDraftError.deleted {
            isDeleted = true
            return
        } catch { issue = FailureText.sentences(String(localized: "Changes could not be saved. Glyvox keeps your edits until you discard them or quit."), FailureText.reason(error)); return }
        // Suggestions are secondary: the transcript is already saved.
        do { try container.history?.rememberSpeakerNames(document.rememberableSpeakerNames) }
        catch { issue = FailureText.sentences(String(localized: "Changes were saved, but speaker names could not be remembered:"), FailureText.reason(error)) }
        loadRecentSpeakerNames()
    }
    private func loadRecentSpeakerNames() {
        recentSpeakerNames = (try? container.history?.recentSpeakerNames()) ?? []
    }
    private func forgetRecentSpeakerNames() {
        do { try container.history?.forgetSpeakerNames(); recentSpeakerNames = [] }
        catch { issue = FailureText.sentences(String(localized: "Recent names could not be removed."), FailureText.reason(error)) }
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
        } catch { issue = Self.playbackFailure(error) }
    }
    private static func playbackFailure(_ error: any Error) -> String {
        FailureText.sentences(String(localized: "Recording could not be played."), FailureText.reason(error))
    }
    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(document.textForCopy(original: showOriginal), forType: .string)
    }
    private func export(_ format: TranscriptExport.Format) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .plainText]
        panel.nameFieldStringValue = title.replacingOccurrences(of: "/", with: "-") + "." + format.rawValue
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let managed = container.dataDirectory.standardizedFileURL.resolvingSymlinksInPath().path
                let target = url.standardizedFileURL.resolvingSymlinksInPath().path
                guard target != managed, !target.hasPrefix(managed + "/") else { throw CocoaError(.fileWriteNoPermission) }
                try TranscriptExport.data(document, format: format, original: showOriginal, title: title).write(to: url, options: .atomic)
            } catch { issue = FailureText.sentences(String(localized: "The transcript could not be exported."), FailureText.reason(error)) }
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
