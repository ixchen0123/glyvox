import AppKit
import GlyvoxCore
import Observation

@MainActor @Observable
final class MeetingController {
    enum State { case idle, starting, recording, finishing }
    private(set) var state = State.idle
    var isBusy: Bool { state != .idle }
    var isPresented = false
    private(set) var elapsed: Double = 0
    private(set) var microphoneLevel: Float = 0
    private(set) var systemLevel: Float = 0
    private(set) var microphoneReceived = false
    private(set) var systemReceived = false
    private(set) var microphoneEnabled = true
    private(set) var sourceName = String(localized: "All Apps")
    /// The name the recording is saved under; empty uses the library's default.
    private(set) var title = ""
    private(set) var startedAt: Date?
    @ObservationIgnored private var lastStatusAt = Date.distantPast
    @ObservationIgnored private var lastAudioAt = Date.distantPast
    private(set) var saved: RecordingAsset?
    /// FaceTime and Phone, while either runs. The setup sheet follows it.
    private(set) var runningCallApps: Set<String> = []
    /// This recording may miss the other person in a FaceTime or Phone call (AD-379). Stays until it stops.
    private(set) var mayMissCaller = false
    @ObservationIgnored var readCallApps: @MainActor () -> Set<String> = CallRecordingNotice.runningApps
    /// Told once per recording of All Apps, when one of them opens after it began and neither ran before.
    @ObservationIgnored var onCallAppOpened: (() -> Void)?
    private enum CallAppNotice { case none, waiting, told }
    @ObservationIgnored private var callAppNotice = CallAppNotice.none
    @ObservationIgnored private var recordsAllApps = false
    private(set) var drafts: [MeetingDraft] = []
    var issue: String?
    private(set) var recoveryIssue: String?
    var onBusyChanged: ((Bool) -> Void)?
    /// Told once, after saving, when a recording ended without the user stopping it, could not
    /// be saved (AD-295) or misses part of the microphone (AD-377).
    @ObservationIgnored var onUnexpectedStop: ((String) -> Void)?
    private var stopNotice: String?
    private var draftsSeen = false
    /// False when every draft was cut off before any audio arrived. One that cannot be checked counts as audio.
    private var draftsHoldAudio = false
    /// What the menu keeps until Transcribe has been open: that notice, or recordings a
    /// crash or restart cut off.
    var unseenStop: String? {
        stopNotice ?? (draftsSeen || drafts.isEmpty || isBusy ? nil
            : draftsHoldAudio ? String(localized: "Any captured audio remains available for recovery in Transcribe.")
            : String(localized: "Nothing was recorded."))
    }
    /// Display-only live transcript (AD-084). The saved transcript still comes
    /// from the post-recording job; this text is never stored.
    private(set) var liveTranscriptActive = false
    private(set) var liveText = ""
    private(set) var liveIssue: String?
    typealias LivePreviewStarter = @MainActor (@escaping @Sendable (String) -> Void, @escaping @Sendable (String) -> Void) async -> (any SpeechPreviewSession)?
    /// Nil when live preview is off. Set by the container.
    @ObservationIgnored var livePreviewStarter: LivePreviewStarter?
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var liveSession: (any SpeechPreviewSession)?
    @ObservationIgnored private var liveMixer: MeetingPreviewMixer?
    @ObservationIgnored let directory: URL
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored let canStart: () -> Bool
    @ObservationIgnored private var session: (any MeetingCapturing)?
    typealias CaptureFactory = (URL, Bool, @escaping @Sendable (MeetingCaptureStatus) -> Void, @escaping @Sendable (String) -> Void) throws -> any MeetingCapturing
    @ObservationIgnored var captureFactory: CaptureFactory = { try MeetingCaptureSession(directory: $0, microphone: $1, onStatus: $2, onFailure: $3) }
    @ObservationIgnored var sourceProvider: @Sendable () async throws -> [MeetingAudioSource] = { try await MeetingCaptureSession.sources() }
    /// Reads the permission without asking for it. Listing or capturing apps
    /// without it makes macOS ask, which a command must never cause.
    @ObservationIgnored var mayCaptureApps: () -> Bool = { CGPreflightScreenCaptureAccess() }
    /// The clock and the disk. Tests replace them, so no recording waits for hours or fills a disk.
    struct Surroundings {
        var now: @MainActor () -> Date = { Date() }
        var sleep: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
        var freeSpace: @MainActor (URL) throws -> Int64? = {
            try $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        }
        var recover: @Sendable (MeetingDraft, URL, HistoryStore, Bool) throws -> RecordingAsset = {
            try MeetingAudioStore.recover($0, directory: $1, history: $2, interrupted: $3)
        }
    }
    @ObservationIgnored var surroundings = Surroundings()
    /// Two raw tracks, final stereo WAV and its adopted copy can coexist during finalization.
    private static let spaceToStart: Int64 = 2_000_000_000
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var leavingObservers: [NSObjectProtocol] = []
    init(directory: URL, history: HistoryStore, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, canStart: @escaping () -> Bool) {
        self.directory = directory; self.history = history; self.canStart = canStart
        refreshDrafts()
        // The lock alone ends nothing: a call goes on behind it. Another user must not be recorded (AD-339).
        for (name, reason) in [(NSWorkspace.willSleepNotification, String(localized: "Recording stopped when the Mac went to sleep.")),
                               (NSWorkspace.sessionDidResignActiveNotification, String(localized: "Recording stopped when the Mac switched to another user."))] {
            leavingObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.interrupt(.unexpected(reason)) }
            })
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            leavingObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshCallApps() }
            })
        }
    }
    func noteStopSeen() { stopNotice = nil; draftsSeen = true }
    func refreshDrafts() {
        do {
            let scan = try MeetingAudioStore.scanDrafts(in: directory)
            drafts = scan.drafts
            draftsHoldAudio = drafts.contains { (try? MeetingAudioStore.isEmpty(id: $0.id, directory: directory)) != true }
            recoveryIssue = scan.unreadable > 0 ? String(localized: "\(scan.unreadable) unfinished recordings could not be read. Check folder access. Other recordings can still be recovered. Remove Audio Files in Settings clears the unreadable ones, but it also deletes all your saved audio.") : nil
        } catch { recoveryIssue = FailureText.because(String(localized: "Unfinished recordings could not be checked. Your saved recordings are not affected."), error) }
    }
    func refreshCallApps() {
        let running = readCallApps()
        guard running != runningCallApps else { return }
        let opened = !running.isSubset(of: runningCallApps)
        runningCallApps = running
        guard opened, recordsAllApps, state == .starting || state == .recording else { return }
        mayMissCaller = true
        if callAppNotice == .none { callAppNotice = .waiting }
        tellOpenedCallApp()
    }
    /// Waits for a start that may still fail.
    private func tellOpenedCallApp() {
        guard callAppNotice == .waiting, state == .recording else { return }
        callAppNotice = .told
        onCallAppOpened?()
    }
    /// `bundleID` belongs to the app chosen with `applicationID`.
    func start(applicationID: Int32?, bundleID: String? = nil, microphoneID: String?, microphone: Bool, microphoneChannel: Int? = nil, sourceName: String = String(localized: "All Apps"), title: String = "") {
        guard !isBusy, canStart() else { return }
        refreshCallApps()
        recordsAllApps = applicationID == nil
        mayMissCaller = CallRecordingNotice.isNeeded(applicationID: applicationID, bundleID: bundleID, running: runningCallApps)
        // The setup sheet or the command's notice named both apps already, so another one adds nothing.
        callAppNotice = mayMissCaller ? .told : .none
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines); startedAt = nil
        state = .starting; onBusyChanged?(true); saved = nil; issue = nil; elapsed = 0
        microphoneReceived = false; systemReceived = false; microphoneLevel = 0; systemLevel = 0
        microphoneEnabled = microphone; self.sourceName = sourceName; lastStatusAt = surroundings.now(); lastAudioAt = lastStatusAt
        generation = UUID(); let token = generation
        task = Task { [self] in
            do {
                if let free = try surroundings.freeSpace(directory), free < Self.spaceToStart { throw MeetingError.diskSpaceToStart(Self.spaceToStart) }
                let capture = try captureFactory(directory, microphone, { [weak self] status in
                    Task { @MainActor in
                        guard let self, self.generation == token, self.state == .recording else { return }
                        self.lastStatusAt = self.surroundings.now()
                        if status.microphoneReceived || status.systemReceived { self.lastAudioAt = self.lastStatusAt }
                        self.microphoneLevel = status.microphoneLevel; self.systemLevel = status.systemLevel
                        self.microphoneReceived = status.microphoneReceived; self.systemReceived = status.systemReceived
                    }
                }, { [weak self] message in
                    Task { @MainActor in guard self?.generation == token else { return }; await self?.interrupt(.unexpected(message)) }
                })
                session = capture
                try Task.checkCancellation()
                try await capture.start(applicationID: applicationID, microphoneID: microphoneID, includeMicrophone: microphone, microphoneChannel: microphoneChannel)
                try Task.checkCancellation()
                state = .recording; lastAudioAt = surroundings.now(); lastStatusAt = lastAudioAt
                startLiveTranscript(capture: capture, token: token)
                tellOpenedCallApp()
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording audio for transcription")
                let surroundings = surroundings
                let started = surroundings.now()
                startedAt = started
                timer = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await surroundings.sleep(1) } catch { return }
                        guard let self, self.state == .recording else { return }
                        let now = surroundings.now()
                        self.elapsed = now.timeIntervalSince(started)
                        if now.timeIntervalSince(self.lastStatusAt) > 3 {
                            self.microphoneReceived = false; self.systemReceived = false
                            self.microphoneLevel = 0; self.systemLevel = 0
                        }
                        if now.timeIntervalSince(self.lastAudioAt) >= 15 {
                            await self.end(.unexpected(String(localized: "Recording stopped because no audio was received for 15 seconds."))); return
                        }
                        if self.elapsed >= MediaConfiguration.maximumDuration { await self.end(.unexpected(String(localized: "Recording stopped at the two-hour limit."))); return }
                    }
                }
            } catch {
                issue = error is CancellationError ? issue ?? String(localized: "Recording start cancelled.") : MeetingError.notStarted(error)
                if let capture = session {
                    _ = try? await capture.stop(reason: issue)
                    // A capture that ended by itself says where its audio is, but none had arrived (AD-358).
                    if (try? MeetingAudioStore.discardEmpty(id: capture.id, directory: directory)) == true,
                       issue.map(Self.namesPage) == true { issue = MeetingError.didNotStart }
                }
                session = nil; finish(); refreshDrafts()
            }
        }
    }
    func cancelStart() { task?.cancel() }

    /// Waits for a recording just started, so its command reports real capture.
    /// A caller that stops waiting cancels the start.
    func started() async throws {
        await withTaskCancellationHandler { await task?.value } onCancel: { Task { @MainActor in self.cancelStart() } }
        try Task.checkCancellation()
        guard state == .recording else {
            if let issue { throw RecordingPrerequisiteError(issue) }
            throw MediaError.busy
        }
    }

    private func startLiveTranscript(capture: any MeetingCapturing, token: UUID) {
        guard let starter = livePreviewStarter else { return }
        liveTranscriptActive = true
        liveText = ""; liveIssue = nil
        // Callbacks belong to this recording; a later or stopped recording rejects them.
        let onText: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in
                guard let self, self.generation == token, self.state == .recording, self.liveTranscriptActive else { return }
                self.liveText = String(text.suffix(1_500)); self.liveIssue = nil
            }
        }
        let onIssue: @Sendable (String) -> Void = { [weak self] issue in
            Task { @MainActor in
                guard let self, self.generation == token, self.state == .recording, self.liveTranscriptActive else { return }
                self.liveText = ""; self.liveIssue = issue
            }
        }
        liveTask = Task { [weak self] in
            let session = await starter(onText, onIssue)
            guard let session else { return }
            guard let self, !Task.isCancelled, self.generation == token, self.state == .recording, self.liveTranscriptActive else {
                session.cancel(); return
            }
            let mixer = MeetingPreviewMixer { session.append($0) }
            self.liveSession = session
            self.liveMixer = mixer
            capture.previewAudioHandler = { track, samples, offset in mixer.append(samples, track: track, at: offset) }
        }
    }

    private func stopLiveTranscript() {
        liveTask?.cancel(); liveTask = nil
        session?.previewAudioHandler = nil
        liveMixer?.finish(); liveMixer = nil
        liveSession?.cancel(); liveSession = nil
        liveTranscriptActive = false; liveText = ""; liveIssue = nil
    }
    /// Who ended the recording. Only an ending nobody asked for is announced.
    private enum Ending {
        case user, quit
        /// Sleep, Glyvox's own limits or a capture failure.
        case unexpected(String)

        var reason: String? {
            switch self {
            case .user: nil
            case .quit: String(localized: "Recording stopped when Glyvox quit.")
            case .unexpected(let reason): reason
            }
        }
    }
    private func interrupt(_ ending: Ending) async {
        if state == .starting { issue = ending.reason; task?.cancel() }
        else { await end(ending) }
    }
    func stop() async { await end(.user) }
    private func end(_ ending: Ending) async {
        guard state == .recording, let capture = session else { return }
        // Little space usually still holds the finished file. Only a save that fails too asks to recover it (AD-322).
        let reason = ending.reason == MeetingError.diskSpace.localizedDescription
            ? String(localized: "Recording stopped because disk space is low.") : ending.reason
        var notice: String?
        state = .finishing; timer?.cancel(); timer = nil; mayMissCaller = false
        // Free the speech engine before saving; the saved transcript never uses this text.
        stopLiveTranscript()
        do {
            let draft = try await capture.stop(reason: reason)
            let directory = directory; let history = history; let recover = surroundings.recover
            saved = try await Task.detached { try recover(draft, directory, history, reason != nil) }.value
            let missed = lossMessages(in: draft)
            var notes = reason.map { [$0] + missed } ?? [saved?.captureIssue].compactMap { $0 }
            if !title.isEmpty, let id = saved?.id {
                do { saved = try history.renameRecording(id: id, title: title) } catch {
                    notes.append(String(localized: "The recording is saved in Transcribe, but its name could not be saved."))
                }
            }
            issue = notes.isEmpty ? nil : FailureText.sentences(notes)
            // The notice stays for five seconds. When the microphone came and went before it was gone, the last
            // sentence is the one that matters; the details name every gap.
            let told = [reason].compactMap { $0 } + missed.suffix(1)
            notice = told.isEmpty ? nil : Self.adding(String(localized: "What was recorded is saved in Transcribe."), to: FailureText.sentences(told))
        } catch MeetingError.noAudio {
            _ = try? MeetingAudioStore.discardEmpty(id: capture.id, directory: directory)
            notice = nothingArrived(reason)
        } catch where (try? MeetingAudioStore.discardEmpty(id: capture.id, directory: directory)) == true {
            // Saving failed, but there was nothing to save or recover.
            notice = nothingArrived(reason)
        } catch {
            issue = Self.adding(String(localized: "Any captured audio remains available for recovery in Transcribe."), to: MeetingError.notSaved(error))
            // A failed save is told even when the user stopped the recording.
            notice = issue
        }
        session = nil; finish(); refreshDrafts()
        NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
        if case .quit = ending { return }
        guard let notice else { return }
        stopNotice = notice
        onUnexpectedStop?(notice)
    }
    /// What the microphone stopped delivering. App audio that is missing stays in the details: apps that
    /// play nothing may deliver nothing (AD-377).
    private func lossMessages(in draft: MeetingDraft) -> [String] {
        (draft.losses ?? []).filter { $0.track == .microphone }.map(\.message)
    }
    /// Nothing arrived, so nothing waits for recovery.
    private func nothingArrived(_ reason: String?) -> String? {
        issue = MeetingError.noAudio.localizedDescription
        // A reason that says where the audio is does not hold here.
        return reason.map(Self.namesPage) == true ? issue
            : FailureText.sentences(reason ?? "", String(localized: "Nothing was recorded."))
    }
    /// Says where the audio is once: some reasons already name the page.
    private static func adding(_ whereabouts: String, to reason: String) -> String {
        namesPage(reason) ? reason : FailureText.sentences(reason, whereabouts)
    }
    private static func namesPage(_ reason: String) -> Bool { reason.contains(Page.meetings.title) }
    /// Returns once a started recovery has saved its recording or failed.
    func recovered() async { await task?.value }
    func recover(_ draft: MeetingDraft) {
        guard !isBusy, canStart() else { return }
        state = .finishing; onBusyChanged?(true); saved = nil; issue = nil
        task = Task {
            defer { finish(); refreshDrafts(); NotificationCenter.default.post(name: .historyEntriesChanged, object: nil) }
            do {
                let history = history; let directory = directory; let recover = surroundings.recover
                saved = try await Task.detached { try recover(draft, directory, history, true) }.value
                issue = saved?.captureIssue
            } catch MeetingError.noAudio where (try? MeetingAudioStore.discardEmpty(id: draft.id, directory: directory)) == true {
                issue = String(localized: "Nothing was recorded, so this empty recording was removed.")
            } catch { issue = MeetingError.notSaved(error) }
        }
    }
    private func finish() {
        stopLiveTranscript()
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        state = .idle; mayMissCaller = false; onBusyChanged?(false)
    }
    func prepareForQuit() async {
        if state == .starting { task?.cancel(); await task?.value }
        if state == .recording { await end(.quit) }
        // A save already in progress must finish before models and process teardown.
        while state == .finishing { try? await Task.sleep(for: .milliseconds(25)) }
    }
    #if DEBUG
    func previewRecording(microphone: Float = 0.16, system: Float = 0.28, receiving: Bool = true, liveText: String? = nil, liveIssue: String? = nil) {
        state = .recording; elapsed = 742
        if liveText != nil || liveIssue != nil {
            liveTranscriptActive = true; self.liveText = liveText ?? ""; self.liveIssue = liveIssue
        }
        microphoneReceived = receiving; systemReceived = receiving
        microphoneLevel = microphone; systemLevel = system
        mayMissCaller = !readCallApps().isEmpty
    }
    func previewStop(_ notice: String) { stopNotice = notice }
    #endif
}
