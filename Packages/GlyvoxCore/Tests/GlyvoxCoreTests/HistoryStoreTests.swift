import GRDB
import XCTest
@testable import GlyvoxCore

final class HistoryStoreTests: XCTestCase {
    /// Merged: Home's first-run state, the period overview, SQL aggregates
    /// including uncounted rows (AD-077) and the streak rule.
    func testOverviewSummarisesPeriodAggregatesHomeFirstRunAndStreak() throws {
        XCTAssertEqual(HomeHistoryContent(loaded: false, available: true, hasDictations: false), .loading)
        XCTAssertEqual(HomeHistoryContent(loaded: true, available: true, hasDictations: false), .firstDictation)
        XCTAssertEqual(HomeHistoryContent(loaded: true, available: true, hasDictations: true), .metrics)
        // A failed read or a missing store is not a new user's first run.
        XCTAssertEqual(HomeHistoryContent(loaded: true, available: false, hasDictations: false), .unavailable)
        XCTAssertEqual(HomeHistoryContent(loaded: false, available: false, hasDictations: false), .unavailable)

        try overviewSummarisesPeriodLocally()
        try overviewAggregatesIncludeUncountedRowsAndKeepAppIdentity()

        // The streak survives until the day after the last active day.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-09-25T12:00:00Z")!
        let day = { (ago: Double) in now.addingTimeInterval(-ago * 86_400) }
        XCTAssertEqual(HistoryStore.streak([day(1), day(2), day(4)], now: now, calendar: calendar), 2)
        XCTAssertEqual(HistoryStore.streak([day(2), day(3)], now: now, calendar: calendar), 0)
        XCTAssertEqual(HistoryStore.streak([], now: now, calendar: calendar), 0)
    }

    /// AD-142: stage averages, weighted rates per 100 words, per-model rows
    /// named by their latest saved name, older unnamed rows, and the period.
    func testStageStatisticsAggregateStagesAndModels() throws {
        let store = try HistoryStore(inMemory: true)
        let now = ISO8601DateFormatter().date(from: "2026-11-01T12:00:00Z")!
        func save(_ words: String, ago: Double = 0, asr: String, asrMs: Int, seconds: Double, llm: String? = nil,
                  llmMs: Int = 0, speechName: String? = nil, refinementName: String? = nil) throws {
            try store.save(DictationRecord(
                createdAt: now.addingTimeInterval(-ago * 86_400), mode: "clean", family: "other",
                rawTranscript: words, refinedText: words, finalText: words, asrEngine: asr, llmEngine: llm,
                audioSeconds: seconds, asrMs: asrMs, llmMs: llmMs, inserted: true,
                speechModel: speechName, speechOnDevice: speechName.map { _ in true },
                refinementModel: refinementName, refinementOnDevice: refinementName.map { _ in false }))
        }
        let ten = Array(repeating: "word", count: 10).joined(separator: " ")
        let thirty = Array(repeating: "word", count: 30).joined(separator: " ")
        try save(ten, ago: 1, asr: "local-a", asrMs: 1_000, seconds: 4, llm: "cloud-x", llmMs: 2_000,
                 speechName: "Model A", refinementName: "Cloud X")
        try save(thirty, asr: "local-a", asrMs: 3_000, seconds: 12, speechName: "Model A renamed")
        // Saved before AD-142: no names, so the identifier stands in.
        try save(ten, asr: "legacy-b", asrMs: 500, seconds: 2)
        // Outside the last 7 days.
        try save(ten, ago: 30, asr: "old-c", asrMs: 9_000, seconds: 9, speechName: "Old")
        // A failed refinement attempt has time but no engine: not refinement.
        try save(ten, asr: "local-a", asrMs: 1_000, seconds: 4, llmMs: 5_000, speechName: "Model A renamed")

        let week = try store.stageStatistics(days: 7, now: now)
        XCTAssertEqual(week.speaking.dictations, 4)
        XCTAssertEqual(week.speaking.averageSeconds, 22.0 / 4, accuracy: 0.001)
        XCTAssertEqual(week.transcription.averageSeconds, 5.5 / 4, accuracy: 0.001)
        // Weighted: 5.5 s over 60 words.
        XCTAssertEqual(week.transcription.secondsPer100Words ?? 0, 5.5 / 60 * 100, accuracy: 0.001)
        XCTAssertEqual(week.refinement.dictations, 1)
        XCTAssertEqual(week.refinement.averageSeconds, 2, accuracy: 0.001)
        XCTAssertEqual(week.refinement.secondsPer100Words ?? 0, 20, accuracy: 0.001)

        XCTAssertEqual(week.speechModels.map(\.id), ["local-a", "legacy-b"])
        XCTAssertEqual(week.speechModels.map(\.name), ["Model A renamed", "legacy-b"])
        XCTAssertEqual(week.speechModels.map(\.onDevice), [true, nil])
        XCTAssertEqual(week.speechModels[0].stage.dictations, 3)
        XCTAssertEqual(week.speechModels[0].stage.secondsPer100Words ?? 0, 5.0 / 50 * 100, accuracy: 0.001)
        XCTAssertEqual(week.refinementModels.map(\.name), ["Cloud X"])
        XCTAssertEqual(week.refinementModels.first?.onDevice, false)

        XCTAssertEqual(try store.stageStatistics(now: now).speechModels.count, 3)
        XCTAssertTrue(try HistoryStore(inMemory: true).stageStatistics(now: now).isEmpty)
    }

    /// Launch asks this. A dictation that only reached the clipboard, or setup's own practice
    /// editor, is no proof that pasting into other apps works.
    func testDeliveredDictationCountsOnlyOtherApps() throws {
        let own = "com.example.own", notes = "com.apple.Notes"
        let cases: [(app: String?, inserted: Bool, succeeded: Bool?, expected: Bool)] = [
            (notes, true, nil, true), (notes, false, true, true), (notes, false, false, false), (notes, false, nil, false),
            (nil, true, true, false), (own, true, true, false),
        ]
        for item in cases {
            let store = try HistoryStore(inMemory: true)
            XCTAssertFalse(try store.hasDeliveredDictation(outside: own))
            var record = DictationRecord(appBundleId: item.app, mode: "clean", family: "document", rawTranscript: "a",
                                         refinedText: "a", finalText: "a", asrEngine: "test", audioSeconds: 1,
                                         asrMs: 1, llmMs: 0, inserted: item.inserted)
            record.outputSucceeded = item.succeeded
            _ = try store.save(record)
            XCTAssertEqual(try store.hasDeliveredDictation(outside: own), item.expected, "\(item)")
        }
    }

    /// Merged: save, search and delete, waveform record identity and complete
    /// delivered text, and the WAV header used for saved audio.
    func testSaveSearchDeleteWaveformIdentityAndWavHeader() throws {
        let store = try HistoryStore(inMemory: true)
        let record = DictationRecord(
            appBundleId: "com.apple.Notes", appName: "Notes", mode: "clean", family: "document",
            rawTranscript: "raw text about floze", refinedText: "Raw text about Floze.", finalText: "Raw text about Floze.",
            asrEngine: "test", audioSeconds: 1.2, asrMs: 10, llmMs: 20, inserted: true
        )
        let saved = try store.save(record)
        XCTAssertNotNil(saved.id)
        XCTAssertEqual(try store.count(), 1)
        XCTAssertEqual(try store.recent(query: "floze").count, 1)
        XCTAssertEqual(try store.recent(query: "nothing").count, 0)
        try store.delete(id: saved.id!)
        XCTAssertEqual(try store.count(), 0)

        try waveformKeepsRecordIdentityAndCompleteDeliveredText()

        let data = WAVEncoder.encode(samples: [0, 0.5, -0.5], sampleRate: 16_000)
        XCTAssertEqual(data.count, 44 + 6)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
    }

    /// The unverified-paste status is derived from existing columns, so it
    /// survives a save round trip and older rows keep their meaning.
    func testDeliveryStatusRoundTripsWithoutSchemaChange() throws {
        let store = try HistoryStore(inMemory: true)
        func saved(inserted: Bool, destination: TextOutputDestination?, succeeded: Bool?) throws -> TextDeliveryStatus {
            try store.save(DictationRecord(mode: "clean", family: "document", rawTranscript: "text", refinedText: "text",
                finalText: "text", asrEngine: "test", audioSeconds: 1, asrMs: 1, llmMs: 1, inserted: inserted,
                outputDestination: destination?.rawValue, outputSucceeded: succeeded))
            return try XCTUnwrap(store.recent(limit: 1).first).deliveryStatus
        }
        XCTAssertEqual(try saved(inserted: true, destination: .cursor, succeeded: true), .delivered)
        XCTAssertEqual(try saved(inserted: false, destination: .cursor, succeeded: true), .sentUnverified)
        XCTAssertEqual(try saved(inserted: false, destination: .cursor, succeeded: false), .notDelivered)
        XCTAssertEqual(try saved(inserted: false, destination: .script, succeeded: true), .delivered)
        XCTAssertEqual(try saved(inserted: false, destination: .script, succeeded: false), .notDelivered)
        XCTAssertEqual(try saved(inserted: true, destination: nil, succeeded: nil), .delivered)
        XCTAssertEqual(try saved(inserted: false, destination: nil, succeeded: nil), .notDelivered)
        // Statistics count every dictation whatever its delivery status.
        XCTAssertEqual(try store.overview().stats.dictations, 7)
    }

    private func overviewSummarisesPeriodLocally() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-09-25T12:00:00Z")!
        let store = try HistoryStore(inMemory: true)
        func save(daysAgo: Double, app: String?, text: String, seconds: Double) throws {
            try store.save(DictationRecord(
                createdAt: now.addingTimeInterval(-daysAgo * 86_400), appBundleId: app.map { "test.\($0)" }, appName: app,
                mode: "clean", family: "document", rawTranscript: text, refinedText: text, finalText: text,
                asrEngine: "test", audioSeconds: seconds, asrMs: 1, llmMs: 1, inserted: true
            ))
        }
        try save(daysAgo: 10, app: "Mail", text: "one two three four five six", seconds: 3)
        try save(daysAgo: 2, app: "Slack", text: "one two", seconds: 1.5)
        try save(daysAgo: 1, app: "Slack", text: "one two three four", seconds: 3)
        try save(daysAgo: 0.1, app: "Notes", text: "one two three", seconds: 1.8)
        try save(daysAgo: 0, app: nil, text: "one", seconds: 0.5)

        let week = try store.overview(days: 7, now: now, calendar: calendar, pulseLimit: 3, appLimit: 2)
        XCTAssertEqual(week.stats.dictations, 4)
        XCTAssertEqual(week.stats.words, 10)
        XCTAssertEqual(week.pulses.map(\.words), [4, 3, 1], "latest pulses, oldest first")
        XCTAssertEqual(week.pulses.first?.wordsPerMinute, 80)
        XCTAssertEqual(week.pulses.last?.wordsPerMinute, 0, "sub-second audio has no rate")
        XCTAssertEqual(week.topApps.map(\.name), ["Slack", "Notes"])
        XCTAssertEqual(week.topApps.first?.words, 6)
        XCTAssertEqual(week.topApps.first?.bundleId, "test.Slack")
        XCTAssertEqual(week.streakDays, 3)
        XCTAssertEqual(week.activeDays, 3)
        XCTAssertEqual(week.longestWords, 4)

        let all = try store.overview(now: now, calendar: calendar)
        XCTAssertEqual(all.stats.dictations, 5)
        XCTAssertEqual(all.longestWords, 6)
        XCTAssertEqual(all.streakDays, week.streakDays, "streak ignores the period")
        XCTAssertEqual(try HistoryStore(inMemory: true).overview(now: now, calendar: calendar), .empty)
    }

    /// AD-077: the overview aggregates in SQL. Rows without a stored count
    /// (written by an older version) still count from their text, in totals,
    /// app shares and the longest dictation; an app keeps its earliest name.
    private func overviewAggregatesIncludeUncountedRowsAndKeepAppIdentity() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-09-25T12:00:00Z")!
        let store = try HistoryStore(inMemory: true)
        func save(hoursAgo: Double, bundle: String?, name: String?, text: String) throws {
            try store.save(DictationRecord(createdAt: now.addingTimeInterval(-hoursAgo * 3600), appBundleId: bundle,
                appName: name, mode: "clean", family: "document", rawTranscript: text, refinedText: text,
                finalText: text, asrEngine: "test", audioSeconds: 6, asrMs: 1, llmMs: 1, inserted: true))
        }
        try save(hoursAgo: 30, bundle: "test.mail", name: "Mail", text: "one two")
        try save(hoursAgo: 20, bundle: "test.mail", name: "Mail Renamed", text: "one two three")
        try save(hoursAgo: 10, bundle: nil, name: "Notes", text: "one")
        try save(hoursAgo: 2, bundle: nil, name: nil, text: "one two")
        // An older version's row: no stored count, so its text is counted.
        let long = "one two three four five six seven"
        try store.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO dictation (createdAt, appBundleId, appName, mode, family, rawTranscript, refinedText,
                                       finalText, asrEngine, audioSeconds, asrMs, llmMs, inserted)
                VALUES (?, 'test.mail', 'Mail', 'clean', 'document', ?, ?, ?, 'old', 6, 1, 1, 1)
                """, arguments: [now.addingTimeInterval(-3600), long, long, long])
        }

        let all = try store.overview(now: now, calendar: calendar, pulseLimit: 2, appLimit: 5)
        XCTAssertEqual(all.stats, HistoryStore.Stats(dictations: 5, words: 15, audioSeconds: 30, apps: 2, hasTypedCharacters: false),
                       "The older row still waits to be counted for the time saved")
        XCTAssertEqual(all.longestWords, 7, "The uncounted row is the longest")
        XCTAssertEqual(all.topApps.map(\.name), ["Mail", "Notes"], "Earliest name; unnamed rows have no share")
        XCTAssertEqual(all.topApps.map(\.words), [12, 1])
        XCTAssertEqual(all.topApps.first?.bundleId, "test.mail")
        XCTAssertEqual(all.pulses.map(\.finalText), ["one two", long], "Latest pulses, oldest first")
        XCTAssertEqual(all.pulses.map(\.words), [2, 7])
        XCTAssertEqual(all.activeDays, 2)
        XCTAssertEqual(all.streakDays, 2)

        let today = try store.overview(days: 1, now: now, calendar: calendar, calendarDay: true)
        XCTAssertEqual(today.stats.dictations, 3, "Today starts at midnight in the calendar's time zone")
        XCTAssertEqual(today.stats.words, 10)
        XCTAssertEqual(today.activeDays, 1)
        XCTAssertEqual(try store.overview(now: now, calendar: calendar, pulseLimit: 0).pulses, [])
    }

    private func waveformKeepsRecordIdentityAndCompleteDeliveredText() throws {
        let store = try HistoryStore(inMemory: true)
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let texts = ["First dictation.", String(repeating: "保留完整文字 🎙️\n", count: 300), "Final dictation."]
        let saved = try texts.map { text in
            try store.save(DictationRecord(createdAt: date, appName: "Notes", mode: "Clean", family: "document",
                rawTranscript: "unrefined source", refinedText: "before final processing", finalText: text,
                asrEngine: "test", audioSeconds: 3, asrMs: 1, llmMs: 1, inserted: true))
        }

        let overview = try store.overview(now: date, pulseLimit: 2)
        XCTAssertEqual(overview.pulses.map(\.id), saved.suffix(2).compactMap(\.id),
                       "Equal timestamps must still identify distinct, consistently ordered bars")
        XCTAssertEqual(overview.pulses.map(\.finalText), Array(texts.suffix(2)),
                       "The hero shows complete delivered text, not raw or intermediate refinement")
        try store.delete(id: XCTUnwrap(saved[1].id))
        let refreshed = try store.overview(now: date, pulseLimit: 2)
        XCTAssertEqual(refreshed.pulses.map(\.id), [saved[0], saved[2]].compactMap(\.id))
        XCTAssertEqual(refreshed.pulses.last?.finalText, texts.last)
        try store.deleteAll()
        XCTAssertEqual(try store.overview(now: date), .empty)
    }

    // MARK: - AD-072 stored word counts

    private func dictation(_ text: String, app: String? = "com.example.editor", date: Date = Date()) -> DictationRecord {
        DictationRecord(createdAt: date, appBundleId: app, appName: app.map { _ in "Editor" }, mode: "clean",
                        family: "document", rawTranscript: text, refinedText: text, finalText: text,
                        asrEngine: "test", audioSeconds: 6, asrMs: 1, llmMs: 1, inserted: true)
    }

    /// Merged: totals come from counts stored at save time and equal per-row
    /// counting; uncounted rows are counted and backfilled on open; a database
    /// from before `v7-word-count` gains the column and its counts.
    func testWordCountsAreStoredBackfilledAndMigrated() throws {
        let store = try HistoryStore(inMemory: true)
        let now = Date()
        let texts = ["Ship the build today.", "會議改到星期四下午", "Mixed 中文 and English words 123", ""]
        for (index, text) in texts.enumerated() {
            let saved = try store.save(dictation(text, app: index == 3 ? nil : "app.\(index % 2)",
                                                 date: now.addingTimeInterval(-Double(index) * 2 * 86_400)))
            XCTAssertEqual(saved.wordCount, DictationPipeline.approximateWordCount(text))
        }
        let expected = texts.map(DictationPipeline.approximateWordCount)
        XCTAssertEqual(try store.totalWords(), expected.reduce(0, +))
        let all = try store.stats(now: now)
        XCTAssertEqual(all, HistoryStore.Stats(dictations: 4, words: expected.reduce(0, +), audioSeconds: 24, apps: 2,
                                               chineseCharacters: 11, japaneseCharacters: 0))
        // The period filter is the same as before: the last `days` days from now.
        let recent = try store.stats(days: 3, now: now)
        XCTAssertEqual(recent.dictations, 2)
        XCTAssertEqual(recent.words, expected[0] + expected[1])
        XCTAssertEqual(try store.overview(now: now).stats, all)
        XCTAssertEqual(try store.recent(limit: 4).map(\.wordCount), expected.map(Optional.some))

        try uncountedRowsAreCountedAndBackfilledOnOpen()
        try wordCountMigrationBackfillsExistingHistory()
    }

    /// Rows written without a count (by an older version, or before migration)
    /// are still counted from their text, then backfilled when the store opens.
    private func uncountedRowsAreCountedAndBackfilledOnOpen() throws {
        let directory = TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = "Four words right here"
        do {
            let store = try HistoryStore(directory: directory)
            try store.save(dictation(text))
            try store.save(dictation("two words"))
            // An older app version inserts rows without the new column.
            try store.dbQueue.write { db in
                try db.execute(sql: """
                    INSERT INTO dictation (createdAt, mode, family, rawTranscript, refinedText, finalText,
                                           asrEngine, audioSeconds, asrMs, llmMs, inserted)
                    VALUES (?, 'clean', 'document', ?, ?, ?, 'old', 1, 1, 1, 1)
                    """, arguments: [Date(), text, text, text])
            }
            XCTAssertEqual(try store.totalWords(), 10, "Uncounted rows are counted from their text")
            XCTAssertEqual(try store.stats().words, 10)
            try store.close()
        }
        let reopened = try HistoryStore(directory: directory)
        let uncounted = try reopened.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation WHERE wordCount IS NULL")
        }
        XCTAssertEqual(uncounted, 0)
        XCTAssertEqual(try reopened.totalWords(), 10)
        try reopened.close()
    }

    /// AD-293: Chinese and Japanese characters are told apart sentence by sentence,
    /// stay within the word count, and are typed at their own speeds.
    func testTimeSavedTypesEachScriptAtItsOwnSpeed() throws {
        let cases: [(text: String, words: Int, chinese: Int, japanese: Int)] = [
            ("會議改到星期四下午", 9, 9, 0),
            ("会議を木曜日の午後に変更します。", 15, 0, 15),
            ("請把 API 文件更新到 v2", 9, 7, 0),
            // A long text in both languages is never judged as a whole.
            ("今天開會討論預算。会議は午後三時からです。\n東京でも確認します", 28, 8, 20),
            ("今天開會討論預算\n会議は午後三時からです", 19, 8, 11),
            ("Ship the build today.", 4, 0, 0),
            ("회의를 목요일로 옮겼어요", 3, 0, 0),
            ("Reunión el jueves", 3, 0, 0),
            // The middle dot in a Chinese name is not kana.
            ("卡爾・馬克思", 6, 6, 0),
            ("・", 1, 0, 0),
            // Half-width katakana mark Japanese but count as words.
            ("ｶﾒﾗを確認", 4, 0, 3),
            ("", 0, 0, 0),
        ]
        for item in cases {
            XCTAssertEqual(ApproximateWordCount.of(item.text), item.words, item.text)
            let typed = ApproximateWordCount.typedCharacters(in: item.text)
            XCTAssertEqual(typed.chinese, item.chinese, item.text)
            XCTAssertEqual(typed.japanese, item.japanese, item.text)
            XCTAssertLessThanOrEqual(typed.chinese + typed.japanese, item.words, item.text)
        }

        // Ten minutes of typing each, less a minute of speech.
        let texts = [String(repeating: "字", count: 600), String(repeating: "かな", count: 450),
                     String(repeating: "word ", count: 400), String(repeating: "단어 ", count: 400)]
        let all = try HistoryStore(inMemory: true)
        for text in texts {
            let store = try HistoryStore(inMemory: true)
            for store in [store, all] {
                var record = dictation(text)
                record.audioSeconds = 60
                try store.save(record)
            }
            XCTAssertEqual(try store.stats().minutesSaved, 9, String(text.prefix(4)))
        }
        XCTAssertEqual(try all.stats().minutesSaved, 36)
        XCTAssertEqual(try all.overview().stats, try all.stats())
        XCTAssertEqual(HistoryStore.Overview.empty.stats.minutesSaved, 0)
        // Speaking slower than typing saves nothing.
        XCTAssertEqual(HistoryStore.Stats(dictations: 1, words: 40, audioSeconds: 600, apps: 1).minutesSaved, 0)
    }

    /// AD-293: opening a history from before `v12-typed-characters` reads no
    /// transcript. The time saved stays unknown until a period's rows are counted,
    /// and rows an older version writes later are counted the same way.
    func testOlderDictationsAreCountedInTheBackground() async throws {
        let directory = TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let old = String(repeating: "字", count: 120)
        do {
            let store = try HistoryStore(directory: directory)
            for _ in 0..<5 { try store.save(dictation(old, date: now.addingTimeInterval(-30 * 86_400))) }
            try await store.dbQueue.write { db in
                try db.execute(sql: """
                    DROP INDEX dictation_untyped;
                    ALTER TABLE dictation DROP COLUMN chineseCharacters;
                    ALTER TABLE dictation DROP COLUMN japaneseCharacters;
                    DELETE FROM grdb_migrations WHERE identifier = 'v12-typed-characters';
                    """)
            }
            try store.close()
        }
        let store = try HistoryStore(directory: directory)
        func uncounted() throws -> Int? {
            try store.dbQueue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM dictation WHERE chineseCharacters IS NULL") }
        }
        XCTAssertEqual(try uncounted(), 5, "Opening must leave the counting to the background")
        try store.save(dictation(old, date: now))
        XCTAssertNil(try store.stats(now: now).minutesSaved)
        XCTAssertNil(try store.overview(now: now).stats.minutesSaved)
        XCTAssertEqual(try store.stats(now: now).words, 720, "Other totals do not wait")
        // A period whose rows are all counted is already right.
        XCTAssertEqual(try store.stats(days: 7, now: now).minutesSaved, 1)

        // Stopping halfway, as quitting does, keeps the rest for the next launch.
        let cancelled = Task { try await store.countTypedCharacters(batchSize: 1, pause: .seconds(60)) }
        while try uncounted() == 5 { await Task.yield() }
        cancelled.cancel()
        _ = await cancelled.result
        XCTAssertEqual(try uncounted(), 4)
        XCTAssertNil(try store.stats(now: now).minutesSaved)

        try await store.countTypedCharacters(batchSize: 2, pause: .zero)
        XCTAssertEqual(try uncounted(), 0)
        // 720 characters take 12 minutes; six dictations of six seconds.
        XCTAssertEqual(try store.stats(now: now).minutesSaved, 11)
        XCTAssertEqual(try store.overview(now: now).stats, try store.stats(now: now))

        // An older app version stores a word count but not the new columns.
        try await store.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO dictation (createdAt, mode, family, rawTranscript, refinedText, finalText,
                                       asrEngine, audioSeconds, asrMs, llmMs, inserted, wordCount)
                VALUES (?, 'clean', 'document', ?, ?, ?, 'old', 6, 1, 1, 1, 120)
                """, arguments: [now, old, old, old])
        }
        XCTAssertNil(try store.stats(now: now).minutesSaved)
        try await store.countTypedCharacters(pause: .zero)
        XCTAssertEqual(try store.stats(now: now).minutesSaved, 13)

        // Deleted dictations leave the total.
        let ids = try store.recent().compactMap(\.id)
        for id in ids.prefix(5) { try store.delete(id: id) }
        XCTAssertEqual(try store.stats(now: now).chineseCharacters, 240)
        XCTAssertEqual(try store.stats(now: now).minutesSaved, 3)
        try store.close()
    }

    /// A database from before `v7-word-count` gains the column and its counts.
    private func wordCountMigrationBackfillsExistingHistory() throws {
        let directory = TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let store = try HistoryStore(directory: directory)
            for text in ["one", "one two", "會議"] { try store.save(dictation(text)) }
            // Return the schema to v6: no column, index or migration record.
            try store.dbQueue.write { db in
                try db.execute(sql: """
                    DROP INDEX dictation_uncounted;
                    ALTER TABLE dictation DROP COLUMN wordCount;
                    DELETE FROM grdb_migrations WHERE identifier = 'v7-word-count';
                    """)
            }
            try store.close()
        }
        let migrated = try HistoryStore(directory: directory)
        XCTAssertEqual(try migrated.recent().map(\.wordCount).sorted { ($0 ?? 0) < ($1 ?? 0) }, [1, 2, 2])
        XCTAssertEqual(try migrated.totalWords(), 5)
        try migrated.close()
    }
}
