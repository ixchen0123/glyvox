import CryptoKit
import Foundation
import Synchronization

/// Anonymous downloads into `LocalModels.root`, every file checked by size and SHA-256
/// (AD-234). Never sends a Hugging Face
/// token, so a stale `~/.cache/huggingface/token` cannot break it.
public actor ModelDownloader {
    public static let shared = ModelDownloader()

    private let fetch: ModelDownloadTransfer.Fetch

    init(fetch: @escaping ModelDownloadTransfer.Fetch = { try await ModelDownloadTransfer.download(from: $0, progress: $1) }) {
        self.fetch = fetch
    }

    #if DEBUG
    /// Local E2E only: requests to `host` go to a closed local port, like a blocked network.
    public init(unreachableHost host: String) {
        self.init { url, progress in
            try await ModelDownloadTransfer.download(from: url.host() == host ? URL(string: "https://127.0.0.1:9/")! : url,
                                                     progress: progress)
        }
    }
    #endif

    public struct Progress: Sendable, Equatable {
        /// Nil means the current stage has no measurable total, never an invented zero percent.
        public var fraction: Double?
        public var currentFile: String
        public var receivedBytes: Int64?
        public var totalBytes: Int64?
        public init(fraction: Double?, currentFile: String, receivedBytes: Int64? = nil, totalBytes: Int64? = nil) {
            self.fraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
            self.currentFile = currentFile
            self.receivedBytes = receivedBytes
            self.totalBytes = totalBytes
        }

        public var detail: String {
            var parts: [String] = []
            if let fraction, fraction > 0 {
                // Tiny files can arrive well before the first weights chunk. Keep that
                // progress visible, and never round an unfinished transfer up to 100%.
                parts.append(fraction < 0.001 ? "<0.1%" : String(format: "%.1f%%", floor(fraction * 1_000) / 10))
            }
            if let receivedBytes, receivedBytes > 0 {
                let received = ByteCountFormatter.string(fromByteCount: receivedBytes, countStyle: .file)
                if let totalBytes {
                    let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                    parts.append(String(localized: "\(received) of \(total)", bundle: .module, comment: "Downloaded and total size"))
                } else { parts.append(String(localized: "\(received) received", bundle: .module)) }
            }
            return parts.joined(separator: " · ")
        }
    }

    public enum DownloadError: Error, LocalizedError {
        case download(file: String, status: Int)
        case alreadyInProgress
        case incomplete
        case checksumMismatch
        case unsafePath(String)
        case unpinned(String)
        /// Neither the main source nor the backup archive could deliver the model.
        case unreachable
        public var errorDescription: String? {
            switch self {
            case .download(let f, let s): return String(localized: "Download of \(f) failed (HTTP \(s)).", bundle: .module)
            case .alreadyInProgress: return String(localized: "This model is already downloading.", bundle: .module)
            case .incomplete: return String(localized: "The model download is incomplete. Retry to finish the missing files.", bundle: .module)
            case .checksumMismatch: return String(localized: "The downloaded model isn’t the version Glyvox checked, so it wasn’t installed. Trying again is unlikely to help. Update Glyvox or choose another model.", bundle: .module)
            case .unreachable: return String(localized: "Glyvox couldn’t download this model from either of its sources. Check your internet connection, then try again.", bundle: .module)
            case .unsafePath(let path): return String(localized: "Refused to download \(path): it points outside the models folder.", bundle: .module)
            case .unpinned(let model): return String(localized: "\(model) has no reviewed download. Choose a model from the Models list.", bundle: .module)
            }
        }

        /// False when the same request would fail the same way, so nothing should offer a retry.
        public var retryCanHelp: Bool {
            switch self {
            case .checksumMismatch, .unsafePath, .unpinned: return false
            case .download(_, let status): return ![401, 403, 404, 410].contains(status)
            case .alreadyInProgress, .incomplete, .unreachable: return true
            }
        }
    }

    public typealias ProgressHandler = @Sendable (Progress) -> Void

    /// Keys of downloads in flight; a second request fails instead of claiming completion.
    private var active: Set<String> = []

    private func exclusive(_ key: String, _ work: () async throws -> Void) async throws {
        guard !active.contains(key) else { throw DownloadError.alreadyInProgress }
        active.insert(key)
        defer { active.remove(key) }
        try await work()
    }

    /// Downloads whatever the engine `config` selects needs; no-op for engines without files.
    public func download(_ config: ASRConfig, progress: @escaping ProgressHandler) async throws {
        try await exclusive("install:\(config.engineID)") {
            let marker: URL?
            if let folder = LocalModels.folder(for: config) {
                let root = LocalModels.root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
                guard folder.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root) else {
                    throw DownloadError.unsafePath(folder.path)
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                marker = folder.appendingPathComponent(LocalModels.incompleteMarker)
                try Data().write(to: marker!, options: .atomic)
            } else { marker = nil }
            try await downloadFiles(config, progress: progress)
            try Task.checkCancellation()
            guard LocalModels.hasFiles(config) else { throw DownloadError.incomplete }
            if let marker { try FileManager.default.removeItem(at: marker) }
        }
    }

    private func downloadFiles(_ config: ASRConfig, progress: @escaping ProgressHandler) async throws {
        switch config.kind {
        case .fluidAudio:
            // A damaged catalogue refuses with its reinstall message; nothing is installed from it.
            let entry = try CoreMLSpeechModelCatalog.bundled.require(config.model)
            guard let folder = LocalModels.coreMLSpeechFolder(for: entry.id) else { throw DownloadError.unpinned(config.model) }
            let files = try entry.files.map { file in
                guard let url = entry.downloadURL(for: file) else { throw DownloadError.unsafePath(file.path) }
                return ModelDownloadTransfer.File(url: url, destination: folder.appendingPathComponent(file.path),
                                                  size: file.bytes, sha256: file.sha256)
            }
            try await ModelDownloadTransfer.install(files, progress: progress)
        case .orukeet: try await downloadSherpa(model: .orukeet, progress: progress)
        case .haasJa: try await downloadSherpa(model: .haasJa, progress: progress)
        case .transcribeCpp:
            let entry = try GGUFModelCatalog.bundled.require(config.model)
            guard let file = LocalModels.ggufFile(for: entry.id), let url = entry.downloadURL else {
                throw DownloadError.unpinned(config.model)
            }
            try await ModelDownloadTransfer.install([
                .init(url: url, destination: file, size: entry.bytes, sha256: entry.sha256)
            ], progress: progress)
        case .whisperKit: try await downloadWhisper(variant: config.whisperModel, progress: progress)
        case .qwen3: try await downloadQwen3(modelId: config.qwen3Model, progress: progress)
        case .cohere: try await downloadCohere(modelId: config.cohereModel, progress: progress)
        case .fireRed: try await downloadSherpa(model: .fireRed, progress: progress)
        case .senseVoice: try await downloadSherpa(model: .senseVoice, progress: progress)
        case .senseVoiceMultilingual: try await downloadSherpa(model: .senseVoiceMultilingual, progress: progress)
        case .parakeet: try await downloadSherpa(model: .parakeet, progress: progress)
        case .apple:
            progress(Progress(fraction: nil, currentFile: String(localized: "Installing language…", bundle: .module)))
            try await AppleSpeechTranscriber(locale: config.effectiveAppleLocale).prepare()
            progress(Progress(fraction: 1, currentFile: String(localized: "Language installed", bundle: .module)))
        case .openAICompatible, .openAI, .openRouter, .groq, .elevenLabs, .deepgram, .soniox,
             .assemblyAI, .cartesia, .speechmatics, .xAI, .mistral, .gemini: return
        }
    }

    /// Qwen3-ASR weights and tokenizer at a pinned revision, each file checked
    /// against its manifest size and SHA-256 before it enters the model folder.
    /// Files already present are kept when they match, so existing installs
    /// never download again.
    public func downloadQwen3(modelId: String, progress: @escaping ProgressHandler) async throws {
        try await exclusive("qwen3:\(modelId)") {
            let artifact = try PinnedHubModelCatalog.bundled.require("qwen3:\(modelId)", model: modelId)
            progress(Progress(fraction: nil, currentFile: String(localized: "Preparing download…", bundle: .module)))
            try await ModelDownloadTransfer.install(artifact.transferFiles(into: LocalModels.qwen3Folder(for: modelId)),
                                                    progress: progress)
        }
    }

    /// Cohere Transcribe weights at a pinned revision. Loading goes through
    /// speech-swift's offline path, never its downloader, which follows `main`.
    public func downloadCohere(modelId: String, progress: @escaping ProgressHandler) async throws {
        try await exclusive("cohere:\(modelId)") {
            guard let artifact = PinnedHubArtifact.cohere(modelId) else { throw DownloadError.unpinned(modelId) }
            progress(Progress(fraction: nil, currentFile: String(localized: "Preparing download…", bundle: .module)))
            try await ModelDownloadTransfer.install(artifact.transferFiles(into: LocalModels.cohereFolder(for: modelId)),
                                                    progress: progress)
        }
    }

    /// A sherpa-onnx model from its pinned revision: file by file, or as an archive
    /// (.tar.bz2) unpacked with /usr/bin/tar where the publisher offers nothing else.
    public func downloadSherpa(model: SherpaTranscriber.Model, progress: @escaping ProgressHandler) async throws {
        try await exclusive("sherpa:\(model.rawValue)") {
            progress(Progress(fraction: nil, currentFile: String(localized: "Connecting…", bundle: .module)))
            switch model.source {
            case .files(let artifact):
                try await Self.installSherpaFiles(artifact.transferFiles(into: LocalModels.sherpaFolder(for: model)),
                                                  model: model, fallback: model.fallbackArchive,
                                                  root: LocalModels.sherpaRoot, progress: progress, fetch: fetch)
            case .archive(let archive):
                try await Self.downloadSherpaArchive(archive, model: model, root: LocalModels.sherpaRoot,
                                                     progress: progress, fetch: fetch)
            }
        }
    }

    /// The pinned files, or `fallback` when their host cannot be reached. A cancelled
    /// download, a full disk or a file that fails its check never switches source.
    static func installSherpaFiles(_ files: [ModelDownloadTransfer.File], model: SherpaTranscriber.Model,
                                   fallback: SherpaTranscriber.Model.Archive?, root: URL,
                                   progress: @escaping ProgressHandler, fetch: @escaping ModelDownloadTransfer.Fetch) async throws {
        let last = Mutex(Progress(fraction: nil, currentFile: ""))
        do {
            try await ModelDownloadTransfer.install(files, progress: { update in
                last.withLock { last in
                    last.fraction = update.fraction ?? last.fraction
                    last.receivedBytes = update.receivedBytes ?? last.receivedBytes
                }
                progress(update)
            }, fetch: fetch)
        } catch {
            guard let fallback, isUnreachable(error) else { throw error }
            try Task.checkCancellation()
            // Bytes already received stay counted, so neither the bytes nor the percentage run
            // backwards and the total covers what this download really transfers.
            let before = last.withLock { $0 }
            do {
                try await downloadSherpaArchive(fallback, model: model, root: root, after: before, progress: progress, fetch: fetch)
            } catch DownloadError.checksumMismatch {
                // The backup was replaced upstream; the pinned files are still right once reachable.
                throw DownloadError.unreachable
            } catch where isUnreachable(error) {
                throw DownloadError.unreachable
            }
        }
    }

    /// No connection, a timeout or a server-side failure: another host may still work.
    static func isUnreachable(_ error: Error) -> Bool {
        if case DownloadError.download(_, let status) = error { return status == 408 || status == 429 || (500...599).contains(status) }
        guard let code = (error as? URLError)?.code else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost,
                .notConnectedToInternet, .cannotLoadFromNetwork, .resourceUnavailable, .badServerResponse,
                .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot].contains(code)
    }

    private static func downloadSherpaArchive(_ archive: SherpaTranscriber.Model.Archive, model: SherpaTranscriber.Model, root: URL,
                                              after before: Progress? = nil, progress: @escaping ProgressHandler,
                                              fetch: @escaping ModelDownloadTransfer.Fetch) async throws {
        let done = before?.receivedBytes ?? 0, floor = before?.fraction ?? 0
        let (tmp, response) = try await fetch(archive.url) { received, total in
            let total = total.map { $0 + done }
            progress(Progress(fraction: total.map { max(floor, Double(done + received) / Double($0)) },
                              currentFile: model.folderName + ".tar.bz2", receivedBytes: done + received, totalBytes: total))
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DownloadError.download(file: model.folderName, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        try Task.checkCancellation()
        try await installSherpaArchive(tmp, archive: archive, model: model, root: root, progress: progress)
    }

    /// Verify before touching the installation root, including an existing model.
    static func installSherpaArchive(_ downloaded: URL, archive pinned: SherpaTranscriber.Model.Archive,
                                    model: SherpaTranscriber.Model, root: URL, progress: ProgressHandler) async throws {
        // Pinned by URL, exact bytes and SHA-256: a different size fails before hashing.
        let size = (try? downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        guard size == pinned.bytes else { throw DownloadError.checksumMismatch }
        progress(Progress(fraction: nil, currentFile: String(localized: "Verifying archive…", bundle: .module)))
        try verifySHA256(of: downloaded, expected: pinned.sha256)
        progress(Progress(fraction: nil, currentFile: String(localized: "Unpacking…", bundle: .module)))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent(model.folderName + ".tar.bz2")
        try? FileManager.default.removeItem(at: archive)
        try FileManager.default.moveItem(at: downloaded, to: archive)
        defer { try? FileManager.default.removeItem(at: archive) }
        let status = try await unpack(archive, into: root)
        guard status == 0, LocalModels.hasSherpa(model, at: root.appendingPathComponent(model.folderName)) else {
            throw DownloadError.download(file: model.folderName, status: Int(status))
        }
    }

    /// Stream the archive so verification does not retain hundreds of MB in memory.
    static func verifySHA256(of file: URL, expected: String) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: bytes)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected.lowercased() else { throw DownloadError.checksumMismatch }
    }

    /// A WhisperKit variant plus the shared tokenizer files, each pinned to an
    /// immutable revision with its size and SHA-256.
    public func downloadWhisper(variant: String, progress: @escaping ProgressHandler) async throws {
        try await exclusive("whisper:\(variant)") {
            guard let choice = WhisperModelVariant(rawValue: variant) else { throw DownloadError.unpinned(variant) }
            let artifact = try PinnedHubModelCatalog.bundled.require("whisper:\(choice.rawValue)", model: variant)
            progress(Progress(fraction: nil, currentFile: String(localized: "Preparing download…", bundle: .module)))
            var files = try artifact.transferFiles(into: LocalModels.whisperFolder(for: variant))
            if !LocalModels.hasWhisperTokenizer {
                let tokenizer = try PinnedHubModelCatalog.bundled.require("whisper-tokenizer", model: "whisper-tokenizer")
                files += try tokenizer.transferFiles(into: LocalModels.whisperTokenizerFolder)
            }
            try await ModelDownloadTransfer.install(files, progress: progress)
        }
    }

    /// bsdtar refuses absolute and `..` member paths by default.
    static func unpack(_ archive: URL, into root: URL) async throws -> Int32 {
        #if os(macOS)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xjf", archive.path, "-C", root.path]
        return try await CLIProcess.run(tar, input: "", timeout: 300).status
        #else
        // Sherpa archives are tar.bz2 and iOS has no tar; sherpa models are macOS only.
        throw CocoaError(.featureUnsupported)
        #endif
    }

    /// Explicit user-triggered installation. SpeakerKit inference always uses download: false.
    public func downloadSpeakerModel(progress: @escaping ProgressHandler) async throws {
        try await exclusive("speakerkit") {
            let folder = LocalSpeakerDiarizer.folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let marker = folder.appendingPathComponent(LocalModels.incompleteMarker)
            try Data().write(to: marker, options: .atomic)
            try await ModelDownloadTransfer.install(PinnedHubArtifact.speakerKit.transferFiles(into: folder), progress: progress)
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: marker)
            guard LocalSpeakerDiarizer.isInstalled else { throw DownloadError.incomplete }
        }
    }
}
