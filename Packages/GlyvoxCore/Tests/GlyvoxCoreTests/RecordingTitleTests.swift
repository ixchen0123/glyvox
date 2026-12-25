@testable import GlyvoxCore
import XCTest

/// A recording nobody named is called Recording in the language people read, and only there (AD-380).
final class RecordingTitleTests: XCTestCase {
    private static let names = ["en": ("Recording", "Imported Recording"), "es": ("Grabación", "Grabación importada"),
                                "ja": ("録音", "読み込んだ録音"), "zh-Hans": ("录音", "导入的录音"), "zh-Hant": ("錄音", "匯入的錄音")]
    private var folder: URL!
    private var history: HistoryStore!

    override func setUpWithError() throws {
        folder = TestScratch.directory.appendingPathComponent("recording-title-\(UUID().uuidString)", isDirectory: true)
        history = try HistoryStore(directory: folder)
    }

    override func tearDownWithError() throws {
        try history.close()
        history = nil
        try FileManager.default.removeItem(at: folder)
    }

    func testAnUnnamedRecordingReadsInTheInterfaceLanguage() throws {
        XCTAssertEqual(Set(Self.names.keys), Set(Bundle.module.localizations))
        let recorded = try history.saveRecording(samples: [0.1], source: .meeting)
        let imported = try history.saveRecording(samples: [0.1], source: .imported)
        var named = recorded
        named.title = "Weekly sync"
        for (language, (recording, importedRecording)) in Self.names {
            let titles = try XCTUnwrap(RecordingTitle(language: language), language)
            XCTAssertEqual(titles.text("Recording", asset: recorded), recording)
            XCTAssertEqual(titles.text("Imported Recording", asset: imported), importedRecording)
            // Its audio is gone, so only the words can tell.
            XCTAssertEqual(titles.text("Recording", asset: nil), recording)
            XCTAssertEqual(titles.text("Imported Recording", asset: nil), importedRecording)
            // Earlier builds added the date.
            XCTAssertEqual(titles.text("Recording · Oct 8, 2026 at 01:36", asset: recorded), recording)
            XCTAssertEqual(titles.text("Recording · Oct 8, 2026 at 01:36", asset: named), "Weekly sync")
            XCTAssertEqual(titles.text("Weekly sync", asset: recorded), "Weekly sync")
            XCTAssertEqual(titles.text("", asset: recorded), "")
        }
    }

    func testANameSomebodyChoseStaysAsWritten() throws {
        let titles = try XCTUnwrap(RecordingTitle(language: "zh-Hant"))
        let recorded = try history.saveRecording(samples: [0.1], source: .meeting)
        let named = try history.renameRecording(id: recorded.id, title: "Recording")
        XCTAssertEqual(titles.text("Recording", asset: named), "Recording")
        let imported = try history.saveRecording(samples: [0.1], source: .imported)
        XCTAssertEqual(titles.text("Recording", asset: imported), "Recording", "It came from a file called Recording")
        XCTAssertEqual(titles.text("Imported Recording", asset: recorded), "Imported Recording")
    }

    func testOnlyWhatPeopleReadIsTranslated() throws {
        let titles = try XCTUnwrap(RecordingTitle(language: "zh-Hant"))
        let recorded = try history.saveRecording(samples: [0.1], source: .meeting)
        var document = try history.createDocument(asset: recorded, title: "Recording", configuration: .init())
        document.words = [.init(start: 0, end: 1, text: "Hello.")]
        document.rebuildTurns()
        document = try history.updateDocument(document)
        let entry = try XCTUnwrap(history.meetings().first)
        XCTAssertEqual(entry.title, "Recording", "Commands report the saved title")
        XCTAssertEqual(entry.shownTitle, RecordingTitle.localized.text("Recording", asset: recorded))
        XCTAssertEqual(try history.transcriptReferences().map(\.title), ["Recording"])

        let shown = titles.text(document.title, asset: recorded)
        func export(_ format: TranscriptExport.Format, title: String?) throws -> String {
            String(decoding: try TranscriptExport.data(document, format: format, title: title), as: UTF8.self)
        }
        XCTAssertTrue(try export(.txt, title: shown).hasPrefix("錄音\n\n"))
        XCTAssertTrue(try export(.txt, title: nil).hasPrefix("Recording\n\n"))
        for format in [TranscriptExport.Format.json, .srt, .vtt] {
            XCTAssertEqual(try export(format, title: shown), try export(format, title: nil), "\(format) does not change")
        }
        XCTAssertEqual(try history.document(id: document.id)?.title, "Recording")
    }

    func testSearchFindsAnUnnamedRecordingByTheNameItShows() throws {
        let titles = try XCTUnwrap(RecordingTitle(language: "zh-Hant"))
        func recording(_ source: RecordingAsset.Source, at seconds: Double) throws -> RecordingAsset {
            try history.saveRecording(samples: [0.1], source: source, createdAt: Date(timeIntervalSince1970: seconds))
        }
        let untouched = try recording(.meeting, at: 100), transcribed = try recording(.meeting, at: 200)
        let dated = try recording(.meeting, at: 300), imported = try recording(.imported, at: 400)
        let named = try recording(.meeting, at: 500), orphan = try recording(.meeting, at: 600)
        _ = try history.createDocument(asset: transcribed, title: "Recording", configuration: .init())
        _ = try history.createDocument(asset: dated, title: "Recording · Oct 8, 2026 at 01:36", configuration: .init())
        _ = try history.renameRecording(id: named.id, title: "Weekly sync")
        let kept = try history.createDocument(asset: orphan, title: "Recording", configuration: .init(), createdAt: Date(timeIntervalSince1970: 600))
        try history.deleteRecording(id: orphan.id)
        func found(_ query: String) throws -> [String] { try history.meetings(query: query, titles: titles).map(\.recordID) }

        XCTAssertEqual(try found(" 錄音 "), [kept.id, imported.id, dated.id, transcribed.id, untouched.id])
        XCTAssertEqual(try found("匯入"), [imported.id])
        XCTAssertEqual(try found("Weekly"), [named.id])
        XCTAssertEqual(try found("沒有這個"), [])
        XCTAssertEqual(try found("").count, 6)
        XCTAssertEqual(try history.meetings(limit: 2, offset: 1, query: "錄音", titles: titles).map(\.recordID), [imported.id, dated.id])
    }
}
