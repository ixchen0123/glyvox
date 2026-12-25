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

        // A quiet half is not halved again.
        let quiet = LocalASRRecovery()
        var first = true
        XCTAssertEqual(try quiet.decode([Float](repeating: 0.001, count: 24 * 16_000), using: { _ in
            defer { first = false }
            return Decode(text: "", end: first ? .truncated : .complete)
        }), "")
        XCTAssertEqual(quiet.extraDecodes, 2)
    }

    // MARK: - Blank windows (AD-376)

    /// `speech`, loud enough to count as sound.
    private func loud(_ seconds: Range<Int>) -> [Float] { speech(seconds).map { $0 * 20 } }
    private func heard(_ samples: [Float]) -> [String] { words(samples.map { $0 / 20 }) }

    /// The middle window ends normally without a word, and its neighbours would close over it.
    func testABlankWindowInTheMiddleIsHeardAgainInHalves() throws {
        let samples = loud(0..<60)
        func hear(_ part: [Float]) -> Decode {
            let all = heard(part)
            return Decode(text: all.contains("w30") && all.count > 17 ? "" : all.joined(separator: " "))
        }
        for marksGaps in [false, true] {
            let recovery = LocalASRRecovery(marksGaps: marksGaps)
            var decodes = 0, starts: [Double] = [], ends: [Double] = []
            let text = try AudioChunker.transcribe(samples, maxSeconds: 25) { window in
                try recovery.decode(window, using: { decodes += 1; return hear($0) },
                                    onPart: { starts.append($0.chunk.startSeconds); ends.append($0.endSeconds) })
            }
            XCTAssertEqual(text, (0..<60).map { "w\($0)" }.joined(separator: " "))
            XCTAssertEqual(decodes, 5, "Three windows, and two halves of one")
            XCTAssertEqual([recovery.blankChecks, recovery.blanksFilled, recovery.extraDecodes], [1, 2, 0])
            XCTAssertEqual(Array(starts.dropFirst()), Array(ends.dropLast()), "Times stay on the recording's clock")
            XCTAssertEqual(recovery.runs.map(\.text).joined(separator: " "), marksGaps ? text : "")
            XCTAssertTrue(recovery.gaps.isEmpty)
            var transcript = Transcript(text: text, engine: "test", latencyMs: 0)
            recovery.report(in: &transcript)
            XCTAssertEqual(transcript.adjustments, [.emptyRetried], "Words found the second time are marked")
        }
        // Live text that becomes the transcript decodes window by window and must read the same.
        let oneByOne = try AudioChunker.split(samples, maxSeconds: 25).map { try LocalASRRecovery().decode($0.samples, using: hear) }
        XCTAssertEqual(TranscriptJoin.join(oneByOne), (0..<60).map { "w\($0)" }.joined(separator: " "))
    }

    /// Most blank windows hold only noise. Two more decodes, and the transcript is what it was:
    /// no invented words, no gap in Transcribe and no failed dictation.
    func testNoiseStaysBlankWhateverItsHalvesReturn() throws {
        struct Broken: Error {}
        let halves: [() throws -> Decode] = [
            { Decode(text: "") }, { Decode(text: "。") }, { Decode(text: "Thank you.") }, { Decode(text: "<unk>") },
            { Decode(text: "la la la", end: .truncated) }, { Decode(text: "la", end: .repetition) }, { throw Broken() },
        ]
        for (index, half) in halves.enumerated() {
            for marksGaps in [false, true] {
                let recovery = LocalASRRecovery(marksGaps: marksGaps)
                var decodes = 0
                let texts = try [loud(0..<20), loud(20..<40), loud(40..<60)].map { window in
                    try recovery.decode(window, using: { part in
                        decodes += 1
                        let all = self.heard(part)
                        if !all.contains(where: { (20..<40).contains(Int($0.dropFirst())!) }) { return Decode(text: all[0]) }
                        return try all.count > 14 ? Decode(text: "") : half()
                    })
                }
                XCTAssertEqual(texts, ["w0", "", "w40"], "Case \(index)")
                XCTAssertEqual(decodes, 5)
                XCTAssertEqual([recovery.blankChecks, recovery.blanksFilled, recovery.extraDecodes], [1, 0, 0])
                XCTAssertTrue(recovery.gaps.isEmpty)
                var transcript = Transcript(text: "w0 w40", engine: "test", latencyMs: 0)
                recovery.report(in: &transcript)
                XCTAssertEqual(transcript.adjustments, [])
            }
        }
    }

    /// Out of time, a blank window is skipped as before. Noise never uses up the time of a window
    /// that stops early, which would fail the whole dictation.
    func testBlankWindowsStopAtTheirShareOfTheTimeLimit() throws {
        for decodeSeconds in [0.5, 4.0, 16.0] {
            var clock = 0.0, decodes = 0
            let recovery = LocalASRRecovery(now: { clock })
            for _ in 0..<40 {
                XCTAssertEqual(try recovery.decode(loud(0..<24), using: { _ in
                    decodes += 1
                    clock += decodeSeconds
                    return Decode(text: "")
                }), "")
            }
            XCTAssertGreaterThanOrEqual(recovery.spentSeconds, LocalASRRecovery.checkSeconds)
            XCTAssertLessThan(recovery.spentSeconds, LocalASRRecovery.checkSeconds + decodeSeconds, "At most one decode past the limit")
            XCTAssertEqual(decodes, 40 + Int((recovery.spentSeconds / decodeSeconds).rounded()))
            // Then a window stops early and still comes back whole.
            let text = try recovery.decode(loud(0..<20), using: { part in
                clock += 1
                let all = self.heard(part)
                return all.count > 14 ? Decode(text: "cut", end: .truncated) : Decode(text: all.joined(separator: " "))
            })
            XCTAssertEqual(text, (0..<20).map { "w\($0)" }.joined(separator: " "))
        }
        // The time runs out between the halves: what the first one held stays.
        var clock = 0.0
        let recovery = LocalASRRecovery(now: { clock })
        let text = try recovery.decode(loud(0..<24), using: { part in
            clock += 16
            let all = self.heard(part)
            return Decode(text: all.count > 20 ? "" : all[0])
        })
        XCTAssertEqual(text, "w0")
        XCTAssertEqual(recovery.blanksFilled, 1)
    }

    func testCancellingWhileABlankWindowIsHeardAgainCancels() async {
        var decodes = 0
        XCTAssertThrowsError(try LocalASRRecovery().decode(loud(0..<24), using: { _ in
            decodes += 1
            if decodes > 1 { throw CancellationError() }
            return Decode(text: "")
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(decodes, 2)

        let calls = Locked(0), samples = loud(0..<24)
        let task = Task {
            try await LocalASRRecovery().decodeAsync(samples, using: { _ in
                if calls.withLock({ $0 += 1; return $0 }) == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return Decode(text: "")
            })
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled transcription returned text")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(calls.value, 2)
    }

    func testSilenceAndShortWindowsAreHeardOnce() throws {
        func decodes(_ samples: [Float], _ recovery: LocalASRRecovery = LocalASRRecovery()) throws -> Int {
            var count = 0
            XCTAssertEqual(try recovery.decode(samples, using: { _ in count += 1; return Decode(text: "") }), "")
            return count
        }
        XCTAssertEqual(try decodes([Float](repeating: 0, count: 24 * 16_000)), 1)
        XCTAssertEqual(try decodes([Float](repeating: 0.001, count: 24 * 16_000)), 1, "A quiet room")
        XCTAssertEqual(try decodes(loud(0..<5)), 1, "Too short to halve")
        XCTAssertEqual(try decodes(loud(0..<24), LocalASRRecovery(hearsBlanksAgain: false)), 1)
        XCTAssertEqual(try decodes(loud(0..<24)), 3)
        // Only the half with sound.
        XCTAssertEqual(try decodes(loud(0..<12) + [Float](repeating: 0, count: 12 * 16_000)), 2)
    }

    /// Words found the second time go through the same check for invented repeats (AD-271).
    func testARepeatInsideABlankWindowIsCheckedInItsPlace() throws {
        for (again, kept) in [(6, 12), (0, 1)] {
            var decodes = 0
            let text = try LocalASRRecovery().decode(loud(0..<24), using: { _ in
                decodes += 1
                switch decodes {
                case 1: return Decode(text: "")
                case 2: return Decode(text: String(repeating: "はい", count: 12))
                case 3, 4: return Decode(text: String(repeating: "はい", count: again))
                default: return Decode(text: "おわり")
                }
            })
            XCTAssertEqual(text, TranscriptJoin.join([String(repeating: "はい", count: kept), "おわり"]))
            XCTAssertEqual(decodes, 5)
        }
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

    // MARK: - Repeats (AD-271)

    /// Decodes one window with an engine that writes `text` for the whole window and, for a part
    /// of it, one "對不起，" per second of audio that `isSpoken` says was really said.
    private func hear(_ seconds: Int, writing text: String, isSpoken: Bool, recovery: LocalASRRecovery) throws -> (text: String, decodes: Int) {
        var decodes = 0
        let heard = try recovery.decode(speech(0..<seconds), using: { part in
            decodes += 1
            if decodes == 1 { return Decode(text: text) }
            return Decode(text: isSpoken ? String(repeating: "對不起，", count: self.words(part).count) : "我遲到了")
        })
        return (heard, decodes)
    }

    func testAPersonsRepeatsAreKeptAndInventedOnesAreNot() throws {
        for marksGaps in [false, true] {
            // Said twelve times, once a second: every copy stays, for two short decodes.
            let said = String(repeating: "對不起，", count: 12)
            var recovery = LocalASRRecovery(marksGaps: marksGaps)
            let kept = try hear(12, writing: said, isSpoken: true, recovery: recovery)
            XCTAssertEqual(kept.text, said)
            XCTAssertEqual(kept.decodes, 3)
            XCTAssertEqual([recovery.repeatChecks, recovery.repeatsCut, recovery.extraDecodes], [1, 0, 0])
            var transcript = Transcript(text: kept.text, engine: "test", latencyMs: 0)
            recovery.report(in: &transcript)
            XCTAssertEqual(transcript.adjustments, [])

            // Written nine times by a decoder that ended normally, and gone in the halves.
            recovery = LocalASRRecovery(marksGaps: marksGaps)
            let invented = try hear(4, writing: "就一個任務" + String(repeating: "這", count: 9), isSpoken: false, recovery: recovery)
            XCTAssertEqual(invented.text, "就一個任務這")
            XCTAssertEqual(recovery.runs.map(\.text), marksGaps ? ["就一個任務這"] : [], "Transcribe takes its text from the parts")
            transcript = Transcript(text: invented.text, engine: "test", latencyMs: 0)
            recovery.report(in: &transcript)
            XCTAssertEqual(transcript.adjustments, [.repetitionTrimmed])

            // Said twelve times and written 216 times: as many copies stay as were heard.
            recovery = LocalASRRecovery(marksGaps: marksGaps)
            let overwritten = try hear(12, writing: "他說" + String(repeating: "對不起，", count: 216) + "好", isSpoken: true, recovery: recovery)
            XCTAssertEqual(overwritten.text, "他說" + String(repeating: "對不起，", count: 12) + "好")
            XCTAssertEqual(recovery.repeatsCut, 1)
        }
    }

    /// The second hearing uses the time around it, not the wording, and never replaces the text.
    func testASecondHearingCountsRepeatsWhateverTheyWereWrittenAs() throws {
        var decodes = 0
        let text = try LocalASRRecovery().decode(speech(0..<8), using: { part in
            decodes += 1
            if decodes == 1 { return Decode(text: String(repeating: "プロジェクト", count: 8)) }
            return Decode(text: Array(repeating: "project", count: self.words(part).count).joined(separator: " "))
        })
        XCTAssertEqual(text, String(repeating: "プロジェクト", count: 8))

        // The cut can swallow a word or two, so half of the repeats is enough to keep them all.
        for (heard, kept) in [(3, 12), (2, 4)] {
            decodes = 0
            XCTAssertEqual(try LocalASRRecovery().decode(speech(0..<8), using: { _ in
                decodes += 1
                return Decode(text: String(repeating: "はい", count: decodes == 1 ? 12 : heard))
            }), String(repeating: "はい", count: kept))
        }

        // A half that loops beyond what anyone can say, or stops at its cap, confirms nothing.
        for (copies, end) in [(200, Decode.End.complete), (6, .truncated)] {
            decodes = 0
            let text = try LocalASRRecovery().decode(speech(0..<8), using: { _ in
                decodes += 1
                return Decode(text: String(repeating: "はい", count: decodes == 1 ? 12 : copies), end: decodes == 1 ? .complete : end)
            })
            XCTAssertEqual(text, "はい")
        }
    }

    func testWithoutASecondHearingOnlyImpossibleRepeatsAreCut() throws {
        struct Broken: Error {}
        let possible = String(repeating: "對不起，", count: 8), impossible = String(repeating: "對不起，", count: 200)
        for (written, expected) in [(possible, possible), (impossible, "對不起，")] {
            // The engine fails while listening again: the dictation is not lost with it.
            var decodes = 0
            XCTAssertEqual(try LocalASRRecovery().decode(speech(0..<8), using: { _ in
                decodes += 1
                if decodes > 1 { throw Broken() }
                return Decode(text: written)
            }), expected)
            XCTAssertEqual(decodes, 2)

            // Out of time.
            var clock = 0.0
            let recovery = LocalASRRecovery(now: { clock })
            decodes = 0
            XCTAssertEqual(try recovery.decode(speech(0..<8), using: { _ in
                decodes += 1
                clock += 31
                return Decode(text: decodes == 1 ? written : "")
            }), expected)
            XCTAssertEqual(decodes, 2)
        }
        // Cancelling still cancels.
        var decodes = 0
        XCTAssertThrowsError(try LocalASRRecovery().decode(speech(0..<8), using: { _ in
            decodes += 1
            if decodes > 1 { throw CancellationError() }
            return Decode(text: possible)
        })) { XCTAssertTrue($0 is CancellationError) }
    }

    /// Engines that read every frame write what was said; hearing it again could only lose words.
    /// Only a repeat nobody could say that fast is cut, and the transcript says so.
    func testFrameByFrameEnginesAreNotHeardAgain() throws {
        for (copies, seconds, expected) in [(12, 6, 12), (20, 2, 20), (21, 2, 1), (90, 6, 1)] {
            let recovery = LocalASRRecovery(marksGaps: true, repeats: .cutImpossible)
            let heard = try hear(seconds, writing: "まず" + String(repeating: "はい", count: copies), isSpoken: false, recovery: recovery)
            XCTAssertEqual(heard.text, "まず" + String(repeating: "はい", count: expected))
            XCTAssertEqual(heard.decodes, 1)
            XCTAssertEqual(recovery.runs.map(\.text), [heard.text])
            var transcript = Transcript(text: heard.text, engine: "test", latencyMs: 0)
            recovery.report(in: &transcript)
            XCTAssertEqual(transcript.adjustments, copies == expected ? [] : [.repetitionTrimmed])
        }
        // Transcribe's Whisper keeps its words and their times whatever they say.
        let impossible = String(repeating: "はい", count: 90)
        XCTAssertEqual(try hear(2, writing: impossible, isSpoken: false, recovery: LocalASRRecovery(repeats: .keep)).text, impossible)

        // Apple Speech decodes by itself: each finished passage is checked, in both of its paths.
        func passage(_ text: String, _ seconds: Double) -> String? {
            LocalASRRecovery.withoutImpossibleRepeat(text, seconds: seconds, engine: "test")
        }
        let words = " " + Array(repeating: "no", count: 40).joined(separator: " ")
        XCTAssertNil(passage(words, 2), "Twenty words a second")
        XCTAssertEqual(passage(words, 1.9), " no", "The space before a passage joins it to the last one")
        XCTAssertNil(passage(words, 0), "Without a time there is no speed")
        XCTAssertNil(passage(" An ordinary sentence.", 0.1))
    }

    /// Live text decodes one window at a time and becomes the transcript, so it must read the same.
    func testWindowsCheckedOneByOneReadLikeTheWholeRecording() throws {
        func text(_ samples: [Float]) -> Decode {
            Decode(text: String(repeating: "はい", count: samples.count > 20 * 16_000 ? 12 : 300))
        }
        let samples = speech(0..<60)
        let shared = LocalASRRecovery(repeats: .cutImpossible)
        let whole = try AudioChunker.transcribe(samples, maxSeconds: 25) { try shared.decode($0, using: text) }
        let windows = AudioChunker.split(samples, maxSeconds: 25)
        let oneByOne = try windows.map { window in
            try AudioChunker.transcribe(Array(window.samples), maxSeconds: 25) { try LocalASRRecovery(repeats: .cutImpossible).decode($0, using: text) }
        }
        XCTAssertGreaterThan(windows.count, 1)
        XCTAssertGreaterThan(shared.repeatsCut, 0)
        XCTAssertEqual(TranscriptJoin.join(oneByOne), whole)
    }

    func testCancellingWhileListeningAgainStopsBeforeTheNextDecode() async {
        let decodes = Locked(0), samples = speech(0..<20)
        let task = Task {
            try await LocalASRRecovery().decodeAsync(samples, using: { _ in
                decodes.withLock { $0 += 1 }
                if decodes.withLock({ $0 }) == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return Decode(text: String(repeating: "はい", count: 12))
            })
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled transcription returned text")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(decodes.withLock { $0 }, 2)
    }

    /// Ten minutes in which every window repeats: listening again stops at half of the shared
    /// limit, so a later window that stops early can still be recovered.
    func testListeningAgainLeavesTimeForWindowsThatStopEarly() throws {
        let said = String(repeating: "はい", count: 12)
        for decodeSeconds in [0.5, 2.0, 7.0] {
            var clock = 0.0
            let recovery = LocalASRRecovery(now: { clock })
            for _ in 0..<24 {
                var decodes = 0
                XCTAssertEqual(try recovery.decode(speech(0..<25), using: { _ in
                    decodes += 1
                    clock += decodeSeconds
                    return Decode(text: decodes == 1 ? said : String(repeating: "はい", count: 6))
                }), said, "Checked or not, a possible repeat stays")
            }
            XCTAssertGreaterThanOrEqual(recovery.spentSeconds, min(24, LocalASRRecovery.checkSeconds))
            XCTAssertLessThan(recovery.spentSeconds, LocalASRRecovery.checkSeconds + decodeSeconds, "At most one decode past the limit")
            // Then the last window stops early and still comes back whole.
            let text = try recovery.decode(speech(0..<20), using: { part in
                clock += 1
                return self.words(part).count > 14 ? Decode(text: "cut", end: .truncated) : Decode(text: self.words(part).joined(separator: " "))
            })
            XCTAssertEqual(text, (0..<20).map { "w\($0)" }.joined(separator: " "))
        }
    }

    /// The check stays with its own part: the window around it and the next one are untouched.
    func testARepeatInsideARecoveredWindowKeepsTheOrderOfTheRecording() async throws {
        let recovery = LocalASRRecovery(marksGaps: true)
        var starts: [Double] = []
        let text = try await AudioChunker.transcribeAsync(speech(0..<40), maxSeconds: 25) { window in
            try await recovery.decodeAsync(window, using: { part in
                let heard = self.words(part)
                if heard.count > 14 { return Decode(text: "cut", end: .truncated) }
                // Seconds 0 to 9 are the same phrase; everything else is ordinary.
                let repeated = heard.filter { Int($0.dropFirst())! < 10 }.count
                return Decode(text: (Array(repeating: "I am sorry", count: repeated) + heard.dropFirst(repeated)).joined(separator: " "))
            }, onPart: { starts.append($0.chunk.startSeconds) })
        }
        let expected = Array(repeating: "I am sorry", count: 10) + (10..<40).map { "w\($0)" }
        XCTAssertEqual(text, expected.joined(separator: " "))
        XCTAssertEqual(recovery.runs.map(\.text).joined(separator: " "), text)
        XCTAssertEqual(starts, starts.sorted())
        XCTAssertEqual(Set(starts).count, starts.count, "A part heard again is reported once")
        XCTAssertEqual([recovery.repeatChecks, recovery.repeatsCut], [1, 0])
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
