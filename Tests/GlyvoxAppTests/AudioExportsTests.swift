import Foundation
@testable import GlyvoxCore
import Synchronization
import XCTest

/// Holds a copy before its first piece until the test lets it go on, as a slow disk would.
final class CopyGate: Sendable {
    private let begun = Mutex(false)
    private let held = DispatchSemaphore(value: 0)
    private let failure: (any Error)?

    init(failure: (any Error)? = nil) { self.failure = failure }

    var hasBegun: Bool { begun.withLock { $0 } }
    func release() { held.signal() }

    var open: @Sendable (HistoryStore, String, URL, Bool) throws -> RecordingExport {
        { history, id, destination, replacing in
            try history.openForExport(id: id, to: destination, replacing: replacing, hooks: .init(sharesBlocks: false, beforePiece: { _ in
                self.begun.withLock { $0 = true }
                // The limit only ends a test that would otherwise hang.
                _ = self.held.wait(timeout: .now() + 60)
                self.held.signal()
                if let failure = self.failure { throw failure }
            }))
        }
    }
}

/// Saving audio to a file goes on when its page is gone, and quitting and cleanup know about it (AD-406).
@MainActor
final class AudioExportsTests: XCTestCase {
    private struct Speech: Transcriber {
        let id: String
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { throw CancellationError() }
    }

    private var fixture: IsolatedContainer!
    private var app: AppContainer { fixture.container }
    private var exports: AudioExports { app.audioExports }
    private var history: HistoryStore { get throws { try XCTUnwrap(app.history) } }
    private var folder: URL { fixture.root.appendingPathComponent("saved", isDirectory: true) }
    private var target: URL { folder.appendingPathComponent("Interview.wav") }

    override func setUp() async throws {
        // A finished cleanup loads the speech model as at launch.
        fixture = IsolatedContainer(transcriber: { Speech(id: $0.engineID) })
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        fixture.tearDown()
        fixture = nil
    }

    private func recording() throws -> (id: String, bytes: Data) {
        let asset = try history.saveRecording(samples: (0..<16_000).map { sinf(Float($0) * 0.09) * 0.3 })
        return (asset.id, try Data(contentsOf: XCTUnwrap(history.audioURL(for: asset))))
    }

    /// Starts a copy that waits at `gate`.
    private func begin(_ id: String, _ gate: CopyGate) async throws -> Task<Void, Never> {
        exports.open = gate.open
        let task = exports.start(id, to: target, from: try history)
        try await waitUntil { gate.hasBegun }
        return task
    }

    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path) }

    private func review() -> QuitReview {
        QuitReview(work: QuitReview.pending(in: app), wait: .initial, files: exports.unfinished(in: app.history))
    }

    func testQuittingNamesTheFileStopsTheCopyAndKeepsTheOldFile() async throws {
        let old = Data([42])
        try old.write(to: target)
        let id = try recording().id, gate = CopyGate()
        let task = try await begin(id, gate)
        XCTAssertTrue(exports.isSaving(id))
        XCTAssertEqual(review().work, [.savingAudio])
        XCTAssertTrue(review().message.contains("Interview.wav"))
        XCTAssertEqual(review().quitTitle, "Quit Glyvox")

        app.beginShutdown()
        gate.release()
        await app.finishShutdown()
        await task.value
        XCTAssertEqual(try names(), ["Interview.wav"])
        XCTAssertEqual(try Data(contentsOf: target), old)
        XCTAssertNil(exports.issue)
        XCTAssertNotNil(try history.recording(id: id))
        do { try await exports.save(id, to: target, replacing: true, from: history); XCTFail("Nothing begins after quitting was approved") } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: target), old)
    }

    func testADiskThatDoesNotAnswerDoesNotHoldUpQuitting() async throws {
        let gate = CopyGate()
        let task = try await begin(try recording().id, gate)
        app.quitExportSeconds = 0.01
        app.beginShutdown()
        await app.finishShutdown()
        XCTAssertEqual(exports.items.count, 1, "The copy still waits for the disk")
        gate.release()
        await task.value
        XCTAssertEqual(try names(), [])
    }

    func testDeletingTheRecordingDoesNotStopItsCopy() async throws {
        let recording = try recording(), gate = CopyGate()
        let task = try await begin(recording.id, gate)
        try history.deleteRecording(id: recording.id)
        XCTAssertEqual(review().work, [.savingLastAudio])
        XCTAssertEqual(review().quitTitle, "Quit and Discard")
        gate.release()
        await task.value
        XCTAssertEqual(try Data(contentsOf: target), recording.bytes)
        XCTAssertNil(exports.issue)
        XCTAssertEqual(review().work, [])
    }

    func testAFailureSaysWhetherTheAudioIsStillThereAndStoppingSaysNothing() async throws {
        for isDeleted in [false, true] {
            let id = try recording().id, gate = CopyGate(failure: CocoaError(.fileWriteOutOfSpace))
            let task = try await begin(id, gate)
            if isDeleted { try history.deleteRecording(id: id) }
            gate.release()
            await task.value
            let issue = try XCTUnwrap(exports.issue)
            XCTAssertTrue(issue.hasPrefix("“Interview.wav” could not be saved."), issue)
            XCTAssertTrue(issue.hasSuffix(isDeleted ? "Its recording was deleted from Glyvox, so this audio is gone." : "The audio is still in Glyvox."), issue)
            XCTAssertEqual(try names(), [])
        }
        let id = try recording().id, gate = CopyGate()
        let task = try await begin(id, gate)
        XCTAssertNil(exports.issue, "A new copy clears the last failure")
        exports.stop(id)
        gate.release()
        await task.value
        XCTAssertNil(exports.issue)
        XCTAssertFalse(exports.isSaving(id))
        XCTAssertEqual(try names(), [])
    }

    /// The copy may still fail, and then the recording would be gone.
    func testRemovingAudioWaitsForTheCopy() async throws {
        let recording = try recording(), gate = CopyGate()
        let task = try await begin(recording.id, gate)
        for scope in [DataCleanupScope.audio, .historyAndAudio, .reset] {
            await app.performCleanup(scope)
            XCTAssertEqual(app.cleanup.error, CleanupError.savingAudio.localizedDescription)
            XCTAssertFalse(app.cleanup.blocksWork, "Nothing was deleted, so nothing is left to finish")
            XCTAssertNotNil(try history.recording(id: recording.id))
        }
        await app.performCleanup(.history)
        XCTAssertNil(app.cleanup.error, "It keeps the audio")
        gate.release()
        await task.value
        XCTAssertEqual(try Data(contentsOf: target), recording.bytes)

        await app.performCleanup(.audio)
        XCTAssertNil(app.cleanup.error)
        XCTAssertNil(try history.recording(id: recording.id))
        XCTAssertEqual(try Data(contentsOf: target), recording.bytes, "The saved file belongs to the person")
    }
}
