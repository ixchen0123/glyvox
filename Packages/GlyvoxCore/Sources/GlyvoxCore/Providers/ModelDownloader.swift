import CryptoKit
import Foundation
import os
import Synchronization

/// Anonymous downloads into `LocalModels.root`, every file checked by size and SHA-256
/// (AD-234). Never sends a Hugging Face
/// token, so a stale `~/.cache/huggingface/token` cannot break it.
public actor ModelDownloader {
    public static let shared = ModelDownloader()

    private let makeContext: @Sendable (URL) -> ModelDownloadTransfer.Context
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "downloads")

    init(fetch: @escaping ModelDownloadTransfer.Fetch = { try await ModelDownloadTransfer.network($0, $1) }) {
        makeContext = { .init(partials: $0, fetch: fetch) }
    }

    /// Tests replace the network, the pauses and the free space.
    init(context: @escaping @Sendable (URL) -> ModelDownloadTransfer.Context) {
        makeContext = context
    }

    #if DEBUG
    /// Local E2E only: requests to `host` go to this Mac instead. The default port is closed,
    /// like a blocked network; a test server on another one can drop, stall or replace the file.
    public init(unreachableHost host: String, servedBy local: URL = URL(string: "https://127.0.0.1:9")!) {
        self.init { request, receiver in
            var request = request
            if let url = request.url, url.host() == host { request.url = local.appending(path: url.path()) }
            try await ModelDownloadTransfer.network(request, receiver)
        }
    }
    #endif

    private var context: ModelDownloadTransfer.Context { makeContext(LocalModels.partialsFolder) }

    public struct Progress: Sendable, Equatable {
        public enum Phase: Sendable, Equatable {
            case preparing, connecting, downloading
            /// The bytes received before could not be used, so the count starts again.
            case restarting
            case verifying, unpacking
            /// Complete, but the files it replaces are in use.
            case waiting
        }
        public var phase = Phase.downloading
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

        /// One stage of a transfer of known size. `name` is the file on its way.
        init(_ phase: Phase, received: Int64, total: Int64?, name: String) {
            let measured = phase == .downloading || (phase == .connecting && received > 0)
            let label = switch phase {
            case .preparing: String(localized: "Preparing download…", bundle: .module)
            case .connecting: String(localized: "Connecting…", bundle: .module)
            case .downloading: name
            case .restarting: String(localized: "Incomplete file. Starting over…", bundle: .module)
            case .verifying: String(localized: "Verifying…", bundle: .module)
            case .unpacking: String(localized: "Unpacking…", bundle: .module)
            case .waiting: String(localized: "Downloaded. Installs when Glyvox is idle…", bundle: .module, comment: "Newer files of an installed speech model wait for the end of a dictation or transcription")
            }
            self.init(fraction: measured ? total.map { Double(received) / Double($0) } : nil, currentFile: label,
                      receivedBytes: received, totalBytes: total)
            self.phase = phase
        }

        static let preparing = Progress(.preparing, received: 0, total: nil, name: "")

        /// Tiny files can arrive well before the first weights chunk. Keep that
        /// progress visible, and never round an unfinished transfer up to 100%.
        public static func percentage(_ fraction: Double, locale: Locale = .autoupdatingCurrent) -> String {
            fraction < 0.001 ? "<" + NumberText.percent(0.001, places: 1...1, locale: locale)
                : NumberText.percent(fraction, places: 1...1, roundedDown: true, locale: locale)
        }

        /// Nil before the first byte and in stages without a measurable total.
        public var percentage: String? { fraction.flatMap { $0 > 0 ? Self.percentage($0) : nil } }

        public var detail: String {
            var parts: [String] = []
            if let percentage { parts.append(percentage) }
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
        /// The answer is not the pinned file, such as the page of a network that blocks the
        /// source. Refused before any of it is written.
        case unexpectedContent
        case unsafePath(String)
        case unpinned(String)
        /// Free bytes the download needs, and how many are missing.
        case insufficientSpace(required: Int64, missing: Int64)
        /// This Mac has no connection.
        case offline
        /// The connection works, but not to any source of the model.
        case unreachable
        /// The source answered that it cannot serve the file now.
        case busy
        public var errorDescription: String? {
            switch self {
            case .download where !retryCanHelp: return Self.refused
            case .download(let f, let s): return FailureText.adding("\(f), HTTP \(s)", to: String(localized: "The download didn’t finish. Retry to continue.", bundle: .module))
            case .alreadyInProgress: return String(localized: "This model is already downloading.", bundle: .module)
            case .incomplete: return String(localized: "The model download is incomplete. Retry to finish the missing files.", bundle: .module)
            case .checksumMismatch: return Self.refused
            case .unexpectedContent: return String(localized: "Received a different file. Try another network or model.", bundle: .module)
            case .insufficientSpace(let required, let missing):
                let required = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
                let missing = ByteCountFormatter.string(fromByteCount: missing, countStyle: .file)
                return String(localized: "Needs \(required) free. You’re \(missing) short.", bundle: .module, comment: "Free disk space a model download needs")
            case .offline: return String(localized: "You’re offline. Progress is saved.", bundle: .module)
            case .unreachable: return String(localized: "Can’t connect. Try another network.", bundle: .module)
            case .busy: return String(localized: "Can’t download now. Try again later.", bundle: .module)
            case .unsafePath(let path): return String(localized: "Refused to download \(path): it points outside the models folder.", bundle: .module)
            case .unpinned(let model): return String(localized: "\(model) has no reviewed download. Choose a model from the Models list.", bundle: .module)
            }
        }

        private static var refused: String {
            String(localized: "This model can’t be downloaded now. Choose another one.", bundle: .module)
        }

        /// False when the same request would fail the same way, so nothing should offer a retry.
        public var retryCanHelp: Bool {
            switch self {
            case .checksumMismatch, .unsafePath, .unpinned: return false
            case .download(_, let status): return ![401, 403, 404, 410].contains(status)
            case .alreadyInProgress, .incomplete, .unexpectedContent, .insufficientSpace, .offline, .unreachable, .busy: return true
            }
        }
    }

    public typealias ProgressHandler = @Sendable (Progress) -> Void

    /// Keys of downloads in flight; a second request fails instead of claiming completion.
    private var active: Set<String> = []

    /// Whether anything is on its way, including what no page tracks, such as the speaker model.
    public var isBusy: Bool { !active.isEmpty }

    private func exclusive(_ model: String, _ work: () async throws -> Void) async throws {
        guard !active.contains(model) else { throw DownloadError.alreadyInProgress }
        active.insert(model)
        defer { active.remove(model) }
        do { try await work() } catch {
            if !Task.isCancelled {
                Self.log.error("download failed model=\(model, privacy: .public) error=\(LogText.code(error), privacy: .public)")
            }
            throw Self.explained(error)
        }
    }

    /// The failure in terms of what the user can do. The original goes to the log.
    static func explained(_ error: any Error) -> any Error {
        if let code = (error as? URLError)?.code, [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(code) {
            return DownloadError.offline
        }
        guard isUnreachable(error) else { return error }
        return error is URLError ? DownloadError.unreachable : DownloadError.busy
    }

    /// Downloads whatever the engine `config` selects needs; no-op for engines without files.
    /// `fromBackup` goes straight to a model's second source, for a user who was just told
    /// that the first one cannot be reached (AD-252). Models without one ignore it.
    public func download(_ config: ASRConfig, fromBackup: Bool = false, progress: @escaping ProgressHandler) async throws {
        try await exclusive("install:\(config.engineID)") {
            // A finished model is never marked unfinished: cancelling a second request would
            // take a working model away (AD-323).
            if LocalModels.folder(for: config) != nil, LocalModels.isInstalled(config) { return }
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
            if fromBackup, let model = Self.sherpaModel(config.kind), let backup = model.fallbackArchive {
                try await exclusive("sherpa:\(model.rawValue)") {
                    try await Self.installSherpaBackup(backup, model: model, root: LocalModels.sherpaRoot, context: context, progress: progress)
                }
            } else {
                try await downloadFiles(config, progress: progress)
            }
            try Task.checkCancellation()
            guard LocalModels.hasFiles(config) else { throw DownloadError.incomplete }
            if let marker { try FileManager.default.removeItem(at: marker) }
            Self.removePartials(of: config)
        }
    }

    /// Runs its argument once nothing reads the files of a model. The argument puts new files in
    /// place, or throws and changes nothing.
    public typealias Exchange = @Sendable (@escaping @Sendable () throws -> Void) async throws -> Void

    /// Replaces an installed model with its newer files (`ModelFileUpdate`); no-op without any.
    /// The installed copy is never marked unfinished and stays usable until every new file has
    /// arrived and passed its check. Stopping at any point keeps both it and the bytes received.
    public func downloadNewerFiles(_ config: ASRConfig, exchange: @escaping Exchange, progress: @escaping ProgressHandler) async throws {
        try await exclusive("install:\(config.engineID)") {
            guard ModelFileUpdate(of: config) != nil, let model = Self.sherpaModel(config.kind),
                  case .files(let artifact) = model.source else { return }
            let folder = LocalModels.sherpaFolder(for: model), context = context
            let files = try artifact.transferFiles(into: folder), total = files.reduce(0) { $0 + $1.size }
            progress(.preparing)
            let parts = try await ModelDownloadTransfer.obtain(files, context: context, progress: progress)
            defer { for part in parts { part.close(keeping: true) } }
            progress(Progress(.waiting, received: total, total: total, name: ""))
            try await exchange { try ModelFileUpdate.exchange(parts, for: model, at: folder, partials: context.partials) }
        }
    }

    // MARK: Unfinished downloads

    /// How much of the model `config` selects is on disk, or nil when nothing is. Reads
    /// file sizes only; call it off the main actor.
    public static func savedFraction(of config: ASRConfig) -> Double? {
        savedFraction(files: (try? files(for: config)) ?? [], archives: archives(for: config), in: LocalModels.partialsFolder,
                      model: LocalModels.folder(for: config))
    }

    /// `model` is the model's own folder. A file outside it, such as the tokenizer every Whisper
    /// model shares, never makes a model that was not downloaded look unfinished.
    static func savedFraction(files: [ModelDownloadTransfer.File], archives: [SherpaTranscriber.Model.Archive], in folder: URL,
                              model: URL? = nil) -> Double? {
        func saved(_ sha256: String, _ size: Int64) -> Int64 { PartialFile.savedBytes(of: sha256, size: size, in: folder) }
        let total = files.reduce(0) { $0 + $1.size }
        var received: Int64 = 0, own: Int64 = 0
        for file in files {
            let bytes = file.isPresent ? file.size : saved(file.sha256, file.size)
            received += bytes
            if model.map({ file.destination.path.hasPrefix($0.path + "/") }) ?? true { own += bytes }
        }
        let fractions = [total > 0 && own > 0 ? Double(received) / Double(total) : 0]
            + archives.map { Double(saved($0.sha256, $0.bytes)) / Double($0.bytes) }
        return fractions.max().flatMap { $0 > 0 ? min(1, $0) : nil }
    }

    /// Deletes what is left of unfinished downloads of one model, from any source.
    static func removePartials(of config: ASRConfig, in folder: URL = LocalModels.partialsFolder) {
        for digest in ((try? files(for: config)) ?? []).map(\.sha256) + archives(for: config).map(\.sha256) {
            PartialFile.remove(PartialFile.location(of: digest, in: folder))
        }
    }

    /// Deletes unfinished downloads nobody continued for a week. Run at launch.
    public static func removeStalePartials() { PartialFile.removeStale(in: LocalModels.partialsFolder) }

    /// The pinned files of the model `config` selects. Empty for an archive and for engines
    /// without files; throws for a model without a reviewed download.
    static func files(for config: ASRConfig) throws -> [ModelDownloadTransfer.File] {
        switch config.kind {
        case .fluidAudio:
            // A damaged catalogue refuses with its reinstall message; nothing is installed from it.
            let entry = try CoreMLSpeechModelCatalog.bundled.require(config.model)
            guard let folder = LocalModels.coreMLSpeechFolder(for: entry.id) else { throw DownloadError.unpinned(config.model) }
            return try entry.files.map { file in
                guard let url = entry.downloadURL(for: file) else { throw DownloadError.unsafePath(file.path) }
                return .init(url: url, destination: folder.appendingPathComponent(file.path), size: file.bytes, sha256: file.sha256)
            }
        case .transcribeCpp:
            let entry = try GGUFModelCatalog.bundled.require(config.model)
            guard let file = LocalModels.ggufFile(for: entry.id), let url = entry.downloadURL else {
                throw DownloadError.unpinned(config.model)
            }
            return [.init(url: url, destination: file, size: entry.bytes, sha256: entry.sha256)]
        case .whisperKit: return try whisperFiles(config.whisperModel)
        case .qwen3: return try qwen3Files(config.qwen3Model)
        case .cohere: return try cohereFiles(config.cohereModel)
        case .orukeet, .haasJa, .fireRed, .senseVoice, .senseVoiceMultilingual, .parakeet:
            guard let model = sherpaModel(config.kind), case .files(let artifact) = model.source else { return [] }
            return try artifact.transferFiles(into: LocalModels.sherpaFolder(for: model))
        case .apple, .openAICompatible, .openAI, .openRouter, .groq, .elevenLabs, .deepgram, .soniox,
             .assemblyAI, .cartesia, .speechmatics, .xAI, .mistral, .gemini: return []
        }
    }

    static func archives(for config: ASRConfig) -> [SherpaTranscriber.Model.Archive] {
        guard let model = sherpaModel(config.kind) else { return [] }
        if case .archive(let archive) = model.source { return [archive] }
        return model.fallbackArchive.map { [$0] } ?? []
    }

    /// Size of the model's copy on a second source, or nil when it has only one.
    public static func backupBytes(for config: ASRConfig) -> Int64? { sherpaModel(config.kind)?.fallbackArchive?.bytes }

    static func sherpaModel(_ kind: ASRProviderKind) -> SherpaTranscriber.Model? {
        switch kind {
        case .orukeet: .orukeet
        case .haasJa: .haasJa
        case .fireRed: .fireRed
        case .senseVoice: .senseVoice
        case .senseVoiceMultilingual: .senseVoiceMultilingual
        case .parakeet: .parakeet
        default: nil
        }
    }

    /// Qwen3-ASR weights and tokenizer at a pinned revision, each file checked
    /// against its manifest size and SHA-256 before it enters the model folder.
    /// Files already present are kept when they match, so existing installs
    /// never download again.
    private static func qwen3Files(_ modelId: String) throws -> [ModelDownloadTransfer.File] {
        try PinnedHubModelCatalog.bundled.require("qwen3:\(modelId)", model: modelId)
            .transferFiles(into: LocalModels.qwen3Folder(for: modelId))
    }

    /// Cohere Transcribe weights at a pinned revision. Loading goes through
    /// speech-swift's offline path, never its downloader, which follows `main`.
    private static func cohereFiles(_ modelId: String) throws -> [ModelDownloadTransfer.File] {
        guard let artifact = PinnedHubArtifact.cohere(modelId) else { throw DownloadError.unpinned(modelId) }
        return try artifact.transferFiles(into: LocalModels.cohereFolder(for: modelId))
    }

    /// A WhisperKit variant plus the shared tokenizer files, each pinned to an
    /// immutable revision with its size and SHA-256.
    private static func whisperFiles(_ variant: String) throws -> [ModelDownloadTransfer.File] {
        guard let choice = WhisperModelVariant(rawValue: variant) else { throw DownloadError.unpinned(variant) }
        let files = try PinnedHubModelCatalog.bundled.require("whisper:\(choice.rawValue)", model: variant)
            .transferFiles(into: LocalModels.whisperFolder(for: variant))
        if LocalModels.hasWhisperTokenizer { return files }
        return try files + PinnedHubModelCatalog.bundled.require("whisper-tokenizer", model: "whisper-tokenizer")
            .transferFiles(into: LocalModels.whisperTokenizerFolder)
    }

    private func downloadFiles(_ config: ASRConfig, progress: @escaping ProgressHandler) async throws {
        switch config.kind {
        case .fluidAudio, .transcribeCpp:
            try await ModelDownloadTransfer.install(Self.files(for: config), context: context, progress: progress)
        case .orukeet: try await downloadSherpa(model: .orukeet, progress: progress)
        case .haasJa: try await downloadSherpa(model: .haasJa, progress: progress)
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

    public func downloadQwen3(modelId: String, progress: @escaping ProgressHandler) async throws {
        try await exclusive("qwen3:\(modelId)") {
            let files = try Self.qwen3Files(modelId)
            progress(.preparing)
            try await ModelDownloadTransfer.install(files, context: context, progress: progress)
        }
    }

    public func downloadCohere(modelId: String, progress: @escaping ProgressHandler) async throws {
        try await exclusive("cohere:\(modelId)") {
            let files = try Self.cohereFiles(modelId)
            progress(.preparing)
            try await ModelDownloadTransfer.install(files, context: context, progress: progress)
        }
    }

    public func downloadWhisper(variant: String, progress: @escaping ProgressHandler) async throws {
        try await exclusive("whisper:\(variant)") {
            let files = try Self.whisperFiles(variant)
            progress(.preparing)
            try await ModelDownloadTransfer.install(files, context: context, progress: progress)
        }
    }

    /// A sherpa-onnx model from its pinned revision: file by file, or as an archive
    /// (.tar.bz2) unpacked with /usr/bin/tar where the publisher offers nothing else.
    public func downloadSherpa(model: SherpaTranscriber.Model, progress: @escaping ProgressHandler) async throws {
        try await exclusive("sherpa:\(model.rawValue)") {
            switch model.source {
            case .files(let artifact):
                try await Self.installSherpaFiles(artifact.transferFiles(into: LocalModels.sherpaFolder(for: model)),
                                                  model: model, fallback: model.fallbackArchive,
                                                  root: LocalModels.sherpaRoot, context: context, progress: progress)
            case .archive(let archive):
                try await Self.downloadSherpaArchive(archive, model: model, root: LocalModels.sherpaRoot,
                                                     context: context, progress: progress)
            }
        }
    }

    /// The pinned files, or `fallback` when their host cannot be reached. A cancelled
    /// download, a full disk or a file that fails its check never switches source.
    static func installSherpaFiles(_ files: [ModelDownloadTransfer.File], model: SherpaTranscriber.Model,
                                   fallback: SherpaTranscriber.Model.Archive?, root: URL,
                                   context: ModelDownloadTransfer.Context, progress: @escaping ProgressHandler) async throws {
        let last = Mutex(Progress(fraction: nil, currentFile: ""))
        do {
            try await ModelDownloadTransfer.install(files, context: context, hasBackup: fallback != nil) { update in
                last.withLock { last in
                    last.fraction = update.fraction ?? last.fraction
                    last.receivedBytes = update.receivedBytes ?? last.receivedBytes
                }
                progress(update)
            }
        } catch {
            guard let fallback, isUnreachable(error) else { throw error }
            try Task.checkCancellation()
            // Bytes already received stay counted, so neither the bytes nor the percentage run
            // backwards and the total covers what this download really transfers.
            let before = last.withLock { $0 }
            try await installSherpaBackup(fallback, model: model, root: root, after: before, context: context, progress: progress)
        }
    }

    /// The archive on the second source. Its failures never blame the model: another attempt
    /// asks the first source again.
    static func installSherpaBackup(_ archive: SherpaTranscriber.Model.Archive, model: SherpaTranscriber.Model, root: URL,
                                    after before: Progress? = nil, context: ModelDownloadTransfer.Context,
                                    progress: @escaping ProgressHandler) async throws {
        do {
            try await downloadSherpaArchive(archive, model: model, root: root, after: before, context: context, progress: progress)
        } catch DownloadError.checksumMismatch, DownloadError.unexpectedContent {
            // The backup was replaced upstream or is blocked; the pinned files are still right once reachable.
            throw DownloadError.unreachable
        } catch where isUnreachable(error) {
            if case DownloadError.offline = explained(error) { throw DownloadError.offline }
            throw DownloadError.unreachable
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

    /// Verified before it touches the installation root, including an existing model. The archive
    /// stays among the partials, so an unpacking that fails needs no second download.
    static func downloadSherpaArchive(_ archive: SherpaTranscriber.Model.Archive, model: SherpaTranscriber.Model, root: URL,
                                              after before: Progress? = nil, context: ModelDownloadTransfer.Context,
                                              progress: @escaping ProgressHandler) async throws {
        let done = before?.receivedBytes ?? 0, floor = before?.fraction ?? 0
        let name = model.folderName + ".tar.bz2"
        let file = ModelDownloadTransfer.File(url: archive.url, destination: root.appendingPathComponent(name),
                                              size: archive.bytes, sha256: archive.sha256)
        let needed = { archive.bytes - PartialFile.savedBytes(of: archive.sha256, size: archive.bytes, in: context.partials) + archive.unpackedBytes }
        try await context.checkingSpace(for: needed) {
            var responded = false
            let partial = try await ModelDownloadTransfer.obtain(file, context: context, responded: &responded) { phase, bytes in
                var update = Progress(phase, received: done + bytes, total: done + archive.bytes, name: name)
                update.fraction = update.fraction.map { max(floor, $0) }
                progress(update)
            }
            do {
                try Task.checkCancellation()
                progress(Progress(.unpacking, received: done + archive.bytes, total: done + archive.bytes, name: name))
                try await unpackSherpaArchive(partial.url, model: model, root: root)
            } catch {
                partial.close(keeping: true)
                throw error
            }
            partial.close(keeping: false)
        }
    }

    private static func unpackSherpaArchive(_ archive: URL, model: SherpaTranscriber.Model, root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let status = try await unpack(archive, into: root)
        guard status == 0, LocalModels.hasSherpa(model, at: root.appendingPathComponent(model.folderName)) else {
            log.error("unpacking failed model=\(model.rawValue, privacy: .public) status=\(status)")
            throw DownloadError.incomplete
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
            try await ModelDownloadTransfer.install(PinnedHubArtifact.speakerKit.transferFiles(into: folder), context: context, progress: progress)
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: marker)
            guard LocalSpeakerDiarizer.isInstalled else { throw DownloadError.incomplete }
        }
    }
}
