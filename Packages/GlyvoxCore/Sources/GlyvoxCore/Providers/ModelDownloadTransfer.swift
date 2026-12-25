import Foundation
import Synchronization

/// Writes model files straight to disk, without buffering weights in memory, and continues
/// unfinished ones.
enum ModelDownloadTransfer {
    /// A file to install. Its size and digest are pinned, so any source and any number of
    /// attempts end in the same bytes or in nothing.
    struct File: Sendable {
        let url: URL
        let destination: URL
        let size: Int64
        let sha256: String
        var name: String { destination.lastPathComponent }

        /// Right size at the destination. The digest is checked before it is trusted.
        var isPresent: Bool {
            // A URL can keep values it read before the file changed.
            let values = try? URL(fileURLWithPath: destination.path).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            return size > 0 && values?.isRegularFile == true && values?.fileSize == Int(size)
        }
    }

    /// Takes one response: `begin` once, before its data. Throwing from either ends the transfer.
    struct Receiver: Sendable {
        let begin: @Sendable (HTTPURLResponse) throws -> Void
        let append: @Sendable (Data) throws -> Void
    }

    typealias Fetch = @Sendable (URLRequest, Receiver) async throws -> Void
    typealias Report = @Sendable (ModelDownloader.Progress.Phase, Int64) -> Void

    /// One byte budget includes model files and tokenizer assets. Files already present count
    /// only after matching their digest; partial files never become installed assets.
    static func install(_ files: [File], context: Context, hasBackup: Bool = false,
                        progress: @escaping ModelDownloader.ProgressHandler) async throws {
        let total = files.reduce(0) { $0 + $1.size }
        let remaining = {
            files.reduce(Int64(0)) { sum, file in
                file.isPresent ? sum : sum + file.size - PartialFile.savedBytes(of: file.sha256, size: file.size, in: context.partials)
            }
        }
        try await context.checkingSpace(for: remaining) {
            var completed: Int64 = 0
            var responded = false
            for file in files {
                try Task.checkCancellation()
                let before = completed
                let report: Report = { phase, bytes in
                    progress(.init(phase, received: before + bytes, total: total, name: file.name))
                }
                completed += file.size
                if file.isPresent {
                    report(.verifying, 0)
                    do {
                        try ModelDownloader.verifySHA256(of: file.destination, expected: file.sha256)
                        continue
                    } catch ModelDownloader.DownloadError.checksumMismatch {}
                }
                let partial = try await obtain(file, context: context, hasBackup: hasBackup, responded: &responded, report: report)
                do {
                    try Task.checkCancellation()
                    try partial.install(at: file.destination)
                } catch {
                    partial.close(keeping: true)
                    throw error
                }
            }
            progress(.init(.downloading, received: total, total: total, name: files.last?.name ?? ""))
        }
    }

    /// Every file, verified and still among the partials, for a caller that puts them in place
    /// together. A failure keeps what arrived. The caller closes the partials.
    static func obtain(_ files: [File], context: Context, progress: @escaping ModelDownloader.ProgressHandler) async throws -> [PartialFile] {
        let total = files.reduce(0) { $0 + $1.size }
        let remaining = { files.reduce(Int64(0)) { $0 + $1.size - PartialFile.savedBytes(of: $1.sha256, size: $1.size, in: context.partials) } }
        var parts: [PartialFile] = []
        do {
            try await context.checkingSpace(for: remaining) {
                var completed: Int64 = 0
                var responded = false
                for file in files {
                    try Task.checkCancellation()
                    let before = completed
                    completed += file.size
                    parts.append(try await obtain(file, context: context, responded: &responded) { phase, bytes in
                        progress(.init(phase, received: before + bytes, total: total, name: file.name))
                    })
                }
            }
        } catch {
            for part in parts { part.close(keeping: true) }
            throw error
        }
        return parts
    }

    /// Downloads `file` or continues it, and returns the verified bytes. Tries again by itself
    /// after a dropped connection; `hasBackup` gives up at once on a source that never answered.
    static func obtain(_ file: File, context: Context, hasBackup: Bool = false, responded: inout Bool,
                       report: @escaping Report) async throws -> PartialFile {
        let partial = try PartialFile(file, in: context.partials)
        do {
            var best = partial.count
            var failures = 0
            var startedOver = false
            // Later files follow without a visible stop.
            if best < file.size, !responded { report(.connecting, best) }
            while true {
                try Task.checkCancellation()
                if partial.count < file.size {
                    do {
                        try await exchange(partial, context: context, report: report)
                        responded = true
                    } catch is PartialFile.RangeMismatch {
                        responded = true
                        partial.startOver()
                        continue
                    } catch {
                        try Task.checkCancellation()
                        responded = responded || partial.responses > 0
                        guard isTransient(error), responded || !hasBackup else { throw error }
                        if partial.count > best { (best, failures) = (partial.count, 0) }
                        let retries = responded ? context.retryDelays.count : min(context.unansweredRetries, context.retryDelays.count)
                        guard failures < retries else { throw error }
                        failures += 1
                        try await context.sleep(context.retryDelays[failures - 1])
                        continue
                    }
                }
                report(.verifying, file.size)
                do {
                    try ModelDownloader.verifySHA256(of: partial.url, expected: file.sha256)
                    return partial
                } catch ModelDownloader.DownloadError.checksumMismatch where partial.isJoined && !startedOver {
                    // The parts may not belong together. One whole download settles it.
                    (startedOver, best, failures) = (true, 0, 0)
                    try partial.reset()
                    report(.restarting, 0)
                }
            }
        } catch {
            // Only bytes that were written and proved wrong are not worth keeping.
            if case ModelDownloader.DownloadError.checksumMismatch = error { partial.close(keeping: false) } else { partial.close(keeping: true) }
            throw error
        }
    }

    /// One request, ended when the server does not answer in time.
    private static func exchange(_ partial: PartialFile, context: Context, report: @escaping Report) async throws {
        let request = partial.request(timeout: context.dataSeconds)
        let answered = partial.responses
        let lastReport = Mutex<ContinuousClock.Instant?>(nil)
        let receiver = Receiver(begin: { response in
            if try partial.begin(response) { report(.restarting, 0) }
        }, append: { data in
            let count = try partial.append(data)
            let now = ContinuousClock.now
            let isDue = lastReport.withLock { last in
                if let last, now - last < .milliseconds(100), count < partial.file.size { return false }
                last = now
                return true
            }
            if isDue { report(.downloading, count) }
        })
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                try await context.fetch(request, receiver)
                return true
            }
            group.addTask {
                try await context.sleep(context.responseSeconds)
                if partial.responses == answered { throw URLError(.timedOut) }
                return false
            }
            defer { group.cancelAll() }
            while let finished = try await group.next(), !finished {}
        }
        // The server ended early without an error.
        guard partial.count == partial.file.size else { throw ModelDownloader.DownloadError.incomplete }
    }

    /// Anonymous and uncached, over a session that lives as long as the request.
    static func network(_ request: URLRequest, _ receiver: Receiver) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        let delegate = TransferDelegate(receiver: receiver)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(session.dataTask(with: request), continuation: continuation)
            }
        } onCancel: { delegate.cancel() }
    }

    private final class TransferDelegate: NSObject, URLSessionDataDelegate, Sendable {
        let receiver: Receiver
        private struct State {
            // Bridges Swift task cancellation and URLSession's serial delegate queue.
            var task: URLSessionDataTask?
            var continuation: CheckedContinuation<Void, any Error>?
            var cancelled = false
            var refusal: (any Error)?
        }
        private let state = Mutex(State())

        init(receiver: Receiver) { self.receiver = receiver }

        func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Void, any Error>) {
            let wasCancelled = state.withLock { state in
                state.task = task
                state.continuation = continuation
                return state.cancelled
            }
            if wasCancelled { task.cancel() } else { task.resume() }
        }

        func cancel() {
            let task = state.withLock { state in
                state.cancelled = true
                return state.task
            }
            task?.cancel()
        }

        /// The hosts answer from another address. Ask it for the same part of the file.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            var request = request
            for field in ["Range", "Accept-Encoding"] {
                request.setValue(task.originalRequest?.value(forHTTPHeaderField: field), forHTTPHeaderField: field)
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            do {
                guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                try receiver.begin(response)
                completionHandler(.allow)
            } catch {
                state.withLock { $0.refusal = error }
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard state.withLock({ $0.refusal == nil && !$0.cancelled }) else { return }
            do { try receiver.append(data) } catch {
                state.withLock { $0.refusal = error }
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, failure) = state.withLock { state -> (CheckedContinuation<Void, any Error>?, (any Error)?) in
                let continuation = state.continuation
                state.continuation = nil
                state.task = nil
                if state.cancelled { return (continuation, CancellationError()) }
                return (continuation, state.refusal ?? error)
            }
            if let failure { continuation?.resume(throwing: failure) } else { continuation?.resume() }
        }
    }
}
