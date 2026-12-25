import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-402: an installed model whose older files are known gets newer ones only when the person
/// asks, and the older ones stay whole and usable until every new file is there.
@MainActor
final class ModelFileUpdateTests: XCTestCase {
    private nonisolated static let config = ASRConfig(kind: .parakeet)
    private nonisolated static let model = SherpaTranscriber.Model.parakeet

    /// A models folder with tiny files in the place of the pinned ones.
    private final class Fixture {
        let root = TestScratch.directory.appendingPathComponent("newer-files-\(UUID())", isDirectory: true)
        private let restore: () -> Void
        var folder: URL { LocalModels.sherpaFolder(for: model) }
        var partials: URL { LocalModels.partialsFolder }

        init() throws {
            restore = TestScratch.useModels(in: root)
            PinnedHubArtifact.testFile.withLock {
                $0 = { file in
                    let data = Fixture.newBytes(of: file.name)
                    return .init(url: file.url, destination: file.destination, size: Int64(data.count), sha256: data.testDigest)
                }
            }
            try installOlder()
        }

        func remove() {
            for url in [folder.deletingLastPathComponent(), partials] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
            PinnedHubArtifact.testFile.withLock { $0 = nil }
            restore()
            try? FileManager.default.removeItem(at: root)
        }

        static func newBytes(of name: String) -> Data { Data(String(repeating: "new " + name, count: 20).utf8) }

        func installOlder(encoderBytes: UInt64 = 652_184_281) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"] {
                try Data(("older " + name).utf8).write(to: folder.appendingPathComponent(name))
            }
            try setSize(encoderBytes)
        }

        /// Takes no space: nothing is written.
        func setSize(_ bytes: UInt64) throws {
            let encoder = folder.appendingPathComponent("encoder.int8.onnx")
            try Data().write(to: encoder)
            let handle = try FileHandle(forWritingTo: encoder)
            try handle.truncate(atOffset: bytes)
            try handle.close()
        }

        func source(limit: Int = .max) -> FakeDownloadSource {
            FakeDownloadSource { request, _ in .part(of: Fixture.newBytes(of: request.url!.lastPathComponent), for: request, limit: limit) }
        }

        func assertOlderFilesAreWhole(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(LocalModels.isInstalled(config), "Still usable", file: file, line: line)
            XCTAssertNotNil(ModelFileUpdate(of: config), "Still offered", file: file, line: line)
            for name in ["decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"] {
                XCTAssertEqual(try? Data(contentsOf: folder.appendingPathComponent(name)), Data(("older " + name).utf8), name, file: file, line: line)
            }
            XCTAssertFalse(leftovers.contains { $0.hasSuffix(".exchange") }, file: file, line: line)
        }

        func assertNewFilesAreInPlace(file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertTrue(LocalModels.isInstalled(config), file: file, line: line)
            XCTAssertNil(ModelFileUpdate(of: config), file: file, line: line)
            for item in try ModelDownloader.files(for: config) {
                XCTAssertEqual(try? Data(contentsOf: item.destination), Fixture.newBytes(of: item.name), item.name, file: file, line: line)
            }
            XCTAssertEqual(leftovers, [], file: file, line: line)
        }

        var leftovers: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: partials.path)) ?? []).sorted() }
    }

    /// Runs one download of newer files. The model counts as idle unless `exchange` says otherwise.
    private func update(from source: FakeDownloadSource, free: Int64? = nil,
                        exchange: @escaping ModelDownloader.Exchange = { try $0() }) async -> (error: (any Error)?, phases: [ModelDownloader.Progress.Phase]) {
        let phases = Locked<[ModelDownloader.Progress.Phase]>([])
        let downloader = ModelDownloader { source.context(in: $0, free: free) }
        do {
            try await downloader.downloadNewerFiles(Self.config, exchange: exchange) { update in phases.withLock { $0.append(update.phase) } }
            return (nil, phases.value)
        } catch { return (error, phases.value) }
    }

    func testOnlyTheKnownOlderFilesAreRecognized() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        XCTAssertEqual(ModelFileUpdate(of: Self.config)?.bytes, 671_607_391)

        for size in [653_312_901, 652_282_294, 652_184_280, 1] as [UInt64] {
            try fixture.setSize(size)
            XCTAssertNil(ModelFileUpdate(of: Self.config), "\(size) bytes say nothing about being older")
        }
        try fixture.setSize(652_184_281)
        for kind in [ASRProviderKind.senseVoice, .orukeet, .apple, .deepgram] { XCTAssertNil(ModelFileUpdate(of: ASRConfig(kind: kind)), kind.rawValue) }

        // An unfinished download is no installed model.
        let marker = fixture.folder.appendingPathComponent(LocalModels.incompleteMarker)
        try Data().write(to: marker)
        XCTAssertNil(ModelFileUpdate(of: Self.config))
        try FileManager.default.removeItem(at: marker)
        XCTAssertNotNil(ModelFileUpdate(of: Self.config))

        // What cannot be read says nothing.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fixture.folder.path)
        XCTAssertNil(ModelFileUpdate(of: Self.config))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.folder.path)
        let encoder = fixture.folder.appendingPathComponent("encoder.int8.onnx")
        try FileManager.default.removeItem(at: encoder)
        XCTAssertNil(ModelFileUpdate(of: Self.config))
        try FileManager.default.createDirectory(at: encoder, withIntermediateDirectories: true)
        XCTAssertFalse(ModelFileUpdate.isOlder(Self.model, at: fixture.folder))
    }

    /// A pin that moves without its older size here would offer the same files again and again.
    func testTheOlderFileIsNeverTheOneDownloadedNow() throws {
        for model in SherpaTranscriber.Model.allCases {
            guard let older = model.olderFile else { continue }
            guard case .files(let artifact) = model.source else { XCTFail("\(model) is not downloaded file by file"); continue }
            let file = try XCTUnwrap(artifact.transferFiles(into: TestScratch.directory).first { $0.name == older.name }, "\(model)")
            XCTAssertNotEqual(file.size, older.bytes, "\(model)")
        }
    }

    func testEveryNewFileArrivesBeforeTheOlderOnesGo() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // An app that ended during an earlier exchange left this.
        let left = fixture.partials.appendingPathComponent(Self.model.folderName + ".exchange", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: left.appendingPathComponent("tokens.txt"))

        let source = fixture.source(), asked = Locked(0)
        let result = await update(from: source) { replace in
            asked.withLock { $0 += 1 }
            XCTAssertNotNil(ModelFileUpdate(of: Self.config), "Nothing changes before the model is idle")
            try replace()
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(asked.value, 1)
        XCTAssertEqual(source.requests.count, 4)
        XCTAssertEqual(result.phases.last, .waiting)
        try fixture.assertNewFilesAreInPlace()

        // Nothing newer: nothing is asked for.
        let again = await update(from: source) { _ in XCTFail("Nothing to replace") }
        XCTAssertNil(again.error)
        XCTAssertEqual(source.requests.count, 4)
    }

    func testWhateverStopsItTheOlderFilesStayAndTheNextAttemptContinues() async throws {
        do { // The connection ends for good inside the first file
            let fixture = try Fixture()
            defer { fixture.remove() }
            let broken = FakeDownloadSource { request, index in
                index == 0 ? .part(of: Fixture.newBytes(of: request.url!.lastPathComponent), for: request, limit: 100) : .failure(URLError(.notConnectedToInternet))
            }
            let stopped = await update(from: broken) { _ in XCTFail("Not complete") }
            guard case ModelDownloader.DownloadError.offline? = stopped.error else { return XCTFail("\(String(describing: stopped.error))") }
            fixture.assertOlderFilesAreWhole()
            let source = fixture.source()
            let resumed = await update(from: source)
            XCTAssertNil(resumed.error)
            XCTAssertEqual(source.ranges.first, "bytes=100-")
            try fixture.assertNewFilesAreInPlace()
        }
        do { // The disk has no room for a second copy
            let fixture = try Fixture()
            defer { fixture.remove() }
            let source = fixture.source()
            let refused = await update(from: source, free: 500_000_000) { _ in XCTFail("Not complete") }
            guard case ModelDownloader.DownloadError.insufficientSpace? = refused.error else { return XCTFail("\(String(describing: refused.error))") }
            XCTAssertEqual(source.requests.count, 0)
            fixture.assertOlderFilesAreWhole()
        }
        do { // The source sends something else
            let fixture = try Fixture()
            defer { fixture.remove() }
            let source = FakeDownloadSource { request, _ in
                .whole(Data(Fixture.newBytes(of: request.url!.lastPathComponent).reversed()))
            }
            let refused = await update(from: source) { _ in XCTFail("Not verified") }
            guard case ModelDownloader.DownloadError.checksumMismatch? = refused.error else { return XCTFail("\(String(describing: refused.error))") }
            fixture.assertOlderFilesAreWhole()
            XCTAssertEqual(fixture.leftovers, [])
        }
        do { // Cancelled while the model is in use
            let fixture = try Fixture()
            defer { fixture.remove() }
            let waiting = expectation(description: "Complete and waiting")
            let first = fixture.source()
            let running = Task {
                await update(from: first) { _ in
                    waiting.fulfill()
                    try await Task.sleep(for: .seconds(600))
                }
            }
            await fulfillment(of: [waiting], timeout: 20)
            fixture.assertOlderFilesAreWhole()
            running.cancel()
            let cancelled = await running.value
            XCTAssertTrue(cancelled.error is CancellationError)
            fixture.assertOlderFilesAreWhole()
            XCTAssertEqual(fixture.leftovers.count, 4, "The verified files wait for the next attempt")
            let source = fixture.source()
            let resumed = await update(from: source)
            XCTAssertNil(resumed.error)
            XCTAssertEqual(source.requests.count, 0)
            try fixture.assertNewFilesAreInPlace()
        }
    }

    /// The last step can fail too: the folder of the unfinished files or the one of the models
    /// refuses a change.
    func testAFailedExchangeKeepsBothVersions() async throws {
        for refusesModels in [false, true] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let locked = refusesModels ? fixture.folder.deletingLastPathComponent() : fixture.partials
            let failed = await update(from: fixture.source()) { replace in
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
                try replace()
            }
            XCTAssertNotNil(failed.error, "\(refusesModels)")
            fixture.assertOlderFilesAreWhole()
            XCTAssertEqual(fixture.leftovers.count, 4, "\(refusesModels)")
            let source = fixture.source()
            let again = await update(from: source)
            XCTAssertNil(again.error)
            XCTAssertEqual(source.requests.count, 0)
            try fixture.assertNewFilesAreInPlace()
        }
    }

    func testAnInterruptedExchangeIsRemovedAtALaterLaunch() throws {
        let folder = TestScratch.directory.appendingPathComponent("exchange-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = folder.appendingPathComponent("model.exchange", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: left.appendingPathComponent("tokens.txt"))
        PartialFile.removeStale(in: folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: left.path))
        PartialFile.removeStale(in: folder, now: Date().addingTimeInterval(8 * 86_400))
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
    }

    func testTheModelLeavesMemoryFirstAndADictationKeepsIt() async throws {
        struct Refused: Error {}
        let id = Self.config.engineID, status = EngineStatus(), speech = Speech(id: id)
        let factory = EngineFactory(status: status, credentialReader: { _ in nil }, transcriberBuilder: { _ in speech })
        try await factory.prepare(Self.config)
        XCTAssertEqual(status.state(for: id), .ready)

        let pin = await factory.pinForSession(id, recordingSeconds: 60)
        let whileDictating = try await factory.exchangeFiles(of: id) { XCTFail("A dictation needs these files") }
        XCTAssertFalse(whileDictating)
        XCTAssertEqual(status.state(for: id), .ready)

        await factory.releaseSessionPin(pin)
        let whenIdle = try await factory.exchangeFiles(of: id) { XCTAssertFalse(speech.isLoaded.value, "No engine has the files open") }
        XCTAssertTrue(whenIdle)
        XCTAssertEqual(status.state(for: id), .notLoaded)

        // A failed exchange leaves a model that loads again.
        try await factory.prepare(Self.config)
        do {
            _ = try await factory.exchangeFiles(of: id) { throw Refused() }
            XCTFail("The failure must be told")
        } catch is Refused {}
        try await factory.prepare(Self.config)
        XCTAssertEqual(status.state(for: id), .ready)
        await factory.unloadAll()
    }

    private final class Speech: Transcriber {
        let id: String
        let isLoaded = Locked(false)
        init(id: String) { self.id = id }
        func isReady() async -> Bool { isLoaded.value }
        func prepare() async throws { isLoaded.withLock { $0 = true } }
        func unload() async { isLoaded.withLock { $0 = false } }
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { Transcript(text: "", engine: id, latencyMs: 0) }
    }
}
