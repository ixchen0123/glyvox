import XCTest
@testable import GlyvoxCore

final class HistoryFilterTests: XCTestCase {
    func testFiltersCountAndPageTogether() throws {
        let history = try HistoryStore(inMemory: true)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func add(_ index: Int, _ text: String, app: String, bundle: String, raw: String? = nil) throws -> Int64 {
            try XCTUnwrap(try history.save(DictationRecord(createdAt: start.addingTimeInterval(Double(index) * 60),
                appBundleId: bundle, appName: app, mode: "Clean", family: "other", rawTranscript: raw ?? text,
                refinedText: text, finalText: text, asrEngine: "fixture", audioSeconds: 1, asrMs: 1, llmMs: 1,
                inserted: true)).id)
        }
        let first = try add(0, "send 100% today", app: "Mail", bundle: "com.apple.mail")
        let second = try add(1, "send 1000 today", app: "Notes", bundle: "com.apple.Notes")
        let third = try add(2, "plain", app: "Notes", bundle: "com.apple.Notes", raw: "um plain")

        let all = try history.dictations(DictationFilter(), limit: 2)
        XCTAssertEqual(all.total, 3)
        XCTAssertEqual(all.records.map(\.id), [third, second])
        XCTAssertEqual(try history.dictations(DictationFilter(), limit: 2, offset: 2).records.map(\.id), [first])

        func ids(_ filter: DictationFilter) throws -> [Int64?] { try history.dictations(filter).records.map(\.id) }
        XCTAssertEqual(try ids(.init(query: "100%")), [first], "A percent sign is text")
        XCTAssertEqual(try ids(.init(query: "UM PLAIN")), [third], "The raw transcript counts")
        XCTAssertEqual(try ids(.init(app: "notes")), [third, second])
        XCTAssertEqual(try ids(.init(app: "com.apple.mail")), [first])
        XCTAssertEqual(try ids(.init(app: "Note")), [], "An app is matched whole")
        XCTAssertEqual(try ids(.init(since: start.addingTimeInterval(60), until: start.addingTimeInterval(120))), [second])
        XCTAssertEqual(try ids(.init(withAudio: true)), [])
        XCTAssertEqual(try history.dictation(id: second)?.finalText, "send 1000 today")
        XCTAssertNil(try history.dictation(id: 999))
    }

    func testFindsTranscriptsByTitleRecordingAndVersion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-library-\(UUID())")
        let history = try HistoryStore(directory: root)
        defer { try? history.close(); try? FileManager.default.removeItem(at: root) }
        let samples = [Float](repeating: 0.1, count: 1_600)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func recording(_ offset: Double, source: RecordingAsset.Source = .imported) throws -> RecordingAsset {
            try history.saveRecording(samples: samples, source: source, createdAt: start.addingTimeInterval(offset))
        }
        let plain = try recording(0)
        _ = try recording(1, source: .dictation)
        let named = try recording(2)
        let first = try history.createDocument(asset: named, title: "Budget 50%", configuration: MediaConfiguration())
        let old = try recording(3)
        _ = try history.createDocument(asset: old, title: "Recording · May 1", configuration: MediaConfiguration())

        let all = try history.transcripts(limit: 2)
        XCTAssertEqual(all.total, 3, "A dictation's audio is not in the library")
        XCTAssertEqual(all.entries.map(\.recordID), [old.id, named.id])
        XCTAssertEqual(try history.transcripts(limit: 2, offset: 2).entries.map(\.recordID), [plain.id])
        XCTAssertEqual(try history.transcripts(titled: "budget 50%").entries.map(\.recordID), [named.id])
        XCTAssertEqual(try history.transcripts(titled: "0%x").total, 0)
        // The query and the card agree on every title.
        XCTAssertEqual(try history.transcriptReferences().map(\.title), try history.transcripts().entries.map(\.title))

        XCTAssertEqual(try history.transcript(id: named.id)?.documents.map(\.id), [first.id])
        XCTAssertEqual(try history.transcript(id: first.id)?.recordID, named.id)
        try history.deleteRecording(id: named.id)
        XCTAssertEqual(try history.transcript(id: first.id)?.recordID, first.id, "A transcript outlives its audio")
        XCTAssertNil(try history.transcript(id: "missing"))
    }
}
