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
        public var cancelling = false
        /// Nothing arrived for ten seconds. Shorter gaps are not worth mentioning.
        public var isStalled = false
        /// From the speed of the last ten seconds. Nil while that says too little.
        public var secondsRemaining: Double?
        fileprivate let token: UUID
    }
    public private(set) var jobs: [String: Job] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var rates: [String: DownloadRate] = [:]
    @ObservationIgnored private let now: @Sendable () -> Double
    @ObservationIgnored private let sleep: @Sendable (Double) async throws -> Void
    @ObservationIgnored private let download: @Sendable (ASRConfig, @escaping ModelDownloader.ProgressHandler) async throws -> Void
    @ObservationIgnored private let installed: @Sendable (ASRConfig) -> Bool

    public init(
        download: @escaping @Sendable (ASRConfig, @escaping ModelDownloader.ProgressHandler) async throws -> Void = { config, progress in
            try await ModelDownloader.shared.download(config, progress: progress)
        },
        installed: @escaping @Sendable (ASRConfig) -> Bool = { LocalModels.isInstalled($0) },
        now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.now = now
        self.sleep = sleep
        self.download = download
        self.installed = installed
    }

    public var isBusy: Bool { !tasks.isEmpty }

    #if DEBUG
    /// Isolated UI render data; does not start a transfer or change installed files.
    public func setPreviewProgress(_ progress: ModelDownloader.Progress, for config: ASRConfig) {
        guard tasks[config.engineID] == nil else { return }
        jobs[config.engineID] = Job(progress: progress, token: UUID())
    }
    #endif

    public func start(_ config: ASRConfig, onComplete: @escaping @MainActor () -> Void = {}) {
        let id = config.engineID
        guard tasks[id] == nil else { return }
        let token = UUID()
        jobs[id] = Job(progress: .preparing, token: token)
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
                try await download(config) { continuation.yield($0) }
                continuation.finish()
                await receiver.value
                try Task.checkCancellation()
                guard installed(config) else { throw ModelDownloader.DownloadError.incomplete }
                jobs[id] = Job(progress: nil, token: token)
                onComplete()
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                jobs[id] = Job(progress: nil, error: cancelled ? String(localized: "Download cancelled. Retry to resume.", bundle: .module) : error.localizedDescription,
                               canRetry: (error as? ModelDownloader.DownloadError)?.retryCanHelp ?? true, token: token)
            }
        }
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

    public func cancelAll() { for task in tasks.values { task.cancel() } }
}
