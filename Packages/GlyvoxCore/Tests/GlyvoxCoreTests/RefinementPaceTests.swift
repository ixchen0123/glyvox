import XCTest
@testable import GlyvoxCore

/// AD-470: a dictation that the system model clearly cannot refine in time is not sent. Only what this
/// device refined before may say so.
final class RefinementPaceTests: XCTestCase {
    private func request(_ text: String, profile: UUID = RefinementProfile.cleanID, selection: String? = nil) throws -> RefineRequest {
        let profile = try XCTUnwrap(RefinementProfile.defaults.first { $0.id == profile })
        return RefineRequest(transcript: text, profile: profile, context: AppContext(selectedText: selection), family: .general, dictionary: [])
    }

    func testTheTimeComesFromDictationsLongEnoughToTell() {
        func seconds(_ length: Int, _ samples: (Int, Double)...) -> Double? {
            RefinementPace(samples: samples.map { .init(written: $0.0, seconds: $0.1) }).seconds(for: length)
        }
        XCTAssertNil(seconds(900))
        XCTAssertNil(seconds(900, (90, 1), (90, 1), (90, 1)), "How much of it was spent before writing is unknown")
        XCTAssertNil(seconds(3_000, (600, 3), (600, 3), (90, 1)), "Two are too few")
        XCTAssertEqual(try XCTUnwrap(seconds(3_000, (600, 9), (600, 3), (600, 30), (90, 1))), 11, accuracy: 0.001, "300 a second after the first one; of three, the fastest")
        XCTAssertEqual(try XCTUnwrap(seconds(3_000, (600, 30), (600, 2), (600, 30), (600, 3), (90, 1))), 11, accuracy: 0.001, "One that was faster than usual is not enough")
        XCTAssertEqual(try XCTUnwrap(seconds(6_000, (600, 3), (600, 3), (600, 3), (90, 1))), 21, accuracy: 0.001)
        XCTAssertNil(seconds(6_001, (600, 3), (600, 3), (600, 3), (90, 1)), "Too short to tell about ten times as much")
        let slower = Array(repeating: (600, 9.0), count: 20), newer = Array(repeating: (600, 3.0), count: 3)
        let pace = RefinementPace(samples: (newer + slower + [(90, 1)]).map { .init(written: $0.0, seconds: $0.1) })
        XCTAssertEqual(try XCTUnwrap(pace.seconds(for: 3_000)), 11, accuracy: 0.001, "Three since the system model became faster")
    }

    /// Nobody whose words were refined in time may lose that. Long texts in nine languages, every twelfth of 311
    /// by length, as Apple Intelligence took them on one Mac: thirds of a token said, written, and the seconds.
    func testWhoeverWasRefinedInTimeStillIs() async throws {
        let measured: [(said: Int, written: Int, seconds: Double)] = [
            (506, 453, 2.4), (732, 732, 3.5), (755, 458, 2.9), (795, 795, 3.3), (846, 685, 3.4), (950, 950, 4.6), (978, 951, 3.9),
            (1_005, 986, 4.3), (1_045, 1_045, 4.4), (1_098, 1_098, 4.7), (1_129, 1_001, 4.6), (1_290, 2_393, 9.3), (1_422, 1_362, 5.7),
            (1_466, 1_467, 6.1), (1_490, 1_485, 6.8), (1_519, 1_520, 6.7), (1_559, 1_494, 6.0), (1_613, 1_613, 6.4), (1_673, 1_667, 6.8),
            (1_839, 1_839, 8.9), (2_018, 2_019, 7.7), (2_086, 2_085, 7.8), (2_212, 2_212, 8.1), (2_876, 2_871, 13.5), (3_704, 3_713, 20.6),
            (8_677, 8_669, 38.7)]
        typealias Past = (said: Int, written: Int, seconds: Double)
        func slowed(_ past: [Past], by factor: Double, _ isSlow: (Int) -> Bool) -> [Past] {
            past.enumerated().map { (said: $0.element.said, written: $0.element.written, seconds: $0.element.seconds * (isSlow($0.offset) ? factor : 1)) }
        }
        let edit: Past = (said: 30, written: 300, seconds: 5)
        let situations: [(String, ([Past]) -> [Past])] = [
            ("as usual", { $0 }),
            ("one waited for a busy Mac", { slowed($0, by: 2.5) { $0 == 1 } }),
            ("the latest three waited", { slowed($0, by: 2) { $0 < 3 } }),
            ("the system model became faster", { slowed($0, by: 1.6) { $0 >= 5 } }),
            ("long selections were edited", { $0.flatMap { [edit, $0] } }),
            ("only one long dictation before", { Array($0.prefix(1)) }),
        ]
        for (name, change) in situations {
            var held = 0
            for (index, text) in measured.enumerated() {
                // Always the same order, the latest first, without the text that is judged.
                let others = measured.enumerated().filter { $0.offset != index }.map(\.element)
                let past = change(others.indices.map { others[$0 * 7 % others.count] }) + [(said: 40, written: 40, seconds: 0.7)]
                let directory = TestScratch.directory.appendingPathComponent("glyvox.pace.\(UUID().uuidString)")
                let history = try HistoryStore(directory: directory)
                defer { try? history.close(); try? FileManager.default.removeItem(at: directory) }
                for (age, one) in past.enumerated() {
                    try history.save(DictationRecord(createdAt: Date(timeIntervalSinceNow: -Double(age)), mode: "Clean", family: "general",
                                                     rawTranscript: String(repeating: "a", count: one.said), refinedText: String(repeating: "a", count: one.written),
                                                     finalText: "a", asrEngine: "fixture", llmEngine: AppleIntelligenceRefiner.engineID,
                                                     audioSeconds: 1, asrMs: 1, llmMs: Int(one.seconds * 1000), inserted: true))
                }
                let read = await RefinementPace.read(from: history, for: LLMConfig(kind: .appleIntelligence))
                let pace = try XCTUnwrap(read), said = try request(String(repeating: "a", count: text.said))
                XCTAssertFalse(pace.isTooSlow(for: said, limit: text.seconds), "\(name): \(text) was refined in time")
                if pace.isTooSlow(for: said, limit: text.seconds / 2) { held += 1 }
            }
            XCTAssertEqual(held, name.hasPrefix("only one") ? 0 : 25, "\(name): of 26 that need twice the time")
        }
    }

    /// Someone who mostly has key points made of their words, or edits selected text, must not lose cleanup
    /// for it. Thirds of a token said and written, and the seconds, as Apple Intelligence took them.
    func testSummariesAndEditsDoNotMakeCleanupLookSlow() async throws {
        typealias Past = (said: Int, written: Int, seconds: Double)
        let summaries: [Past] = [(8_990, 863, 10.1), (4_496, 1_232, 9.6), (1_798, 390, 2.4), (3_000, 733, 3.7)]
        let edits: [Past] = [(18, 2_968, 24.3), (18, 3_130, 27.1), (18, 1_198, 7.2), (21, 2_950, 12.9)]
        let cleanups: [Past] = [(1_839, 1_839, 8.9), (2_018, 2_019, 7.7), (2_212, 2_212, 8.1), (1_490, 1_485, 6.8)]
        func pace(_ past: [Past]) async throws -> RefinementPace {
            let directory = TestScratch.directory.appendingPathComponent("glyvox.pace.\(UUID().uuidString)")
            let history = try HistoryStore(directory: directory)
            defer { try? history.close(); try? FileManager.default.removeItem(at: directory) }
            for (age, one) in (past + [(said: 40, written: 40, seconds: 0.7)]).enumerated() {
                try history.save(DictationRecord(createdAt: Date(timeIntervalSinceNow: -Double(age)), mode: "Key points", family: "general",
                                                 rawTranscript: String(repeating: "a", count: one.said), refinedText: String(repeating: "a", count: one.written),
                                                 finalText: "a", asrEngine: "fixture", llmEngine: AppleIntelligenceRefiner.engineID,
                                                 audioSeconds: 1, asrMs: 1, llmMs: Int(one.seconds * 1000), inserted: true))
            }
            let read = await RefinementPace.read(from: history, for: LLMConfig(kind: .appleIntelligence))
            return try XCTUnwrap(read)
        }
        let long = try request(String(repeating: "a", count: 8_000))
        for (name, others) in [("summaries", summaries), ("edits", edits), ("both", summaries + edits)] {
            let alone = try await pace(others)
            XCTAssertNil(alone.seconds(for: 2_000), name)
            XCTAssertFalse(alone.isTooSlow(for: long, limit: 1), "\(name): nothing tells how long cleanup takes, so it is sent")
            let clean = try await pace(cleanups), mixed = try await pace(zip(others, cleanups).flatMap { [$0, $1] } + others)
            XCTAssertEqual(mixed, clean, name)
            XCTAssertTrue(mixed.isTooSlow(for: long, limit: 20), name)
            XCTAssertFalse(mixed.isTooSlow(for: long, limit: 30), name)
        }
    }

    func testOnlyPlainCleanupThatIsClearlyTooLongIsNotSent() throws {
        // A second, and then 300 thirds of a token a second: 100 Chinese characters.
        let pace = RefinementPace(samples: Array(repeating: .init(written: 3_000, seconds: 11), count: 3) + [.init(written: 90, seconds: 1)])
        func tooSlow(_ characters: Int, _ limit: Double) throws -> Bool {
            pace.isTooSlow(for: try request(String(repeating: "會", count: characters)), limit: limit)
        }
        XCTAssertFalse(try tooSlow(1_800, 20))
        XCTAssertFalse(try tooSlow(2_400, 20), "25 seconds may still be 20")
        XCTAssertTrue(try tooSlow(2_500, 20))
        XCTAssertFalse(try tooSlow(2_500, 30), "The person waits longer")
        let long = String(repeating: "會", count: 2_500)
        for profile in RefinementProfile.defaults where profile.id != RefinementProfile.cleanID && profile.usesLLM {
            XCTAssertFalse(pace.isTooSlow(for: try request(long, profile: profile.id), limit: 20), profile.name)
        }
        XCTAssertFalse(pace.isTooSlow(for: try request(long, selection: "Some text"), limit: 20), "How long the answer is depends on what was asked")
    }

    func testOnlyWhatTheSystemModelWroteHereCounts() async throws {
        let directory = TestScratch.directory.appendingPathComponent("glyvox.pace.\(UUID().uuidString)")
        let history = try HistoryStore(directory: directory)
        defer { try? history.close(); try? FileManager.default.removeItem(at: directory) }
        func save(_ refined: String, _ ms: Int, said: String? = nil, engine: String? = AppleIntelligenceRefiner.engineID, error: String? = nil, at age: TimeInterval) throws {
            try history.save(DictationRecord(createdAt: Date(timeIntervalSinceNow: -age), mode: "Clean", family: "general", rawTranscript: said ?? refined,
                                             refinedText: refined, finalText: "Words", asrEngine: "fixture", llmEngine: engine, audioSeconds: 1, asrMs: 1, llmMs: ms,
                                             inserted: true, error: error))
        }
        let apple = LLMConfig(kind: .appleIntelligence)
        var samples = await RefinementPace.read(from: history, for: apple)?.samples
        XCTAssertEqual(samples, [])
        try save("十個字的中文句子喔喔", 1_000, at: 500)
        try save("Ten letters", 1_500, at: 400)
        try save("Another model", 200, engine: "openai:fixture", at: 300)
        try save("Nobody refined this", 0, engine: nil, error: "Refinement took too long.", at: 200)
        try save("Partly as recognized", 20_000, error: "Part of the text couldn’t be refined", at: 100)
        try save("Shorter", 5_000, said: "An edit of a long text, which took the model a while to read", at: 90)
        try save("A long letter that was written from only a few words", 5_000, said: "Decline politely", at: 80)
        samples = await RefinementPace.read(from: history, for: apple)?.samples
        XCTAssertEqual(samples, [.init(written: 11, seconds: 1.5), .init(written: 30, seconds: 1)], "The latest first")
        let others = await RefinementPace.read(from: history, for: LLMConfig(kind: .openAI, model: "fixture"))
        XCTAssertNil(others)
        let none = await RefinementPace.read(from: nil, for: apple)
        XCTAssertNil(none)
        // A Mac whose system model got faster is not judged by last year's dictations.
        for index in 0..<199 { try save("Newer", 900, at: Double(index) / 10) }
        samples = await RefinementPace.read(from: history, for: apple)?.samples
        XCTAssertEqual(samples?.count, 199)
        XCTAssertEqual(samples?.contains(.init(written: 30, seconds: 1)), false)
    }
}
