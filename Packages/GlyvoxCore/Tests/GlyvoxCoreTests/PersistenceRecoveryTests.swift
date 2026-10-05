import XCTest
@testable import GlyvoxCore

@MainActor
final class PersistenceRecoveryTests: XCTestCase {
    func testUnsavedDictionaryDraftCanBeRetriedAfterStorageRecovery() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("blocking file".utf8).write(to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictionaryStore(directory: folder)
        store.add(DictionaryEntry(term: "Glyvox"))
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(store.entries.count, 1, "Unsaved work stays available")
        try FileManager.default.removeItem(at: folder)
        store.retrySave()
        XCTAssertNil(store.persistenceError)
        XCTAssertEqual(DictionaryStore(directory: folder).entries.first?.term, "Glyvox")
    }

    func testUnsavedProfileDraftSurvivesAndRetries() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("blocking file".utf8).write(to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(directory: folder)
        store.setBaseRules("A custom draft")
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(store.baseRules, "A custom draft")
        try FileManager.default.removeItem(at: folder)
        store.retrySave()
        XCTAssertNil(store.persistenceError)
        XCTAssertEqual(ProfileStore(directory: folder).baseRules, "A custom draft")
    }

    func testAliasRemovalPreservesSiblingsAndCanBeUndone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictionaryStore(directory: folder)
        let entry = DictionaryEntry(term: "Glyvox", aliases: ["gly vox", "glee vox"])
        store.add(entry)
        store.removeAlias("gly vox", from: entry.id)
        XCTAssertEqual(DictionaryStore(directory: folder).entries.first?.aliases, ["glee vox"])
        store.restore(entry)
        XCTAssertEqual(store.entries.first?.aliases, entry.aliases)
    }

    func testHistoryPaginationHasNoGapsWithEqualTimestamps() throws {
        let store = try HistoryStore(inMemory: true)
        let date = Date()
        for i in 0..<305 { _ = try store.save(record(String(i), at: date)) }
        let first = try store.recent(limit: 200)
        let next = try store.recent(limit: 200, offset: 200)
        XCTAssertEqual(first.count, 200)
        XCTAssertEqual(next.count, 105)
        XCTAssertEqual(Set((first + next).compactMap(\.id)).count, 305)
        XCTAssertEqual(try store.recent(limit: 200, offset: 400), [])
    }

    func testCalendarTodayExcludesYesterdayAcrossDST() throws {
        let store = try HistoryStore(inMemory: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = ISO8601DateFormatter().date(from: "2026-03-08T18:00:00Z")!
        let start = calendar.startOfDay(for: now)
        _ = try store.save(record("yesterday", at: start.addingTimeInterval(-1)))
        _ = try store.save(record("today", at: start))
        let overview = try store.overview(days: 1, now: now, calendar: calendar, calendarDay: true)
        XCTAssertEqual(overview.stats.dictations, 1)
    }

    func testRecordingCeilingAppliesToEveryProviderWithoutLimitingImportedAudio() {
        for kind in ASRProviderKind.allCases {
            XCTAssertEqual(SpeechInputLimits.maximumRecordingSeconds(for: kind), 600, "\(kind)")
            XCTAssertEqual(SpeechInputLimits.recordingSeconds(1800, for: kind), 600, "\(kind)")
            XCTAssertEqual(SpeechInputLimits.recordingSeconds(300, for: kind), 300, "\(kind)")
            XCTAssertEqual(SpeechInputLimits.recordingSeconds(0, for: kind), 10, "\(kind)")
            XCTAssertNoThrow(try SpeechInputLimits.validate(sampleCount: 11_200_000, for: kind), "\(kind)")
        }
        XCTAssertThrowsError(try SpeechInputLimits.validate(sampleCount: 12_000_001, for: .groq))
    }

    private func record(_ text: String, at date: Date) -> DictationRecord {
        DictationRecord(createdAt: date, mode: "Clean", family: "general", rawTranscript: text,
            refinedText: text, finalText: text, asrEngine: "test", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: false)
    }
}
