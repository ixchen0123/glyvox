import XCTest
@testable import GlyvoxCore

/// AD-254: a GGUF decoder that got stuck repeating one phrase. The fake engine
/// hears one spoken word per second of audio and gets stuck when a part holds
/// too much of the repeated phrase, as Cohere Transcribe 2 Nano did.
extension GGUFModelTests {
    private actor FakeEngine {
        private(set) var parts: [[Float]] = []
        let stuckSeconds: Double
        init(stuckSeconds: Double) { self.stuckSeconds = stuckSeconds }

        func decode(_ samples: [Float]) -> GGUFDecode {
            parts.append(samples)
            let repeated = samples.count { $0 == GGUFModelTests.repeated }
            if Double(repeated) / 16_000 > stuckSeconds {
                return GGUFDecode(text: String(repeating: "no, ", count: 200) + "n", language: "en", end: .truncated)
            }
            let words = Set(samples.filter { $0 > 0 && $0 < GGUFModelTests.repeated }).sorted().map { "w\(Int(($0 * 1000).rounded()))" }
            return GGUFDecode(text: (words + (repeated > 0 ? ["no"] : [])).joined(separator: " "), language: "en",
                              tokens: [.init(text: " x", start: 0, end: 0.5, probability: 0.9)])
        }
    }

    private nonisolated static let repeated: Float = 0.9

    /// Seconds of numbered words, each ending in a quiet gap to cut at.
    private func words(_ range: Range<Int>) -> [Float] {
        range.flatMap { [Float](repeating: Float($0) / 1000, count: 15_000) + [Float](repeating: 0, count: 1000) }
    }

    private func loop(seconds: Int) -> [Float] {
        (0..<seconds).flatMap { _ in [Float](repeating: Self.repeated, count: 15_000) + [Float](repeating: 0, count: 1000) }
    }

    private func recover(_ samples: [Float], with engine: FakeEngine, extraSeconds: Double = 30,
                         now: () -> Double = { 0 }) async throws -> GGUFRecovery.Output {
        try await GGUFRecovery.transcribe(samples, windowSeconds: 25, extraSeconds: extraSeconds, now: now) { await engine.decode($0) }
    }

    func testEarlyStopIsRecoveredByHalvingOnlyTheStuckWindow() async throws {
        // OrdinaryRecordingsDecodeOncePerWindow
        do {
            let engine = FakeEngine(stuckSeconds: 3)
            let samples = words(1..<61)
            let output = try await recover(samples, with: engine)
            let parts = await engine.parts
            XCTAssertEqual(parts, AudioChunker.split(samples, maxSeconds: 25).map(\.samples))
            XCTAssertEqual(output.text, (1..<61).map { "w\($0)" }.joined(separator: " "))
            XCTAssertEqual(output.extraDecodes, 0)
            XCTAssertFalse(output.trimmedLoop)
            XCTAssertEqual(output.language, "en")
        }
        // OneStuckWindowLosesNoSpeechAndLeavesTheOthersAlone
        do {
            let engine = FakeEngine(stuckSeconds: 5)
            let samples = words(1..<31) + loop(seconds: 9) + words(31..<61)
            let output = try await recover(samples, with: engine)
            let windows = AudioChunker.split(samples, maxSeconds: 25).map(\.samples)
            let parts = await engine.parts
            XCTAssertEqual(output.text.split(separator: " ").filter { $0 != "no" }.map(String.init), (1..<61).map { "w\($0)" })
            XCTAssertTrue(output.text.contains("no"))
            XCTAssertFalse(output.trimmedLoop)
            XCTAssertGreaterThan(output.extraDecodes, 0)
            XCTAssertEqual(parts.count, windows.count + output.extraDecodes)
            XCTAssertEqual(parts.first, windows.first)
            XCTAssertEqual(parts.last, windows.last)
            // Word times stay on the recording's clock.
            let starts = output.tokens.map { Int(($0.start * 16_000).rounded()) }
            XCTAssertEqual(starts, starts.sorted())
            XCTAssertEqual(starts.count, Set(starts).count)
            XCTAssertEqual(try XCTUnwrap(output.tokens.last).start, Double(samples.count - windows.last!.count) / 16_000, accuracy: 0.001)
        }
        // NothingButTheRepeatedPhraseKeepsOneCopyPerPart
        do {
            let engine = FakeEngine(stuckSeconds: 0)
            let samples = loop(seconds: 25)
            let output = try await recover(samples, with: engine)
            let parts = await engine.parts
            XCTAssertTrue(output.trimmedLoop)
            XCTAssertEqual(Set(output.text.split(separator: " ").map(String.init)), ["no"])
            XCTAssertTrue(output.tokens.isEmpty)
            XCTAssertTrue(parts.allSatisfy { Double($0.count) / 16_000 >= GGUFRecovery.splitSeconds / 3 })
            // Every sample reached the engine in a part it could not halve further.
            let last = parts.filter { Double($0.count) / 16_000 < GGUFRecovery.splitSeconds }
            XCTAssertEqual(last.reduce(0) { $0 + $1.count }, samples.count)
        }
    }

    func testEarlyStopRecoveryIsBoundedAndCancellable() async throws {
        // RecoveryStopsAtItsTimeLimit
        do {
            let engine = FakeEngine(stuckSeconds: 0)
            var clock = 0.0
            do {
                _ = try await recover(loop(seconds: 600), with: engine, extraSeconds: 30, now: { clock += 2; return clock })
                XCTFail("Half a transcript must not pass for a whole one")
            } catch {
                XCTAssertEqual(error.localizedDescription, GGUFRecovery.incomplete.localizedDescription)
            }
            // Two seconds pass per decode: 15 recovery decodes and the first of each window tried.
            let decodes = await engine.parts.count
            XCTAssertLessThanOrEqual(decodes, 15 + 24)
        }
        // CancellingWhileHalvingStopsAtOnce
        do {
            let engine = FakeEngine(stuckSeconds: 0)
            let samples = loop(seconds: 60)
            let task = Task {
                try await GGUFRecovery.transcribe(samples, windowSeconds: 25, now: { 0 }) { part in
                    let result = await engine.decode(part)
                    if await engine.parts.count == 3 { withUnsafeCurrentTask { $0?.cancel() } }
                    return result
                }
            }
            do { _ = try await task.value; XCTFail("A cancelled recording must not return text") }
            catch { XCTAssertTrue(error is CancellationError) }
            let decodes = await engine.parts.count
            XCTAssertEqual(decodes, 3)
        }
        // RunawayTextThatIsNotALoopFails
        do {
            do {
                _ = try await GGUFRecovery.transcribe(words(1..<5), windowSeconds: 25, now: { 0 }) { _ in
                    GGUFDecode(text: (1...300).map { "word\($0)" }.joined(separator: " "), end: .truncated)
                }
                XCTFail("Invented text must not be delivered")
            } catch {
                XCTAssertEqual(error.localizedDescription, GGUFRecovery.incomplete.localizedDescription)
            }
        }
    }

    func testTextBeforeALoopKeepsOneCopy() {
        func kept(_ text: String, _ end: GGUFDecode.End = .truncated) -> String? {
            GGUFRecovery.textBeforeLoop(GGUFDecode(text: text, end: end))
        }
        XCTAssertEqual(kept("Review the design. " + String(repeating: "No, ", count: 60) + "n"), "Review the design. No")
        XCTAssertEqual(kept(String(repeating: "one two three, ", count: 40) + "one tw"), "one two three")
        XCTAssertEqual(kept("明天開會。" + String(repeating: "測試", count: 80) + "測"), "明天開會。測試")
        // One loop sliding into another, as measured.
        XCTAssertEqual(kept(String(repeating: "よし", count: 200) + String(repeating: "よ", count: 90)), "よし")
        // The decoder moved on after the loop, so the loop is not why it stopped.
        XCTAssertNil(kept(String(repeating: "no ", count: 20) + "and then many other different words came"))
        XCTAssertNil(kept("An ordinary sentence that never repeats itself at all."))
        XCTAssertNil(kept(String(repeating: ",", count: 400)))
        XCTAssertNil(kept(""))
        // The engine cut this loop itself.
        XCTAssertEqual(kept("Review the design. No,", .repetition), "Review the design. No,")
        XCTAssertNil(kept(" ", .repetition))
    }
}
