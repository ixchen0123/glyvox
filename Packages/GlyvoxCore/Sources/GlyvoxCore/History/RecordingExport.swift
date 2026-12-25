import Darwin
import Foundation
import Synchronization

/// Copies one saved recording to a file of the person's own (AD-406).
///
/// `HistoryStore.openForExport` only opens the file under its lock, so a slow disk never holds up History.
/// The open file can still be read after the recording is deleted.
public final class RecordingExport: Sendable {
    public enum ExportError: LocalizedError {
        case cleanupFailed(any Error, any Error)

        public var errorDescription: String? {
            switch self {
            case let .cleanupFailed(original, cleanup): FailureText.sentences(FailureText.reason(original), FailureText.reason(cleanup))
            }
        }
    }

    /// What a test replaces to copy slowly, to fail or to act in the middle of a copy.
    struct Hooks: Sendable {
        /// A copy within one volume shares its blocks and is there at once.
        var sharesBlocks = true
        /// Called before each piece is written, with the bytes written so far.
        var beforePiece: @Sendable (Int) throws -> Void = { _ in }
    }

    static let pieceSize = 1 << 20

    private let source: FileHandle
    private let target: URL
    private let replacing: Bool
    private let hooks: Hooks
    private let cancelled = Mutex(false)

    init(source: FileHandle, target: URL, replacing: Bool, hooks: Hooks = Hooks()) {
        self.source = source
        self.target = target
        self.replacing = replacing
        self.hooks = hooks
    }

    /// Stops at the next piece. A copy that already has its name stays.
    public func cancel() { cancelled.withLock { $0 = true } }

    private func checkCancellation() throws {
        if cancelled.withLock({ $0 }) { throw CancellationError() }
    }

    /// Returns once the finished file has its name. Otherwise it throws, removes what it wrote and
    /// leaves a file that was already there as it was. Runs on a thread of its own: a disk can take minutes.
    public func run() async throws {
        try await withTaskCancellationHandler {
            try await withTaskExecutorPreference(BlockingWorkQueue(label: "com.ixchen.glyvox.audio-export")) {
                try await self.perform()
            }
        } onCancel: { cancel() }
    }

    // Async, so that it runs on the executor `run` prefers.
    private func perform() async throws { try copy() }

    /// The same on the calling thread, for callers that already have one to spare.
    func copy() throws {
        try checkCancellation()
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".Glyvox-\(UUID().uuidString).pending")
        do {
            try write(to: temporary)
            try checkCancellation()
            // From here on the file is there, whoever asks to stop.
            if replacing {
                guard rename(temporary.path, target.path) == 0 else { throw Self.systemError() }
            } else {
                try FileManager.default.moveItem(at: temporary, to: target)
            }
        } catch {
            guard unlink(temporary.path) == 0 || errno == ENOENT else { throw ExportError.cleanupFailed(error, Self.systemError()) }
            throw error
        }
    }

    private func write(to temporary: URL) throws {
        let input = source.fileDescriptor
        if hooks.sharesBlocks, fclonefileat(input, AT_FDCWD, temporary.path, 0) == 0 { return }
        var info = stat()
        guard fstat(input, &info) == 0 else { throw Self.systemError() }
        let output = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, info.st_mode & 0o777)
        guard output >= 0 else { throw Self.systemError() }
        var isOpen = true
        defer { if isOpen { close(output) } }
        // Without this the system takes everything into memory at once and the final synchronization,
        // which nothing can stop, does all the waiting.
        _ = fcntl(output, F_NOCACHE, 1)
        var buffer = [UInt8](repeating: 0, count: Self.pieceSize)
        var offset = 0
        while true {
            try checkCancellation()
            let count = pread(input, &buffer, buffer.count, off_t(offset))
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw Self.systemError() }
            guard count > 0 else { break }
            try hooks.beforePiece(offset)
            try checkCancellation()
            var written = 0
            while written < count {
                let result = buffer.withUnsafeBytes { Darwin.write(output, $0.baseAddress! + written, count - written) }
                if result < 0, errno == EINTR { continue }
                guard result > 0 else { throw Self.systemError() }
                written += result
            }
            offset += count
        }
        guard offset == Int(info.st_size) else { throw CocoaError(.fileReadCorruptFile) }
        // The date of the recording, where the volume can keep it.
        var times = [info.st_atimespec, info.st_mtimespec]
        _ = futimens(output, &times)
        guard fsync(output) == 0 else { throw Self.systemError() }
        // A network volume may report a failed write only now.
        isOpen = false
        guard close(output) == 0 else { throw Self.systemError() }
    }

    private static func systemError() -> any Error {
        // Foundation's own sentences for the usual reasons: a full disk, a folder that cannot be written.
        switch errno {
        case ENOSPC, EDQUOT: CocoaError(.fileWriteOutOfSpace)
        case EACCES, EPERM: CocoaError(.fileWriteNoPermission)
        case EROFS: CocoaError(.fileWriteVolumeReadOnly)
        case let code: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
