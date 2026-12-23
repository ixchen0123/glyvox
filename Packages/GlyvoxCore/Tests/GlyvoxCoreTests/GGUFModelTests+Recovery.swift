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

        func decode(_ samples: [Float]) -> LocalASRDecode {
            parts.append(samples)
            let repeated = samples.count { $0 == GGUFModelTests.repeated }
            if Double(repeated) / 16_000 > stuckSeconds {
                return LocalASRDecode(text: String(repeating: "no, ", count: 200) + "n", language: "en", end: .truncated)
            }
            let words = Set(samples.filter { $0 > 0 && $0 < GGUFModelTests.repeated }).sorted().map { "w\(Int(($0 * 1000).rounded()))" }
            return LocalASRDecode(text: (words + (repeated > 0 ? ["no"] : [])).joined(separator: " "), language: "en",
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

    private struct Recovered {
        var text = ""
        var language: String?
        var tokens: [WordConfidence.Token] = []
        var extraDecodes = 0
    }

    /// The way `GGUFTranscriber` decodes a recording.
    private static func recover(_ samples: [Float], extraSeconds: Double = 30, now: @escaping () -> Double = { 0 },
                                decode: ([Float]) async throws -> LocalASRDecode) async throws -> Recovered {
        let recovery = LocalASRRecovery(skipsSilence: true, extraSeconds: extraSeconds, now: now)
        var result = Recovered()
        result.text = try await AudioChunker.transcribeAsync(samples, maxSeconds: 25) { window in
            try await recovery.decodeAsync(window, using: decode) { result.tokens += $0.tokens }
        }
        (result.language, result.extraDecodes) = (recovery.language, recovery.extraDecodes)
        return result
    }

    private func recover(_ samples: [Float], with engine: FakeEngine, extraSeconds: Double = 30,
                         now: @escaping () -> Double = { 0 }) async throws -> Recovered {
        try await Self.recover(samples, extraSeconds: extraSeconds, now: now) { await engine.decode($0) }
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
        // AShortPartThatStopsEarlyFailsInsteadOfHidingWhatFollowed
        do {
            // Two seconds of the phrase, then three of speech the decoder never reached.
            // The engine's own clean copy (19) and the raw repeats (18) both lack it.
            for early in [LocalASRDecode(text: "no,", language: "en", end: .repetition),
                          LocalASRDecode(text: String(repeating: "no, ", count: 200) + "n", language: "en", end: .truncated)] {
                var decodes = 0
                do {
                    let output = try await Self.recover(loop(seconds: 2) + words(1..<4)) { _ in
                        decodes += 1
                        return early
                    }
                    XCTFail("Missing speech must not be delivered: \(output.text)")
                } catch {
                    XCTAssertEqual(error.localizedDescription, LocalASRRecovery.incomplete.localizedDescription)
                }
                XCTAssertEqual(decodes, 1)
            }
        }
        // NothingButTheRepeatedPhraseFailsOnceAPartIsTooShortToHalve
        do {
            let engine = FakeEngine(stuckSeconds: 0)
            do {
                _ = try await recover(loop(seconds: 25), with: engine)
                XCTFail("A part that never ended normally must not be delivered")
            } catch {
                XCTAssertEqual(error.localizedDescription, LocalASRRecovery.incomplete.localizedDescription)
            }
            let parts = await engine.parts
            XCTAssertTrue(parts.allSatisfy { Double($0.count) / 16_000 >= LocalASRRecovery.splitSeconds / 3 })
            let last = try XCTUnwrap(parts.last)
            XCTAssertLessThan(Double(last.count) / 16_000, LocalASRRecovery.splitSeconds)
        }
    }

    func testEarlyStopRecoveryIsBoundedAndCancellable() async throws {
        // RecoveryStopsAtItsTimeLimit: every part under 6 seconds ends normally here.
        do {
            let engine = FakeEngine(stuckSeconds: 5.7)
            var clock = 0.0
            do {
                _ = try await recover(loop(seconds: 600), with: engine, extraSeconds: 30, now: { clock += 2; return clock })
                XCTFail("Half a transcript must not pass for a whole one")
            } catch {
                XCTAssertEqual(error.localizedDescription, LocalASRRecovery.incomplete.localizedDescription)
            }
            // Two seconds pass per decode: 15 recovery decodes and the first of each window tried.
            let decodes = await engine.parts.count
            XCTAssertGreaterThan(decodes, 15)
            XCTAssertLessThanOrEqual(decodes, 15 + 24)
        }
        // CancellingWhileHalvingStopsAtOnce
        do {
            let engine = FakeEngine(stuckSeconds: 0)
            let samples = loop(seconds: 60)
            let task = Task {
                try await Self.recover(samples) { part in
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
                _ = try await Self.recover(words(1..<5)) { _ in
                    LocalASRDecode(text: (1...300).map { "word\($0)" }.joined(separator: " "), end: .truncated)
                }
                XCTFail("Invented text must not be delivered")
            } catch {
                XCTAssertEqual(error.localizedDescription, LocalASRRecovery.incomplete.localizedDescription)
            }
        }
    }
}
