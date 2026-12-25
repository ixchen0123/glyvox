import Foundation
import Observation

/// Download ownership outlives any Models page or filtered row.
@MainActor @Observable
public final class ModelDownloadStore {
    public struct Job: Equatable {
        public var progress: ModelDownloader.Progress?
        public var error: String?
        /// False when the failure would repeat, so the interface offers another model instead.
        public var canRetry = true
        /// The connection works, but no source of the model could be reached.
        public var isSourceUnreachable = false
        public var cancelling = false
        /// The user stopped it, which is not a failure.
        public var isCancelled = false
        /// Newer files for a model that is installed and keeps working whatever happens to them.
        public var isUpdate = false
        public var failure: String? { isCancelled ? nil : error }
        /// Nothing arrived for ten seconds. Shorter gaps are not worth mentioning.
        public var isStalled = false
        /// From the speed of the last ten seconds. Nil while that says too little.
        public var secondsRemaining: Double?
        fileprivate let token: UUID
    }
    public private(set) var jobs: [String: Job] = [:]
    /// Failures of this session that no page has shown yet, by engine ID.
    public private(set) var unseenFailures: Set<String> = []
    /// Runs after every finished download, whoever asked for it.
    @ObservationIgnored public var onInstalled: (ASRConfig) -> Void = { _ in }
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var rates: [String: DownloadRate] = [:]
    @ObservationIgnored private let now: @Sendable () -> Double
    @ObservationIgnored private let sleep: @Sendable (Double) async throws -> Void
    @ObservationIgnored private let download: @Sendable (ASRConfig, @escaping ModelDownloader.ProgressHandler) async throws -> Void
    @ObservationIgnored private let downloadBackup: @Sendable (ASRConfig, @escaping ModelDownloader.ProgressHandler) async throws -> Void
    @ObservationIgnored private let downloadNewer: @Sendable (ASRConfig, @escaping ModelDownloader.Exchange, @escaping ModelDownloader.ProgressHandler) async throws -> Void
    @ObservationIgnored private let installed: @Sendable (ASRConfig) -> Bool
    @ObservationIgnored private let remove: @Sendable (ASRConfig) throws -> Void

    public init(
        download: @escaping @Sendable (ASRConfig, @escaping ModelDownloader.ProgressHandler) async throws -> Void = { config, progress in
            try await ModelDownloader.shared.download(config, progress: progress)
        },
        downloadBackup: @escaping @Sendable (ASRConfig, @escaping ModelDownloader.ProgressHandler) async throws -> Void = { config, progress in
            try await ModelDownloader.shared.download(config, fromBackup: true, progress: progress)
        },
        downloadNewer: @escaping @Sendable (ASRConfig, @escaping ModelDownloader.Exchange, @escaping ModelDownloader.ProgressHandler) async throws -> Void = { config, exchange, progress in
            try await ModelDownloader.shared.downloadNewerFiles(config, exchange: exchange, progress: progress)
        },
        installed: @escaping @Sendable (ASRConfig) -> Bool = { LocalModels.isInstalled($0) },
        now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        remove: @escaping @Sendable (ASRConfig) throws -> Void = { try LocalModels.remove($0) }
    ) {
        self.remove = remove
        self.now = now
        self.sleep = sleep
        self.download = download
        self.downloadBackup = downloadBackup
        self.downloadNewer = downloadNewer
        self.installed = installed
    }

    public var isBusy: Bool { !tasks.isEmpty }

    #if DEBUG
    /// Isolated UI render data; does not start a transfer or change installed files.
    public func setPreviewProgress(_ progress: ModelDownloader.Progress, isStalled: Bool = false, secondsRemaining: Double? = nil,
                                   for config: ASRConfig) {
        guard tasks[config.engineID] == nil else { return }
        jobs[config.engineID] = Job(progress: progress, isStalled: isStalled, secondsRemaining: secondsRemaining, token: UUID())
    }

    public func setPreviewFailure(_ error: any Error, isUpdate: Bool = false, for config: ASRConfig) {
        guard tasks[config.engineID] == nil else { return }
        end(config.engineID, with: error, cancelled: error is CancellationError, isUpdate: isUpdate, token: UUID())
    }
    #endif

    /// `fromBackup` skips a source the user was just told cannot be reached.
    public func start(_ config: ASRConfig, fromBackup: Bool = false, onComplete: @escaping @MainActor () -> Void = {}) {
        // The copy on the backup has its own size, known before it answers.
        run(config, total: fromBackup ? ModelDownloader.backupBytes(for: config) : nil,
            transfer: fromBackup ? downloadBackup : download, onComplete: onComplete)
    }

    /// Downloads newer files for an installed model; `exchange` says when they may take the place
    /// of the ones in use. The model works all the time, so a failure is told only beside it.
    public func update(_ config: ASRConfig, exchange: @escaping ModelDownloader.Exchange) {
        let transfer = downloadNewer
        run(config, isUpdate: true, transfer: { try await transfer($0, exchange, $1) }, onComplete: {})
    }

    private func run(_ config: ASRConfig, total: Int64? = nil, isUpdate: Bool = false,
                     transfer: @escaping @Sendable (ASRConfig, @escaping ModelDownloader.ProgressHandler) async throws -> Void,
                     onComplete: @escaping @MainActor () -> Void) {
        let id = config.engineID
        guard tasks[id] == nil else { return }
        let token = UUID()
        jobs[id] = Job(progress: .init(.preparing, received: 0, total: total, name: ""), isUpdate: isUpdate, token: token)
        unseenFailures.remove(id)
        rates[id] = DownloadRate(now: now())
        tasks[id] = Task { [self] in
            // Keep callback order and bound pending UI work when the network is fast.
            let (updates, continuation) = AsyncStream<ModelDownloader.Progress>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let receiver = Task { @MainActor [weak self] in
                for await progress in updates {
                    guard let self, self.jobs[id]?.token == token,
                          self.tasks[id] != nil, self.jobs[id]?.cancelling == false else { continue }
                    self.receive(progress, for: id)
                }
            }
            let watcher = Task { @MainActor [weak self, sleep] in
                while !Task.isCancelled, let wait = self?.checkStall(of: id) { try await sleep(wait) }
            }
            defer { continuation.finish(); receiver.cancel(); watcher.cancel(); tasks[id] = nil; rates[id] = nil }
            do {
                try await transfer(config) { continuation.yield($0) }
                continuation.finish()
                await receiver.value
                try Task.checkCancellation()
                guard installed(config) else { throw ModelDownloader.DownloadError.incomplete }
                jobs[id] = Job(progress: nil, isUpdate: isUpdate, token: token)
                onInstalled(config)
                onComplete()
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                continuation.finish()
                await receiver.value
                end(id, with: error, cancelled: cancelled, isUpdate: isUpdate, token: token)
            }
        }
    }

    private func end(_ id: String, with error: any Error, cancelled: Bool, isUpdate: Bool = false, token: UUID) {
        let message = if cancelled {
            String(localized: "Download cancelled. Retry to resume.", bundle: .module)
        } else if case ModelDownloader.DownloadError.offline = error, (jobs[id]?.progress?.receivedBytes ?? 0) == 0 {
            // Nothing arrived, so there is no progress to keep.
            String(localized: "You’re offline.", bundle: .module)
        } else { FailureText.reason(error is URLError ? ModelDownloader.DownloadError.incomplete : error) }
        let isUnreachable = if case ModelDownloader.DownloadError.unreachable = error { !cancelled && !isUpdate } else { false }
        jobs[id] = Job(progress: nil, error: message, canRetry: (error as? ModelDownloader.DownloadError)?.retryCanHelp ?? true,
                       isSourceUnreachable: isUnreachable, isCancelled: cancelled, isUpdate: isUpdate, token: token)
        if !cancelled, !isUpdate { unseenFailures.insert(id) }
    }

    /// Call from a page that shows every download's failure.
    public func markFailuresSeen() {
        if !unseenFailures.isEmpty { unseenFailures = [] }
    }

    private func receive(_ progress: ModelDownloader.Progress, for id: String) {
        let now = now()
        rates[id]?.add(progress, at: now)
        guard var job = jobs[id] else { return }
        job.progress = progress
        job.isStalled = false
        job.secondsRemaining = rates[id]?.secondsRemaining(of: progress.totalBytes, at: now)
        jobs[id] = job
    }

    /// Marks a download that receives nothing, and returns when to look again.
    private func checkStall(of id: String) -> Double? {
        guard let rate = rates[id], let job = jobs[id] else { return nil }
        let now = now()
        guard rate.isStalled(at: now) else { return max(0.1, DownloadRate.windowSeconds - (now - rate.lastAdvance)) }
        if job.progress?.phase == .downloading, !job.isStalled {
            jobs[id]?.isStalled = true
            jobs[id]?.secondsRemaining = nil
        }
        return DownloadRate.windowSeconds
    }

    public func cancel(_ config: ASRConfig) {
        guard let task = tasks[config.engineID] else { return }
        jobs[config.engineID]?.cancelling = true
        task.cancel()
    }

    /// Deletes what an unfinished download left on disk, so a later one starts from zero.
    /// Does nothing while it runs or once the model is installed.
    public func discard(_ config: ASRConfig) throws {
        let id = config.engineID
        guard tasks[id] == nil, !installed(config) else { return }
        try remove(config)
        jobs[id] = nil
        unseenFailures.remove(id)
    }

    public func cancelAll() { for task in tasks.values { task.cancel() } }
}
