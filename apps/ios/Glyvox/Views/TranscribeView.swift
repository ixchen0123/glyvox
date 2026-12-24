import GlyvoxCore
import SwiftUI
import UniformTypeIdentifiers

/// Long audio: import a file or record a conversation, then read, copy or
/// share its transcript with speaker turns.
struct TranscribeView: View {
    @Environment(TranscribeController.self) private var transcribe
    @Environment(DictationController.self) private var dictation
    @State private var importing = false

    var body: some View {
        NavigationStack {
            SoftPage {
                SoftCard {
                    Text("Transcribe recordings, meetings and voice memos. Long audio is processed in parts and can resume if interrupted.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let started = transcribe.recordingStartedAt {
                        HStack {
                            Label("Recording", systemImage: "record.circle")
                                .foregroundStyle(Color.accentColor)
                            Spacer()
                            Text(started, style: .timer).monospacedDigit()
                        }
                        .font(.headline)
                        Button("Stop and Transcribe") { transcribe.stopRecording() }
                            .buttonStyle(.softProminent)
                    } else {
                        SoftButtonPair {
                            Button { importing = true } label: {
                                Label("Import", systemImage: "square.and.arrow.down")
                            }
                            .buttonStyle(.soft)
                            Button { Task { await transcribe.startRecording() } } label: {
                                Label("Record", systemImage: "mic")
                            }
                            .buttonStyle(.soft)
                        }
                        .disabled(transcribe.runner?.isBusy == true || transcribe.isPreparing)
                    }
                    if let runner = transcribe.runner, runner.isBusy {
                        RowDivider()
                        JobProgress(runner: runner)
                    }
                    // Why a recording stopped stays beside a transcription that failed after it.
                    ForEach([transcribe.issue, transcribe.jobIssue, deletionIssue].compactMap(\.self), id: \.self) { issue in
                        Text(issue)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if transcribe.microphoneDenied, transcribe.issue != nil {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .buttonStyle(.softCompact)
                    }
                }
                TranscribeOptions()
                if !transcribe.documents.isEmpty || transcribe.unreadableTranscripts > 0 {
                    SoftSection(title: "Transcripts") {
                        if transcribe.unreadableTranscripts > 0 {
                            Text("\(transcribe.unreadableTranscripts) transcripts could not be read. They are still saved, and a newer version of Glyvox may open them.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !transcribe.documents.isEmpty { RowDivider() }
                        }
                        ForEach(Array(transcribe.documents.enumerated()), id: \.element.id) { index, document in
                            if index > 0 { RowDivider() }
                            NavigationLink(value: document.id) {
                                DocumentRow(document: document, status: transcribe.status(of: document),
                                            notice: transcribe.notice(for: document))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Transcribe")
            .navigationDestination(for: String.self) { id in
                TranscriptDetailView(documentID: id)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie]) { result in
                if case .success(let url) = result { transcribe.importFile(url) }
            }
            .task { await transcribe.reload() }
        }
    }

    /// Still here after its page was left before the deletion failed.
    private var deletionIssue: String? {
        transcribe.failedDeletion.map { FailureText.sentences(String(localized: "The transcript could not be deleted."), $0.reason) }
    }
}

/// How far the running job is, and the button that stops it.
private struct JobProgress: View {
    let runner: MediaJobRunner

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(runner.activity).font(.subheadline)
            if let progress = runner.progress {
                ProgressView(value: progress)
            } else {
                ProgressView().frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Cancel") { runner.cancel() }
                .buttonStyle(.softCompact)
        }
    }
}

private struct TranscribeOptions: View {
    @Environment(TranscribeController.self) private var transcribe

    var body: some View {
        @Bindable var transcribe = transcribe
        SoftSection(title: "Options") {
            SettingPickerRow(title: "Speech model", detail: nil) {
                Picker("Speech model", selection: Binding(
                    get: { transcribe.configuration.selectedModelID },
                    set: { id in
                        transcribe.configuration.engine = .local
                        transcribe.configuration.selectModelChoice(id)
                    })) {
                    ForEach(Self.choices(for: transcribe.configuration), id: \.id) { choice in
                        Text(verbatim: choice.title).tag(choice.id)
                    }
                }
            }
            RowDivider()
            Toggle(isOn: $transcribe.configuration.identifySpeakers) {
                SettingLabel(title: "Identify speakers", detail: "Labels who spoke when, on this iPhone.")
            }
            .frame(minHeight: MobileTheme.touchTarget)
            .disabled(!transcribe.speakerModelInstalled)
            if !transcribe.speakerModelInstalled {
                if let progress = transcribe.speakerDownload {
                    ProgressView(value: progress)
                } else {
                    Button("Download Speaker Model") { transcribe.downloadSpeakerModel() }
                        .buttonStyle(.softCompact)
                }
            }
        }
    }

    /// Media models that suit an iPhone, plus Soniox with your own key.
    static func choices(for configuration: MediaConfiguration) -> [(id: String, title: String)] {
        var choices: [(String, String)] = [(MediaConfiguration.LocalModel.apple.rawValue, "Apple Speech")]
        for id in ["parakeet-v3-int4", "parakeet-v3", "parakeet-v2", "parakeet-ja"] {
            if let model = CoreMLSpeechModelCatalog.model(id) { choices.append(("coreml:\(id)", model.title)) }
        }
        choices.append((MediaConfiguration.LocalModel.whisperTurboCompressed.rawValue,
                        MediaConfiguration.LocalModel.whisperTurboCompressed.title))
        for id in ["sensevoice-small", "whisper-small", "whisper-base"] {
            if let model = GGUFModelCatalog.model(id) { choices.append(("gguf:\(id)", model.title)) }
        }
        choices += configuration.sonioxChoices.map { ($0.id, $0.title) }
        return choices.map { (id: $0.0, title: $0.1) }
    }
}

private struct DocumentRow: View {
    let document: TranscriptDocument
    let status: String
    let notice: TranscriptNotice?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(document.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                Text(verbatim: "\(ClockTime.dayTime(document.createdAt)) · \(status)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let notice {
                    IssueNote(text: Text(notice.text), isProblem: notice.isProblem)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 3)
                }
                if let preview = document.turns.first?.text {
                    Text(preview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: MobileTheme.touchTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct TranscriptDetailView: View {
    let documentID: String

    @Environment(TranscribeController.self) private var transcribe
    @Environment(RecordingPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var confirmsDelete = false
    @State private var recording: TranscriptRecording?

    private var document: TranscriptDocument? {
        transcribe.documents.first { $0.id == documentID }
    }

    var body: some View {
        SoftPage {
            if let document {
                let stage = transcribe.stage(of: document), isDeleting = transcribe.isDeleting(document)
                let isRunning = transcribe.isRunning(document)
                SoftCard {
                    if let runner = transcribe.runner, isRunning, !isDeleting {
                        JobProgress(runner: runner)
                    } else {
                        Text(transcribe.status(of: document))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let notice = transcribe.notice(for: document) {
                        IssueNote(text: Text(notice.text), isProblem: notice.isProblem)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let note = recording?.note {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !document.turns.isEmpty || document.hasGaps {
                        SoftButtonPair {
                            Button {
                                UIPasteboard.general.string = plainText(document)
                                copied = true
                            } label: {
                                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            .buttonStyle(.soft)
                            ShareLink(item: plainText(document)) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.soft)
                        }
                    }
                    if !isRunning, [.ready, .paused, .failed].contains(stage) {
                        Button(stage == .ready ? "Transcribe" : "Resume") { transcribe.transcribe(document) }
                            .buttonStyle(.softProminent)
                            .disabled(transcribe.runner?.isBusy == true || isDeleting)
                    }
                }
                if let recording, let url = recording.url {
                    RecordingSection(recording: recording, url: url, title: document.title)
                        .disabled(isDeleting)
                }
                let passages = document.passages
                // Without its recording, a transcript is as long as its last words.
                let length = recording?.duration ?? document.turns.last?.end ?? 0
                if !passages.isEmpty {
                    SoftSection(title: "Transcript") {
                        ForEach(passages, id: \.self) { passage in
                            if passage != passages.first { RowDivider() }
                            switch passage {
                            case .turn(let index): turn(document.turns[index], of: document, length: length)
                            case .gap(let gap):
                                // The words that copied and shared text has in this place.
                                Text(gap.mark)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                Button(isDeleting ? "Deleting…" : "Delete Transcript", role: .destructive) { confirmsDelete = true }
                    .buttonStyle(.soft)
                    .disabled(isDeleting)
            }
        }
        .task(id: document?.recordingID) {
            guard let document else { return }
            recording = await transcribe.recording(of: document)
            #if DEBUG
            confirmsDelete = DebugLaunch.confirms
            if DebugLaunch.screen == "transcript-playing", let recording, let url = recording.url { player.toggle(id: recording.id, url: url) }
            if DebugLaunch.screen == "transcript-deleting" { transcribe.debugShow(deleting: document) }
            #endif
        }
        .onDisappear { player.stop() }
        // Deleted, perhaps after this page was left and opened again.
        .onChange(of: document == nil) { _, isGone in if isGone { dismiss() } }
        .failureAlert("The transcript could not be deleted.", reason: Binding(
            get: { transcribe.failedDeletion.flatMap { $0.documentID == documentID ? $0.reason : nil } },
            set: { if $0 == nil { transcribe.failedDeletion = nil } }))
        .navigationTitle(Text(verbatim: document?.title ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete this transcript?", isPresented: $confirmsDelete,
                            titleVisibility: .visible) {
            Button(deletesRecording ? "Delete Transcript and Recording" : "Delete", role: .destructive) {
                guard let document else { return }
                Task { await transcribe.delete(document) }
            }
        } message: {
            DeletionMessage(deletesRecording: deletesRecording, keepsRecording: recording?.url != nil)
        }
    }

    private func turn(_ turn: TranscriptTurn, of document: TranscriptDocument, length: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(document.speakerName(turn.speaker))
                    .font(.footnote.weight(.semibold))
                Spacer()
                Text(RecordingClock.text(turn.start, of: length))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(turn.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// Until the recording is loaded, the question says that it goes too.
    private var deletesRecording: Bool {
        recording.map { $0.url != nil && !$0.isShared } ?? (document?.recordingID != nil)
    }

    private func plainText(_ document: TranscriptDocument) -> String {
        (try? TranscriptExport.data(document, format: .txt)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

/// Places in a recording, written one way in the transcript and beside the player: all of them
/// show hours once the recording lasts one.
enum RecordingClock {
    static func text(_ seconds: Double, of duration: Double) -> String {
        Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: duration >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// Listens to the recording behind a transcript, and shares its file.
private struct RecordingSection: View {
    let recording: TranscriptRecording
    let url: URL
    let title: String
    @Environment(RecordingPlayer.self) private var player

    var body: some View {
        let isActive = player.playback.recordingID == recording.id
        let isPlaying = isActive && player.playback.isPlaying
        SoftSection(title: "Recording") {
            HStack(spacing: 12) {
                Button { player.toggle(id: recording.id, url: url) } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        // The two symbols differ in width; the slider beside them stays in place.
                        .frame(minWidth: 20)
                }
                .buttonStyle(.softCompact)
                .accessibilityLabel(isPlaying ? "Pause Playback" : "Play Recording")
                PlaybackPosition(playback: player.playback, isActive: isActive, duration: recording.duration)
            }
            // Time runs left to right in every language.
            .environment(\.layoutDirection, .leftToRight)
            if let issue = player.issue {
                Text(issue)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ShareLink(item: RecordingFile(url: url, title: title), preview: SharePreview(title)) {
                Label("Share Recording", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.soft)
        }
    }
}

/// Only this follows the player's clock, so a long transcript below it is not laid out five times a second.
private struct PlaybackPosition: View {
    let playback: RecordingPlayback
    let isActive: Bool
    let duration: Double

    var body: some View {
        let position = isActive ? playback.currentTime : 0
        VStack(spacing: 2) {
            Slider(value: Binding(get: { position }, set: { playback.seek(to: $0) }), in: 0...max(0.01, duration))
                .disabled(!isActive)
                .accessibilityLabel(Text("Playback position"))
                .accessibilityValue(Text("\(Self.spoken(position)) of \(Self.spoken(duration))"))
            HStack {
                Text(RecordingClock.text(position, of: duration))
                Spacer()
                Text(RecordingClock.text(duration, of: duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            // The slider's value already says both.
            .accessibilityHidden(true)
        }
    }

    private static func spoken(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded(.down)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}
