import GlyvoxCore
import Foundation
import Observation
import os

/// Transcribe on iPhone: import an audio or video file, or record a long
/// conversation with the microphone, then transcribe it with the same
/// resumable media jobs as the Mac (speaker turns, checkpoints, exports).
/// iOS cannot capture other apps' audio, so recordings are microphone only.
@MainActor
@Observable
final class TranscribeController {
    private(set) var documents: [TranscriptDocument] = []
    /// What people read for the transcripts whose saved title is the fixed English one (AD-380).
    private var shownTitles: [String: String] = [:]
    /// Saved transcripts this version cannot read. They stay as they are, and the list says so (AD-321).
    private(set) var unreadableTranscripts = 0
    /// Recordings without a transcript, measured when Settings opens (AD-320).
    private(set) var unusedRecordings = UnusedRecordings()
    /// Transcripts being deleted, which can take as long as an online service needs to answer.
    /// Nothing may start or play them until then.
    private var deleting: Set<String> = []
    /// The transcript the last job is for, and why that job could not even begin.
    private var started: (id: String, issue: String?)?
    /// Why a transcript could not be deleted. It shows even after its page was left.
    var failedDeletion: FailedDeletion?
    /// The Live Activity follows it, so no way of ending a recording leaves one behind.
    private(set) var recordingStartedAt: Date? {
        didSet { activity.showRecording(since: recordingStartedAt) }
    }
    private(set) var issue: String? {
        get { untilReopened?.text(keepsRecording: keepsRecording()) ?? endingIssue }
        set {
            untilReopened = nil
            endingIssue = newValue
        }
    }
    private var endingIssue: String?
    /// Why the list could not be read last time. It keeps what it showed, and the next reading that works clears this.
    private(set) var listIssue: String?
    /// Shown instead, in words that depend on what waits for a retry at that moment.
    private var untilReopened: PhoneFailure.UntilReopened?
    /// iOS asks for the microphone only once; after a no, only its Settings app can allow it.
    private(set) var microphoneDenied = false
    /// A recording is being opened or saved, so no other one can start.
    private(set) var isPreparing = false
    private(set) var speakerModelInstalled: Bool
    /// How far the speaker model's download is; nil when none runs.
    private(set) var speakerDownload: ModelDownloader.Progress?
    /// Why its last download failed. It stands beside its button, not with what happened to a recording.
    private(set) var speakerIssue: String?
    var configuration: MediaConfiguration {
        didSet { save() }
    }

    let runner: MediaJobRunner?
    var isRecording: Bool { recordingStartedAt != nil }
    /// Set by the container: dictation and its keyboard session hold the microphone.
    @ObservationIgnored var dictationHoldsMicrophone: () -> Bool = { false }
    /// Set by the container: a dictation without text waits on Home, only in memory.
    @ObservationIgnored var keepsRecording: () -> Bool = { false }
    /// Set by the container: stops the given recording if it plays, or without one whatever plays.
    @ObservationIgnored var stopPlayback: (_ recordingID: String?) -> Void = { _ in }

    @ObservationIgnored private let history: HistoryStore?
    @ObservationIgnored private let draftsDirectory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let recorder: any AudioRecording
    @ObservationIgnored private let requestMicrophone: () async -> Bool
    @ObservationIgnored private let makeRecording: RecordingFactory
    @ObservationIgnored private let activity: LiveActivityController
    @ObservationIgnored private var recording: MicrophoneRecording?
    @ObservationIgnored private var audioWatch: Task<Void, Never>?
    /// The last recording being saved, and interrupted ones being recovered.
    @ObservationIgnored private(set) var saving: Task<Void, Never>?
    @ObservationIgnored private(set) var recovery: Task<Void, Never>?
    /// A recording that stops in the background still reaches History; its transcription can resume later.
    @ObservationIgnored private let backgroundTime = BackgroundTime.system("Save recording")
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "transcribe")
    private static let configurationKey = "ios.transcribe.configuration"
    private static let unlistedKey = "ios.transcribe.unlistedRecordings"
    private static let unreadableKey = "ios.transcribe.unreadableRecordings"
    /// Bluetooth can take seconds to open or to hand over to the iPhone's own microphone.
    static let longestSilence: TimeInterval = 10

    /// The speaker model on this iPhone. Tests pass one that downloads nothing.
    struct SpeakerModel {
        var isInstalled: () -> Bool = { LocalSpeakerDiarizer.isInstalled }
        var download: (@escaping ModelDownloader.ProgressHandler) async throws -> Void = Self.downloadPinned

        private static func downloadPinned(_ progress: @escaping ModelDownloader.ProgressHandler) async throws {
            try await ModelDownloader.shared.downloadSpeakerModel(progress: progress)
        }
    }

    @ObservationIgnored private let speakerModel: SpeakerModel
    @ObservationIgnored private let recordingTitles: RecordingTitle
    @ObservationIgnored private(set) var speakerDownloadTask: Task<Void, Never>?

    typealias RecordingFactory = (URL, @escaping @Sendable (String, any Error) -> Void) throws -> MicrophoneRecording

    /// Tests pass a recorder that plays samples, a disk that fails and an online service that answers
    /// when told to; nothing opens a microphone or a connection then.
    init(history: HistoryStore?, factory: EngineFactory, directory: URL, speech: ASRConfig,
         dictionary: @escaping @MainActor () -> [DictionaryEntry] = { [] },
         defaults: UserDefaults = .standard, runner: MediaJobRunner? = nil, recorder: any AudioRecording = TranscribeController.microphone(),
         requestMicrophone: @escaping () async -> Bool = { await AudioRecorder.requestMicrophoneAccess() },
         makeRecording: @escaping RecordingFactory = { try MicrophoneRecording(directory: $0, onFailure: $1) },
         activity: LiveActivityController = .shared, speakerModel: SpeakerModel = SpeakerModel(),
         recordingTitles: RecordingTitle = .localized) {
        self.history = history
        self.defaults = defaults
        self.recorder = recorder
        self.requestMicrophone = requestMicrophone
        self.makeRecording = makeRecording
        self.activity = activity
        self.speakerModel = speakerModel
        self.recordingTitles = recordingTitles
        speakerModelInstalled = speakerModel.isInstalled()
        MediaJobRunner.removeLeftovers(in: directory)
        try? FileManager.default.removeItem(at: Self.imports)
        draftsDirectory = directory.appendingPathComponent("MeetingDrafts", isDirectory: true)
        self.runner = runner ?? history.map { MediaJobRunner(history: $0, directory: directory, factory: factory, dictionary: dictionary) }
        if let data = defaults.data(forKey: Self.configurationKey),
           let saved = try? JSONDecoder().decode(MediaConfiguration.self, from: data) {
            configuration = saved
        } else {
            configuration = Self.configuration(matching: speech)
        }
        self.runner?.onChange = { [weak self] in Task { await self?.reload() } }
        recorder.interruptionHandler = { [weak self] error in
            Task { @MainActor in self?.endRecording(because: error) }
        }
        if history == nil { untilReopened = PhoneFailure.transcribeClosed }
    }

    /// Long recordings go to disk while they run, never into memory.
    nonisolated static func microphone() -> AudioRecorder {
        let recorder = AudioRecorder()
        recorder.retainsSamples = false
        return recorder
    }

    /// The media model that matches the dictation model, when media supports it.
    static func configuration(matching speech: ASRConfig) -> MediaConfiguration {
        var configuration = MediaConfiguration(language: speech.language, identifySpeakers: false, localModel: .apple)
        switch speech.kind {
        case .fluidAudio: configuration.selectModelChoice("coreml:\(speech.model)")
        case .transcribeCpp: configuration.selectModelChoice("gguf:\(speech.model)")
        case .whisperKit where speech.whisperModel == WhisperModelVariant.turboCompressed.rawValue:
            configuration.selectLocalModel(.whisperTurboCompressed)
        case .soniox where !speech.needsModel: configuration.selectModelChoice("soniox:\(speech.speechModelID)")
        default: configuration.selectLocalModel(.apple)
        }
        return configuration
    }

    private func save() {
        if let data = try? JSONEncoder().encode(configuration) { defaults.set(data, forKey: Self.configurationKey) }
    }

    func reload() async {
        guard let history else { return }
        do {
            #if DEBUG
            if DebugFailure.current == .transcriptsRead, !documents.isEmpty { throw DebugFailure.missingFile }
            #endif
            let titles = recordingTitles
            let (page, shown) = try await Task.detached(priority: .userInitiated) {
                var page = try history.documentPage(limit: 200)
                #if DEBUG
                DebugFailure.change(&page.documents)
                #endif
                return (page, Self.shownTitles(of: page.documents, in: history, titles))
            }.value
            documents = page.documents
            shownTitles = shown
            unreadableTranscripts = page.unreadable
            listIssue = nil
        } catch {
            listIssue = PhoneFailure.transcripts(error)
        }
    }

    /// Only a title that may be the fixed English one needs its recording, which says whether it was
    /// imported from a file of that name.
    private nonisolated static func shownTitles(of documents: [TranscriptDocument], in history: HistoryStore,
                                                _ titles: RecordingTitle) -> [String: String] {
        var shown: [String: String] = [:]
        for document in documents where titles.text(document.title, asset: nil) != document.title {
            let asset = document.recordingID.flatMap { try? history.recording(id: $0) }
            shown[document.id] = titles.text(document.title, asset: asset)
        }
        return shown
    }

    /// The transcript's title as people read, share and hear it. The saved one stays as it is.
    func title(of document: TranscriptDocument) -> String { shownTitles[document.id] ?? document.title }

    /// What Copy and Share hand over: the title, then who said what.
    func text(of document: TranscriptDocument) -> String {
        (try? TranscriptExport.data(document, format: .txt, title: title(of: document))).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    #if DEBUG
    /// A failure for simulator screenshots (`DebugFailure`).
    func debugShow(issue: String) { self.issue = issue }
    /// A deletion that never ends; nothing is deleted.
    func debugShow(deleting document: TranscriptDocument) { deleting.insert(document.id) }
    #endif

    func clearIssue() {
        issue = nil
        started = nil
        failedDeletion = nil
        runner?.clearIssue()
    }

    // MARK: - Import

    /// Files from the document picker are security scoped: read them while
    /// access lasts, then the job owns a normalized copy.
    func importFile(_ url: URL) {
        guard let runner, !isRecording, !runner.isBusy else { return }
        clearIssue()
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let staging = Self.imports.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = staging.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
        } catch {
            // Half a copy would only take up the space that is missing.
            try? FileManager.default.removeItem(at: staging)
            issue = PhoneFailure.fileImport(explained(error))
            return
        }
        runner.importFile(copy, configuration: configuration)
        Task {
            await runner.finished()
            try? FileManager.default.removeItem(at: staging)
            // Without a document nothing was added, which the system's own errors do not say.
            guard case .failed(let error) = runner.outcome, runner.document == nil, !FailureText.isOwn(error) else { return }
            runner.clearIssue()
            issue = PhoneFailure.fileImport(explained(error))
        }
    }

    private static var imports: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Imports", isDirectory: true)
    }

    /// Names a full iPhone, which the system reports in many ways.
    private func explained(_ error: any Error) -> any Error {
        MeetingAudioStore.explained(error, at: FileManager.default.temporaryDirectory)
    }

    // MARK: - Recording

    func startRecording() async {
        guard history != nil, !isRecording, !isPreparing, runner?.isBusy != true else { return }
        clearIssue()
        isPreparing = true
        defer { isPreparing = false }
        // iOS asks the first time. Without an answer, opening the microphone could only fail.
        microphoneDenied = !(await requestMicrophone())
        guard !microphoneDenied else {
            issue = PhoneFailure.recordingStart(RecordingPrerequisiteError(RecordingPrerequisites.microphoneNotAllowed))
            return
        }
        guard !dictationHoldsMicrophone() else {
            issue = String(localized: "End the keyboard session or dictation before recording.")
            return
        }
        stopPlayback(nil)
        do {
            try FileManager.default.createDirectory(at: draftsDirectory, withIntermediateDirectories: true)
            let recording = try makeRecording(draftsDirectory) { [weak self] id, error in
                Task { @MainActor in
                    guard let self, self.recording?.id == id else { return }
                    self.endRecording(because: error)
                }
            }
            recorder.samplesHandler = { recording.append($0) }
            do { try recorder.start(microphone: .systemDefault) } catch {
                recorder.samplesHandler = nil
                await recording.discard()
                throw error
            }
            self.recording = recording
            recordingStartedAt = Date()
            audioWatch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self?.checkForAudio()
                }
            }
            Self.log.notice("recording started")
        } catch {
            issue = PhoneFailure.recordingStart(explained(error))
        }
    }

    func stopRecording() { endRecording() }

    /// An input that stays open without sound reports nothing by itself.
    func checkForAudio() {
        guard let recording, recording.secondsWithoutAudio > Self.longestSilence else { return }
        endRecording(because: AudioRecorderError.noAudio(""))
    }

    /// Saves what was recorded and transcribes it. `cause` is set when Glyvox stopped by itself:
    /// the reason shows at once, and what became of the audio follows it.
    private func endRecording(because cause: (any Error)? = nil) {
        guard let recording else { return }
        _ = recorder.stop()
        recorder.samplesHandler = nil
        audioWatch?.cancel()
        recordingStartedAt = nil
        self.recording = nil
        isPreparing = true
        issue = cause.map { PhoneFailure.recordingStopped($0) }
        if let cause { Self.log.error("recording stopped by itself: \(LogText.code(cause), privacy: .public)") }
        saving = Task {
            await backgroundTime.hold(UUID(), expired: {}) { await save(recording, cause: cause) }
            isPreparing = false
        }
    }

    private func save(_ recording: MicrophoneRecording, cause: (any Error)?) async {
        guard let history, let runner else { return }
        unlisted.append(recording.id)
        do {
            let asset = try await recording.save(to: history) { failure in (cause ?? failure).map { PhoneFailure.recordingStopped($0) } }
            let document = try runner.add(asset, configuration: configuration)
            unlisted.removeAll { $0 == asset.id }
            if let cause = cause ?? recording.failure { issue = PhoneFailure.recordingStopped(cause, then: PhoneFailure.recordingKept) }
            // While another transcription runs, it waits in the list as ready.
            if !runner.isBusy { started = (document.id, nil) }
            runner.resume(id: document.id)
            await reload()
        } catch MeetingError.noAudio {
            unlisted.removeAll { $0 == recording.id }
            issue = (cause ?? recording.failure).map { PhoneFailure.recordingStopped($0, then: PhoneFailure.nothingRecorded) }
                ?? FailureText.reason(MeetingError.noAudio)
        } catch {
            issue = PhoneFailure.recordingSave(explained(error), stoppedBy: cause ?? recording.failure)
            Self.log.error("recording could not be saved: \(LogText.code(error), privacy: .public)")
        }
    }

    /// Saves recordings Glyvox could not finish: iOS closed the app, it crashed, or the iPhone was full.
    /// They wait in the list instead of starting by themselves, since a transcription may be what ended the app.
    func recoverInterrupted() {
        guard let history, let runner, !isRecording, !isPreparing, recovery == nil, deleting.isEmpty else { return }
        let directory = draftsDirectory
        // Listed before another recording can start, so its draft is never among them.
        guard let found = try? MeetingAudioStore.scanDrafts(in: directory) else {
            Self.log.error("interrupted recordings could not be listed")
            return
        }
        let ids = Set(unlisted + found.drafts.map(\.id))
        guard !ids.isEmpty || found.unreadable > 0 else { return }
        unlisted = Array(ids)
        recovery = Task {
            let result = await Task.detached(priority: .userInitiated) {
                MeetingAudioStore.recover(found.drafts, directory: directory, history: history)
            }.value
            var listed = 0, waiting = result.waiting.first
            for id in ids {
                do {
                    if let asset = try history.recording(id: id), try history.document(recordingID: id) == nil {
                        try runner.add(asset, configuration: configuration)
                        listed += 1
                    }
                    unlisted.removeAll { $0 == id }
                } catch { waiting = explained(error) }
            }
            let unreadable = found.unreadable + result.unreadable
            // Said once: nothing can be done about it, and the files stay.
            let isNews = unreadable > defaults.integer(forKey: Self.unreadableKey)
            defaults.set(unreadable, forKey: Self.unreadableKey)
            let told = [listed > 0 ? PhoneFailure.recordingsRecovered(listed) : nil,
                        isNews ? PhoneFailure.recordingUnreadable : nil,
                        waiting.map { PhoneFailure.recordingSave($0) }].compactMap(\.self)
            if !told.isEmpty { issue = FailureText.sentences(told) }
            Self.log.notice("interrupted recordings listed=\(listed) waiting=\(result.waiting.count) unreadable=\(unreadable)")
            await reload()
            recovery = nil
        }
    }

    /// Recordings that may be saved without being in the list yet. If Glyvox closes in between,
    /// the next launch still lists them. Deleted transcripts are never among them.
    private var unlisted: [String] {
        get { defaults.stringArray(forKey: Self.unlistedKey) ?? [] }
        set { defaults.set(newValue, forKey: Self.unlistedKey) }
    }

    // MARK: - Documents

    func isDeleting(_ document: TranscriptDocument) -> Bool { deleting.contains(document.id) }

    func isRunning(_ document: TranscriptDocument) -> Bool {
        runner?.isBusy == true && (runner?.document?.id ?? started?.id) == document.id
    }

    /// The list is read again only when a job ends; until then the job has the newer copy.
    private func latest(_ document: TranscriptDocument) -> TranscriptDocument {
        guard let newer = runner?.document, newer.id == document.id, newer.revision > document.revision else { return document }
        return newer
    }

    /// A transcription that ended with the app still says it is running; it is paused at its last checkpoint.
    func stage(of document: TranscriptDocument) -> TranscriptDocument.Stage {
        let document = latest(document)
        return switch document.stage {
        case .transcribing, .identifyingSpeakers: isRunning(document) ? document.stage : .paused
        case .ready, .completed, .paused, .failed: document.stage
        }
    }

    /// What the list and the transcript's page say it is doing.
    func status(of document: TranscriptDocument) -> String {
        isDeleting(document) ? String(localized: "Deleting…") : stage(of: document).title
    }

    /// Why a transcript is not finished, or that it misses a part. The list and its page both show it.
    func notice(for document: TranscriptDocument) -> TranscriptNotice? {
        guard !isRunning(document), !isDeleting(document) else { return nil }
        let document = latest(document)
        // Not saved with the transcript, such as when its recording is gone or the iPhone is full.
        if let started, started.id == document.id, let unsaved = started.issue ?? runner?.issue, unsaved != document.issue {
            return TranscriptNotice(text: unsaved, isProblem: true)
        }
        return document.notice.map { TranscriptNotice(text: $0, isProblem: stage(of: document) != .paused) }
    }

    /// Why the last job failed, unless its transcript already says so in the list.
    var jobIssue: String? {
        guard let issue = runner?.issue else { return nil }
        let id = runner?.document?.id ?? started?.id
        return documents.contains { $0.id == id && notice(for: $0)?.text == issue } ? nil : issue
    }

    /// Starts a recording that waits in the list, or continues one from its last checkpoint. Before the
    /// first checkpoint it takes the options chosen now, so a model that cannot run is no dead end.
    func transcribe(_ document: TranscriptDocument) {
        guard let history, let runner, !runner.isBusy, !isDeleting(document) else { return }
        clearIssue()
        do {
            var document = document
            if takesOptions(document) {
                document.configuration = configuration
                document = try history.updateDocument(document)
            }
            started = (document.id, nil)
            runner.resume(id: document.id)
        } catch {
            started = (document.id, FailureText.reason(explained(error)))
        }
    }

    private func takesOptions(_ document: TranscriptDocument) -> Bool {
        document.completedSeconds == 0 && document.turns.isEmpty && !document.diarizationComplete
            && document.remoteFileID == nil && document.remoteJobID == nil
    }

    /// Who would receive this recording if `transcribe` started now; nil when it stays on this iPhone.
    func service(for document: TranscriptDocument) -> OnlineService? {
        OnlineService((takesOptions(document) ? configuration : document.configuration).asr)
    }

    /// The recording behind a transcript, or nil without one.
    func recording(of document: TranscriptDocument) async -> TranscriptRecording? {
        guard let history, let id = document.recordingID else { return nil }
        return await Task.detached {
            guard let asset = try? history.recording(id: id) else { return nil }
            return TranscriptRecording(id: id, url: history.audioURL(for: asset), duration: asset.duration, note: asset.captureIssue,
                                       isShared: (try? history.sharesRecording(documentID: document.id)) == true)
        }.value
    }

    /// Deletes a transcript with its recording, and what an online service still holds of it.
    /// Returns false when nothing was deleted; `failedDeletion` then says why and the transcript stays.
    @discardableResult
    func delete(_ document: TranscriptDocument) async -> Bool {
        guard let history, let runner, deleting.insert(document.id).inserted else { return false }
        defer { deleting.remove(document.id) }
        failedDeletion = nil
        if let recording = document.recordingID { stopPlayback(recording) }
        do {
            // It may be removing a draft of this recording, and it does not start again meanwhile.
            await recovery?.value
            if isRunning(document) {
                runner.cancel()
                await runner.finished()
                runner.clearIssue()
            }
            try await runner.cleanRemote(documentID: document.id)
            let drafts = draftsDirectory
            try await Task.detached {
                if let recording = document.recordingID { try MeetingAudioStore.removeDraft(id: recording, in: drafts) }
                try history.deleteDocumentAndRecording(id: document.id)
            }.value
            documents.removeAll { $0.id == document.id }
            await reload()
            return true
        } catch {
            failedDeletion = FailedDeletion(documentID: document.id, reason: PhoneFailure.nothingDeleted(explained(error)))
            return false
        }
    }

    func measureUnusedRecordings() async {
        guard let history else { return }
        let waiting = Set(unlisted)
        do {
            unusedRecordings = try await Task.detached(priority: .userInitiated) { try history.unusedRecordings(excluding: waiting) }.value
        } catch {
            Self.log.error("recordings without a transcript could not be counted: \(LogText.code(error), privacy: .public)")
        }
    }

    /// Deletes the recordings the person was asked about, never one that arrived since.
    /// Returns why some are still there.
    func deleteUnusedRecordings(_ recordings: UnusedRecordings) async -> String? {
        guard let history else { return nil }
        let waiting = unlisted
        let ids = recordings.ids.filter { !waiting.contains($0) }
        var reason: String?
        do { try await Task.detached { try history.deleteUnusedRecordings(ids) }.value } catch { reason = FailureText.reason(explained(error)) }
        await measureUnusedRecordings()
        return reason
    }

    func downloadSpeakerModel() {
        guard speakerDownloadTask == nil else { return }
        speakerDownload = ModelDownloader.Progress(fraction: nil, currentFile: "")
        speakerIssue = nil
        speakerDownloadTask = Task { [weak self, speakerModel] in
            var failure: (any Error)?
            do {
                try await speakerModel.download { progress in
                    // One that arrives after the end must not show a download again.
                    Task { @MainActor in if self?.speakerDownload != nil { self?.speakerDownload = progress } }
                }
            } catch { failure = error }
            guard let self else { return }
            speakerDownload = nil
            speakerDownloadTask = nil
            speakerModelInstalled = speakerModel.isInstalled()
            // Cancel is no failure; what arrived so far stays for the next time.
            if let failure, !speakerModelInstalled, !Task.isCancelled { speakerIssue = PhoneFailure.speakerModel(failure) }
        }
    }

    func cancelSpeakerDownload() { speakerDownloadTask?.cancel() }
}

/// What a transcript says about itself below its status.
struct TranscriptNotice: Equatable {
    let text: String
    /// False for one the person paused, which only needs Resume.
    let isProblem: Bool
}

/// A transcript that is still there, and why.
struct FailedDeletion: Equatable {
    let documentID: String
    let reason: String
}

/// What a transcript's page needs to know about its recording.
struct TranscriptRecording: Equatable, Sendable {
    let id: String
    /// Nil when the file is gone.
    let url: URL?
    let duration: Double
    /// What is missing from it, such as the end of an interrupted one.
    let note: String?
    /// Something else in Glyvox uses it, so it outlives this transcript.
    let isShared: Bool
}
