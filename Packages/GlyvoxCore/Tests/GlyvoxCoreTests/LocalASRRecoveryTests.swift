import WhisperKit
import XCTest
@testable import GlyvoxCore

/// AD-263: a decoder that runs into its output cap leaves the rest of the window undecoded.
/// Only the cap says so, never the text: people do repeat themselves, and a cap can also cut
/// fast speech that repeats nothing. No model is loaded.
final class LocalASRRecoveryTests: XCTestCase {
    private typealias Decode = LocalASRDecode

    /// Seconds of speech, each second its own level, with a short pause to cut at.
    private func speech(_ seconds: Range<Int>) -> [Float] {
        seconds.flatMap { [Float](repeating: Float($0 + 1) / 1000, count: 15_000) + [Float](repeating: 0, count: 1000) }
    }

    private func words(_ samples: [Float]) -> [String] {
        Set(samples.filter { $0 > 0 }).sorted().map { "w\(Int(($0 * 1000).rounded()) - 1)" }
    }

    // MARK: - Shared recovery

    func testAWindowThatHitsItsCapIsHalvedAndOrdinaryWindowsAreUntouched() throws {
        let samples = speech(0..<60)
        // Ordinary: one decode per window, with the windows the engine always had.
        do {
            var windows: [[Float]] = [], ends: [Double] = []
            let recovery = LocalASRRecovery()
            let text = try AudioChunker.transcribe(samples, maxSeconds: 25) { window in
                try recovery.decode(window, using: { windows.append($0); return Decode(text: self.words($0).joined(separator: " ")) },
                                    onPart: { ends.append($0.endSeconds) })
            }
            XCTAssertEqual(windows, AudioChunker.split(samples, maxSeconds: 25).map(\.samples))
            XCTAssertEqual(text, (0..<60).map { "w\($0)" }.joined(separator: " "))
            XCTAssertEqual(recovery.extraDecodes, 0)
            XCTAssertEqual(ends.last, 60)
        }
        // A cap that only fits ten seconds: nothing is lost, and times stay on the recording's clock.
        do {
            let recovery = LocalASRRecovery()
            var starts: [Double] = [], ends: [Double] = []
            let text = try AudioChunker.transcribe(samples, maxSeconds: 25) { window in
                try recovery.decode(window, using: { part in
                    let heard = self.words(part)
                    return heard.count > 10 ? Decode(text: heard.prefix(10).joined(separator: " "), end: .truncated)
                        : Decode(text: heard.joined(separator: " "))
                }, onPart: { starts.append($0.chunk.startSeconds); ends.append($0.endSeconds) })
            }
            XCTAssertEqual(text, (0..<60).map { "w\($0)" }.joined(separator: " "))
            XCTAssertGreaterThan(recovery.extraDecodes, 0)
            XCTAssertEqual(starts.first, 0)
            XCTAssertEqual(ends.last, 60)
            XCTAssertEqual(Array(starts.dropFirst()), Array(ends.dropLast()), "Parts meet without a gap or an overlap")
        }
    }

    /// AD-255: every on-device engine decodes through here, whichever runtime prints the token.
    func testNoEnginePrintsItsUnknownToken() throws {
        var parts: [String] = []
        let recovery = LocalASRRecovery(marksGaps: true)
        let heard = ["we met <unk> at noon", "<unk>", "小<unk>川"]
        let texts = try heard.map { text in
            try recovery.decode(speech(0..<2), using: { _ in Decode(text: text) }, onPart: { parts.append($0.text) })
        }
        XCTAssertEqual(texts, ["we met at noon", "", "小川"])
        XCTAssertEqual(parts, ["we met at noon", "小川"], "A part with nothing else has no text")
    }

    /// Whisper judged the second half of a stopped window to be silence, and two sentences were gone.
    func testAHalfThatComesBackWithoutWordsIsHalvedAgain() throws {
        func loud(_ seconds: Range<Int>) -> [Float] { speech(seconds).map { $0 * 20 } }
        func heard(_ samples: [Float]) -> [String] { words(samples.map { $0 / 20 }) }
        // Stops on the whole window, hears nothing in 12 s or more, and hears shorter parts.
        let recovery = LocalASRRecovery()
        let text = try recovery.decode(loud(0..<24), using: { part in
            let all = heard(part)
            if all.count == 24 { return Decode(text: "w0", end: .truncated) }
            return Decode(text: all.count >= 12 ? "" : all.joined(separator: " "))
        })
        XCTAssertEqual(text, (0..<24).map { "w\($0)" }.joined(separator: " "))

        // Noise stays empty: a few more decodes, then accepted, without a failure or a gap.
        for marksGaps in [false, true] {
            let recovery = LocalASRRecovery(marksGaps: marksGaps)
            var decodes = 0
            let text = try recovery.decode(loud(0..<24), using: { part in
                decodes += 1
                if decodes == 1 { return Decode(text: "w0", end: .truncated) }
                return Decode(text: heard(part).contains("w0") ? "first" : "")
            })
            XCTAssertEqual(text, "first")
            XCTAssertTrue(recovery.gaps.isEmpty)
            XCTAssertLessThanOrEqual(recovery.extraDecodes, 10)
        }

        // An ordinary window without words is decoded once, as before, and so is a quiet half.
        let ordinary = LocalASRRecovery()
        XCTAssertEqual(try ordinary.decode(loud(0..<24), using: { _ in Decode(text: "") }), "")
        XCTAssertEqual(ordinary.extraDecodes, 0)
        let quiet = LocalASRRecovery()
        var first = true
        XCTAssertEqual(try quiet.decode([Float](repeating: 0.001, count: 24 * 16_000), using: { _ in
            defer { first = false }
            return Decode(text: "", end: first ? .truncated : .complete)
        }), "")
        XCTAssertEqual(quiet.extraDecodes, 2)
    }

    func testAShortPartThatHitsItsCapFailsInsteadOfLosingItsEnd() {
        let recovery = LocalASRRecovery()
        XCTAssertThrowsError(try recovery.decode(speech(0..<5), using: { _ in Decode(text: "w0 w1", end: .truncated) })) {
            XCTAssertEqual($0.localizedDescription, LocalASRRecovery.incomplete.localizedDescription)
        }
    }

    /// Whisper Large can need a minute for one stuck window. The limit follows what the
    /// window already took, so its halves still get their turn.
    func testTheTimeLimitFollowsASlowEngine() throws {
        for secondsPerDecode in [1.0, 20.0] {
            var clock = 0.0
            let recovery = LocalASRRecovery(now: { clock })
            var decodes = 0
            let text = try recovery.decode(speech(0..<20), using: { part in
                decodes += 1
                clock += secondsPerDecode * Double(part.count) / 160_000
                return part.count > 14 * 16_000 ? Decode(text: "cut", end: .truncated) : Decode(text: self.words(part).joined(separator: " "))
            })
            XCTAssertEqual(text, (0..<20).map { "w\($0)" }.joined(separator: " "))
            XCTAssertEqual(decodes, 3)
        }
        // Halves that cost far more than the window did still stop.
        var clock = 0.0
        let recovery = LocalASRRecovery(now: { clock })
        var decodes = 0
        XCTAssertThrowsError(try recovery.decode(speech(0..<25), using: { _ in
            decodes += 1
            clock += decodes == 1 ? 1 : 31
            return Decode(text: "cut", end: .truncated)
        }))
        XCTAssertEqual(decodes, 2)
    }

    // MARK: - Did the decoder hit its cap?

    func testQwenCapIsReadFromTokensAndOnlyWhenTheTextCouldReachIt() {
        let cap = LocalASRDecodeBudget.qwenMaxTokens(sampleCount: 10 * 16_000)
        XCTAssertEqual(cap, 208)
        var counted = 0
        func end(_ text: String, tokens: Int?) -> LocalASRDecode.End {
            LocalASRDecodeBudget.qwenEnd(text, maxTokens: cap) { counted += 1; return tokens }
        }
        // Ordinary speech is too short to fill the cap, so the tokenizer is not even loaded:
        // ten seconds at a brisk pace, seven Chinese characters or twenty Latin letters a second.
        XCTAssertEqual(end("今天下午三點開會請先把資料寄給大家然後我們再討論下一季的計畫所以時間上應該來得及如果有問題就先告訴我我會再安排其他人幫忙處理一下好嗎", tokens: 208), .complete)
        XCTAssertEqual(end(String(repeating: "Then we moved every meeting to another afternoon. ", count: 4), tokens: 208), .complete)
        XCTAssertEqual(counted, 0)
        let fast = Array(repeating: "quickly spoken words", count: 16).enumerated().map { "\($0.element) \($0.offset)" }.joined(separator: " ")
        XCTAssertEqual(end(fast, tokens: 70), .complete, "Long text, few tokens: it ended by itself")
        XCTAssertEqual(end(fast, tokens: 206), .truncated, "Nothing repeats, yet the cap cut it")
        XCTAssertEqual(counted, 2)
        // The model can write a loop in more tokens than its tokenizer would.
        let looped = "是爸爸在" + String(repeating: "克里", count: 100)
        XCTAssertEqual(end(looped, tokens: 105), .truncated)
        // Said that often, but far from the cap: a person, whatever the tokenizer says.
        XCTAssertEqual(end(String(repeating: "對不起", count: 6), tokens: 208), .complete)
        XCTAssertEqual(end(String(repeating: "no ", count: 90), tokens: 90), .complete)
        // Without a readable tokenizer only a loop is certain.
        XCTAssertEqual(end(fast, tokens: nil), .complete)
        XCTAssertEqual(end(looped, tokens: nil), .truncated)
    }

    func testCohereDecodesAgainOnlyWhenTheTextCouldHaveReachedTheCap() {
        var confirmations = 0
        func end(_ text: String, shorter: String) -> LocalASRDecode.End {
            LocalASRDecodeBudget.cohereEnd(text) { confirmations += 1; return shorter }
        }
        XCTAssertEqual(end("Please send the report on Friday.", shorter: ""), .complete)
        XCTAssertEqual(confirmations, 0, "Ordinary dictation costs nothing extra")
        let long = (0..<120).map { "word\($0)" }.joined(separator: " ")
        XCTAssertEqual(end(long, shorter: long), .complete, "A smaller cap changes nothing, so it ended by itself")
        XCTAssertEqual(end(long, shorter: String(long.dropLast(12))), .truncated)
        XCTAssertEqual(confirmations, 2)
        XCTAssertEqual(end(String(repeating: "no, ", count: 200), shorter: ""), .truncated)
        XCTAssertEqual(end("是爸爸在" + String(repeating: "克里", count: 150), shorter: ""), .truncated)
        XCTAssertEqual(confirmations, 2, "A loop of that length needs no second decode")
    }

    func testFireRedCapScalesWithTheAudio() {
        func end(_ tokens: Int, _ seconds: Double) -> LocalASRDecode.End {
            LocalASRDecodeBudget.fireRedEnd(tokenCount: tokens, sampleCount: Int(seconds * 16_000))
        }
        XCTAssertEqual(end(61, 10), .complete, "The fastest measured speech")
        XCTAssertEqual(end(80, 10), .truncated)
        XCTAssertEqual(end(79, 10), .truncated, "The frame count can round down")
        // A wrong guess would fail a short dictation, so there only the exact cap counts.
        XCTAssertEqual(end(7, 1), .complete)
        XCTAssertEqual(end(8, 1), .truncated)
        XCTAssertEqual(end(0, 0.05), .complete)
    }

    func testParakeetCapCountsTokens() {
        XCTAssertEqual(LocalASRDecodeBudget.parakeetEnd(tokenCount: 132), .complete)
        XCTAssertEqual(LocalASRDecodeBudget.parakeetEnd(tokenCount: 150), .truncated)
    }

    /// WhisperKit adds an end token whatever stopped the decoder. It skips the rest of the
    /// window only when the last thing written was text; from a time mark it goes on by itself.
    func testWhisperCapMattersOnlyWhenTheRestIsSkipped() {
        let time = 50_365, end = 50_257
        func segments(_ tokens: [[Int]], seek: Int = 0) -> [TranscriptionSegment] {
            tokens.map { TranscriptionSegment(seek: seek, tokens: $0) }
        }
        func result(_ segments: [TranscriptionSegment], prompt: Int = 0) -> LocalASRDecode.End {
            LocalASRDecodeBudget.whisperEnd(segments, promptTokens: prompt, timeTokenBegin: time)
        }
        let head = [50_258, 50_260, 50_360, time]
        func text(_ count: Int) -> [Int] { Array(repeating: 100, count: count) }
        XCTAssertEqual(result(segments([head + text(40) + [time + 500, end]])), .complete)
        XCTAssertEqual(result(segments([head + text(219) + [end]])), .truncated, "Cut in the middle of a sentence")
        XCTAssertEqual(result(segments([head + text(100) + [time + 400], [time + 400] + text(117) + [end]])), .truncated)
        XCTAssertEqual(result(segments([head + text(100) + [time + 400], [time + 400] + text(116) + [time + 900, end]])), .complete)
        // A script prompt leaves less room.
        XCTAssertEqual(result(segments([head + text(188) + [end]]), prompt: 30), .truncated)
        XCTAssertEqual(result(segments([head + text(188) + [end]])), .complete)
        // Every decode of the window counts for itself.
        XCTAssertEqual(result(segments([head + text(120) + [time + 700, end]]) + segments([head + text(120) + [end]], seek: 160_000)), .complete)
        XCTAssertEqual(result([]), .complete)
    }

    // MARK: - Engines

    func testQwenPartsKeepTheirOwnTimesAndALateCapDiscardsEverything() throws {
        let samples = speech(0..<20)
        let result = try Qwen3ASRTranscriber.decodeChunks(samples, decode: { self.words($0).joined(separator: " ") },
                                                          end: { chunk, _ in chunk.count > 14 * 16_000 ? .truncated : .complete })
        XCTAssertEqual(result.text, (0..<20).map { "w\($0)" }.joined(separator: " "))
        XCTAssertEqual(result.cues.count, 2)
        XCTAssertEqual(result.cues.first?.start, 0)
        XCTAssertEqual(result.cues.first?.end, result.cues.last?.start)
        XCTAssertEqual(result.cues.last?.end, 20)
        XCTAssertThrowsError(try Qwen3ASRTranscriber.decodeChunks(speech(0..<30), decode: { _ in "w" }, end: { chunk, _ in
            chunk.count < 12 * 16_000 ? .truncated : .complete
        }), "One unfinished window must not publish the others")
    }

    /// The guard leaves the engine's failure alone, so the recording is kept.
    func testTheOutputGuardNeverTurnsAnUnfinishedTranscriptIntoAShorterOne() async {
        struct Unfinished: Transcriber {
            let id = "qwen3-asr:unfinished"
            func prepare() async throws {}
            func unload() async {}
            func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { throw LocalASRRecovery.incomplete }
        }
        do {
            _ = try await LocalASROutputGuard.transcribe(engine: Unfinished(), samples: speech(0..<3), hints: .init(), config: ASRConfig(kind: .qwen3))
            XCTFail("An unfinished transcript was delivered")
        } catch { XCTAssertEqual(error.localizedDescription, LocalASRRecovery.incomplete.localizedDescription) }
    }
}
