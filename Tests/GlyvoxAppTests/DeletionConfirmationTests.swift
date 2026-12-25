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

    /// Without the audio nothing more can be transcribed, so only a finished transcript is worth the promise.
    func testDeletingARecordingPromisesTranscriptsOnlyWhenOneIsFinishedAndHasText() throws {
        let stays = String(localized: "All transcript versions are kept. Deleting the audio cannot be undone.")
        let asset = try history.saveRecording(samples: Self.samples, source: .meeting)
        func message() throws -> String { try XCTUnwrap(history.meetings().first).recordingDeletionMessage }
        @discardableResult func add(_ text: String?, stage: TranscriptDocument.Stage, complete: Bool) throws -> TranscriptDocument {
            var document = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration())
            document.words = text.map { [.init(start: 0, end: 1, text: $0, speaker: nil)] } ?? []
            document.rebuildTurns()
            document.stage = stage
            document.transcriptionComplete = complete
            return try history.updateDocument(document)
        }
        XCTAssertEqual(try message(), alone, "No transcript")

        // Not started, failed without a word, finished without speech, and stopped part way.
        for (text, stage, complete) in [(nil, .ready, false), (nil, .failed, false), (nil, .completed, true), ("Half of", .paused, false),
                                        ("Half of", .failed, false)] as [(String?, TranscriptDocument.Stage, Bool)] {
            let document = try add(text, stage: stage, complete: complete)
            XCTAssertEqual(try message(), alone, "\(stage), \(text ?? "no text")")
            try history.deleteDocument(id: document.id)
        }

        // Every word is there even when the step after transcription failed.
        for stage in [TranscriptDocument.Stage.completed, .failed] {
            let document = try add("All of it", stage: stage, complete: true)
            XCTAssertEqual(try message(), stays, "\(stage)")
            try history.deleteDocument(id: document.id)
        }

        // One finished version is enough, whichever is newer.
        try add(nil, stage: .failed, complete: false)
        XCTAssertEqual(try message(), alone)
        try add("All of it", stage: .completed, complete: true)
        try add("Half of", stage: .paused, complete: false)
        XCTAssertEqual(try message(), stays)
    }

    func testDeletingARecordingKeepsItsPromiseForTranscriptsOfOtherVersions() throws {
        let stays = String(localized: "All transcript versions are kept. Deleting the audio cannot be undone.")
        let asset = try history.saveRecording(samples: Self.samples, source: .meeting)
        func message(_ documents: [TranscriptDocument], unreadable: [String] = []) -> String {
            MeetingLibraryEntry(id: "recording:\(asset.id)", createdAt: asset.createdAt, asset: asset, audioAvailable: true, documents: documents,
                                unreadableDocumentIDs: unreadable, recordID: asset.id, documentTitle: nil).recordingDeletionMessage
        }
        XCTAssertEqual(message([], unreadable: ["newer"]), stays, "A version this app cannot read stays saved")
        XCTAssertEqual(message([TranscriptDocument(recordingID: asset.id, title: "Weekly", configuration: MediaConfiguration())], unreadable: ["newer"]), stays)

        // As the first version with transcripts saved them.
        func saved(_ stage: String, complete: Bool) throws -> TranscriptDocument {
            try JSONDecoder().decode(TranscriptDocument.self, from: Data("""
                {"id":"document-1","createdAt":812345678.5,"recordingID":"\(asset.id)","title":"Interview",
                 "configuration":{"engine":"local","whisperModel":"large-v3-v20240930_turbo","language":"en","identifySpeakers":true},
                 "stage":"\(stage)","completedSeconds":2,"transcriptionComplete":\(complete),"diarizationComplete":\(complete),
                 "words":[{"start":0,"end":1,"text":"Hello there.","speaker":"1","overlapping":false}],
                 "turns":[{"id":0,"start":0,"end":1,"speaker":"1","originalText":"Hello there.","originalSpeaker":"1","overlapping":false}],
                 "speakerNames":{"1":"Ana"},"revision":3}
                """.utf8))
        }
        XCTAssertEqual(message([try saved("completed", complete: true)]), stays)
        XCTAssertEqual(message([try saved("paused", complete: false)]), alone)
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
            CleanupPreview(dictationCount: 3, transcriptCount: 0, recordingCount: recordings, audioBytes: 0, managedBytes: 0, countsAvailable: counted)
                .missingRecordingsNote(for: scope)
        }
        XCTAssertEqual(note(.history, recordings: 0), String(localized: "No saved recordings."))
        XCTAssertNil(note(.history, recordings: 1))
        XCTAssertNil(note(.history, recordings: 0, counted: false), "Nothing was counted")
        for scope in [DataCleanupScope.audio, .historyAndAudio, .reset] { XCTAssertNil(note(scope, recordings: 0)) }
    }

    /// Transcripts were counted as saved dictations (AD-365).
    func testRemoveHistoryCountsDictationsAndTranscriptsApart() throws {
        func counts(_ dictations: Int, _ transcripts: Int) -> String {
            CleanupPreview(dictationCount: dictations, transcriptCount: transcripts, recordingCount: 0, audioBytes: 0, managedBytes: 0).historyCounts
        }
        XCTAssertEqual(counts(0, 0), String(localized: "No saved dictations or transcripts."))
        XCTAssertEqual(counts(1, 0), String(localized: "1 saved dictation.").nonbreaking)
        XCTAssertEqual(counts(0, 1), String(localized: "1 saved transcript.").nonbreaking)
        XCTAssertEqual(counts(2, 3), FailureText.sentences(String(localized: "\(2) saved dictations.").nonbreaking, String(localized: "\(3) saved transcripts.").nonbreaking))

        let asset = try history.saveRecording(samples: Self.samples)
        for _ in 1...2 { _ = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration()) }
        let preview = try history.cleanupPreview()
        XCTAssertEqual([preview.dictationCount, preview.transcriptCount, preview.historyCount, preview.recordingCount], [0, 2, 2, 1])
    }

    /// Only interrupted recordings: "0 recordings" stood beside a size that was not zero (AD-365).
    func testTheSizeSaysWhenItIncludesUnfinishedAudio() throws {
        let staging = folder.appendingPathComponent("MeetingStaging/draft", isDirectory: true)
        XCTAssertNil(try history.cleanupPreview().unfinishedAudioNote(for: .audio))
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data(count: 4_096).write(to: staging.appendingPathComponent("microphone.pcm"))
        let preview = try history.cleanupPreview()
        XCTAssertEqual([preview.recordingCount, Int(preview.audioBytes), Int(preview.unfinishedAudioBytes)], [0, 4_096, 4_096])
        let note = String(localized: "The size includes interrupted recordings and files Transcribe has not finished.")
        XCTAssertEqual(preview.unfinishedAudioNote(for: .audio), note)
        XCTAssertEqual(preview.unfinishedAudioNote(for: .historyAndAudio), note)
        for scope in [DataCleanupScope.history, .reset] { XCTAssertNil(preview.unfinishedAudioNote(for: scope)) }
    }

    func testRemovingTheOnlyCopyOfAQueuedTranscriptNeverSaysItIsKept() {
        var result = TranscriptionQueueResult(id: "job", outcome: .done, title: "One.m4a", status: "")
        XCTAssertEqual(result.removalHelp, String(localized: "Transcripts and recordings in Transcribe are kept"))
        result.holdsOnlyCopy = true
        XCTAssertEqual(result.removalHelp,
                       String(localized: "The command that asked for it has not collected it yet, and it was not kept in Transcribe."))
    }
}
