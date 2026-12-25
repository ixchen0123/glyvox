import Foundation
@testable import GlyvoxCore
import XCTest

/// Transcribe shows a recording nobody named in the interface language and saves only what was typed (AD-380).
final class TranscriptTitleTests: XCTestCase {
    private let saved = TranscriptDocument(recordingID: "one", title: "Recording", configuration: .init())
    private var asset = RecordingAsset(filename: "one.wav", createdAt: Date(), duration: 1, source: .meeting)
    private var titles: RecordingTitle!

    override func setUpWithError() throws { titles = try XCTUnwrap(RecordingTitle(language: "zh-Hant")) }

    /// Types one text after another, as the field reports them, and returns what it shows each time.
    private func type(_ texts: [String], field: inout TranscriptTitleField, draft: inout TranscriptDraft) -> [String] {
        texts.map { text in
            let title = field.type(text, saved: saved, asset: asset)
            draft.change { document, _ in document.title = title }
            return field.text(draft.document, saved: saved, asset: asset)
        }
    }

    func testTheShownNameIsNoChange() {
        var field = TranscriptTitleField(titles: titles), draft = TranscriptDraft(saved)
        XCTAssertEqual(field.text(draft.document, saved: saved, asset: asset), "錄音")
        XCTAssertEqual(type(["錄音一", "錄音"], field: &field, draft: &draft), ["錄音一", "錄音"])
        XCTAssertFalse(draft.isEdited)
        XCTAssertEqual(draft.document.title, "Recording")
    }

    func testALongerTitleIsNotTranslatedWhileItIsTyped() {
        var field = TranscriptTitleField(titles: titles), draft = TranscriptDraft(saved)
        let texts = ["", "Recordin", "Recording", "Recording w", "Recording with Kim"]
        XCTAssertEqual(type(texts, field: &field, draft: &draft), texts)
        XCTAssertEqual(draft.document.title, "Recording with Kim")
        // Opened again before it was saved.
        XCTAssertEqual(TranscriptTitleField(titles: titles).text(draft.document, saved: saved, asset: asset), "Recording with Kim")
    }

    func testGivingUpTheChangesShowsTheSavedNameAgain() {
        var field = TranscriptTitleField(titles: titles), draft = TranscriptDraft(saved)
        _ = type(["Weekly"], field: &field, draft: &draft)
        XCTAssertEqual(field.text(saved, saved: saved, asset: asset), "錄音")
    }

    func testTheQueueNamesASavedRecordingAsTheLibraryDoes() {
        func name(_ name: String, recordingID: String?) -> String {
            TranscriptionItem(id: "item", name: name, output: nil, input: nil, recordingID: recordingID)
                .shownName(titles: titles) { $0 == asset.id ? asset : nil }
        }
        XCTAssertEqual(name("Recording", recordingID: asset.id), "錄音")
        XCTAssertEqual(name("Recording", recordingID: "not listed"), "錄音")
        XCTAssertEqual(name("Weekly", recordingID: asset.id), "Weekly")
        XCTAssertEqual(name("Recording", recordingID: nil), "Recording", "A file keeps its name")
        asset.title = "Recording"
        XCTAssertEqual(name("Recording", recordingID: asset.id), "Recording", "Somebody chose this name")
    }
}
