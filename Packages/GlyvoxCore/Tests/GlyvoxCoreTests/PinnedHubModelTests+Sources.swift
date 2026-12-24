import CryptoKit
import Foundation
import Synchronization
import XCTest
@testable import GlyvoxCore

/// AD-234: upstream replaced a release archive in place, so every new Parakeet download
/// failed its check. No model may come from an address whose contents can change, and a
/// file that does not match must not send people into retries.
extension PinnedHubModelTests {
    private func isHex(_ value: some StringProtocol, _ count: Int) -> Bool {
        value.count == count && value.allSatisfy { "0123456789abcdef".contains($0) }
    }

    func testEveryModelDownloadUsesAnImmutableRevisionWithSizesAndDigests() throws {
        var files: [(name: String, url: URL, bytes: Int64, sha256: String)] = []
        func add(_ artifact: PinnedHubArtifact) {
            XCTAssertFalse(artifact.files.isEmpty, artifact.id)
            XCTAssertEqual(Set(artifact.files.map(\.path)).count, artifact.files.count, artifact.id)
            files += artifact.files.map { ("\(artifact.id)/\($0.path)", artifact.url(for: $0), $0.bytes, $0.sha256) }
        }
        PinnedHubModelCatalog.artifacts.forEach(add)
        add(.speakerKit)
        add(try XCTUnwrap(PinnedHubArtifact.cohere(ASRConfig().cohereModel)))
        for model in SherpaTranscriber.Model.allCases {
            switch model.source {
            case .files(let artifact): add(artifact)
            case .archive(let archive): files.append((model.rawValue, archive.url, archive.bytes, archive.sha256))
            }
        }
        for model in GGUFModelCatalog.models {
            files.append((model.id, try XCTUnwrap(model.downloadURL), model.bytes, model.sha256))
        }
        for model in CoreMLSpeechModelCatalog.models {
            files += try model.files.map { ("\(model.id)/\($0.path)", try XCTUnwrap(model.downloadURL(for: $0)), $0.bytes, $0.sha256) }
        }
        XCTAssertGreaterThan(files.count, 200)
        // Backups are the same models' release archives, never a mirror, and only where one still matches.
        let backups = SherpaTranscriber.Model.allCases.filter { $0.fallbackArchive != nil }
        XCTAssertEqual(Set(backups), [.senseVoice, .senseVoiceMultilingual, .fireRed, .haasJa])
        for model in backups {
            let archive = try XCTUnwrap(model.fallbackArchive)
            XCTAssertEqual(archive.url.absoluteString,
                           "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/\(model.folderName).tar.bz2")
            XCTAssertGreaterThan(archive.bytes, 100_000_000)
            XCTAssertTrue(isHex(archive.sha256, 64), model.rawValue)
        }
        for file in files {
            XCTAssertEqual(file.url.host, "huggingface.co", file.name)
            let parts = file.url.path.split(separator: "/")
            let revision = parts.firstIndex(of: "resolve").map { parts[$0 + 1] } ?? ""
            XCTAssertTrue(isHex(revision, 40), "\(file.name) must name a commit, not \(revision)")
            XCTAssertGreaterThan(file.bytes, 0, file.name)
            XCTAssertTrue(isHex(file.sha256, 64), file.name)
        }
    }

    /// The pinned names are the ones the loaders look for, so a verified download is an installed model.
    func testPinnedFilesSatisfyEachLoader() async throws {
        let root = TestScratch.directory.appendingPathComponent("pinned-sources-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        func place(_ artifact: PinnedHubArtifact, in folder: URL) throws {
            for file in try artifact.transferFiles(into: folder) {
                try FileManager.default.createDirectory(at: file.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([1]).write(to: file.destination)
            }
        }
        for model in SherpaTranscriber.Model.allCases {
            guard case .files(let artifact) = model.source else { continue }
            let folder = root.appendingPathComponent(model.folderName)
            try place(artifact, in: folder)
            XCTAssertTrue(LocalModels.hasSherpa(model, at: folder), model.rawValue)
        }
        let cohere = root.appendingPathComponent("cohere")
        try place(try XCTUnwrap(PinnedHubArtifact.cohere(ASRConfig().cohereModel)), in: cohere)
        XCTAssertTrue(LocalModels.hasCohere(at: cohere))
        for bundle in LocalSpeakerDiarizer.modelPaths {
            XCTAssertTrue(PinnedHubArtifact.speakerKit.files.contains { $0.path == bundle + "/weights/weight.bin" }, bundle)
        }
        XCTAssertTrue(PinnedHubArtifact.speakerKit.files.allSatisfy { file in
            LocalSpeakerDiarizer.modelPaths.contains { file.path.hasPrefix($0 + "/") }
        })
        do {
            try await ModelDownloader.shared.downloadCohere(modelId: "someone/unreviewed-model") { _ in }
            XCTFail("An unpinned model must not download")
        } catch ModelDownloader.DownloadError.unpinned {}
    }

    /// A file replaced upstream arrives whole with other bytes. With another size it is refused
    /// unread, and could as well be the page of a network that blocks the source.
    @MainActor func testAReplacedFileIsNotInstalledAndDoesNotInviteRetries() async throws {
        let root = TestScratch.directory.appendingPathComponent("replaced-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("encoder.int8.onnx")
        let digest = SHA256.hash(data: Data("reviewed".utf8)).map { String(format: "%02x", $0) }.joined()
        func install(_ served: String, declared: Int? = nil) async -> ModelDownloader.DownloadError? {
            do {
                var reply = FakeDownloadSource.Reply.whole(Data(served.utf8))
                if let declared { reply.headers["Content-Length"] = String(declared) }
                try await ModelDownloadTransfer.install([.init(url: URL(string: "https://example.invalid/model")!,
                                                               destination: destination, size: 8, sha256: digest)],
                                                        context: FakeDownloadSource([reply]).context(in: root.appendingPathComponent("partials"))) { _ in }
                return nil
            } catch { return error as? ModelDownloader.DownloadError }
        }
        let otherSize = await install("replaced upstream")
        guard case .unexpectedContent? = otherSize else { return XCTFail("\(String(describing: otherSize))") }
        XCTAssertEqual(otherSize?.localizedDescription, "Received a different file. Try another network or model.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let replaced = await install("replaced")
        guard case .checksumMismatch? = replaced else { return XCTFail("\(String(describing: replaced))") }
        XCTAssertEqual(replaced?.retryCanHelp, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let interrupted = await install("rev", declared: 8)
        guard case .incomplete? = interrupted else { return XCTFail("\(String(describing: interrupted))") }
        XCTAssertEqual(interrupted?.retryCanHelp, true)
        let reviewed = await install("reviewed")
        XCTAssertNil(reviewed)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "reviewed")

        let message = ModelDownloader.DownloadError.checksumMismatch.localizedDescription
        XCTAssertTrue(message.contains("Choose another one"), message)
        XCTAssertFalse(message.contains("Download it again"), message)
        XCTAssertFalse(ModelDownloader.DownloadError.download(file: "encoder", status: 404).retryCanHelp)
        XCTAssertTrue(ModelDownloader.DownloadError.download(file: "encoder", status: 503).retryCanHelp)

        let config = ASRConfig(kind: .parakeet)
        let incomplete = ModelDownloader.DownloadError.incomplete.localizedDescription
        for (failure, canRetry, text) in [(ModelDownloader.DownloadError.checksumMismatch as Error, false, message),
                                          (URLError(.networkConnectionLost), true, incomplete)] {
            let store = ModelDownloadStore(download: { _, _ in throw failure }, installed: { _ in false })
            store.start(config)
            for _ in 0..<2_000 where store.isBusy { await Task.yield(); try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertEqual(store.jobs[config.engineID]?.error, text)
            XCTAssertEqual(store.jobs[config.engineID]?.canRetry, canRetry)
        }
    }

    #if os(macOS)
    /// Networks that block Hugging Face still get the model from the release archive, with
    /// progress that never runs backwards. Nothing else switches source, and two failed
    /// sources read as a connection problem worth retrying.
    func testAnUnreachableSourceFallsBackToTheReleaseArchive() async throws {
        let base = TestScratch.directory.appendingPathComponent("fallback-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let model = SherpaTranscriber.Model.senseVoiceMultilingual
        let packed = base.appendingPathComponent("packed/" + model.folderName)
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: true)
        let weights = Data("weights!".utf8), tokens = Data("tokens".utf8)
        try weights.write(to: packed.appendingPathComponent("model.int8.onnx"))
        try tokens.write(to: packed.appendingPathComponent("tokens.txt"))
        let packedArchive = base.appendingPathComponent("model.tar.bz2")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cjf", packedArchive.path, "-C", base.appendingPathComponent("packed").path, model.folderName]
        let packing = try await CLIProcess.run(tar, input: "", timeout: 30)
        XCTAssertEqual(packing.status, 0)
        let archiveData = try Data(contentsOf: packedArchive)
        func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let backup = SherpaTranscriber.Model.Archive(url: URL(string: "https://backup.invalid/model.tar.bz2")!,
                                                     bytes: Int64(archiveData.count), sha256: digest(archiveData))

        typealias Reply = FakeDownloadSource.Reply
        struct Outcome { let error: (any Error)?; let hosts: [String]; let waits: [Double]; let progress: [ModelDownloader.Progress]; let installed: Bool }
        func run(weights first: Reply, tokens second: Reply = .whole(Data("tokens".utf8)), backup reply: Reply) async throws -> Outcome {
            let root = base.appendingPathComponent(UUID().uuidString), folder = root.appendingPathComponent(model.folderName)
            let updates = Mutex<[ModelDownloader.Progress]>([])
            let source = FakeDownloadSource { request, _ in
                if request.url?.host() == "backup.invalid" { return reply }
                return request.url?.lastPathComponent == "tokens.txt" ? second : first
            }
            let files: [ModelDownloadTransfer.File] = [
                .init(url: URL(string: "https://main.invalid/model.int8.onnx")!, destination: folder.appendingPathComponent("model.int8.onnx"),
                      size: Int64(weights.count), sha256: digest(weights)),
                .init(url: URL(string: "https://main.invalid/tokens.txt")!, destination: folder.appendingPathComponent("tokens.txt"),
                      size: Int64(tokens.count), sha256: digest(tokens))
            ]
            var failure: (any Error)?
            do {
                try await ModelDownloader.installSherpaFiles(files, model: model, fallback: backup, root: root,
                                                             context: source.context(in: root.appendingPathComponent("partials"))) { update in
                    updates.withLock { $0.append(update) }
                }
            } catch { failure = error }
            let hosts = source.requests.compactMap { $0.url?.host() }.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
            return Outcome(error: failure, hosts: hosts, waits: source.waits.value, progress: updates.withLock { $0 },
                           installed: LocalModels.hasSherpa(model, at: folder))
        }

        // A source that never answers is left at once. One that answered gets its retries first.
        let archiveReply = Reply.whole(archiveData), retries = [2.0, 5, 15, 30]
        for (first, second, waits) in [(Reply.failure(URLError(.cannotConnectToHost)), Reply.whole(tokens), [Double]()),
                                       (.failure(URLError(.secureConnectionFailed)), .whole(tokens), []),
                                       (.silence, .whole(tokens), []),
                                       (.refusal(503), .whole(tokens), retries),
                                       (.whole(weights), .failure(URLError(.networkConnectionLost)), retries)] {
            let outcome = try await run(weights: first, tokens: second, backup: archiveReply)
            XCTAssertNil(outcome.error)
            XCTAssertEqual(outcome.hosts, ["main.invalid", "backup.invalid"])
            XCTAssertEqual(outcome.waits, waits)
            XCTAssertTrue(outcome.installed)
            let fractions = outcome.progress.compactMap(\.fraction), bytes = outcome.progress.compactMap(\.receivedBytes)
            XCTAssertEqual(fractions, fractions.sorted())
            XCTAssertEqual(bytes, bytes.sorted())
            XCTAssertEqual(fractions.last, 1)
            XCTAssertTrue(outcome.progress.allSatisfy { ($0.receivedBytes ?? 0) <= ($0.totalBytes ?? .max) })
            XCTAssertEqual(outcome.progress.last { $0.totalBytes != nil }?.totalBytes,
                           Int64(archiveData.count) + (outcome.progress.contains { $0.currentFile == "model.int8.onnx" && $0.fraction != nil } ? Int64(weights.count) : 0))
        }

        // Bytes from the main source are never joined to the archive.
        let mixed = FakeDownloadSource { request, _ in
            guard request.url?.host() == "main.invalid" else { return .part(of: archiveData, for: request) }
            return .part(of: weights, for: request, limit: 0)
        }
        let mixedRoot = base.appendingPathComponent("mixed"), partials = mixedRoot.appendingPathComponent("partials")
        let weightsFile = ModelDownloadTransfer.File(url: URL(string: "https://main.invalid/model.int8.onnx")!,
                                                     destination: mixedRoot.appendingPathComponent("unused"), size: Int64(weights.count), sha256: digest(weights))
        try FileManager.default.createDirectory(at: partials, withIntermediateDirectories: true)
        try weights.prefix(3).write(to: PartialFile.location(of: weightsFile.sha256, in: partials))
        try archiveData.prefix(5).write(to: PartialFile.location(of: backup.sha256, in: partials))
        try await ModelDownloader.installSherpaFiles([weightsFile], model: model, fallback: backup, root: mixedRoot,
                                                     context: mixed.context(in: partials)) { _ in }
        XCTAssertEqual(Set(mixed.requests.map { "\($0.url?.host() ?? "") \($0.value(forHTTPHeaderField: "Range") ?? "")" }),
                       ["main.invalid bytes=3-", "backup.invalid bytes=5-"])
        XCTAssertTrue(LocalModels.hasSherpa(model, at: mixedRoot.appendingPathComponent(model.folderName)))

        // AD-252: once the user knows the main source is out of reach, only the archive is asked for,
        // its size is the whole total, and its failures read as a connection problem.
        func direct(_ reply: Reply) async -> (error: (any Error)?, hosts: Set<String?>, totals: Set<Int64?>, installed: Bool) {
            let root = base.appendingPathComponent(UUID().uuidString), totals = Mutex<Set<Int64?>>([])
            let source = FakeDownloadSource { _, _ in reply }
            var failure: (any Error)?
            do {
                try await ModelDownloader.installSherpaBackup(backup, model: model, root: root,
                                                              context: source.context(in: root.appendingPathComponent("partials"))) { update in
                    totals.withLock { _ = $0.insert(update.totalBytes) }
                }
            } catch { failure = error }
            return (failure, Set(source.requests.map { $0.url?.host() }), totals.withLock { $0 },
                    LocalModels.hasSherpa(model, at: root.appendingPathComponent(model.folderName)))
        }
        let straight = await direct(archiveReply)
        XCTAssertNil(straight.error)
        XCTAssertEqual(straight.hosts, ["backup.invalid"])
        XCTAssertEqual(straight.totals, [backup.bytes])
        XCTAssertTrue(straight.installed)
        for reply in [Reply.failure(URLError(.timedOut)), .refusal(500), .whole(Data("replaced archive".utf8))] {
            let outcome = await direct(reply)
            guard case ModelDownloader.DownloadError.unreachable? = outcome.error else {
                return XCTFail("\(String(describing: outcome.error))")
            }
            XCTAssertFalse(outcome.installed)
        }

        // A changed file, a cancellation, a full disk and a missing file keep the main source's error.
        for reply in [Reply.whole(Data("replaced".utf8)), .failure(CancellationError()), .failure(URLError(.cancelled)),
                      .failure(URLError(.cannotWriteToFile)), .failure(CocoaError(.fileWriteOutOfSpace)), .refusal(404)] {
            let outcome = try await run(weights: reply, backup: archiveReply)
            XCTAssertNotNil(outcome.error)
            XCTAssertEqual(outcome.hosts, ["main.invalid"])
            XCTAssertFalse(outcome.installed)
        }

        // Both sources out, or a backup that upstream replaced.
        for reply in [Reply.failure(URLError(.timedOut)), .refusal(500), .whole(Data("replaced archive".utf8))] {
            let outcome = try await run(weights: .failure(URLError(.cannotFindHost)), backup: reply)
            guard case ModelDownloader.DownloadError.unreachable? = outcome.error else {
                return XCTFail("\(String(describing: outcome.error))")
            }
            XCTAssertEqual((outcome.error as? ModelDownloader.DownloadError)?.retryCanHelp, true)
            XCTAssertTrue(outcome.error?.localizedDescription.contains("another network") == true)
            XCTAssertFalse(outcome.installed)
        }
        // Cancelling or filling the disk during the backup is not a connection problem.
        let cancelled = try await run(weights: .failure(URLError(.timedOut)), backup: .failure(CancellationError()))
        XCTAssertTrue(cancelled.error is CancellationError)
        let full = try await run(weights: .failure(URLError(.timedOut)), backup: .failure(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertTrue(full.error is CocoaError)
        // Without any connection the message says so.
        let offline = try await run(weights: .failure(URLError(.notConnectedToInternet)), backup: .failure(URLError(.notConnectedToInternet)))
        guard case ModelDownloader.DownloadError.offline? = offline.error else { return XCTFail("\(String(describing: offline.error))") }
    }
    #endif
}
