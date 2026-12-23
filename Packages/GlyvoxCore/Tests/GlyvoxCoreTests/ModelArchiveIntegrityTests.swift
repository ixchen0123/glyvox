import CryptoKit
import Foundation
import XCTest
@testable import GlyvoxCore

final class ModelArchiveIntegrityTests: XCTestCase {
    /// Verification accepts exact bytes and rejects changes, and an invalid archive never
    /// reaches the installed model, whether its size or only its digest is wrong.
    func testVerificationAndInstallRejectChangedBytes() async throws {
        do {
            let root = TestScratch.directory.appendingPathComponent("glyvox-integrity-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let archive = root.appendingPathComponent("candidate")
            let bytes = Data("harmless model archive fixture".utf8)
            let expected = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            try bytes.write(to: archive)
            XCTAssertNoThrow(try ModelDownloader.verifySHA256(of: archive, expected: expected))
            try Data("changed model archive fixture".utf8).write(to: archive)
            XCTAssertThrowsError(try ModelDownloader.verifySHA256(of: archive, expected: expected)) { error in
                guard case ModelDownloader.DownloadError.checksumMismatch = error else {
                    return XCTFail("Expected integrity rejection, got \(error)")
                }
            }
        }

        let root = TestScratch.directory.appendingPathComponent("glyvox-install-integrity-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = root.appendingPathComponent("models")
        let model = SherpaTranscriber.Model.orukeet
        let folder = installation.appendingPathComponent(model.folderName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let previous = folder.appendingPathComponent("previous")
        try Data("previous valid model".utf8).write(to: previous)
        let bytes = Data("harmless corrupted archive".utf8)
        guard case .archive(let published) = model.source else { return XCTFail("Orukeet publishes only an archive") }
        let sameSize = SherpaTranscriber.Model.Archive(url: published.url, bytes: Int64(bytes.count), sha256: published.sha256)
        for pinned in [published, sameSize] {
            let partials = root.appendingPathComponent("partials")
            let source = FakeDownloadSource([.whole(bytes)])
            do {
                try await ModelDownloader.downloadSherpaArchive(pinned, model: model, root: installation,
                                                                context: source.context(in: partials)) { _ in }
                XCTFail("Changed model bytes must fail before unpacking")
            } catch {
                switch error {
                case ModelDownloader.DownloadError.unexpectedContent where pinned.bytes != Int64(bytes.count): break
                case ModelDownloader.DownloadError.checksumMismatch where pinned.bytes == Int64(bytes.count): break
                default: return XCTFail("Expected integrity rejection, got \(error)")
                }
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["previous"])
            XCTAssertEqual(try String(contentsOf: previous, encoding: .utf8), "previous valid model")
            XCTAssertEqual(source.requests.count, 1)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: partials.path), [], "Wrong bytes are not kept")
            XCTAssertFalse(FileManager.default.fileExists(atPath: installation.appendingPathComponent(model.folderName + ".tar.bz2").path))
        }
    }
}
