import Foundation
@testable import GlyvoxCore
import XCTest

/// A confirmation says that something stays only while it is there (AD-357).
final class DeletionConfirmationTests: XCTestCase {
    private static let samples: [Float] = [0, 0.5, -0.5, 0]
    private let alone = String(localized: "This cannot be undone.")
    private var folder: URL!
    private var history: HistoryStore!

    override func setUpWithError() throws {
        folder = TestScratch.directory.appendingPathComponent("deletion-confirmation-\(UUID().uuidString)", isDirectory: true)
        history = try HistoryStore(directory: folder)
    }

    override func tearDownWithError() throws {
        try history.close()
        history = nil
        try FileManager.default.removeItem(at: folder)
    }

    func testDeletingATranscriptNamesItsRecordingOnlyWhileThatIsThere() throws {
        let inTranscribe = String(localized: "The recording stays in Transcribe. This cannot be undone.")
        let inHistory = String(localized: "The recording stays in History. This cannot be undone.")
        for (source, stays) in [(RecordingAsset.Source.meeting, inTranscribe), (.imported, inTranscribe), (.dictation, inHistory)] {
            let asset = try history.saveRecording(samples: Self.samples, source: source)
            XCTAssertEqual(MediaDocumentEditor.deletionMessage(recordingID: asset.id, in: history), stays)
            // Deleted while the transcript's window was open.
            try history.deleteRecording(id: asset.id)
            XCTAssertEqual(MediaDocumentEditor.deletionMessage(recordingID: asset.id, in: history), alone)
        }
        let lost = try history.saveRecording(samples: Self.samples, source: .meeting)
        try FileManager.default.removeItem(at: XCTUnwrap(history.audioURL(for: lost)))
        XCTAssertEqual(MediaDocumentEditor.deletionMessage(recordingID: lost.id, in: history), alone, "Its file is missing")
        XCTAssertEqual(MediaDocumentEditor.deletionMessage(recordingID: nil, in: history), alone)
        XCTAssertEqual(MediaDocumentEditor.deletionMessage(recordingID: lost.id, in: nil), alone)
    }

    func testDeletingARecordingPromisesTranscriptsOnlyWhenThereAreAny() throws {
        let stays = String(localized: "All transcript versions are kept. Deleting the audio cannot be undone.")
        let asset = try history.saveRecording(samples: Self.samples, source: .meeting)
        XCTAssertEqual(try history.meetings().map(\.recordingDeletionMessage), [alone])
        let document = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration())
        XCTAssertEqual(try history.meetings().map(\.recordingDeletionMessage), [stays])
        try history.deleteDocument(id: document.id)
        XCTAssertEqual(try history.meetings().map(\.recordingDeletionMessage), [alone])
        // A version this app cannot read stays saved too.
        let unreadable = MeetingLibraryEntry(id: "recording:\(asset.id)", createdAt: asset.createdAt, asset: asset, audioAvailable: true,
                                             documents: [], unreadableDocumentIDs: ["newer"], recordID: asset.id, documentTitle: nil)
        XCTAssertEqual(unreadable.recordingDeletionMessage, stays)
    }

    func testDeletingADictationNamesARecordingOnlyWhenOneWasKept() throws {
        for (text, samples) in [("silent", nil), ("heard", Self.samples)] as [(String, [Float]?)] {
            _ = try history.save(DictationRecord(mode: "clean", family: "document", rawTranscript: text, refinedText: text, finalText: text,
                                                 asrEngine: "test", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true), samples: samples)
        }
        let titles = Dictionary(uniqueKeysWithValues: HistorySnapshot.prepareItems(try history.historyItems()).entries
            .map { ($0.finalText.full, $0.deletionTitle) })
        XCTAssertEqual(titles, ["silent": String(localized: "Delete this dictation?"),
                                "heard": String(localized: "Delete this dictation and its recording?")])
    }

    /// Remove History says that recordings stay, and most people keep none.
    func testRemoveHistorySaysWhenNoRecordingStays() {
        func note(_ scope: DataCleanupScope, recordings: Int, counted: Bool = true) -> String? {
            CleanupPreview(historyCount: 3, recordingCount: recordings, audioBytes: 0, managedBytes: 0, countsAvailable: counted)
                .missingRecordingsNote(for: scope)
        }
        XCTAssertEqual(note(.history, recordings: 0), String(localized: "No saved recordings."))
        XCTAssertNil(note(.history, recordings: 1))
        XCTAssertNil(note(.history, recordings: 0, counted: false), "Nothing was counted")
        for scope in [DataCleanupScope.audio, .historyAndAudio, .reset] { XCTAssertNil(note(scope, recordings: 0)) }
    }

    func testRemovingTheOnlyCopyOfAQueuedTranscriptNeverSaysItIsKept() {
        var result = TranscriptionQueueResult(id: "job", outcome: .done, title: "One.m4a", status: "")
        XCTAssertEqual(result.removalHelp, String(localized: "Transcripts and recordings in Transcribe are kept"))
        result.holdsOnlyCopy = true
        XCTAssertEqual(result.removalHelp,
                       String(localized: "The command that asked for it has not collected it yet, and it was not kept in Transcribe."))
    }
}
