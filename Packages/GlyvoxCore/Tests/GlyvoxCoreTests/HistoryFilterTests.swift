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
}
