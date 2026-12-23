import Foundation
import Synchronization

/// The bytes of an unfinished download, kept so a later attempt continues instead of starting
/// again (AD-243). Named after the SHA-256 the finished file must have, so bytes of different
/// files, or of the same model from another source, are never joined.
final class PartialFile: Sendable {
    /// The server cannot continue where the partial ends; the file has to start over.
    struct RangeMismatch: Error {}

    let url: URL
    let file: ModelDownloadTransfer.File
    /// False for a private copy, used while another download holds the shared one.
    private let isShared: Bool
    private let handle: FileHandle
    private struct State {
        var count: Int64
        var responses = 0
        var joined: Bool
        /// The server could not continue the saved bytes, so the next request asks for everything.
        var asksWhole = false
    }
    private let state: Mutex<State>

    static func location(of sha256: String, in folder: URL) -> URL {
        folder.appendingPathComponent(sha256.lowercased() + ".partial")
    }

    /// Bytes already received, without opening or locking anything.
    static func savedBytes(of sha256: String, size: Int64, in folder: URL) -> Int64 {
        let values = try? location(of: sha256, in: folder).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values?.isRegularFile == true, let count = values?.fileSize.map(Int64.init), count <= size else { return 0 }
        return count
    }

    /// Partials being written. Only one copy of the app uses a models folder at a time.
    private static let writing = Mutex<Set<String>>([])

    /// Deletes a partial unless a download is writing it.
    static func remove(_ url: URL) {
        writing.withLock { writing in
            if !writing.contains(url.path) { try? FileManager.default.removeItem(at: url) }
        }
    }

    #if os(macOS)
    /// Deletes partials nobody continued for `days`. Run at launch.
    static func removeStale(in folder: URL, days: Double = 7, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "partial" {
            guard let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(changed) > days * 86_400 else { continue }
            remove(folder.appendingPathComponent(file.lastPathComponent))
        }
    }
    #endif

    init(_ file: ModelDownloadTransfer.File, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let shared = PartialFile.location(of: file.sha256, in: folder)
        // Two models can share a file, such as the Whisper tokenizer. The second download
        // writes its own copy.
        isShared = PartialFile.writing.withLock { $0.insert(shared.path).inserted }
        url = isShared ? shared : folder.appendingPathComponent("\(file.sha256)-\(UUID().uuidString).partial")
        self.file = file
        do {
            if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
            handle = try FileHandle(forUpdating: url)
            var count = Int64(try handle.seekToEnd())
            if count > file.size {
                try handle.truncate(atOffset: 0)
                count = 0
            }
            state = Mutex(State(count: count, joined: count > 0))
        } catch {
            if isShared { _ = PartialFile.writing.withLock { $0.remove(shared.path) } }
            throw error
        }
    }

    private func release() {
        try? handle.close()
        if isShared { _ = PartialFile.writing.withLock { $0.remove(url.path) } }
    }

    var count: Int64 { state.withLock { $0.count } }
    /// HTTP responses received so far, including error statuses.
    var responses: Int { state.withLock { $0.responses } }
    /// True when the bytes came from more than one response.
    var isJoined: Bool { state.withLock { $0.joined } }

    func request(timeout: Double) -> URLRequest {
        var request = URLRequest(url: file.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        // Ranges and sizes count the file's own bytes, never a compressed form.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (count, asksWhole) = state.withLock { ($0.count, $0.asksWhole) }
        if count > 0, !asksWhole { request.setValue("bytes=\(count)-", forHTTPHeaderField: "Range") }
        return request
    }

    /// Asks for the whole file next. The saved bytes stay until a server really sends it.
    func startOver() { state.withLock { $0.asksWhole = true } }

    /// Accepts or refuses a response before any of its bytes. True when the server sends the
    /// whole file again, so the bytes received before are gone. A refused response keeps them:
    /// a network that blocks the source answers with a page of its own.
    func begin(_ response: HTTPURLResponse) throws -> Bool {
        let (count, asksWhole) = state.withLock { state in
            state.responses += 1
            return (state.count, state.asksWhole)
        }
        let isPage = response.mimeType == "text/html"
        switch response.statusCode {
        case 200:
            let hasLength = response.value(forHTTPHeaderField: "Content-Encoding") == nil && response.expectedContentLength >= 0
            // Without a length, only a download with nothing to lose takes the chance.
            guard hasLength ? response.expectedContentLength == file.size : count == 0 && !isPage else {
                throw ModelDownloader.DownloadError.unexpectedContent
            }
            if count > 0 { try reset() }
            return count > 0
        case 401 where isPage, 403 where isPage: throw ModelDownloader.DownloadError.unexpectedContent
        case 206 where count > 0 && !asksWhole:
            guard response.value(forHTTPHeaderField: "Content-Range") == "bytes \(count)-\(file.size - 1)/\(file.size)" else {
                throw RangeMismatch()
            }
            state.withLock { $0.joined = true }
            return false
        case 416 where count > 0 && !asksWhole: throw RangeMismatch()
        case 206: throw URLError(.badServerResponse)
        default: throw ModelDownloader.DownloadError.download(file: file.name, status: response.statusCode)
        }
    }

    /// Writes the next bytes and returns how many the file has now.
    func append(_ data: Data) throws -> Int64 {
        guard count + Int64(data.count) <= file.size else { throw ModelDownloader.DownloadError.checksumMismatch }
        try handle.write(contentsOf: data)
        return state.withLock { state in
            state.count += Int64(data.count)
            return state.count
        }
    }

    func reset() throws {
        try handle.truncate(atOffset: 0)
        state.withLock { $0.count = 0; $0.joined = false; $0.asksWhole = false }
    }

    func install(at destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: url)
        } else {
            try FileManager.default.moveItem(at: url, to: destination)
        }
        release()
    }

    /// Ends a download that did not finish. A shared partial with bytes stays for the next attempt.
    func close(keeping: Bool) {
        if !keeping || !isShared || count == 0 { try? FileManager.default.removeItem(at: url) }
        release()
    }
}

extension ModelDownloadTransfer {
    /// What a download needs from outside, so tests replace the network, the clock and the disk.
    struct Context: Sendable {
        /// Folder of the unfinished files.
        var partials: URL
        var fetch: Fetch = { try await ModelDownloadTransfer.network($0, $1) }
        /// Waits before trying again. New data starts the list over.
        var retryDelays: [Double] = [2, 5, 15, 30]
        /// Retries of a source that never answered. More would only say Connecting for two minutes.
        var unansweredRetries = 2
        /// The longest wait for the first response, and between two pieces of data.
        var responseSeconds = 15.0
        var dataSeconds = 30.0
        var sleep: @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
        /// Free bytes on the volume of a folder. Nil skips the check.
        var freeSpace: @Sendable (URL) -> Int64? = { ModelDownloadTransfer.freeSpace(at: $0) }

        /// Room left for everything else on the Mac.
        static let reserve: Int64 = 500_000_000

        func requireSpace(for bytes: Int64) throws {
            guard bytes > 0, let free = freeSpace(partials) else { return }
            let required = bytes + Self.reserve
            if free < required { throw ModelDownloader.DownloadError.insufficientSpace(required: required, missing: required - free) }
        }

        /// Checks before any request, and explains a disk that fills up meanwhile.
        func checkingSpace(for bytes: () -> Int64, _ work: () async throws -> Void) async throws {
            try FileManager.default.createDirectory(at: partials, withIntermediateDirectories: true)
            try requireSpace(for: bytes())
            do { try await work() } catch {
                if ModelDownloadTransfer.isOutOfSpace(error) { try requireSpace(for: bytes()) }
                throw error
            }
        }
    }

    static func freeSpace(at folder: URL) -> Int64? {
        #if os(macOS)
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // Volumes without purgeable space report zero for important usage.
        if let bytes = values?.volumeAvailableCapacityForImportantUsage, bytes > 0 { return bytes }
        return values?.volumeAvailableCapacity.map(Int64.init)
        #else
        // iOS needs a declared reason to read free space; the write itself still reports a full disk.
        return nil
        #endif
    }

    static func isOutOfSpace(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? any Error).map(isOutOfSpace) ?? false
    }

    /// A dropped connection, a timeout or a busy server: the same request may work in a moment.
    static func isTransient(_ error: any Error) -> Bool {
        switch error {
        case ModelDownloader.DownloadError.incomplete: return true
        case ModelDownloader.DownloadError.download(_, let status): return status == 408 || status == 429 || (500...599).contains(status)
        case let error as URLError:
            return [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                    .dnsLookupFailed, .cannotLoadFromNetwork, .resourceUnavailable].contains(error.code)
        default: return false
        }
    }
}

/// Recent speed of one download, for the time left and for noticing that nothing arrives.
struct DownloadRate {
    static let windowSeconds = 10.0
    /// Less than this says too little about the speed.
    static let minimumSeconds = 3.0

    private var samples: [(time: Double, bytes: Int64)] = []
    private(set) var lastAdvance: Double

    init(now: Double) { lastAdvance = now }

    mutating func add(_ progress: ModelDownloader.Progress, at now: Double) {
        let bytes = progress.receivedBytes ?? 0
        guard progress.phase == .downloading else {
            // Files found on disk and earlier parts are not speed.
            samples = []
            lastAdvance = now
            return
        }
        if let last = samples.last {
            guard bytes != last.bytes else { return }
            // Started over, or continued after a gap that says nothing about the speed.
            if bytes < last.bytes || now - last.time >= Self.windowSeconds { samples = [] }
        }
        samples.append((now, bytes))
        lastAdvance = now
        // One sample from before the window keeps the average over the whole window.
        while samples.count > 2, now - samples[1].time >= Self.windowSeconds { samples.removeFirst() }
    }

    func isStalled(at now: Double) -> Bool { now - lastAdvance >= Self.windowSeconds }

    func secondsRemaining(of total: Int64?, at now: Double) -> Double? {
        guard let total, !isStalled(at: now), let first = samples.first, let last = samples.last,
              last.time - first.time >= Self.minimumSeconds, last.bytes > first.bytes, total >= last.bytes else { return nil }
        return Double(total - last.bytes) / (Double(last.bytes - first.bytes) / (last.time - first.time))
    }
}
