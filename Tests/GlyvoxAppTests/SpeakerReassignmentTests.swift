import GlyvoxCore
import XCTest

final class SpeakerReassignmentTests: XCTestCase {
    private func sample() -> TranscriptDocument {
        var document = TranscriptDocument(recordingID: "test", title: "Meeting", configuration: .init())
        document.stage = .completed
        document.transcriptionComplete = true
        document.words = (0..<105).map { i in
            let start = Double(i * 3)
            let speaker: String? = i == 3 ? nil : ([0, 2, 100, 104].contains(i) ? "3" : "1")
            return TranscriptWord(start: start, end: start + 1, text: "Line \(i)", speaker: speaker,
                                  overlapping: i == 100)
        }
        document.rebuildTurns()
        document.speakerNames = ["1": "Alex", "2": "Alex"]
        document.turns[2].speaker = "2"
        document.turns[100].editedText = "Corrected"
        return document
    }

    func testCurrentAssignmentsAcrossPagesPreserveOriginalAndOtherEdits() throws {
        var document = sample()
        let original = document
        let roster = SpeakerRoster(document)
        XCTAssertNotEqual(roster.label("1"), roster.label("2"))
        XCTAssertTrue(roster.label("1").contains("Alex"))
        XCTAssertEqual(roster.batchCount(for: "3"), 3)
        XCTAssertNil(roster.batchCount(for: "2"))
        let change = try XCTUnwrap(SpeakerReassignment.apply(from: "3", to: "1", expectedCount: 3, in: &document))
        XCTAssertEqual(change.count, 3)
        var expected = original
        for i in [0, 100, 104] { expected.turns[i].speaker = "1" }
        XCTAssertEqual(document, expected)
        XCTAssertTrue(SpeakerRoster(document).ids.contains("3"))
        XCTAssertEqual(SpeakerRoster(document).nextID, "4")
        XCTAssertEqual(try TranscriptExport.data(document, format: .txt, original: true),
                       try TranscriptExport.data(original, format: .txt, original: true))
        change.undo(in: &document)
        XCTAssertEqual(document, original)
    }

    func testCopyDisambiguatesOnlyCurrentSpeakersAndFollowsUndo() throws {
        var document = sample()
        let roster = SpeakerRoster(document)
        let before = document.textForCopy(original: false)
        XCTAssertTrue(before.contains("\(roster.label("1")): Line 1\n"))
        XCTAssertTrue(before.contains("\(roster.label("2")): Line 2\n"))
        XCTAssertEqual(document.textForCopy(original: true), document.originalText)
        let count = try XCTUnwrap(roster.batchCount(for: "1"))
        let change = try XCTUnwrap(SpeakerReassignment.apply(from: "1", to: "2", expectedCount: count, in: &document))
        let after = document.textForCopy(original: false)
        XCTAssertTrue(after.contains("Alex: Line 1\n"))
        XCTAssertFalse(after.contains(" · Alex"))
        XCTAssertEqual(document.textForCopy(original: true), document.originalText)
        change.undo(in: &document)
        XCTAssertEqual(document.textForCopy(original: false), before)
    }

    func testUndoSkipsLaterManualChoicesEvenAfterSwitchingBack() throws {
        var document = sample()
        var change = try XCTUnwrap(SpeakerReassignment.apply(from: "3", to: "2", expectedCount: 3, in: &document))
        change.exclude(document.turns[0].id)
        document.turns[0].speaker = "1"
        document.turns[0].speaker = "2"
        document.turns[100].editedText = "Keep this edit"
        document.turns[104].speaker = nil
        document.speakerNames["3"] = "New name"
        XCTAssertEqual(change.count, 2)
        change.undo(in: &document)
        XCTAssertEqual(document.turns[0].speaker, "2")
        XCTAssertEqual(document.turns[2].speaker, "2")
        XCTAssertEqual(document.turns[100].speaker, "3")
        XCTAssertEqual(document.turns[100].text, "Keep this edit")
        XCTAssertNil(document.turns[104].speaker)
        XCTAssertEqual(document.speakerNames["3"], "New name")
    }

    func testRejectsIneligibleBatchesWithoutChangingDocument() {
        var document = sample()
        let before = document
        for (source, target) in [("3", "3"), ("2", "1"), ("3", "missing"), ("3", SpeakerInterval.unassigned)] {
            XCTAssertNil(SpeakerReassignment.apply(from: source, to: target, expectedCount: 3, in: &document))
        }
        XCTAssertNil(SpeakerReassignment.apply(from: "3", to: "2", expectedCount: 4, in: &document))
        XCTAssertEqual(document, before)
        document.stage = .transcribing
        XCTAssertNil(SpeakerReassignment.apply(from: "3", to: "2", expectedCount: 3, in: &document))
        document.stage = .completed
        document.transcriptionComplete = false
        XCTAssertNil(SpeakerReassignment.apply(from: "3", to: "2", expectedCount: 3, in: &document))
        XCTAssertEqual(document.turns, before.turns)
    }

    func testAnAddedSpeakerIsListedByItsLabelAndASavedLabelIsNotAName() {
        var document = sample()
        let label = TranscriptDocument.defaultSpeakerName
        document.setSpeakerName("", for: "5")
        // Saved by Add Speaker while the interface was in Japanese.
        document.setSpeakerName("話者 6", for: "6")
        let roster = SpeakerRoster(document)
        XCTAssertTrue(Set(["5", "6"]).isSubset(of: roster.ids))
        XCTAssertEqual(roster.label("5"), label("5"))
        XCTAssertEqual(roster.label("6"), label("6"))
        XCTAssertEqual(roster.nextID, "7")
    }

    func testNewIDFindsAHoleAtTheIntegerLimitAndReservesOverlapOnlySpeakers() {
        var document = sample()
        document.speakerNames[String(Int.max)] = "Last"
        document.speakerIntervals = [.init(start: 0, end: 2, speaker: "4")]
        let roster = SpeakerRoster(document)
        XCTAssertEqual(roster.nextID, "5")
        XCTAssertNil(roster.batchCount(for: "4"))
        XCTAssertNotNil(SpeakerReassignment.apply(from: "3", to: "4", expectedCount: 3, in: &document))
    }
}
