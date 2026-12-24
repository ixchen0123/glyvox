import AVFoundation
import GRDB
import XCTest
@testable import GlyvoxCore

/// A long recording keeps what it wrote before something failed (AD-317). The disk is a stand-in
/// that refuses on command; nothing fills a real one and no microphone opens.
final class MicrophoneRecordingTests: XCTestCase {
    private static let plenty: Int64 = 50_000_000_000

    private func directory() throws -> URL {
        let root = TestScratch.directory.appendingPathComponent("Glyvox-RecordingTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func second(_ level: Float = 0.5) -> [Float] { Array(repeating: level, count: 16_000) }

    private func drafts(in root: URL) throws -> [String] {
        let staging = root.appendingPathComponent("MeetingStaging").path
        guard FileManager.default.fileExists(atPath: staging) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: staging)
    }

    /// The saved file plays and transcribes: a normal stereo WAV with the recorded level to its last frame.
    private func assertPlayable(_ asset: RecordingAsset, in history: HistoryStore, seconds: Double, line: UInt = #line) throws {
        XCTAssertEqual(asset.duration, seconds, accuracy: 0.001, line: line)
        let url = try XCTUnwrap(history.audioURL(for: asset), line: line)
        XCTAssertEqual(try AVAudioFile(forReading: url).processingFormat.channelCount, 2, line: line)
        let samples = try MediaAudioWindow.read(url, from: 0, maximumSeconds: seconds + 1)
        XCTAssertEqual(samples.count, Int(seconds * 16_000), line: line)
        XCTAssertEqual(try XCTUnwrap(samples.first), 0.5, accuracy: 0.001, line: line)
        XCTAssertEqual(try XCTUnwrap(samples.last), 0.5, accuracy: 0.001, line: line)
    }

    func testWhatWasWrittenBeforeAFailureBecomesANormalRecording() async throws {
        // The disk runs low: writing ends once, and later audio is dropped.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let checks = Locked(0), told = Locked<[String]>([])
            var disk = RecordingDisk()
            disk.available = { _ in
                // One check at the start, then one every two seconds of audio. Saving asks once more.
                checks.withLock { $0 += 1; return $0 == 4 ? RecordingDisk.reserve : Self.plenty }
            }
            let recording = try MicrophoneRecording(directory: root, disk: disk) { id, error in
                told.withLock { $0.append("\(id) \(error)") }
            }
            for _ in 0..<12 { recording.append(second()) }
            let asset = try await recording.save(to: history) { $0.map { "Stopped: \($0)" } }
            XCTAssertEqual(told.value, ["\(recording.id) diskSpace"])
            guard case MeetingError.diskSpace? = recording.failure else { return XCTFail("\(String(describing: recording.failure))") }
            XCTAssertEqual(asset.id, recording.id)
            XCTAssertEqual(asset.captureIssue, "Stopped: diskSpace", "No app audio is missing from a microphone recording")
            try assertPlayable(asset, in: history, seconds: 6)
            XCTAssertEqual(try drafts(in: root), [])
        }
        // A write fails, and so does everything the disk is asked for afterwards.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let writes = Locked(0)
            var disk = RecordingDisk()
            disk.available = { _ in Self.plenty }
            disk.write = { handle, data in
                guard writes.withLock({ $0 += 1; return $0 }) < 4 else { throw CocoaError(.fileWriteUnknown) }
                try handle.write(contentsOf: data)
            }
            disk.synchronize = { _ in if writes.value >= 4 { throw POSIXError(.EIO) } }
            let recording = try MicrophoneRecording(directory: root, disk: disk) { _, _ in }
            for _ in 0..<6 { recording.append(second()) }
            let asset = try await recording.save(to: history)
            XCTAssertEqual(writes.value, 4, "Nothing is written after the first failure")
            XCTAssertEqual((recording.failure as? CocoaError)?.code, .fileWriteUnknown)
            try assertPlayable(asset, in: history, seconds: 3)
            XCTAssertEqual(try drafts(in: root), [])
        }
        // The limit ends it with every second up to there.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let told = Locked(0)
            let recording = try MicrophoneRecording(directory: root, disk: RecordingDisk(), limit: 3) { _, error in
                if case MediaError.tooLong = error { told.withLock { $0 += 1 } }
            }
            for _ in 0..<5 { recording.append(second()) }
            try assertPlayable(try await recording.save(to: history), in: history, seconds: 3)
            XCTAssertEqual(told.value, 1)
        }
    }

    func testARecordingThatCannotBeSavedStaysUntilThereIsRoom() async throws {
        let root = try directory(); let history = try HistoryStore(directory: root)
        let free = Locked(Self.plenty)
        var disk = RecordingDisk()
        disk.available = { _ in free.value }
        let recording = try MicrophoneRecording(directory: root, disk: disk) { _, _ in }
        recording.append(second())
        // Space is checked every two seconds of audio, so only saving meets the full disk.
        free.value = 0
        do {
            _ = try await recording.save(to: history)
            XCTFail("There was no room for the finished file")
        } catch MeetingError.diskSpace {}
        XCTAssertNil(try history.recording(id: recording.id))
        XCTAssertEqual(try drafts(in: root), [recording.id])
        let folder = root.appendingPathComponent("MeetingStaging/\(recording.id)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("complete.wav").path))

        let result = MeetingAudioStore.recover(try MeetingAudioStore.drafts(in: root), directory: root, history: history)
        XCTAssertEqual(result.saved.map(\.id), [recording.id])
        XCTAssertTrue(result.waiting.isEmpty); XCTAssertEqual(result.unreadable, 0)
        try assertPlayable(try XCTUnwrap(result.saved.first), in: history, seconds: 1)
        XCTAssertEqual(result.saved.first?.captureIssue, "Recovered after recording was interrupted; the final audio may be incomplete.")
    }

    func testInterruptedRecordingsAreSavedOnceAndEmptyOnesGo() throws {
        let root = try directory(); let history = try HistoryStore(directory: root)
        func draft(seconds: Int) throws -> String {
            let writer = try MeetingAudioWriter(directory: root, microphone: true, appAudio: false, disk: RecordingDisk())
            for index in 0..<seconds { try writer.append(second(), track: .microphone, at: Double(index)) }
            return writer.id // Never finished, as when iOS ends the app.
        }
        let heard = try draft(seconds: 2), empty = try draft(seconds: 0), damaged = try draft(seconds: 1)
        let track = root.appendingPathComponent("MeetingStaging/\(damaged)/system.pcm")
        try FileManager.default.removeItem(at: track)

        let first = MeetingAudioStore.recover(try MeetingAudioStore.drafts(in: root), directory: root, history: history)
        XCTAssertEqual(first.saved.map(\.id), [heard])
        XCTAssertEqual(first.unreadable, 1)
        XCTAssertTrue(first.waiting.isEmpty)
        XCTAssertEqual(try drafts(in: root), [damaged], "The empty \(empty) is gone; the unreadable one is never deleted")

        // A crash after the recording was saved leaves part of its folder. It is not saved twice.
        let leftover = root.appendingPathComponent("MeetingStaging/\(heard)")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        try MeetingAudioStore.save(MeetingDraft(id: heard, createdAt: Date(), microphone: true, appAudio: false), in: leftover)
        let again = MeetingAudioStore.recover(try MeetingAudioStore.drafts(in: root), directory: root, history: history)
        XCTAssertEqual(again.saved.map(\.id), [heard])
        XCTAssertEqual(again.unreadable, 1)
        XCTAssertEqual(try history.recordings().entries.count, 1)
        XCTAssertEqual(try drafts(in: root), [damaged])
    }

    func testNothingIsLeftWhenNothingWasRecorded() async throws {
        let root = try directory(); let history = try HistoryStore(directory: root)
        // Too little space to begin leaves no draft.
        var full = RecordingDisk()
        full.available = { _ in MicrophoneRecording.spaceToStart - 1 }
        XCTAssertThrowsError(try MicrophoneRecording(directory: root, disk: full) { _, _ in }) {
            guard case MeetingError.diskSpaceToStart = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try drafts(in: root), [])
        // An input that stayed silent for as long as the clock says.
        let clock = Locked(100.0)
        let silent = try MicrophoneRecording(directory: root, disk: RecordingDisk(), now: { clock.value }) { _, _ in }
        clock.value = 111
        XCTAssertEqual(silent.secondsWithoutAudio, 11)
        do { _ = try await silent.save(to: history); XCTFail("Nothing arrived") } catch MeetingError.noAudio {}
        XCTAssertEqual(try drafts(in: root), [])
        // A microphone that never opened.
        let unopened = try MicrophoneRecording(directory: root, disk: RecordingDisk()) { _, _ in }
        await unopened.discard()
        XCTAssertEqual(try drafts(in: root), [])
        XCTAssertEqual(try history.recordings().entries.count, 0)
    }

    func testAFullDiskIsNamedHoweverTheSystemReportsIt() {
        let folder = TestScratch.directory
        var disk = RecordingDisk()
        disk.available = { _ in Self.plenty }
        func isFull(_ error: any Error) -> Bool {
            if case MeetingError.diskSpace = MeetingAudioStore.explained(error, at: folder, disk: disk) { true } else { false }
        }
        XCTAssertTrue(isFull(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertTrue(isFull(POSIXError(.ENOSPC)))
        XCTAssertTrue(isFull(NSError(domain: "x", code: 1, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC) as NSError])))
        XCTAssertTrue(isFull(DatabaseError(resultCode: .SQLITE_FULL)))
        XCTAssertFalse(isFull(CocoaError(.fileReadNoSuchFile)))
        // Audio frameworks give only a number, so the free space decides. Glyvox's own words stay.
        let audio = NSError(domain: "com.apple.coreaudio.avfaudio", code: -38)
        XCTAssertFalse(isFull(audio))
        disk.available = { _ in 1_000 }
        XCTAssertTrue(isFull(audio))
        XCTAssertFalse(isFull(MediaError.invalidAudio))
    }

    @MainActor
    func testAListedRecordingWaitsAndAFailedImportLeavesNoCopy() async throws {
        let root = try directory(); let history = try HistoryStore(directory: root)
        let runner = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus()),
                                    windowDecoder: { _, _, _ in throw MediaError.unavailable })
        let recording = try MicrophoneRecording(directory: root, disk: RecordingDisk()) { _, _ in }
        recording.append(second())
        let asset = try await recording.save(to: history)
        // A model that cannot run must not hide the recording from the list.
        var broken = MediaConfiguration(identifySpeakers: false, localModel: .gguf)
        broken.ggufModel = "missing"
        let document = try runner.add(asset, configuration: broken)
        XCTAssertFalse(runner.isBusy)
        XCTAssertEqual(document.stage, .ready)
        XCTAssertEqual(try history.documents().map(\.id), [document.id])
        XCTAssertEqual(document.createdAt.timeIntervalSince1970, asset.createdAt.timeIntervalSince1970, accuracy: 1)
        runner.resume(id: document.id)
        await runner.finished()
        XCTAssertEqual(try history.document(id: document.id)?.stage, .failed)

        // The disk fills up between the copy and its transcript.
        let source = try XCTUnwrap(history.audioURL(for: asset))
        try await history.dbQueue.write {
            try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON mediaDocument BEGIN SELECT RAISE(ABORT, 'full'); END")
        }
        runner.importFile(source, configuration: MediaConfiguration(identifySpeakers: false))
        await runner.finished()
        guard case .failed? = runner.outcome else { return XCTFail("\(String(describing: runner.outcome))") }
        XCTAssertNil(runner.document)
        XCTAssertEqual(try history.recordings().entries.map(\.id), [asset.id], "Only the original is left")
        // Working copies of an app that was closed go at the next launch.
        let staging = root.appendingPathComponent("MediaStaging")
        try Data([1]).write(to: staging.appendingPathComponent("old.wav"))
        MediaJobRunner.removeLeftovers(in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }
}
