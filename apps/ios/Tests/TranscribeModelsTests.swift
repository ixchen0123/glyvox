import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// Transcribe's model menu and the speaker model's download (AD-352).
@MainActor
final class TranscribeModelsTests: XCTestCase {
    private func ids(_ models: TranscribeModels, _ configuration: MediaConfiguration) -> [String] {
        models.choices(for: configuration).map(\.id)
    }

    func testTheMenuListsWhatCanStartAndWhatIsChosen() throws {
        let start = TranscribeModels.choosing("gguf:whisper-base", in: MediaConfiguration())
        XCTAssertEqual(ids(TranscribeModels(), start), ["gguf:whisper-base"], "Nothing else before it is measured")
        XCTAssertNil(TranscribeModels().missing(for: start), "Nothing is missing before it is measured")

        let small = TranscribeModels.choosing("gguf:whisper-small", in: start).asr.engineID
        let noKey = TranscribeModels(measuring: start, isInstalled: { $0.kind == .apple || $0.engineID == small }, hasKey: { _ in false })
        XCTAssertEqual(ids(noKey, start), ["apple", "gguf:whisper-small", "gguf:whisper-base"])
        XCTAssertEqual(noKey.missing(for: start), .download)
        XCTAssertNil(noKey.missing(for: TranscribeModels.choosing("gguf:whisper-small", in: start)))

        let soniox = try XCTUnwrap(start.sonioxChoices.first).id
        let online = TranscribeModels.choosing(soniox, in: start)
        XCTAssertEqual(online.engine, .soniox)
        XCTAssertEqual(noKey.missing(for: online), .key)
        XCTAssertTrue(ids(noKey, online).contains(soniox))
        let withKey = TranscribeModels(measuring: start, isInstalled: { _ in false }, hasKey: { $0 == online.asr.keyRef })
        XCTAssertNil(withKey.missing(for: online))
        XCTAssertTrue(ids(withKey, start).contains(soniox))
    }

    /// The speaker model, downloaded when the test says so.
    @MainActor
    private final class Download {
        var isInstalled = false
        var starts = 0
        var report: ModelDownloader.ProgressHandler?
        private var waiting: CheckedContinuation<Void, any Error>?
        func run(_ progress: @escaping ModelDownloader.ProgressHandler) async throws {
            starts += 1
            report = progress
            try await withCheckedThrowingContinuation { waiting = $0 }
        }
        func started(_ count: Int) async throws {
            for _ in 0..<500 where starts < count || waiting == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(starts, count)
        }
        func end(_ result: Result<Void, any Error>) { waiting?.resume(with: result); waiting = nil }
    }

    func testTheSpeakerDownloadCanBeCancelledAndTriedAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Speakers-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Without a History, Transcribe says so and `issue` is never nil.
        let history = try HistoryStore(directory: folder)
        addTeardownBlock { try? history.close(); try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        let download = Download()
        let controller = TranscribeController(
            history: history, factory: EngineFactory(status: EngineStatus()), directory: folder, speech: ASRConfig(), defaults: defaults,
            requestMicrophone: { false }, activity: LiveActivityController(system: FixtureActivities()),
            speakerModel: .init(isInstalled: { download.isInstalled }, download: { try await download.run($0) }))
        XCTAssertFalse(controller.speakerModelInstalled)

        controller.downloadSpeakerModel()
        controller.downloadSpeakerModel()
        try await download.started(1)
        XCTAssertNotNil(controller.speakerDownload)
        let first = controller.speakerDownloadTask
        controller.cancelSpeakerDownload()
        download.end(.failure(CancellationError()))
        await first?.value
        XCTAssertNil(controller.speakerDownload)
        XCTAssertNil(controller.speakerIssue, "Cancel is no failure")

        // Progress that arrives after the end shows no download again.
        download.report?(ModelDownloader.Progress(fraction: 0.5, currentFile: "late"))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(controller.speakerDownload)

        controller.downloadSpeakerModel()
        try await download.started(2)
        let second = controller.speakerDownloadTask
        download.end(.failure(ModelDownloader.DownloadError.offline))
        await second?.value
        XCTAssertNotNil(controller.speakerIssue)
        XCTAssertNil(controller.issue, "It has nothing to do with a recording")

        controller.downloadSpeakerModel()
        XCTAssertNil(controller.speakerIssue, "A new attempt starts without the old reason")
        try await download.started(3)
        download.isInstalled = true
        let third = controller.speakerDownloadTask
        download.end(.success(()))
        await third?.value
        XCTAssertTrue(controller.speakerModelInstalled)
        XCTAssertNil(controller.speakerDownload)
    }
}
