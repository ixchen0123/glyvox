import CryptoKit
import Foundation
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

    /// A file replaced upstream arrives whole with other bytes, often another size. Both are a
    /// changed file, not an interrupted one.
    @MainActor func testAReplacedFileIsNotInstalledAndDoesNotInviteRetries() async throws {
        let root = TestScratch.directory.appendingPathComponent("replaced-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("encoder.int8.onnx")
        let digest = SHA256.hash(data: Data("reviewed".utf8)).map { String(format: "%02x", $0) }.joined()
        func install(_ served: String, declared: Int? = nil) async -> ModelDownloader.DownloadError? {
            do {
                try await ModelDownloadTransfer.install([.init(url: URL(string: "https://example.invalid/model")!,
                                                               destination: destination, size: 8, sha256: digest)],
                                                        progress: { _ in }, fetch: { url, _ in
                    let temporary = root.appendingPathComponent(UUID().uuidString)
                    try Data(served.utf8).write(to: temporary)
                    return (temporary, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                       headerFields: ["Content-Length": String(declared ?? served.utf8.count)])!)
                })
                return nil
            } catch { return error as? ModelDownloader.DownloadError }
        }
        for served in ["replaced upstream", "replaced"] {
            let error = await install(served)
            guard case .checksumMismatch? = error else { return XCTFail("\(served): \(String(describing: error))") }
            XCTAssertEqual(error?.retryCanHelp, false)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
        let interrupted = await install("rev", declared: 8)
        guard case .incomplete? = interrupted else { return XCTFail("\(String(describing: interrupted))") }
        XCTAssertEqual(interrupted?.retryCanHelp, true)
        let reviewed = await install("reviewed")
        XCTAssertNil(reviewed)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "reviewed")

        let message = ModelDownloader.DownloadError.checksumMismatch.localizedDescription
        XCTAssertTrue(message.contains("choose another model"), message)
        XCTAssertFalse(message.contains("Download it again"), message)
        XCTAssertFalse(ModelDownloader.DownloadError.download(file: "encoder", status: 404).retryCanHelp)
        XCTAssertTrue(ModelDownloader.DownloadError.download(file: "encoder", status: 503).retryCanHelp)

        let config = ASRConfig(kind: .parakeet)
        for (failure, canRetry) in [(ModelDownloader.DownloadError.checksumMismatch as Error, false),
                                    (URLError(.networkConnectionLost), true)] {
            let store = ModelDownloadStore(download: { _, _ in throw failure }, installed: { _ in false })
            store.start(config)
            for _ in 0..<2_000 where store.isBusy { await Task.yield(); try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertEqual(store.jobs[config.engineID]?.error, failure.localizedDescription)
            XCTAssertEqual(store.jobs[config.engineID]?.canRetry, canRetry)
        }
    }
}
