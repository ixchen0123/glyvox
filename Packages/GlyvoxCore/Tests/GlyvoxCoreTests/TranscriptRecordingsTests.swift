import Foundation
import GRDB
import XCTest
@testable import GlyvoxCore

/// Deleting a transcript with its recording, and the recordings earlier deletions left (AD-320).
final class TranscriptRecordingsTests: XCTestCase {
    private func store() throws -> (HistoryStore, URL) {
        let folder = TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return (try HistoryStore(directory: folder), folder.appendingPathComponent("Recordings", isDirectory: true))
    }

    private func recording(in history: HistoryStore, seconds: Int = 1) throws -> RecordingAsset {
        try history.saveRecording(samples: Array(repeating: 0.5, count: seconds * 16_000), source: .meeting)
    }

    private func files(_ folder: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// A file the system refuses to remove, like one a full or failing disk keeps.
    private func lock(_ asset: RecordingAsset, in folder: URL, _ locked: Bool = true) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: folder.appendingPathComponent(asset.filename).path)
    }

    func testATranscriptTakesItsRecordingUnlessSomethingElseUsesIt() throws {
        let (history, folder) = try store()
        let asset = try recording(in: history), other = try recording(in: history)
        let first = try history.createDocument(asset: asset, title: "First", configuration: .init())
        let second = try history.createDocument(asset: asset, title: "Second", configuration: .init())
        _ = try history.createDocument(asset: other, title: "Other", configuration: .init())
        XCTAssertTrue(try history.sharesRecording(documentID: first.id))
        try history.deleteDocumentAndRecording(id: first.id)
        XCTAssertNil(try history.document(id: first.id))
        XCTAssertEqual(try history.document(id: second.id)?.recordingID, asset.id)
        XCTAssertEqual(try files(folder), [asset.filename, other.filename])

        XCTAssertFalse(try history.sharesRecording(documentID: second.id))
        try history.deleteDocumentAndRecording(id: second.id)
        XCTAssertNil(try history.recording(id: asset.id))
        XCTAssertEqual(try files(folder), [other.filename])

        // A dictation's saved audio stays with the dictation.
        let dictation = try history.save(DictationRecord(mode: "clean", family: "document", rawTranscript: "words", refinedText: "words",
                                                         finalText: "words", asrEngine: "test", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true),
                                         samples: Array(repeating: 0.5, count: 16_000))
        let spoken = try XCTUnwrap(history.recording(id: XCTUnwrap(dictation.recordingID)))
        let third = try history.createDocument(asset: spoken, title: "Third", configuration: .init())
        XCTAssertTrue(try history.sharesRecording(documentID: third.id))
        try history.deleteDocumentAndRecording(id: third.id)
        XCTAssertNotNil(history.audioURL(for: spoken))

        // A recording that is already gone does not keep its transcript.
        let fourth = try history.createDocument(asset: recording(in: history), title: "Fourth", configuration: .init())
        try history.deleteRecording(id: XCTUnwrap(fourth.recordingID))
        try history.deleteDocumentAndRecording(id: fourth.id)
        XCTAssertNil(try history.document(id: fourth.id))
        XCTAssertEqual(try history.documents(limit: 10).map(\.title), ["Other"])
    }

    func testARecordingThatCannotBeDeletedKeepsItsTranscript() throws {
        let (history, folder) = try store()
        let asset = try recording(in: history)
        let document = try history.createDocument(asset: asset, title: "Kept", configuration: .init())
        try lock(asset, in: folder)
        XCTAssertThrowsError(try history.deleteDocumentAndRecording(id: document.id)) { XCTAssertTrue($0 is POSIXError, "\($0)") }
        XCTAssertEqual(try history.document(id: document.id)?.recordingID, asset.id)
        XCTAssertNotNil(history.audioURL(for: asset))
        try lock(asset, in: folder, false)
        // The database refuses: the file is still there too.
        try history.dbQueue.write {
            try $0.execute(sql: "CREATE TRIGGER refuse BEFORE DELETE ON recordingAsset BEGIN SELECT RAISE(ABORT, 'refused'); END")
        }
        XCTAssertThrowsError(try history.deleteDocumentAndRecording(id: document.id))
        XCTAssertNotNil(try history.document(id: document.id))
        XCTAssertEqual(try files(folder), [asset.filename])
        try history.dbQueue.write { try $0.execute(sql: "DROP TRIGGER refuse") }
        // It refuses only when everything is about to be saved, after the file was moved aside.
        try history.dbQueue.write {
            try $0.execute(sql: "CREATE TABLE holder (id TEXT REFERENCES recordingAsset(id) DEFERRABLE INITIALLY DEFERRED)")
            try $0.execute(sql: "INSERT INTO holder VALUES (?)", arguments: [asset.id])
        }
        let bytes = try Data(contentsOf: folder.appendingPathComponent(asset.filename))
        XCTAssertThrowsError(try history.deleteDocumentAndRecording(id: document.id)) { XCTAssertTrue($0 is DatabaseError, "\($0)") }
        XCTAssertNotNil(try history.document(id: document.id))
        XCTAssertEqual(try files(folder), [asset.filename])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(history.audioURL(for: asset))), bytes)
        try history.dbQueue.write { try $0.execute(sql: "DROP TABLE holder") }
        try history.deleteDocumentAndRecording(id: document.id)
        XCTAssertEqual(try files(folder), [])
    }

    func testADraftLeftBehindGoesWithItsRecording() throws {
        let (history, folder) = try store()
        let drafts = folder.deletingLastPathComponent().appendingPathComponent("Drafts", isDirectory: true)
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        let writer = try MeetingAudioWriter(directory: drafts, microphone: true)
        try writer.append(Array(repeating: 0.5, count: 16_000), track: .microphone, at: 0)
        let other = try MeetingAudioWriter(directory: drafts, microphone: true)
        try MeetingAudioStore.removeDraft(id: writer.id, in: drafts)
        XCTAssertEqual(try MeetingAudioStore.drafts(in: drafts).map(\.id), [other.id])
        // Nothing left, and names that are not a recording's, are no error.
        try MeetingAudioStore.removeDraft(id: writer.id, in: drafts)
        try MeetingAudioStore.removeDraft(id: "../Recordings", in: drafts)
        XCTAssertNoThrow(try recording(in: history))
        XCTAssertEqual(try files(folder).count, 1)
    }

    /// AD-358: a draft that stays behind unseen would bring the deleted recording back.
    func testDraftsThatCannotBeReachedAreNotReportedAsGone() throws {
        let (_, folder) = try store()
        let drafts = folder.deletingLastPathComponent().appendingPathComponent("Drafts", isDirectory: true)
        let staging = drafts.appendingPathComponent("MeetingStaging", isDirectory: true)
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        let writer = try MeetingAudioWriter(directory: drafts, microphone: true)
        try writer.append(Array(repeating: 0.5, count: 16_000), track: .microphone, at: 0)
        func permit(_ mode: Int, _ url: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        defer { for url in [drafts, staging] { try? permit(0o700, url) } }
        for blocked in [staging, drafts] {
            try permit(0, blocked)
            XCTAssertThrowsError(try MeetingAudioStore.removeDraft(id: writer.id, in: drafts))
            XCTAssertThrowsError(try MeetingAudioStore.scanDrafts(in: drafts))
            if blocked == drafts { XCTAssertThrowsError(try MeetingAudioStore.removeDrafts(in: drafts)) }
            try permit(0o700, blocked)
            XCTAssertEqual(try MeetingAudioStore.drafts(in: drafts).map(\.id), [writer.id])
        }
        try MeetingAudioStore.removeDrafts(in: drafts)
        XCTAssertEqual(try MeetingAudioStore.drafts(in: drafts).count, 0)
    }

    func testRecordingsWithoutATranscriptAreCountedAndDeletedOnlyWhenAsked() throws {
        let (history, folder) = try store()
        XCTAssertEqual(try history.unusedRecordings(), UnusedRecordings())
        let left = try (1...3).map { try recording(in: history, seconds: $0) }
        let waiting = try recording(in: history), used = try recording(in: history)
        // The Mac's way of deleting, and the iPhone's before AD-320, leaves the recording.
        let document = try history.createDocument(asset: left[0], title: "Deleted", configuration: .init())
        XCTAssertEqual(Set(try history.unusedRecordings(excluding: [waiting.id]).ids), [left[1].id, left[2].id, used.id])
        try history.deleteDocument(id: document.id)
        _ = try history.createDocument(asset: used, title: "Used", configuration: .init())
        let found = try history.unusedRecordings(excluding: [waiting.id])
        XCTAssertEqual(Set(found.ids), Set(left.map(\.id)))
        let bytes = try left.reduce(0) { try $0 + Data(contentsOf: folder.appendingPathComponent($1.filename)).count }
        XCTAssertEqual(found.bytes, Int64(bytes))
        // A transcript this version cannot read is not listed, but it still uses its recording (AD-319).
        try history.dbQueue.write { try $0.execute(sql: "UPDATE mediaDocument SET payload = ?", arguments: [Data("newer".utf8)]) }
        XCTAssertEqual(try history.documents(), [])
        XCTAssertGreaterThan(try history.documentPage().unreadable, 0)
        XCTAssertEqual(Set(try history.unusedRecordings(excluding: [waiting.id]).ids), Set(left.map(\.id)))
        try history.deleteUnusedRecordings([used.id])
        XCTAssertNotNil(history.audioURL(for: used))

        // Transcribed again after the question was asked, so it is no longer unused.
        _ = try history.createDocument(asset: left[2], title: "Again", configuration: .init())
        // One that cannot go does not keep the others.
        try lock(left[0], in: folder)
        XCTAssertThrowsError(try history.deleteUnusedRecordings(found.ids))
        XCTAssertEqual(try history.unusedRecordings(excluding: [waiting.id]).ids, [left[0].id])
        try lock(left[0], in: folder, false)
        XCTAssertEqual(try files(folder), [left[0].filename, left[2].filename, waiting.filename, used.filename])
        try history.deleteUnusedRecordings(found.ids)
        XCTAssertEqual(try files(folder), [left[2].filename, waiting.filename, used.filename])
        XCTAssertEqual(try history.unusedRecordings(excluding: [waiting.id]), UnusedRecordings())
    }
}
