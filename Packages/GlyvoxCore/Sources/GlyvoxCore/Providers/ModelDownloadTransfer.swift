import Foundation
import Synchronization

/// Reports bytes while URLSession writes to disk, without buffering model weights in memory.
enum ModelDownloadTransfer {
    struct File: Sendable {
        let url: URL
        let destination: URL
        let size: Int64?
        let sha256: String?
        init(url: URL, destination: URL, size: Int64?, sha256: String? = nil) {
            self.url = url; self.destination = destination; self.size = size; self.sha256 = sha256
        }
    }

    typealias Fetch = @Sendable (URL, @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, URLResponse)

    /// One byte budget includes model files and tokenizer assets. Cached files count only
    /// after matching their manifest size; partial files never become installed assets.
    static func install(_ files: [File], progress: @escaping ModelDownloader.ProgressHandler,
                        fetch: @escaping Fetch = { try await download(from: $0, progress: $1) }) async throws {
        let total: Int64? = files.allSatisfy { ($0.size ?? 0) > 0 }
            ? files.reduce(0) { $0 + ($1.size ?? 0) } : nil
        var completed: Int64 = 0
        for file in files {
            try Task.checkCancellation()
            let name = file.destination.lastPathComponent
            let values = try? file.destination.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            var validCache = file.size.map { $0 > 0 && values?.isRegularFile == true && values?.fileSize == Int($0) } ?? false
            if validCache, let digest = file.sha256 {
                progress(.init(fraction: nil, currentFile: String(localized: "Verifying…", bundle: .module), receivedBytes: completed, totalBytes: total))
                do { try ModelDownloader.verifySHA256(of: file.destination, expected: digest) }
                catch ModelDownloader.DownloadError.checksumMismatch { validCache = false }
            }
            if validCache, let size = file.size {
                completed += size
                progress(.init(fraction: total.map { Double(completed) / Double($0) }, currentFile: name,
                               receivedBytes: completed, totalBytes: total))
                continue
            }
            progress(.init(fraction: completed > 0 ? total.map { Double(completed) / Double($0) } : nil,
                           currentFile: String(localized: "Connecting…", bundle: .module), receivedBytes: completed, totalBytes: total))
            let before = completed
            let (temporary, response) = try await fetch(file.url) { received, _ in
                progress(.init(fraction: total.map { Double(before + received) / Double($0) }, currentFile: name,
                               receivedBytes: before + received, totalBytes: total))
            }
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                throw ModelDownloader.DownloadError.download(file: name, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            let size = Int64(try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard size > 0, file.size == nil || size == file.size else {
                // The server sent its whole file, only a different one: a retry gets the same bytes.
                throw size > 0 && file.sha256 != nil && response.expectedContentLength == size
                    ? ModelDownloader.DownloadError.checksumMismatch : .incomplete
            }
            if let digest = file.sha256 {
                progress(.init(fraction: nil, currentFile: String(localized: "Verifying…", bundle: .module), receivedBytes: before + size, totalBytes: total))
                try ModelDownloader.verifySHA256(of: temporary, expected: digest)
            }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: file.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.destination.path) {
                _ = try FileManager.default.replaceItemAt(file.destination, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: file.destination)
            }
            completed += size
            progress(.init(fraction: total.map { Double(completed) / Double($0) }, currentFile: name,
                           receivedBytes: completed, totalBytes: total))
        }
    }

    static func download(
        from url: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> (URL, URLResponse) {
        let delegate = DownloadDelegate(progress: progress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                delegate.start(session.downloadTask(with: url), continuation: continuation)
            }
        } onCancel: { delegate.cancel() }
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
        let progress: @Sendable (Int64, Int64?) -> Void
        private struct State {
            // Bridges Swift task cancellation and URLSession's serial delegate queue.
            var task: URLSessionDownloadTask?
            var continuation: CheckedContinuation<(URL, URLResponse), Error>?
            var cancelled = false
            // Written only by the serial delegate queue; locked so the class stays Sendable.
            var lastReport = Date.distantPast
            var result: (URL, URLResponse)?
            var fileError: Error?
        }
        private let state = Mutex(State())

        init(progress: @escaping @Sendable (Int64, Int64?) -> Void) { self.progress = progress }

        func start(_ task: URLSessionDownloadTask, continuation: CheckedContinuation<(URL, URLResponse), Error>) {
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

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            let now = Date()
            let report = state.withLock { state in
                guard now.timeIntervalSince(state.lastReport) >= 0.1 || totalBytesWritten == totalBytesExpectedToWrite else { return false }
                state.lastReport = now
                return true
            }
            guard report else { return }
            progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            // URLSession deletes its temporary file after this callback returns.
            let owned = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-download-\(UUID().uuidString)")
            do {
                guard let response = downloadTask.response else { throw URLError(.badServerResponse) }
                try FileManager.default.moveItem(at: location, to: owned)
                state.withLock { $0.result = (owned, response) }
            } catch { state.withLock { $0.fileError = error } }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (continuation, wasCancelled, result, fileError) = state.withLock { state in
                let continuation = state.continuation
                state.continuation = nil
                state.task = nil
                return (continuation, state.cancelled, state.result, state.fileError)
            }
            if let failure: Error = wasCancelled ? CancellationError() : (error ?? fileError) {
                if let result { try? FileManager.default.removeItem(at: result.0) }
                continuation?.resume(throwing: failure)
            } else if let result {
                continuation?.resume(returning: result)
            } else {
                continuation?.resume(throwing: URLError(.badServerResponse))
            }
        }
    }
}
