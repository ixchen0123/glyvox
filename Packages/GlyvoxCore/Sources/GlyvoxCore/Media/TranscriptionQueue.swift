import Foundation
import Observation
import OSLog

/// Transcription jobs that outlive the app: one file at a time through a
/// `MediaJobRunner` of its own, saved as JSON beside History.
///
/// Dictation and every other exclusive job come first. The queue runs only while
/// `allowed` is true; when that changes it stops at the runner's last checkpoint,
/// releases the engine and continues by itself afterwards. It never makes the
/// pipeline busy, so nothing in the app has to wait for a long batch.
///
/// A failure that the next file would meet as well leaves the files with the same setup in the
/// queue (`TranscriptionHold`, AD-431). What an online service may already charge for is never sent
/// again by itself: that file fails, and only a person tries it again.
@MainActor @Observable
public final class TranscriptionQueue {
    public enum Input: Sendable, Equatable {
        /// A file already inside `inputsDirectory`, by name, and the name it had.
        case staged(String, name: String, output: String? = nil)
        /// A recording Transcribe owns. Its audio is never removed by `keep`.
        case recording(id: String, name: String)
    }

    /// The file being transcribed, for the window and the command's progress.
    public struct Activity: Sendable, Equatable {
        public let jobID: String
        public let itemID: String
        public let name: String
        public let label: String
        /// Nil while loading or preparing; otherwise 0 to 1 for this file.
        public let progress: Double?
        /// For this file. Nil until its speed has been measured.
        public let secondsRemaining: Double?
        public let documentID: String?
    }

    public static let retention: TimeInterval = 24 * 60 * 60
    static let jobRetention: TimeInterval = 30 * 24 * 60 * 60

    public private(set) var jobs: [TranscriptionJob] = []
    /// A queue file that could not be saved. Transcripts are in History either way.
    public private(set) var issue: String?
    private var running: (jobID: String, itemID: String, name: String)?
    /// Why files wait, one entry for each setup that has a problem. One whose time has come lets the
    /// next file try, and keeps its count until that file gets an answer.
    public private(set) var holds: [TranscriptionHold] = []

    /// The transcript library changed, as with `MediaJobRunner.onChange`.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Held while files are transcribed, also from one to the next, but not while the queue waits
    /// for a dictation or has nothing to do (AD-410).
    @ObservationIgnored public var keepAwake: AwakeHold?

    public let inputsDirectory: URL
    @ObservationIgnored private let resultsDirectory: URL
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let runner: MediaJobRunner
    @ObservationIgnored private let resolve: @MainActor (TranscriptionJobOptions) async throws -> MediaRequest
    @ObservationIgnored private let setup: @MainActor (TranscriptionJobOptions) -> TranscriptionSetup?
    /// Whether this Mac has no network at all: its state now, then every change.
    @ObservationIgnored private let offline: @Sendable () -> AsyncStream<Bool>
    @ObservationIgnored private let allowed: @MainActor () -> Bool
    @ObservationIgnored private let awaitsAnswer: @MainActor () -> Bool
    @ObservationIgnored private let resumeDelay: Duration
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    /// `answer` waits for a section that its online service already has, and is saved (AD-423). The
    /// other two end the file at once, also during that wait.
    private enum Stop { case user, yield, answer }
    @ObservationIgnored private var stop: Stop?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var loaded = false
    /// Saved jobs this version cannot read. They never run here and are saved again unchanged.
    @ObservationIgnored private var unknownJobs: [RawJSON] = []
    /// The saved list is still in place but was not read, so nothing may replace it and the
    /// files its jobs wait for must stay. `jobs` is empty until it is read again or set aside.
    @ObservationIgnored private var hasUnreadList = false
    /// The saved list is behind, because the last attempt to save it failed.
    @ObservationIgnored private var isUnsaved = false
    /// Whether `issue` says that a finished file left something behind.
    @ObservationIgnored private var hasLeftovers = false
    @ObservationIgnored private var suspensions = 0
    @ObservationIgnored private var isMaintainingData = false
    /// The engine ended a file nobody stopped, so the next attempt waits.
    @ObservationIgnored private var backsOff = false
    @ObservationIgnored private var pump: Task<Void, Never>?
    /// What finished files leave behind, until the list is saved.
    @ObservationIgnored private var removals: [() -> Void] = []
    @ObservationIgnored private var resumption: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    /// Ends the hold whose time comes first.
    @ObservationIgnored private var retryTimer: (date: Date, task: Task<Void, Never>)?
    @ObservationIgnored private var networkWatch: Task<Void, Never>?
    /// The jobs whose setup is being watched.
    @ObservationIgnored private var watchedJobs: Set<String> = []
    /// Only the latest watch counts. An earlier one cannot be ended, and covers fewer jobs.
    @ObservationIgnored private var setupWatch = 0
    /// Files whose next try a person asked for, by item. Every other try is the queue's own.
    @ObservationIgnored private var requested: Set<String> = []
    /// Files that a service did not take, the latest last. The next try is another file's, so one whose
    /// upload always breaks off never keeps the others waiting.
    @ObservationIgnored private var refused: [(item: String, scope: TranscriptionHold.Scope)] = []
    private static let log = Logger(subsystem: "com.ixchen.glyvox", category: "queue")

    /// `resumeDelay` keeps two dictations in a row from reloading the batch's
    /// model in between. `awaitsAnswer` is false while whatever closes `allowed` needs the queue to
    /// stop at once; a dictation or a recording does not. `setup` says what `resolve` would use now;
    /// without it only a full disk holds files back.
    public init(history: HistoryStore, directory: URL, runner: MediaJobRunner,
                resolve: @escaping @MainActor (TranscriptionJobOptions) async throws -> MediaRequest,
                setup: @escaping @MainActor (TranscriptionJobOptions) -> TranscriptionSetup? = { _ in nil },
                allowed: @escaping @MainActor () -> Bool, awaitsAnswer: @escaping @MainActor () -> Bool = { true },
                resumeDelay: Duration = .seconds(3), offline: (@Sendable () -> AsyncStream<Bool>)? = nil,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.history = history; self.runner = runner; self.resolve = resolve; self.allowed = allowed
        self.awaitsAnswer = awaitsAnswer; self.setup = setup
        #if os(macOS)
        self.offline = offline ?? NetworkPath.system.offline
        #else
        self.offline = offline ?? { AsyncStream { $0.yield(false) } }
        #endif
        self.resumeDelay = resumeDelay; self.now = now; self.sleep = sleep
        self.directory = directory
        file = directory.appendingPathComponent("transcription-queue.json")
        inputsDirectory = directory.appendingPathComponent("TranscriptionInputs", isDirectory: true)
        resultsDirectory = directory.appendingPathComponent("TranscriptionResults", isDirectory: true)
        runner.onChange = { [weak self] in self?.noteDocument(); self?.onChange?() }
    }

    // MARK: - State

    public var activity: Activity? {
        guard let running else { return nil }
        return Activity(jobID: running.jobID, itemID: running.itemID, name: running.name, label: runner.activity,
                        progress: runner.progress, secondsRemaining: runner.secondsRemaining, documentID: runner.document?.id)
    }
    /// Files not finished yet, including the current one.
    public var remainingCount: Int { jobs.reduce(0) { $0 + $1.items.count { !$0.state.isFinished } } }
    /// Work remains, but the app is recording, importing or cleaning up, or the files that remain are held.
    public var isWaiting: Bool { running == nil && remainingCount > 0 }
    /// This transcript is the queue's: do not edit, delete or resume it elsewhere.
    public func owns(documentID: String) -> Bool {
        jobs.contains { $0.items.contains { !$0.state.isFinished && $0.documentID == documentID } }
    }
    public func job(_ id: String) -> TranscriptionJob? { jobs.first { $0.id == id } }
    /// What keeps this job's remaining files from starting now. Nil while one of them runs.
    public func hold(jobID: String) -> TranscriptionHold? {
        guard running?.jobID != jobID, let job = job(jobID), !job.isFinished else { return nil }
        return hold(on: setup(job.options))
    }
    private func hold(on setup: TranscriptionSetup?) -> TranscriptionHold? {
        let active = holds.filter { $0.isActive(at: now()) && $0.scope.stops(setup) }
        // The one that a person has to deal with says more than one that ends by itself.
        return active.first(where: \.needsPerson) ?? active.first
    }

    // MARK: - Lifecycle

    /// Call once, only by the app copy that holds the data lease.
    public func start() {
        guard !started else { return }
        // An import that a crash cut off. A job of the window may be using the folder already.
        if allowed() { MediaJobRunner.removeLeftovers(in: directory) }
        load()
        started = true
        purgeExpired()
        watch()
        kick()
    }

    /// Stops at the last checkpoint and starts nothing until `resumeWork()`.
    /// Quitting waits for this before models unload and History closes.
    public func suspendWork() async {
        suspensions += 1
        stopWaiting()
        stopAtOnce()
        await pump?.value
        // The last chance before quitting: a file that finished while the list could not be
        // saved would otherwise be transcribed again.
        // Beside a list that was not read there is no job to save.
        if isUnsaved, !hasUnreadList { persist() }
    }
    public func resumeWork() {
        suspensions = max(0, suspensions - 1)
        kick()
    }

    /// Runs a person's own media work before the rest of the batch. The current
    /// file stops at its last checkpoint and `activity` is nil when `work` starts
    /// a job on the window's runner; the batch continues once that job ends.
    /// Returns false, without calling `work`, when dictation, a recording or a
    /// cleanup took over in the meantime.
    @discardableResult
    public func runFirst(_ work: @MainActor () -> Void) async -> Bool {
        await suspendWork()
        // `allowed` closes as soon as `work` starts a job, so this cannot overlap it.
        defer { resumeWork() }
        guard !isMaintainingData, allowed() else { return false }
        work()
        return true
    }

    /// Stops at the last checkpoint for a cleanup or reset. Unlike `suspendWork`
    /// this does not nest: an interrupted cleanup prepares again before it resumes.
    public func beginDataMaintenance() async {
        isMaintainingData = true
        stopWaiting()
        stopAtOnce()
        await pump?.value
    }

    /// The cleanup is over, or never began. Also starts a queue that launch held
    /// back for an interrupted cleanup.
    public func endDataMaintenance() {
        isMaintainingData = false
        if started { kick() } else { start() }
    }

    /// Cleanup's part of the queue, repeatable after an interruption and called
    /// between `beginDataMaintenance` and `endDataMaintenance`, also before
    /// `start()`. Removing history drops finished jobs and held results; removing
    /// audio ends unfinished files, whose audio is what remains to be done.
    public func removeContent(history removesHistory: Bool, audio removesAudio: Bool) throws {
        load()
        if removesHistory {
            try remove(resultsDirectory)
            // Lists and jobs nobody could read name files too.
            try remove(retiredUnreadableFile)
            try UnreadableFile.removeCopies(of: file)
            if hasUnreadList { try remove(file); hasUnreadList = false }
            unknownJobs = []
            jobs.removeAll(where: \.isFinished)
        }
        if removesAudio {
            try remove(inputsDirectory)
            edit { item in
                item.input = nil; item.importedID = nil
                guard !item.state.isFinished else { return }
                item.state = .cancelled; item.finishedAt = now()
            }
            if removesHistory { jobs = [] }
        }
        // Deleted documents restart their unfinished files from the staged copy.
        if removesHistory { edit { $0.documentID = nil; $0.holdsResult = false } }
        dropIdleHolds()
        // Its text stays; the next launch finds the audio gone.
        guard !hasUnreadList else { return }
        // A repeated reset step leaves no new file in an emptied data folder.
        if jobs.isEmpty, unknownJobs.isEmpty { try remove(file); issue = nil; saved() } else { try save() }
    }

    // MARK: - Jobs

    @discardableResult
    public func submit(_ inputs: [Input], options: TranscriptionJobOptions) throws -> TranscriptionJob {
        guard started, !isMaintainingData else { throw TranscriptionQueueError.unavailable }
        guard !inputs.isEmpty else { throw TranscriptionQueueError.invalidInput }
        // What stood in the way of reading the saved list may be over: its jobs go on beside this one.
        if hasUnreadList { load(); scheduleExpiry(); kick() }
        var options = options
        let items = try inputs.map { input in
            switch input {
            case .staged(let staged, let name, let output):
                _ = try stagedURL(staged)
                return TranscriptionItem(id: Self.identifier(), name: name, output: output, input: staged, recordingID: nil)
            case .recording(let id, let name):
                guard try history.recording(id: id) != nil else { throw TranscriptionQueueError.notFound }
                options.keep = .all
                return TranscriptionItem(id: Self.identifier(), name: name, output: nil, input: nil, recordingID: id)
            }
        }
        let job = TranscriptionJob(id: Self.identifier(), createdAt: now(), options: options, items: items)
        let before = holds
        jobs.append(job)
        // Whoever adds a file may have dealt with the reason. A try that can cost money waits for Resume.
        let needs = setup(options)
        holds.removeAll { $0.needsPerson && $0.charged == 0 && $0.scope.stops(needs) }
        do { try save() } catch { jobs.removeLast(); holds = before; throw error }
        kick()
        return job
    }

    /// Cancels the whole job or one file. Finished files keep their results, and
    /// a started transcript stays in Transcribe at its last checkpoint.
    public func cancel(jobID: String, itemID: String? = nil) throws {
        guard let job = job(jobID), itemID == nil || job.items.contains(where: { $0.id == itemID }) else {
            throw TranscriptionQueueError.notFound
        }
        for item in job.items where !item.state.isFinished && (itemID == nil || item.id == itemID) {
            if running?.itemID == item.id {
                stop = .user; runner.cancel()
            } else {
                edit(jobID, item.id) { $0.state = .cancelled; $0.finishedAt = now() }
                discardPartial(jobID, item.id)
            }
        }
        dropIdleHolds()
        persist()
        planRetry()
    }

    /// Tries held files again now: one job's, or all of them. Returns how many files may start.
    @discardableResult
    public func continueHeld(jobID: String? = nil) throws -> Int {
        if let jobID, job(jobID) == nil { throw TranscriptionQueueError.notFound }
        let before = holds
        let held = jobs.filter { (jobID == nil || $0.id == jobID) && !$0.isFinished && hold(on: setup($0.options)) != nil }
        guard !held.isEmpty else { return 0 }
        held.forEach { lift(for: $0.options) }
        do { try save() } catch { holds = before; throw error }
        for job in held { requested.formUnion(job.items.filter { !$0.state.isFinished }.map(\.id)) }
        kick()
        return held.reduce(0) { $0 + $1.items.count { !$0.state.isFinished } }
    }

    /// Continues cancelled files from their last checkpoint. Returns how many.
    @discardableResult
    public func resume(jobID: String) throws -> Int { try requeue(jobID, from: .cancelled) }
    /// Tries failed files again, from their last checkpoint when they have one.
    /// `withoutSpeakers` finishes a file whose speaker identification failed, from
    /// its last checkpoint and without telling speakers apart. Returns how many files run again.
    @discardableResult
    public func retry(jobID: String, withoutSpeakers: Bool = false) throws -> Int {
        try requeue(jobID, from: .failed, withoutSpeakers: withoutSpeakers)
    }

    /// Forgets a finished job, with its held results and staged files.
    /// Transcripts and recordings in Transcribe stay.
    public func remove(jobID: String) throws {
        let job = try checkRemovable(jobID: jobID)
        for item in job.items { try removeFiles(of: item) }
        jobs.removeAll { $0.id == jobID }
        try save()
    }

    /// The job, when `remove` would accept it. A preview asks the same question.
    @discardableResult
    public func checkRemovable(jobID: String) throws -> TranscriptionJob {
        guard let job = job(jobID) else { throw TranscriptionQueueError.notFound }
        guard job.isFinished, running?.jobID != jobID else { throw TranscriptionQueueError.unfinished }
        guard !keepsProviderCopy(job) else { throw TranscriptionQueueError.copyRemains }
        return job
    }

    /// A finished file's transcript, from Transcribe or held by the queue. Throws
    /// `MissingTranscriptionResult` when the file finished but its text cannot be had.
    public func document(jobID: String, itemID: String) throws -> TranscriptDocument {
        guard let job = job(jobID), let item = job.items.first(where: { $0.id == itemID }), item.state == .done else {
            throw TranscriptionQueueError.notFound
        }
        if item.holdsResult {
            guard !UnreadableFile.isMissing(resultURL(item.id)) else { throw MissingTranscriptionResult.expired }
            do { return try JSONDecoder().decode(TranscriptDocument.self, from: Data(contentsOf: resultURL(item.id))) } catch {
                throw MissingTranscriptionResult.unreadable
            }
        }
        let saved: TranscriptDocument?
        do { saved = try item.documentID.flatMap { try history.document(id: $0) } } catch { throw MissingTranscriptionResult.unreadable }
        guard let saved else { throw job.options.keep == .none ? MissingTranscriptionResult.expired : .deleted }
        return saved
    }

    /// Drops results a `none` job held, once the caller has written them.
    public func discardResults(jobID: String, itemIDs: [String]) throws {
        guard let job = job(jobID) else { throw TranscriptionQueueError.notFound }
        for item in job.items where item.holdsResult && itemIDs.contains(item.id) {
            try remove(resultURL(item.id))
            edit(jobID, item.id) { $0.holdsResult = false }
        }
        try save()
    }

    // MARK: - Running

    private var canRun: Bool { started && !isMaintainingData && suspensions == 0 && allowed() }

    private func kick() {
        planRetry()
        guard pump == nil, canRun, next != nil else { return }
        resumption?.cancel(); resumption = nil
        let letSleep = keepAwake?()
        pump = Task {
            while canRun, !backsOff, let next { await run(next.job, next.item) }
            // No suspension between the check above and here, so a later
            // submission or resumption always finds the pump stopped.
            pump = nil
            letSleep?()
            if backsOff {
                backsOff = false
                if canRun { resumeLater() }
            }
            planRetry()
        }
    }

    private var next: (job: TranscriptionJob, item: TranscriptionItem)? {
        let first = waiting { _ in true }
        guard !self.refused.isEmpty else { return first }
        // With another model or service since then, a file counts as one that was never refused.
        let refused = self.refused.filter { entry in
            jobs.first { $0.items.contains { $0.id == entry.item } }.map { entry.scope.stops(setup($0.options)) } ?? false
        }
        guard let first, let scope = refused.first(where: { $0.item == first.item.id })?.scope else { return first }
        // Only files that need the same service go before it, and the one refused longest ago comes first.
        if let other = waiting(where: { item in !refused.contains { $0.item == item.id } }, scope: scope) { return other }
        for (id, _) in refused { if let other = waiting(where: { $0.id == id }, scope: scope) { return other } }
        return first
    }

    /// The first file that may start now, of those that `scope` covers.
    private func waiting(where matches: (TranscriptionItem) -> Bool, scope: TranscriptionHold.Scope? = nil) -> (job: TranscriptionJob, item: TranscriptionItem)? {
        for job in jobs where !job.isFinished {
            if !holds.isEmpty || scope != nil {
                let needs = setup(job.options)
                if hold(on: needs) != nil || scope?.stops(needs) == false { continue }
            }
            // A paused file continues before new ones start.
            if let item = job.items.first(where: { $0.state == .paused && matches($0) }) ?? job.items.first(where: { $0.state == .queued && matches($0) }) {
                return (job, item)
            }
        }
        return nil
    }

    private func yield() {
        guard awaitsAnswer() else { return stopAtOnce() }
        resumption?.cancel(); resumption = nil
        guard running != nil, stop == nil else { return }
        stop = runner.pauseAfterAnswer() ? .answer : .yield
    }

    /// Stops the current file at its last checkpoint, whatever it waits for.
    private func stopAtOnce() {
        resumption?.cancel(); resumption = nil
        guard running != nil, stop == nil || stop == .answer else { return }
        stop = .yield
        runner.cancel()
    }

    /// Follows `allowed` through whatever observable state it reads.
    private func watch() {
        let open = withObservationTracking {
            _ = awaitsAnswer()
            return allowed()
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        guard open else { yield(); return }
        resumeLater()
    }

    private func resumeLater() {
        guard pump == nil, resumption == nil, next != nil else { return }
        resumption = Task { [sleep, resumeDelay] in
            guard (try? await sleep(resumeDelay)) != nil, !Task.isCancelled else { return }
            resumption = nil
            kick()
        }
    }

    private func run(_ job: TranscriptionJob, _ item: TranscriptionItem) async {
        stop = nil
        running = (job.id, item.id, item.name)
        defer { running = nil }
        edit(job.id, item.id) { $0.state = .running; $0.error = nil; $0.notice = nil; $0.startedAt = $0.startedAt ?? now() }
        let setup = setup(job.options)
        let isRequested = requested.remove(item.id) != nil
        var isResolved = false
        do {
            var options = job.options
            if item.withoutSpeakers { options.identifySpeakers = false }
            let request = try await resolve(options)
            isResolved = true
            if stop == nil, let document = try await begin(job, item, request, isRequested: isRequested) {
                try finish(job, item, document)
                return
            }
            guard stop == nil || runner.isBusy else { return interrupted(job, item) }
            await runner.finished()
            if runner.hasHeard {
                if case .completed = runner.outcome { answered(setup, wholeFile: true) } else { answered(setup, wholeFile: false) }
            }
            switch runner.outcome {
            case .completed:
                guard let document = runner.document else { throw MediaError.unavailable }
                try finish(job, item, document)
            case .failed(let error):
                // It failed before anything could stop it, even when the queue was told to stop while
                // that was saved. Sending the audio again by itself could be charged again (AD-423).
                guard stop != .user else { return interrupted(job, item) }
                await failed(job, item, error, setup: setup, mayHaveCharged: runner.mayHaveCharged, retryAfter: runner.retryAfter,
                             hasLostJob: runner.hasLostJob)
            case .cancelled, nil: interrupted(job, item)
            }
        } catch {
            guard stop == nil || stop == .answer else { return interrupted(job, item) }
            // Once resolved, only what the runner reports is about the engine.
            await failed(job, item, error, setup: isResolved ? nil : setup)
        }
    }

    /// Ends the file, or leaves it in the queue when the next one would fail as well and trying it
    /// again costs nothing.
    private func failed(_ job: TranscriptionJob, _ item: TranscriptionItem, _ error: any Error, setup: TranscriptionSetup?,
                        mayHaveCharged: Bool = false, retryAfter: TimeInterval? = nil, hasLostJob: Bool = false) async {
        let failure = TranscriptionItemError(error)
        var stays = false
        if let cause = TranscriptionHold.cause(of: error, setup: setup, hasLostJob: hasLostJob) {
            let isOffline = cause.mayBeOffline ? await isOffline() : false
            // Stopped by the person meanwhile.
            guard stop != .user else { return interrupted(job, item) }
            // Without a network nothing says that the service has a problem, so that is no failed try.
            let scope = isOffline ? .online : cause.scope
            var hold = holds.first { $0.scope == scope } ?? TranscriptionHold(reason: cause.reason, scope: scope, error: failure)
            hold.reason = isOffline ? .offline : cause.reason
            hold.error = failure
            if cause.recovers, !isOffline {
                hold.postpone(from: now(), charged: mayHaveCharged, retryAfter: retryAfter)
                refused.removeAll { $0.item == item.id }
                refused.append((item.id, scope))
            } else {
                // Whatever failed before, now only a person or the network can help.
                hold.nextTry = nil; hold.failures = 0
            }
            holds.removeAll { $0.scope == scope }
            holds.append(hold)
            stays = !mayHaveCharged
        }
        edit(job.id, item.id) {
            if stays { $0.state = $0.documentID == nil ? .queued : .paused } else {
                $0.state = .failed; $0.error = failure; $0.finishedAt = now()
            }
        }
        dropIdleHolds()
        persist()
        // Other files may go on for hours meanwhile.
        planRetry()
    }

    // MARK: - Holds

    private func isOffline() async -> Bool {
        #if os(macOS)
        await NetworkPath(offline: offline).isOffline()
        #else
        false
        #endif
    }

    /// The engine or service works again, so its next failure is the first one. Only a whole file ends
    /// the count of those that may have cost: a service that fails in the middle of every file answers too.
    private func answered(_ setup: TranscriptionSetup?, wholeFile: Bool) {
        let current = now()
        for index in holds.indices where !holds[index].isActive(at: current) && holds[index].scope.stops(setup) {
            holds[index].answered()
        }
        holds.removeAll { !$0.isActive(at: current) && $0.scope.stops(setup) && (wholeFile || $0.charged == 0) }
    }

    private func lift(for options: TranscriptionJobOptions) {
        let needs = setup(options)
        holds.removeAll { $0.scope.stops(needs) }
    }

    /// A hold is over once no file waits for it.
    private func dropIdleHolds() {
        guard !holds.isEmpty else { return }
        let waiting = jobs.filter { !$0.isFinished }.map { setup($0.options) }
        holds.removeAll { hold in !waiting.contains { hold.scope.stops($0) } }
    }

    private func stopWaiting() {
        retryTimer?.task.cancel(); retryTimer = nil
        networkWatch?.cancel(); networkWatch = nil
    }

    /// Waits for the first hold that ends by itself, for the network, and for another setup. The time
    /// is saved as a date, so a wait that ended while the Mac slept or Glyvox was closed is over at once.
    private func planRetry() {
        guard started, !isMaintainingData, suspensions == 0, !holds.isEmpty else { return stopWaiting() }
        let current = now()
        let due = holds.filter { ($0.remaining(at: current) ?? 0) > 0 }.min { $0.remaining(at: current)! < $1.remaining(at: current)! }
        if let due, let date = due.nextTry, let seconds = due.remaining(at: current) {
            if retryTimer?.date != date {
                retryTimer?.task.cancel()
                let scope = due.scope
                retryTimer = (date, Task { [weak self, sleep] in
                    guard (try? await sleep(.seconds(seconds))) != nil, !Task.isCancelled else { return }
                    self?.waited(for: scope, until: date)
                })
            }
        } else { retryTimer?.task.cancel(); retryTimer = nil }

        if holds.contains(where: { $0.reason == .offline }) {
            if networkWatch == nil {
                networkWatch = Task { [weak self, offline] in
                    for await isOffline in offline() where !isOffline { break }
                    guard !Task.isCancelled else { return }
                    self?.isOnlineAgain()
                }
            }
        } else { networkWatch?.cancel(); networkWatch = nil }
        watchSetups()
    }

    private func waited(for scope: TranscriptionHold.Scope, until date: Date) {
        retryTimer = nil
        // Also when the clock was set back meanwhile, and would call for the same wait again.
        if let index = holds.firstIndex(where: { $0.scope == scope && $0.nextTry == date }) {
            holds[index].nextTry = min(date, now())
        }
        kick()
    }

    private func isOnlineAgain() {
        networkWatch = nil
        holds.removeAll { $0.reason == .offline }
        persist()
        planRetry()
        // A network that comes and goes never makes one try follow the other at once.
        if canRun { resumeLater() }
    }

    /// Another model, server or profile may let held files start.
    private func watchSetups() {
        let waiting = jobs.filter { !$0.isFinished }, ids = Set(waiting.map(\.id))
        // A job added since may depend on settings that no other one does.
        guard !ids.isSubset(of: watchedJobs) else { return }
        watchedJobs = ids
        setupWatch += 1
        let watch = setupWatch
        withObservationTracking { for job in waiting { _ = setup(job.options) } } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.setupWatch == watch else { return }
                self.watchedJobs = []
                guard !self.holds.isEmpty else { return }
                self.watchSetups()
                if self.canRun { self.resumeLater() }
            }
        }
    }

    /// Starts the runner, or returns a transcript that was already complete.
    private func begin(_ job: TranscriptionJob, _ item: TranscriptionItem, _ request: MediaRequest, isRequested: Bool) async throws -> TranscriptDocument? {
        if let id = item.documentID, let saved = try history.document(id: id) {
            // The provider's copy may still wait to be deleted, and only this document names it.
            if saved.stage == .completed || saved.hasWholeProviderText { return try await runner.finish(saved) }
            if let recordingID = saved.recordingID, let recording = try history.recording(id: recordingID),
               // Without its audio a file starts over from its working copy. A recording has none:
               // its one transcript waits until the audio is back.
               item.recordingID != nil || history.audioURL(for: recording) != nil {
                if saved.configuration.dictation == request.dictation?.selection {
                    // A submitted cloud job can only be collected as it was sent.
                    let dropsSpeakers = item.withoutSpeakers && (saved.configuration.engine == .local || saved.remoteJobID == nil)
                    runner.resume(id: id, withoutSpeakers: dropsSpeakers, dictation: request.dictation, mayOrderAgain: isRequested)
                    return nil
                }
                // The profile changed since the checkpoint. One transcript never
                // mixes two setups, so this file starts over on the same audio.
                guard history.audioURL(for: recording) != nil else { throw MediaError.unavailable }
                try await runner.cleanRemote(documentID: id)
                try history.deleteDocument(id: id)
                edit(job.id, item.id) { $0.documentID = nil }
                guard stop == nil else { return nil }
                runner.transcribeRecording(recording, configuration: request.configuration, dictation: request.dictation, title: item.title,
                                           missing: saved.missingFromFile)
                return nil
            }
        }
        if let id = item.recordingID {
            guard let recording = try history.recording(id: id) else { throw TranscriptionQueueError.notFound }
            runner.transcribeRecording(recording, configuration: request.configuration, dictation: request.dictation, title: item.title)
        } else if let id = item.importedID, let recording = try history.recording(id: id), history.audioURL(for: recording) != nil {
            runner.transcribeRecording(recording, configuration: request.configuration, dictation: request.dictation, title: item.title)
        } else {
            guard let input = item.input else { throw TranscriptionQueueError.notFound }
            runner.importFile(try stagedURL(input), configuration: request.configuration, dictation: request.dictation, title: item.title)
        }
        return nil
    }

    /// Saved as soon as the transcript exists, so a restart continues it.
    private func noteDocument() {
        guard let running, let document = runner.document, case let id = document.id,
              let item = job(running.jobID)?.items.first(where: { $0.id == running.itemID }), item.documentID != id else { return }
        edit(running.jobID, running.itemID) {
            $0.documentID = id
            if $0.recordingID == nil { $0.importedID = document.recordingID }
        }
        persist()
    }

    private func interrupted(_ job: TranscriptionJob, _ item: TranscriptionItem) {
        guard stop == .user else {
            edit(job.id, item.id) { $0.state = .paused }
            // The dictation may be over by the time the answer is here, and another may follow it.
            backsOff = stop == nil || stop == .answer
            persist()
            return
        }
        edit(job.id, item.id) { $0.state = .cancelled; $0.finishedAt = now() }
        discardPartial(job.id, item.id)
        dropIdleHolds()
        persist()
    }

    private func finish(_ job: TranscriptionJob, _ item: TranscriptionItem, _ document: TranscriptDocument) throws {
        let keep = item.recordingID == nil ? job.options.keep : .all
        if keep == .none {
            try createPrivateDirectory(resultsDirectory)
            try write(JSONEncoder().encode(document), to: resultURL(item.id))
        }
        let notices = [document.issue, document.gapNotice].compactMap { $0 }
        edit(job.id, item.id) {
            $0.state = .done; $0.finishedAt = now(); $0.input = nil; $0.documentID = document.id
            $0.holdsResult = keep == .none; $0.notice = notices.isEmpty ? nil : FailureText.sentences(notices)
        }
        // Nothing goes before the saved list says the file is finished: a list that still
        // names it as unfinished needs its audio after a restart (AD-322). Launch repeats
        // a removal that a crash interrupted.
        removals.append { [weak self] in
            guard let self else { return }
            if let input = item.input { try? FileManager.default.removeItem(at: inputsDirectory.appendingPathComponent(input)) }
            applyKeep(job, item, document)
        }
        dropIdleHolds()
        persist()
        if keep == .none { scheduleExpiry() }
    }

    /// The job may have left the list since: what it was asked not to keep goes all the same.
    private func applyKeep(_ job: TranscriptionJob, _ item: TranscriptionItem, _ document: TranscriptDocument) {
        guard item.recordingID == nil, job.options.keep != .all else { return }
        let kept = TranscriptionQueueError.copyRemains.localizedDescription
        defer { onChange?() }
        do {
            // Only the transcript names a provider's copy that nobody could take over yet (AD-353).
            if job.options.keep == .none, try namesProviderCopy(document.id) {
                issue = kept; hasLeftovers = true
                return
            }
            // While the list could not be saved, the person may have transcribed this recording again (AD-327).
            let recording = document.recordingID
            let isUsedAgain = try recording.map { recording in
                try jobs.contains { $0.items.contains { $0.recordingID == recording && $0.state != .done } }
                    || history.sharesRecording(documentID: document.id)
            } ?? false
            if job.options.keep == .none {
                try history.deleteDocument(id: document.id)
                edit(job.id, item.id) { $0.documentID = nil }
            }
            if isUsedAgain {
                edit(job.id, item.id) { if $0.state == .done { $0.recordingID = recording } }
            } else if let recording { try history.deleteRecording(id: recording) }
        } catch {
            issue = FailureText.sentences(kept, FailureText.reason(error)); hasLeftovers = true
        }
    }

    private func namesProviderCopy(_ documentID: String) throws -> Bool {
        guard let saved = try history.document(id: documentID) else { return false }
        return saved.remoteFileID != nil || saved.remoteJobID != nil
    }
    /// Such a job stays in the list: nothing else knows that its transcript was not to be kept.
    private func keepsProviderCopy(_ job: TranscriptionJob) -> Bool {
        job.options.keep == .none && job.items.contains { item in
            item.state == .done && item.recordingID == nil && item.documentID.map { (try? namesProviderCopy($0)) == true } == true
        }
    }

    /// A cancelled file of a job that keeps nothing leaves no partial transcript.
    private func discardPartial(_ jobID: String, _ itemID: String) {
        guard let job = job(jobID), job.options.keep == .none,
              let item = job.items.first(where: { $0.id == itemID }), item.recordingID == nil,
              let id = item.documentID, let document = try? history.document(id: id),
              // Provider-owned copies must be cleaned first; that document stays visible.
              document.remoteFileID == nil, document.remoteJobID == nil else { return }
        applyKeep(job, item, document)
    }

    private func requeue(_ jobID: String, from state: TranscriptionItem.State, withoutSpeakers: Bool = false) throws -> Int {
        guard let job = job(jobID) else { throw TranscriptionQueueError.notFound }
        let before = (jobs, holds)
        var requeued = 0
        for item in job.items where item.state == state && item.hasSource {
            requeued += 1
            edit(jobID, item.id) {
                $0.state = $0.documentID == nil ? .queued : .paused; $0.error = nil; $0.finishedAt = nil
                if withoutSpeakers, job.options.identifySpeakers { $0.withoutSpeakers = true }
            }
        }
        if requeued > 0 { lift(for: job.options) }
        do { try save() } catch { (jobs, holds) = before; throw error }
        requested.formUnion(job.items.filter { $0.state == state && $0.hasSource }.map(\.id))
        kick()
        return requeued
    }

    // MARK: - Storage

    /// Decodes job by job: one written by another version must not hide the others.
    private struct Saved: Codable {
        var version = 1
        var jobs: [TranscriptionJob]
        var unknown: [RawJSON] = []
        /// Since AD-431. Lists without it, or with a reason this version does not know, wait for nothing.
        var holds: [TranscriptionHold] = []

        enum CodingKeys: CodingKey { case version, jobs, holds }

        init(jobs: [TranscriptionJob], unknown: [RawJSON], holds: [TranscriptionHold]) {
            self.jobs = jobs; self.unknown = unknown; self.holds = holds
        }

        init(from decoder: Decoder) throws {
            jobs = []
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var list = try container.nestedUnkeyedContainer(forKey: .jobs)
            while !list.isAtEnd {
                if let job = try? list.decode(TranscriptionJob.self) { jobs.append(job) } else {
                    unknown.append(try list.decode(RawJSON.self))
                }
            }
            guard var saved = try? container.nestedUnkeyedContainer(forKey: .holds) else { return }
            while !saved.isAtEnd {
                if let hold = try? saved.decode(TranscriptionHold.self) { holds.append(hold) } else {
                    guard (try? saved.decode(RawJSON.self)) != nil else { return }
                }
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(version, forKey: .version)
            var list = container.nestedUnkeyedContainer(forKey: .jobs)
            for job in jobs { try list.encode(job) }
            for job in unknown { try list.encode(job) }
            if !holds.isEmpty { try container.encode(holds, forKey: .holds) }
        }
    }

    /// The single copy 0.37.2 and earlier kept.
    private var retiredUnreadableFile: URL { file.deletingPathExtension().appendingPathExtension("unreadable.json") }

    private func load() {
        guard !loaded || hasUnreadList else { return }
        loaded = true
        guard !UnreadableFile.isMissing(file) else {
            if hasUnreadList { hasUnreadList = false; isUnsaved = false; issue = nil }
            return
        }
        do {
            hasUnreadList = true
            let data = try Data(contentsOf: file)
            do {
                let saved = try JSONDecoder().decode(Saved.self, from: data)
                jobs = saved.jobs; unknownJobs = saved.unknown; holds = saved.holds
                hasUnreadList = false; isUnsaved = false
            } catch {
                // Kept for inspection beside any earlier one; transcripts are in History.
                hasUnreadList = UnreadableFile.setAside(file) == nil
                throw error
            }
        } catch {
            issue = FailureText.sentences(String(localized: "The list of queued files could not be read. Add unfinished files again. Transcripts in Transcribe are unaffected.", bundle: .module), FailureText.reason(error))
            return
        }
        if !unknownJobs.isEmpty { Self.log.error("\(self.unknownJobs.count) saved jobs could not be read") }
        issue = unknownJobsIssue
        // The previous process ended while this file ran: it continues.
        edit { if $0.state == .running { $0.state = $0.documentID == nil ? .queued : .paused } }
        removeFinished()
    }

    /// Removes what finished files were not to keep and an earlier try left. Launch repeats this once
    /// `MediaJobRunner.settleFinished()` has let go of the providers' copies.
    public func removeFinished() {
        // An unsaved list may still name these files as unfinished.
        guard loaded, !isUnsaved else { return }
        if hasLeftovers { issue = unknownJobsIssue; hasLeftovers = false }
        for job in jobs where job.options.keep != .all {
            for item in job.items where item.state == .done && item.recordingID == nil {
                // A cleanup may have taken the audio of a transcript that was not to stay either.
                guard let id = item.documentID, let document = try? history.document(id: id),
                      document.recordingID != nil || job.options.keep == .none else { continue }
                applyKeep(job, item, document)
            }
        }
    }

    private func save() throws {
        isUnsaved = true
        if hasUnreadList {
            guard UnreadableFile.setAside(file) != nil else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path]) }
            hasUnreadList = false
        }
        try write(JSONEncoder().encode(Saved(jobs: jobs, unknown: unknownJobs, holds: holds)), to: file)
        issue = unknownJobsIssue
        saved()
    }
    /// The disk now holds what `jobs` says, so nothing there names what finished files leave.
    private func saved() {
        isUnsaved = false
        let due = removals
        removals = []
        due.forEach { $0() }
        // Tries again, and says so again when it still fails: the save took the message away.
        if hasLeftovers { removeFinished() }
    }
    private var unknownJobsIssue: String? {
        guard !unknownJobs.isEmpty else { return nil }
        return String(localized: "Some queued files could not be read and will not be transcribed. They are kept for a newer version of Glyvox. To transcribe them now, add them again.", bundle: .module)
    }
    private func persist() {
        do { try save() } catch {
            Self.log.error("queue save failed: \(LogText.code(error), privacy: .public)")
            issue = FailureText.sentences(String(localized: "The list of queued files could not be saved. Keep Glyvox open until they finish.", bundle: .module), FailureText.reason(error))
        }
    }
    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Creates the private folder callers clone files into.
    public func prepareInputsDirectory() throws {
        guard !isMaintainingData else { throw TranscriptionQueueError.unavailable }
        try createPrivateDirectory(inputsDirectory)
    }
    private func createPrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Accepts a plain file directly inside the staging folder and nothing else.
    private func stagedURL(_ name: String) throws -> URL {
        let url = inputsDirectory.appendingPathComponent(name)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
              let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
              type == .typeRegular else { throw TranscriptionQueueError.invalidInput }
        return url
    }

    /// Held results and the staged copies of failed or cancelled files last 24
    /// hours after the whole job ended: until then other files can wait for days
    /// for a person. Forgotten staged files last as long, and finished jobs 30 days.
    /// Files of jobs that could not be read are not forgotten.
    func purgeExpired() {
        guard !hasUnreadList else { return }
        let limit = now().addingTimeInterval(-Self.retention)
        var expired: [URL] = []
        for job in jobs {
            guard let finished = job.finishedAt, finished < limit else { continue }
            for item in job.items where item.finishedAt != nil {
                if item.holdsResult { expired.append(resultURL(item.id)) }
                if let input = item.input { expired.append(inputsDirectory.appendingPathComponent(input)) }
                edit(job.id, item.id) { $0.holdsResult = false; $0.input = nil }
            }
        }
        jobs.removeAll { job in
            job.finishedAt.map { $0 < now().addingTimeInterval(-Self.jobRetention) } ?? false && !keepsProviderCopy(job)
        }
        let known = Set(jobs.flatMap(\.items).compactMap(\.input)).union(unknownJobs.flatMap(\.strings))
        for url in (try? FileManager.default.contentsOfDirectory(at: inputsDirectory, includingPropertiesForKeys: nil)) ?? [] {
            // Clones keep the original's dates, so age is when the copy appeared.
            var info = stat()
            guard !known.contains(url.lastPathComponent), lstat(url.path, &info) == 0,
                  Date(timeIntervalSince1970: TimeInterval(info.st_ctimespec.tv_sec)) < limit else { continue }
            expired.append(url)
        }
        for url in expired { try? FileManager.default.removeItem(at: url) }
        if !expired.isEmpty { persist() }
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        guard expiry == nil, jobs.contains(where: { $0.items.contains { $0.holdsResult || $0.input != nil } }) else { return }
        expiry = Task { [weak self, sleep] in
            guard (try? await sleep(.seconds(60 * 60))) != nil else { return }
            self?.expiry = nil
            self?.purgeExpired()
        }
    }

    private func removeFiles(of item: TranscriptionItem) throws {
        if let input = item.input { try remove(inputsDirectory.appendingPathComponent(input)) }
        if item.holdsResult { try remove(resultURL(item.id)) }
    }
    private func remove(_ url: URL) throws {
        if !UnreadableFile.isMissing(url) { try FileManager.default.removeItem(at: url) }
    }
    private func resultURL(_ itemID: String) -> URL { resultsDirectory.appendingPathComponent(itemID + ".json") }
    private static func identifier() -> String { UUID().uuidString.lowercased() }

    private func edit(_ jobID: String, _ itemID: String, _ change: (inout TranscriptionItem) -> Void) {
        guard let job = jobs.firstIndex(where: { $0.id == jobID }),
              let item = jobs[job].items.firstIndex(where: { $0.id == itemID }) else { return }
        change(&jobs[job].items[item])
    }
    private func edit(_ change: (inout TranscriptionItem) -> Void) {
        for job in jobs.indices { for item in jobs[job].items.indices { change(&jobs[job].items[item]) } }
    }
}

private extension RawJSON {
    /// Every text value in it, at any depth.
    var strings: [String] {
        switch self {
        case .string(let value): [value]
        case .array(let values): values.flatMap(\.strings)
        case .object(let values): values.values.flatMap(\.strings)
        case .null, .bool, .integer, .number: []
        }
    }
}

/// Why a finished file has no text to give. The job still lists the file as done (AD-359).
public enum MissingTranscriptionResult: Error, Equatable, Sendable {
    /// The job was to keep nothing, and its copy was collected or is more than a day old.
    case expired
    /// Its transcript was deleted in Transcribe.
    case deleted
    case unreadable
}

extension TranscriptionItem {
    /// False once the staged copy of a failed or cancelled file is gone, so it cannot run again.
    public var hasSource: Bool { input != nil || recordingID != nil || documentID != nil || importedID != nil }
}
