import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-072: per-dictation history maintenance must not scale with history size.
/// Opt-in (`GLYVOX_BENCHMARK=1`, or `TEST_RUNNER_GLYVOX_BENCHMARK=1` through
/// xcodebuild) because it writes thousands of WAV sidecars. Results go to
/// `GLYVOX_BENCHMARK_OUTPUT` when set, and always to the test log.
@MainActor
final class HistoryMaintenanceBenchmarkTests: XCTestCase {
    private static let sentence = "Please move the quarterly review to Thursday afternoon and send the agenda to the design team before lunch "

    func testPerDictationMaintenanceWithLargeHistory() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GLYVOX_BENCHMARK"] == "1" else { throw XCTSkip("Opt-in history maintenance benchmark") }
        let count = Int(environment["GLYVOX_BENCHMARK_HISTORY_COUNT"] ?? "") ?? 2000
        let suite = "glyvox.benchmark.\(UUID().uuidString)"
        let directory = TestScratch.directory.appendingPathComponent(suite, isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            TestScratch.removeDefaults(suite)
        }
        let store = try HistoryStore(directory: directory)
        let samples = [Float](repeating: 0.01, count: 4_000)
        let now = Date()
        for index in 0..<count {
            let text = String(repeating: Self.sentence, count: 1 + index % 4)
            _ = try store.save(record(text: text, date: now.addingTimeInterval(Double(index - count) * 60)), samples: samples)
        }

        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.audioRetention = .month
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
            profiles: ProfileStore(directory: directory), history: store, historyDirectory: directory,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }))

        // The pipeline's own save path: what every delivered dictation runs.
        var saveMs: [Double] = []
        for _ in 0..<15 {
            pipeline.unsavedHistory.append(.init(record(text: Self.sentence, date: Date()), samples: samples))
            let started = ContinuousClock.now
            await pipeline.retryHistorySave()
            saveMs.append(Self.milliseconds(ContinuousClock.now - started))
            XCTAssertNil(pipeline.historyStorageError)
        }
        // The sidebar total refreshed after every save.
        var wordsMs: [Double] = []
        var words = 0
        for _ in 0..<15 {
            let started = ContinuousClock.now
            words = try store.stats().words
            wordsMs.append(Self.milliseconds(ContinuousClock.now - started))
        }
        // The full reconciliation, still run at launch, hourly and on retention changes.
        var pruneMs: [Double] = []
        for _ in 0..<3 {
            let started = ContinuousClock.now
            try store.pruneAudio(olderThan: AudioRetention.month.cutoff())
            pruneMs.append(Self.milliseconds(ContinuousClock.now - started))
        }
        let rows = count + 15
        let expected = try store.recent(limit: rows).reduce(0) { $0 + DictationPipeline.approximateWordCount($1.finalText) }
        XCTAssertEqual(words, expected)

        let result: [String: Any] = [
            "historyCount": rows,
            "pipelineSaveMedianMs": Self.median(saveMs), "pipelineSaveMaxMs": saveMs.max() ?? 0,
            "wordTotalMedianMs": Self.median(wordsMs), "wordTotalMaxMs": wordsMs.max() ?? 0,
            "fullPruneMedianMs": Self.median(pruneMs),
            "words": words,
        ]
        let json = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        print("HISTORY_BENCHMARK " + String(decoding: json, as: UTF8.self))
        if let output = environment["GLYVOX_BENCHMARK_OUTPUT"] {
            try json.write(to: URL(fileURLWithPath: output))
        }
    }

    /// AD-293: the first launch after the update opens a large history without
    /// reading it; the counting that follows runs in the background.
    func testFirstOpenAndBackgroundCountingWithLargeHistory() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GLYVOX_BENCHMARK"] == "1" else { throw XCTSkip("Opt-in history maintenance benchmark") }
        let count = Int(environment["GLYVOX_BENCHMARK_HISTORY_COUNT"] ?? "") ?? 2000
        let directory = TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = String(repeating: "請把會議改到星期四下午，然後通知設計團隊。", count: 8)
        do {
            let store = try HistoryStore(directory: directory)
            try await store.dbQueue.write { db in
                for _ in 0..<count {
                    var row = DictationRecord(mode: "clean", family: "document", rawTranscript: text, refinedText: text, finalText: text,
                                              asrEngine: "benchmark", audioSeconds: 6, asrMs: 1, llmMs: 0, inserted: true)
                    row.wordCount = 160
                    try row.insert(db)
                }
                try db.execute(sql: """
                    DROP INDEX dictation_untyped;
                    ALTER TABLE dictation DROP COLUMN chineseCharacters;
                    ALTER TABLE dictation DROP COLUMN japaneseCharacters;
                    DELETE FROM grdb_migrations WHERE identifier = 'v12-typed-characters';
                    """)
            }
            try store.close()
        }
        var started = ContinuousClock.now
        let store = try HistoryStore(directory: directory)
        let openMs = Self.milliseconds(ContinuousClock.now - started)
        started = .now
        let counting = Task { try await store.countTypedCharacters() }
        var slowestSaveMs = 0.0
        for _ in 0..<15 {
            let saved = ContinuousClock.now
            try store.save(record(text: Self.sentence, date: Date()))
            slowestSaveMs = max(slowestSaveMs, Self.milliseconds(ContinuousClock.now - saved))
            try await Task.sleep(for: .milliseconds(5))
        }
        try await counting.value
        let countMs = Self.milliseconds(ContinuousClock.now - started)
        XCTAssertNotNil(try store.stats().minutesSaved)
        try store.close()
        started = .now
        let reopened = try HistoryStore(directory: directory)
        let reopenMs = Self.milliseconds(ContinuousClock.now - started)
        try reopened.close()
        let result = ["historyCount": Double(count), "firstOpenMs": openMs, "laterOpenMs": reopenMs,
                      "backgroundCountMs": countMs, "slowestSaveDuringCountMs": slowestSaveMs]
        print("HISTORY_COUNT_BENCHMARK " + String(decoding: try JSONSerialization.data(withJSONObject: result, options: .sortedKeys), as: UTF8.self))
    }

    /// AD-395: a search without a result compares every text. `LIKE` on the same rows is the measure.
    func testSearchWithLargeHistory() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GLYVOX_BENCHMARK"] == "1" else { throw XCTSkip("Opt-in history maintenance benchmark") }
        let count = Int(environment["GLYVOX_BENCHMARK_HISTORY_COUNT"] ?? "") ?? 2000
        let cases = [("English", Self.sentence, "xylophone"),
                     ("Chinese", "請把會議改到星期四下午，然後通知設計團隊。", "預算表"),
                     ("German", "Bitte sage dem Team, dass wir uns in der Hauptstraße treffen. ", "Rechnung"),
                     ("Hindi", "कृपया टीम को बता दें कि समीक्षा गुरुवार को होगी। ", "बजट")]
        var result: [String: Double] = ["historyCount": Double(count)]
        for (name, sentence, query) in cases {
            for length in [160, 1_000] {
                let store = try HistoryStore(inMemory: true)
                let text = String(repeating: sentence, count: length / sentence.count + 1)
                try await store.dbQueue.write { db in
                    for _ in 0..<count {
                        var row = DictationRecord(mode: "clean", family: "document", rawTranscript: text, refinedText: text, finalText: text,
                                                  asrEngine: "benchmark", audioSeconds: 6, asrMs: 1, llmMs: 0, inserted: true)
                        try row.insert(db)
                    }
                }
                var searchMs: [Double] = [], likeMs: [Double] = []
                for _ in 0..<3 {
                    var started = ContinuousClock.now
                    XCTAssertTrue(try store.recent(query: query).isEmpty)
                    searchMs.append(Self.milliseconds(ContinuousClock.now - started))
                    started = .now
                    let matches = try await store.dbQueue.read { db in
                        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation WHERE rawTranscript LIKE ? OR finalText LIKE ? OR appName LIKE ?",
                                         arguments: ["%\(query)%", "%\(query)%", "%\(query)%"])
                    }
                    likeMs.append(Self.milliseconds(ContinuousClock.now - started))
                    XCTAssertEqual(matches, 0)
                }
                result["\(name)-\(length)-searchMs"] = Self.median(searchMs)
                result["\(name)-\(length)-likeMs"] = Self.median(likeMs)
                try store.close()
            }
        }
        print("HISTORY_SEARCH_BENCHMARK " + String(decoding: try JSONSerialization.data(withJSONObject: result, options: .sortedKeys), as: UTF8.self))
    }

    private func record(text: String, date: Date) -> DictationRecord {
        DictationRecord(createdAt: date, appBundleId: "com.example.editor", appName: "Editor", mode: "clean",
                        family: "document", rawTranscript: text, refinedText: text, finalText: text,
                        asrEngine: "benchmark", audioSeconds: 0.25, asrMs: 1, llmMs: 0, inserted: true)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }
}
