import GlyvoxCore
import SwiftUI
import UniformTypeIdentifiers

/// Meetings and imported media share a durable library; dictation remains in History.
struct MeetingsPage: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.appearsActive) private var windowActive
    @State private var entries: [MeetingLibraryEntry] = []
    @State private var query = ""
    @State private var loading = false
    @State private var hasMore = false
    @State private var issue: String?
    /// The list could not be read; it is not empty.
    @State private var loadIssue: String?
    @State private var dismissedQueueIssue: String?
    @State private var loadID = UUID()
    @State private var presentation: Presentation?
    @State private var playback = makeHistoryPlayback()
    /// The recording whose model files are being checked before it starts.
    @State private var startingID: String?
    private let pageSize = 100

    enum Presentation: Identifiable {
        case transcription(MediaImportRequest), document(TranscriptDocument)
        var id: String {
            switch self {
            case .transcription(let request): return request.id.uuidString
            case .document(let document): return document.id
            }
        }
    }
    var body: some View {
        PageScaffold(.meetings) {
            if let meeting = container.meeting {
                if meeting.isBusy { MeetingRecordingStatus(meeting: meeting) }
                recovery(meeting)
            }
            let queue = queueSummary
            let results = queueResults
            if queue != nil || !results.isEmpty {
                TranscriptionQueueStatus(summary: queue, results: results, locked: queueLocked,
                    cancel: { container.mediaQueue?.cancelAll() },
                    retry: { result in attempt { try $0.retry(jobID: result.id) } },
                    resume: { result in attempt { try $0.resume(jobID: result.id) } },
                    remove: { result in attempt { try $0.remove(jobID: result.id) } })
            }
            // The window's own work keeps its card while the queue waits for it.
            if let job = activeJob, queue?.isRunning != true { MeetingJobStatus(job: job) { container.media?.cancel() } }
            if let message = issue ?? container.media?.issue {
                InlineNotice(message) {
                    Button("Dismiss") { issue = nil; container.media?.clearIssue() }
                }
            }
            // Cleanup removes what the queue would save, so it says nothing meanwhile.
            if let message = container.mediaQueue?.issue, message != dismissedQueueIssue, !container.pipeline.isMaintainingData {
                InlineNotice(message) { Button("Dismiss") { dismissedQueueIssue = message } }
            }
            PageSection("Recordings") {
                SearchField(text: $query, placeholder: "Search recordings")
            } content: {
                if let loadIssue {
                    InlineNotice(loadIssue) {
                        // Opens History first when it is not open, and saves dictations that wait for it.
                        Button("Retry") {
                            Task {
                                if container.history == nil { await container.pipeline.retryHistorySave() }
                                await reload()
                            }
                        }
                        .disabled(container.pipeline.isSavingHistory)
                    }
                }
                if unreadableCount > 0 {
                    InlineNotice("\(unreadableCount) transcripts could not be read. They are still saved, and a newer version of Glyvox may open them.") {
                        Button("Check for Updates…") { container.updates.checkForUpdates() }
                            .disabled(!container.updates.canCheckForUpdates)
                    }
                }
                if entries.isEmpty, loading || loadIssue == nil {
                    Card {
                        if loading { ProgressView("Loading Recordings…").controlSize(.small) }
                        else {
                            EmptyNote(query.isEmpty ? "Record audio or import a file. Recordings and transcripts are saved on this Mac." : "No recordings match “\(query)”.")
                        }
                    }
                }
                LazyVStack(spacing: Theme.controlSpacing) {
                    ForEach(entries) { entry in
                        MeetingLibraryCard(entry: entry, playback: playback,
                            starting: startingID != nil,
                            transcribe: { asset in start(asset) },
                            configure: { asset in playback.stop(); presentation = .transcription(.recording(asset)) },
                            open: { document in playback.stop(); presentation = .document(document) },
                            report: { issue = $0 })
                    }
                }
                if hasMore {
                    Button(loading ? "Loading…" : "Load More") { Task { await reload(append: true) } }
                        .buttonStyle(SoftButtonStyle()).disabled(loading)
                        .frame(maxWidth: .infinity)
                }
            }
        } accessory: {
            Button("Import…", action: chooseMedia).buttonStyle(SoftButtonStyle())
                .disabled(container.pipeline.isBusy || container.media == nil)
                .help("Transcribe an audio or video file")
                .accessibilityIdentifier("meetings.import")
            Button("Record Audio") { container.meeting?.isPresented = true }
                .primaryButtonStyle().disabled(container.pipeline.isBusy || container.meeting == nil)
                .accessibilityIdentifier("meetings.record")
        }
        .task(id: query) {
            loadID = UUID()
            playback.stop()
            if !query.isEmpty { do { try await Task.sleep(for: .milliseconds(200)) } catch { return } }
            await reload()
        }
        .sheet(item: $presentation) { item in
            switch item {
            case .transcription(let request): MediaImportSheet(request: request, withTimestamps: container.settings.transcribesWithTimestamps).environment(container)
            case .document(let document): MediaDocumentEditor(initial: document).environment(container)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            guard !container.pipeline.isBusy, let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                Task { @MainActor in
                    guard !container.pipeline.isBusy, presentation == nil, let url else { return }
                    presentation = .transcription(.file(url))
                }
            }
            return true
        }
        .onReceive(NotificationCenter.default.publisher(for: .historyEntriesChanged)) { _ in Task { await reload() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            container.meeting?.refreshDrafts(); Task { await reload() }
        }
        // This page says why a recording stopped, so the menu no longer has to (AD-295).
        .onChange(of: windowActive && container.meeting?.unseenStop != nil, initial: true) { _, seen in
            if seen { container.meeting?.noteStopSeen() }
        }
        .onChange(of: container.meeting?.saved?.id) { _, saved in
            if saved != nil { query = ""; Task { await reload() } }
        }
        .onChange(of: container.pipeline.audioRevision) { _, _ in playback.stop(); Task { await reload() } }
        .onChange(of: container.history == nil) { _, _ in Task { await reload() } }
        .onChange(of: container.pipeline.isBusy) { _, busy in if busy { playback.stop() } }
        // The same failure is worth telling again after a save in between.
        .onChange(of: container.mediaQueue?.issue) { _, message in if message == nil { dismissedQueueIssue = nil } }
        .onDisappear { playback.stop() }
    }

    private var unreadableCount: Int { entries.reduce(0) { $0 + $1.unreadableDocumentIDs.count } }
    private var activeJob: MeetingJobStatus.Job? {
        #if DEBUG
        if let state = RenderMode.value("MEDIA_JOB") { return MeetingJobStatus.Job(preview: state) }
        #endif
        return container.media.flatMap { $0.isBusy ? MeetingJobStatus.Job($0, asset: $0.document?.recordingID.flatMap { asset($0) }) : nil }
    }
    /// One press starts the recording; the setup sheet opens only when it has something to ask.
    private func start(_ asset: RecordingAsset) {
        guard startingID == nil, !container.pipeline.isBusy else { return }
        playback.stop()
        startingID = asset.id
        Task {
            defer { startingID = nil }
            guard await !container.startTranscription(of: asset), presentation == nil, !container.pipeline.isBusy else { return }
            presentation = .transcription(.recording(asset))
        }
    }
    /// A listed recording, which tells whether somebody named it.
    private func asset(_ id: String) -> RecordingAsset? { entries.lazy.compactMap(\.asset).first { $0.id == id } }
    private var queueSummary: TranscriptionQueueSummary? {
        #if DEBUG
        if let state = RenderMode.value("QUEUE") { return TranscriptionQueuePreview.summary(state) }
        #endif
        return container.mediaQueue.flatMap { queue in TranscriptionQueueSummary(queue) { asset($0) } }
    }
    private var queueLocked: Bool {
        #if DEBUG
        if RenderMode.value("QUEUE") == "cleanup" { return true }
        #endif
        return container.pipeline.isMaintainingData
    }
    private var queueResults: [TranscriptionQueueResult] {
        #if DEBUG
        if let state = RenderMode.value("QUEUE") { return TranscriptionQueuePreview.results(state) }
        #endif
        return TranscriptionQueueResult.all(container.mediaQueue?.jobs ?? []) { asset($0) }
    }
    private func attempt(_ action: (TranscriptionQueue) throws -> Void) {
        guard let queue = container.mediaQueue, !container.pipeline.isMaintainingData else { return }
        do { try action(queue) } catch { issue = FailureText.reason(error) }
    }

    @ViewBuilder private func recovery(_ meeting: MeetingController) -> some View {
        if let message = meeting.issue {
            InlineNotice(message) {
                Button("Dismiss") { meeting.issue = nil; meeting.refreshDrafts() }
            }
        } else if let message = meeting.recoveryIssue {
            InlineNotice(message) { Button("Retry") { meeting.refreshDrafts() } }
        }
        if !meeting.drafts.isEmpty {
            PageSection("Interrupted recordings") {
                SettingsCard {
                    ForEach(meeting.drafts) { draft in
                        if draft.id != meeting.drafts.first?.id { RowDivider() }
                        SettingRow(title: .verbatim(ClockTime.dateTime(draft.createdAt))) {
                            Button("Recover Recording") { meeting.recover(draft) }.buttonStyle(SoftButtonStyle())
                                .disabled(container.pipeline.isBusy)
                        }
                    }
                }
            }
        }
    }
    private func chooseMedia() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, !container.pipeline.isBusy, let url = panel.url else { return }
            presentation = .transcription(.file(url))
        }
    }
    private func reload(append: Bool = false) async {
        if let error = RenderMode.historyError {
            loadIssue = FailureText.because(String(localized: "Recordings could not be loaded."), error)
            return
        }
        guard let history = container.history else {
            loadIssue = String(localized: "Recordings are unavailable. Check available disk space, then retry.")
            return
        }
        let token = UUID(); loadID = token; loading = true
        defer { if loadID == token { loading = false } }
        let offset = append ? entries.count : 0
        let query = query, count = pageSize + 1
        do {
            let found: [MeetingLibraryEntry]
            if RenderMode.isActive { found = try history.meetings(limit: count, offset: offset, query: query) }
            else { found = try await Task.detached { try history.meetings(limit: count, offset: offset, query: query) }.value }
            guard !Task.isCancelled, token == loadID else { return }
            entries = (append ? entries : []) + Array(found.prefix(pageSize)); loadIssue = nil
            hasMore = found.count > pageSize
            if let id = playback.recordingID, !entries.contains(where: { $0.asset?.id == id }) { playback.stop() }
        } catch { if token == loadID { loadIssue = FailureText.because(String(localized: "Recordings could not be loaded."), error) } }
    }
}

/// The import or transcription in progress, with its own pause or cancel action.
private struct MeetingJobStatus: View {
    struct Job {
        var title: String
        var activity: String
        /// Nil while the stage has no measurable length.
        var progress: Double?
        var secondsRemaining: Double?
        var canPause = true
    }
    let job: Job
    let stop: () -> Void
    var body: some View {
        Card(spacing: Theme.controlSpacing) {
            HStack(spacing: Theme.controlSpacing) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: job.title).appFont(.body, weight: .semibold).lineLimit(1)
                    Text(verbatim: TranscriptionProgressText.line(job.activity, secondsRemaining: job.secondsRemaining))
                        .monospacedDigit().supportingText().lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(job.canPause ? "Pause" : "Cancel", action: stop)
                    .buttonStyle(SoftButtonStyle())
            }
            ProgressView(value: job.progress).controlSize(.small)
                .accessibilityLabel(Text(verbatim: job.title))
        }.accessibilityIdentifier("meetings.active-job")
    }
}

extension MeetingJobStatus.Job {
    @MainActor init(_ media: MediaJobRunner, asset: RecordingAsset?) {
        self.init(title: media.document.map { RecordingTitle.localized.text($0.title, asset: asset) } ?? String(localized: "Preparing Media…"),
                  activity: media.isRefining ? String(localized: "Refining…") : media.activity,
                  // A full bar that waits for refinement would look stuck.
                  progress: media.isRefining ? nil : media.progress, secondsRemaining: media.secondsRemaining,
                  canPause: media.document != nil && !media.isSummarizing)
    }
    #if DEBUG
    /// `GLYVOX_RENDER_MEDIA_JOB=running|resumed|last` shows the card without a job.
    init(preview state: String) {
        self.init(title: "Planning review", activity: String(localized: "Transcribing…"),
                  progress: state == "resumed" ? 0.64 : state == "last" ? 0.93 : 0.19,
                  secondsRemaining: state == "resumed" ? nil : state == "last" ? 25 : 170)
    }
    #endif
}

extension MeetingLibraryEntry {
    /// Promises that transcripts stay only when one holds everything that was said: finished and with
    /// text, or saved in a way this version cannot read. Without the audio, an unfinished one stays so.
    var recordingDeletionMessage: String {
        !unreadableDocumentIDs.isEmpty || documents.contains { $0.transcriptionComplete && !$0.text.isEmpty }
            ? String(localized: "All transcript versions are kept. Deleting the audio cannot be undone.")
            : String(localized: "This cannot be undone.")
    }
}

/// One recording: what it is, where its transcript stands, and its audio.
/// The primary next step sits beside the player; everything else is in the actions menu.
private struct MeetingLibraryCard: View {
    @Environment(AppContainer.self) private var container
    let entry: MeetingLibraryEntry
    let playback: RecordingPlayback
    /// A recording on this page is about to start.
    let starting: Bool
    let transcribe: (RecordingAsset) -> Void
    /// Opens the setup sheet, whatever it would start with.
    let configure: (RecordingAsset) -> Void
    let open: (TranscriptDocument) -> Void
    let report: (String) -> Void
    @State private var exporting = false
    @State private var confirmDelete = false
    @State private var confirmDeleteUnreadable = false

    private var document: TranscriptDocument? { entry.documents.first }
    /// All that is left of this entry, with no text to open and no audio to transcribe again.
    private var unreadableID: String? { entry.asset == nil && entry.documents.isEmpty ? entry.unreadableDocumentIDs.first : nil }
    private var busy: Bool { container.pipeline.isBusy }
    private var playableAsset: RecordingAsset? { entry.audioAvailable ? entry.asset : nil }
    private var processing: Bool {
        guard let document, let media = container.media else { return false }
        return media.isBusy && media.document?.id == document.id
    }
    private var resumable: Bool {
        guard let document else { return false }
        return document.stage != .completed && !processing && !queued && document.recordingID != nil && playableAsset != nil
    }
    /// The command-line queue goes on with this recording by itself.
    private var queued: Bool { container.queueOwns(entry) }

    var body: some View {
        Card(spacing: Theme.controlSpacing) {
            header
            if let document { transcript(document) }
            if let issue = entry.asset?.captureIssue {
                DisclosureGroup("Recording Details") { Text(issue).supportingText().textSelection(.enabled) }.settingsDisclosure()
            }
            RowDivider()
            footer
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting.entry.\(entry.id)")
        .confirmationDialog("Delete this recording?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Recording", role: .destructive) {
                guard !container.pipeline.isBusy, !queued, let asset = entry.asset, let history = container.history else { return }
                playback.stop()
                Task {
                    do {
                        try await Task.detached { try history.deleteRecording(id: asset.id) }.value
                        NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
                    } catch { report(FailureText.because(String(localized: "Recording could not be deleted."), error)) }
                }
            }
        } message: { Text(verbatim: entry.recordingDeletionMessage) }
        .confirmationDialog("Delete this transcript?", isPresented: $confirmDeleteUnreadable, titleVisibility: .visible) {
            Button("Delete Transcript", role: .destructive) {
                guard !container.pipeline.isBusy, !queued, let id = unreadableID else { return }
                Task {
                    do {
                        guard let media = container.media else { throw CleanupError.storageUnavailable }
                        if try await !media.deleteUnreadable(documentID: id) { report(RemoteCopyNotice.message) }
                        NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
                    } catch { report(FailureText.sentences(String(localized: "The transcript could not be deleted."), FailureText.reason(error))) }
                }
            }
        } message: { Text("Glyvox could not read it, but a newer version may open it. This cannot be undone.") }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Theme.controlSpacing) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.shownTitle).appFont(.body, weight: .semibold).lineLimit(1)
                Text(metadata).supportingText().accessibilityLabel(metadata.spoken)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                StatusDot(status.tone)
                Text(status.text).supportingText().lineLimit(1)
            }
            .frame(height: SoftControl.height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.text)
            .accessibilityAddTraits(.isStaticText)
            actions
        }
    }

    private var metadata: String {
        var parts = [ClockTime.dateTime(entry.createdAt)]
        if let asset = entry.asset { parts.append(HistoryRecordingControls.time(asset.duration)) }
        if let selection = document?.configuration.dictation { parts.append(selection.model) }
        else if let document { parts.append(document.configuration.engine == .local ? String(localized: "On this Mac") : "Soniox") }
        if entry.documents.count > 1 { parts.append(String(localized: "\(entry.documents.count) transcripts")) }
        // A wrapped line ends with its separator and keeps the last part whole.
        return parts.dropLast().map { $0 + "\u{00A0}· " }.joined() + (parts.last?.unbroken ?? "")
    }

    private var status: (text: String, tone: StatusDot.Tone) {
        if processing { return (container.media?.activity ?? String(localized: "Processing"), .busy) }
        if queued {
            if let activity = document.flatMap(container.queueActivity) { return (activity.label, .busy) }
            return (String(localized: "In queue"), .inactive)
        }
        // Kept until they are saved or discarded in the editor.
        if entry.documents.contains(where: { container.navigation.drafts.isEdited(transcript: $0.id) }) {
            return (String(localized: "Unsaved changes"), .attention)
        }
        if let document {
            return document.stage == .completed ? (String(localized: "Transcribed"), .ok) : (String(localized: "Paused"), .attention)
        }
        if !entry.unreadableDocumentIDs.isEmpty { return (String(localized: "Transcript unreadable"), .attention) }
        return entry.audioAvailable ? (String(localized: "Not transcribed"), .inactive) : (String(localized: "Audio unavailable"), .attention)
    }

    @ViewBuilder private func transcript(_ document: TranscriptDocument) -> some View {
        if !document.text.isEmpty {
            Text(String(document.text.prefix(400)))
                .appFont(.body).mutedForeground(0.85)
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                .naturalAlignment(for: document.text)
        } else if document.transcriptionComplete {
            Text(document.noSpeechMessage(audioAvailable: playableAsset != nil)).supportingText()
        }
        if let issue = document.issue, !processing, !queued { Text(issue).supportingText().lineLimit(2).textSelection(.enabled) }
        if let notice = document.gapNotice, !processing, !queued { Text(notice).supportingText().lineLimit(2) }
    }

    /// The player and the next step for this recording: its text, once there is one.
    private var footer: some View {
        HStack(spacing: 10) {
            if let asset = playableAsset {
                MeetingPlaybackRow(asset: asset, playback: playback, busy: busy, play: { play(asset) })
            } else {
                Text(entry.asset == nil ? "Transcript kept · Audio deleted" : "Audio file unavailable").supportingText()
                Spacer(minLength: 0)
            }
            primaryAction.fixedSize()
            if let document, document.stage == .completed, !document.text.isEmpty, !processing, !queued {
                CopyTranscriptButton { document.textForCopy(original: false) }.fixedSize()
                    .accessibilityIdentifier("meeting.copy.\(document.id)")
            }
        }
    }

    @ViewBuilder private var primaryAction: some View {
        if let document {
            if resumable {
                MediaResumeButton(document: document)
                    .buttonStyle(SoftButtonStyle()).disabled(busy)
            } else {
                Button("Open Transcript") { open(document) }.buttonStyle(SoftButtonStyle())
                    .accessibilityIdentifier("meeting.open.\(document.id)")
            }
        } else if let asset = playableAsset {
            Button(container.transcriptionAsksFirst ? "Transcribe…" : "Transcribe") { transcribe(asset) }
                .buttonStyle(SoftButtonStyle()).disabled(busy || queued || starting)
                .accessibilityIdentifier("meeting.transcribe.\(asset.id)")
        }
    }

    private var actions: some View {
        SoftMenuButton(title: "Recording Actions") {
            if let document, resumable {
                Button("Open Transcript") { open(document) }
                if container.experiments[.speakerIdentification] && document.configuration.identifySpeakers && document.configuration.engine == .local {
                    Button("Resume Without Speakers") { container.media?.resume(id: document.id, withoutSpeakers: true) }.disabled(busy)
                }
                if document.transcriptionComplete && document.remoteFileID == nil {
                    Button("Keep Transcript as Is") {
                        do { try container.media?.keepTranscript(id: document.id) } catch { report(FailureText.reason(error)) }
                    }.disabled(busy)
                }
                Divider()
            }
            if let asset = playableAsset {
                Button(document == nil ? "Transcription Options…" : "New Transcription…") { configure(asset) }
                    .disabled(busy || queued || starting)
                    .accessibilityIdentifier("meeting.configure.\(asset.id)")
            }
            if entry.documents.count > 1 {
                Menu("Transcript Versions") {
                    ForEach(Array(entry.documents.enumerated()), id: \.element.id) { index, version in
                        let name = String(localized: "\(entry.documents.count - index) · \(ClockTime.dateTime(version.createdAt)) · \(version.configuration.selectedModelTitle)")
                        let isEdited = container.navigation.drafts.isEdited(transcript: version.id)
                        Button(isEdited ? name + " · " + String(localized: "Unsaved changes") : name) { open(version) }
                    }
                }
            }
            if let asset = playableAsset {
                Divider()
                Button(exporting ? "Saving Audio…" : "Save Audio…") { save(asset) }.disabled(exporting)
                    .accessibilityIdentifier("recording.save.\(asset.id)")
                Button("Show in Finder") { reveal(asset) }
                    .accessibilityIdentifier("meeting.reveal.\(asset.id)")
            }
            if entry.asset != nil {
                Divider()
                Button("Delete Recording…", role: .destructive) { confirmDelete = true }.disabled(busy || queued)
            } else if unreadableID != nil {
                Button("Delete Transcript…", role: .destructive) { confirmDeleteUnreadable = true }.disabled(busy || queued)
                    .accessibilityIdentifier("meeting.delete-unreadable.\(entry.recordID)")
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 14)
        }
        .help("Recording actions")
    }
    private func reveal(_ asset: RecordingAsset) {
        guard let url = container.history?.audioURL(for: asset) else { report(String(localized: "This audio file is no longer available.")); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    private func play(_ asset: RecordingAsset) {
        guard !container.pipeline.isBusy, let url = container.history?.audioURL(for: asset) else { return }
        do { try playback.toggle(id: asset.id, url: url) } catch { report(FailureText.because(String(localized: "Recording could not be played."), error)) }
    }
    private func save(_ asset: RecordingAsset) {
        guard !exporting, let history = container.history else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "Glyvox_\(asset.createdAt.formatted(.iso8601.year().month().day()))_\(asset.id.prefix(8)).wav"
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            exporting = true
            Task {
                defer { exporting = false }
                do { try await Task.detached { try history.exportRecording(id: asset.id, to: destination, replacing: true) }.value }
                catch { report(FailureText.because(String(localized: "Audio could not be saved."), error)) }
            }
        }
    }
}

/// Play/pause, then position and time once this recording was started. Only that
/// card observes the playback clock; the duration is in the metadata line.
private struct MeetingPlaybackRow: View {
    let asset: RecordingAsset
    let playback: RecordingPlayback
    let busy: Bool
    let play: () -> Void

    var body: some View {
        let active = playback.recordingID == asset.id
        let playing = active && playback.isPlaying
        // Media transport: play, position and time run left to right in every language.
        HStack(spacing: 10) {
            Button(action: play) {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 11)).frame(width: SoftControl.height, height: SoftControl.height)
            }
            .buttonStyle(SoftIconButtonStyle())
            .help(playing ? "Pause playback" : "Play recording")
            .accessibilityLabel(playing ? "Pause Playback" : "Play Recording")
            .accessibilityIdentifier("recording.play.\(asset.id)")
            .disabled(busy)
            if active {
                HistoryPlaybackProgress(playback: playback)
            } else {
                Spacer(minLength: 0)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

extension TranscriptDocument {
    /// An already submitted Soniox job can only be retrieved, never reconfigured.
    func resumeWithoutSpeakers(allowSpeakers: Bool) -> Bool {
        !allowSpeakers && configuration.identifySpeakers && configuration.dictation == nil &&
            (configuration.engine == .local || remoteJobID == nil)
    }
}

/// The editor and library must both re-confirm external processing after a pause.
struct MediaResumeButton: View {
    @Environment(AppContainer.self) private var container
    let document: TranscriptDocument
    @State private var confirm = false
    private var withoutSpeakers: Bool {
        document.resumeWithoutSpeakers(allowSpeakers: container.experiments[.speakerIdentification])
    }

    var body: some View {
        Button(withoutSpeakers ? "Resume Without Speakers" : "Resume") {
            if let saved = document.configuration.dictation, saved.uploadsAudio || saved.refinement != nil {
                confirm = true
            } else { resume() }
        }
        .confirmationDialog(MediaProcessingCopy.resumeTitle, isPresented: $confirm, titleVisibility: .visible) {
            Button("Resume") { resume() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if document.configuration.dictation?.uploadsAudio == true {
                Text(container.speechConfig.displayName + " · " + MediaProcessingCopy.remote)
            }
            if document.configuration.dictation?.refinement != nil {
                Text(container.settings.llm.displayName + " · " + (container.settings.llm.runsOnThisMac ? MediaProcessingCopy.localRefine : MediaProcessingCopy.refineHint))
            }
        }
    }

    private func resume() {
        guard !container.pipeline.isBusy, !container.queueOwns(document) else { return }
        let request = document.configuration.dictation.map { container.pipeline.mediaDictation(refine: $0.refinement != nil) }
        container.media?.resume(id: document.id, withoutSpeakers: withoutSpeakers, dictation: request)
    }
}
