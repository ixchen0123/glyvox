import XCTest
@testable import GlyvoxCore

/// Transcribe marks a passage the model could not finish and goes on with the file. Dictation
/// still fails there instead (AD-263). Decoders are scripted; no model is loaded.
@MainActor
final class TranscriptGapTests: XCTestCase {
    private typealias Gap = TranscriptGap

    private func fixture() throws -> (URL, HistoryStore) {
        let root = TestScratch.directory.appendingPathComponent("transcript-gaps-\(UUID())")
        let history = try HistoryStore(directory: root)
        addTeardownBlock {
            try history.close()
            try FileManager.default.removeItem(at: root)
        }
        return (root, history)
    }

    private func recording(_ history: HistoryStore, seconds: Int) throws -> RecordingAsset {
        try history.saveRecording(samples: Array(repeating: 0.125, count: seconds * 16_000), source: .imported)
    }

    private func runner(_ history: HistoryStore, _ root: URL, decode: @escaping MediaJobRunner.WindowDecoder) -> MediaJobRunner {
        MediaJobRunner(history: history, directory: root,
                       factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("Read a credential"); return nil }),
                       credentialReader: { _ in XCTFail("Read a credential"); return nil }, windowDecoder: decode)
    }

    private func document(gaps: [Gap]?, words: [TranscriptWord]) -> TranscriptDocument {
        var document = TranscriptDocument(recordingID: "r", title: "Weekly", configuration: .init(language: "en", identifySpeakers: false, localModel: .qwenLarge))
        document.words = words
        document.gaps = gaps
        document.stage = .completed
        document.transcriptionComplete = true
        document.rebuildTurns()
        return document
    }

    private let spoken: [TranscriptWord] = [.init(start: 0, end: 60, text: "Before. ", timing: .segment),
                                            .init(start: 61, end: 90, text: "After. ", timing: .segment)]

    // MARK: - Recovery

    func testRecoveryMarksOnlyThePartItCannotFinishAndOnlyWhenAsked() throws {
        // Seconds 8 and 9 never decode; everything else does.
        let samples = (0..<20).flatMap { [Float](repeating: Float($0 + 1) / 1000, count: 15_000) + [Float](repeating: 0, count: 1000) }
        func decode(_ part: [Float]) -> LocalASRDecode {
            let heard = Set(part.filter { $0 > 0 }).map { Int(($0 * 1000).rounded()) - 1 }.sorted()
            return heard.contains(8) ? LocalASRDecode(text: "loop", end: .truncated)
                : LocalASRDecode(text: heard.map { "w\($0)" }.joined(separator: " "))
        }
        XCTAssertThrowsError(try LocalASRRecovery(now: { 0 }).decode(samples, using: decode), "Dictation keeps the recording instead")
        let recovery = LocalASRRecovery(marksGaps: true, now: { 0 })
        let text = try recovery.decode(samples, using: decode)
        XCTAssertEqual(recovery.gaps.count, 1)
        let gap = try XCTUnwrap(recovery.gaps.first)
        XCTAssertLessThanOrEqual(gap.start, 8)
        XCTAssertGreaterThanOrEqual(gap.end, 9)
        XCTAssertLessThan(gap.end - gap.start, LocalASRRecovery.splitSeconds)
        // Text, runs and gaps cover the recording once, in order.
        XCTAssertEqual(recovery.runs.map(\.text).joined(separator: " "), text)
        let spans = (recovery.runs.map { ($0.start, $0.end) } + [(gap.start, gap.end)]).sorted { $0.0 < $1.0 }
        XCTAssertEqual(spans.first?.0, 0)
        XCTAssertEqual(spans.last?.1, 20)
        for (one, next) in zip(spans, spans.dropFirst()) { XCTAssertEqual(one.1, next.0) }
        var transcript = Transcript(text: text, engine: "e", latencyMs: 0)
        recovery.report(in: &transcript)
        XCTAssertEqual(transcript.gaps, recovery.gaps)
        // Cancelling is never a gap.
        XCTAssertThrowsError(try LocalASRRecovery(marksGaps: true).decode(samples) { _ in throw CancellationError() }) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testAnUnmarkedTranscriptCarriesNothingExtra() throws {
        let recovery = LocalASRRecovery(marksGaps: true)
        var transcript = Transcript(text: try recovery.decode([0.1, 0.1]) { _ in LocalASRDecode(text: "hi") }, engine: "e", latencyMs: 0)
        let plain = transcript
        recovery.report(in: &transcript)
        XCTAssertEqual(transcript, plain)
    }

    func testOnlyTranscribeAsksForGapsAndWindowsKeepTheirTimes() async throws {
        let asked = Locked<[Bool]>([])
        struct Speech: Transcriber {
            let id: String, asked: Locked<[Bool]>
            func prepare() async throws {}
            func unload() async {}
            func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
                asked.withLock { $0.append(hints.marksGaps) }
                var transcript = Transcript(text: "one two", engine: id, latencyMs: 0)
                guard hints.marksGaps else { return transcript }
                transcript.gaps = [.init(start: 4, end: 7)]
                transcript.runs = [.init(text: "one", start: 0, end: 4), .init(text: "two", start: 7, end: 10)]
                return transcript
            }
        }
        let config = ASRConfig(kind: .qwen3, language: "en")
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                    transcriberBuilder: { _ in Speech(id: config.engineID, asked: asked) })
        let window = try await factory.transcribeMediaWindow(Array(repeating: 0.1, count: 160_000), offset: 100, config: config)
        XCTAssertEqual(window.words.map(\.text), ["one ", "two "])
        XCTAssertEqual(window.words.map(\.start), [100, 107])
        XCTAssertEqual(window.words.map(\.end), [104, 110])
        XCTAssertEqual(window.gaps, [.init(start: 104, end: 107)])
        let dictated = try await factory.transcribe(Array(repeating: 0.1, count: 160_000), hints: .init(language: "en"), config: config)
        XCTAssertTrue(dictated.gaps.isEmpty)
        XCTAssertEqual(asked.value, [true, false])
        await factory.unloadAll()
    }

    // MARK: - Jobs

    func testAStuckWindowIsMarkedAndTheRestIsTranscribed() async throws {
        let (root, history) = try fixture()
        let asset = try recording(history, seconds: 60)
        let runner = runner(history, root) { samples, offset, _ in
            let end = offset + Double(samples.count) / 16_000
            guard offset > 0, offset < 25 else { return [.init(start: offset, end: end, text: "words ")] }
            return MediaWindow(words: [.init(start: offset + 3, end: end, text: "middle ")], gaps: [.init(start: offset, end: offset + 3)])
        }
        runner.transcribeRecording(asset, configuration: .init(identifySpeakers: false))
        await runner.finished()
        let saved = try XCTUnwrap(history.documents().first)
        XCTAssertEqual(saved.stage, .completed)
        XCTAssertEqual(saved.completedSeconds, 60)
        XCTAssertEqual(saved.gaps?.count, 1)
        XCTAssertNil(saved.issue)
        XCTAssertNotNil(saved.gapNotice)
        guard case .completed = runner.outcome else { return XCTFail("\(String(describing: runner.outcome))") }
    }

    /// Before, such a job stopped at the same passage on every Resume.
    func testAJobStoppedBeforeGapsExistedFinishesOnResume() async throws {
        let (root, history) = try fixture()
        let asset = try recording(history, seconds: 40)
        var stuck = try history.createDocument(asset: asset, title: "Old", configuration: .init(identifySpeakers: false))
        stuck.words = [.init(start: 0, end: 20, text: "Kept ")]
        stuck.completedSeconds = 20
        stuck.stage = .failed
        stuck.issue = LocalASRRecovery.incomplete.localizedDescription
        stuck.rebuildTurns()
        stuck = try history.updateDocument(stuck)
        let runner = runner(history, root) { samples, offset, _ in
            MediaWindow(gaps: [.init(start: offset, end: offset + Double(samples.count) / 16_000)])
        }
        runner.resume(id: stuck.id)
        await runner.finished()
        let saved = try XCTUnwrap(history.document(id: stuck.id))
        XCTAssertEqual(saved.stage, .completed)
        XCTAssertEqual(saved.words, stuck.words)
        XCTAssertEqual(saved.gaps, [.init(start: 20, end: 40)])
        XCTAssertNil(saved.issue)
    }

    func testATranscriptOfNothingButGapsFailsAndStartsOverOnResume() async throws {
        let (root, history) = try fixture()
        let asset = try recording(history, seconds: 40)
        let works = Locked(false)
        let runner = runner(history, root) { samples, offset, _ in
            let end = offset + Double(samples.count) / 16_000
            return works.value ? [.init(start: offset, end: end, text: "words ")] : MediaWindow(gaps: [.init(start: offset, end: end)])
        }
        runner.transcribeRecording(asset, configuration: .init(identifySpeakers: false))
        await runner.finished()
        let failed = try XCTUnwrap(history.documents().first)
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertFalse(failed.transcriptionComplete)
        XCTAssertNil(failed.gaps)
        XCTAssertEqual(failed.issue, LocalASRRecovery.incomplete.localizedDescription)
        works.value = true
        runner.resume(id: failed.id)
        await runner.finished()
        let saved = try XCTUnwrap(history.document(id: failed.id))
        XCTAssertEqual(saved.stage, .completed)
        XCTAssertEqual(saved.words.first?.start, 0, "The part that failed first is tried again")
        XCTAssertNil(saved.gaps)
    }

    /// The same without times: the section keeps its text, and saved audio transcribed for a
    /// single text, which has no place for a mark, still fails.
    func testTextOnlyMarksThePartAndAnEmptySectionIsNotAFailure() async throws {
        struct Speech: Transcriber {
            let id: String, text: String
            func prepare() async throws {}
            func unload() async {}
            func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
                guard hints.marksGaps else { throw LocalASRRecovery.incomplete }
                var transcript = Transcript(text: text, engine: id, latencyMs: 0)
                transcript.gaps = [.init(start: 5, end: 8)]
                return transcript
            }
        }
        for text in ["We agreed on Friday.", ""] {
            let (root, history) = try fixture()
            let suite = "transcript-gaps-\(UUID())"
            defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
            let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
            settings.asr = ASRConfig(kind: .parakeet, language: "en")
            settings.llm = LLMConfig(kind: .none)
            let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("Read a credential"); return nil },
                                        transcriberBuilder: { Speech(id: $0.engineID, text: text) })
            let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: root), profiles: ProfileStore(directory: root),
                                             history: history, factory: factory, requestMicrophoneAccess: { XCTFail("Asked for the microphone"); return false })
            let runner = MediaJobRunner(history: history, directory: root, factory: factory, windowDecoder: { _, _, _ in XCTFail("Timed"); return [] })
            runner.transcribeRecording(try recording(history, seconds: 20), configuration: .init(), dictation: pipeline.mediaDictation(refine: false))
            await runner.finished()
            let saved = try XCTUnwrap(history.documents().first)
            if text.isEmpty {
                XCTAssertEqual(saved.stage, .failed, "Nothing but a gap")
                XCTAssertNil(saved.gaps)
            } else {
                XCTAssertEqual(saved.stage, .completed, runner.issue ?? "")
                XCTAssertEqual(saved.gaps, [.init(start: 5, end: 8)])
                XCTAssertEqual(saved.text, text)
                XCTAssertEqual(try TranscriptExport.data(saved, format: .txt), Data((text + "\n" + TranscriptGap(start: 5, end: 8).mark).utf8))
            }
            await factory.unloadAll()
        }
    }

    /// Only an unfinished passage is marked. Everything else stops the job, as before.
    func testOtherFailuresStillStopTheJob() async throws {
        for error in [TranscriberError.modelNotDownloaded, TranscriberError.timedOut, CocoaError(.fileReadNoSuchFile),
                      URLError(.networkConnectionLost), LocalASRRecovery.incomplete] as [any Error] {
            let (root, history) = try fixture()
            let asset = try recording(history, seconds: 40)
            let runner = runner(history, root) { samples, offset, _ in
                guard offset == 0 else { throw error }
                return [.init(start: 0, end: Double(samples.count) / 16_000, text: "words ")]
            }
            runner.transcribeRecording(asset, configuration: .init(identifySpeakers: false))
            await runner.finished()
            let saved = try XCTUnwrap(history.documents().first)
            XCTAssertEqual(saved.stage, .failed, "\(error)")
            XCTAssertNil(saved.gaps, "\(error)")
            XCTAssertLessThan(saved.completedSeconds, 40)
        }
    }

    // MARK: - Documents

    func testOlderDocumentsOpenAndUnmarkedOnesAreWrittenAsBefore() throws {
        let plain = document(gaps: nil, words: spoken)
        let data = try JSONEncoder().encode(plain)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("gaps"))
        XCTAssertNil(try JSONDecoder().decode(TranscriptDocument.self, from: data).gaps)
        XCTAssertNil(plain.gapNotice)
        XCTAssertEqual(plain.passages, plain.turns.indices.map { .turn($0) })
        for original in [false, true] {
            XCTAssertEqual(plain.readableText(original: original), original ? plain.originalText : plain.text)
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: TranscriptExport.data(plain, format: .json)) as? [String: Any])
        XCTAssertNil(json["gaps"])
        XCTAssertFalse(String(decoding: try TranscriptExport.data(plain, format: .vtt), as: UTF8.self).contains("NOTE"))
    }

    func testAMarkSitsBetweenThePassagesAroundItInEveryFormat() throws {
        // One second apart and short enough to be one passage, which they are without the gap.
        let close: [TranscriptWord] = [.init(start: 50, end: 60, text: "Before. ", timing: .segment),
                                       .init(start: 61, end: 70, text: "After. ", timing: .segment)]
        XCTAssertEqual(document(gaps: nil, words: close).passages, [.turn(0)])
        let marked = document(gaps: [.init(start: 60, end: 61)], words: close)
        XCTAssertEqual(marked.passages, [.turn(0), .gap(.init(start: 60, end: 61)), .turn(1)])
        let mark = TranscriptGap(start: 60, end: 61).mark
        XCTAssertTrue(mark.contains("1:00–1:01"), mark)
        for text in [marked.readableText(original: false), marked.readableText(original: true), marked.textForCopy(original: false),
                     marked.textForCopy(original: true), String(decoding: try TranscriptExport.data(marked, format: .txt), as: UTF8.self)] {
            let places = ["Before.", mark, "After."].compactMap { text.range(of: $0)?.lowerBound }
            XCTAssertEqual(places.count, 3, text)
            XCTAssertEqual(places, places.sorted(), text)
        }
        // The search index and the words themselves stay what was said.
        XCTAssertFalse(marked.text.contains(mark))
        XCTAssertFalse(marked.originalText.contains(mark))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: TranscriptExport.data(marked, format: .json)) as? [String: Any])
        XCTAssertEqual(json["gaps"] as? [[String: Double]], [["start": 60, "end": 61]])
        XCTAssertEqual((json["turns"] as? [Any])?.count, 2)
    }

    func testSubtitlesNeverShowAMark() throws {
        let marked = document(gaps: [.init(start: 60, end: 61)], words: spoken)
        let srt = String(decoding: try TranscriptExport.data(marked, format: .srt), as: UTF8.self)
        XCTAssertEqual(srt.components(separatedBy: " --> ").count - 1, 2)
        XCTAssertFalse(srt.contains("1:00–1:01"))
        let vtt = String(decoding: try TranscriptExport.data(marked, format: .vtt), as: UTF8.self)
        // A WebVTT comment is not shown. It must not hold the arrow and ends at a blank line.
        let note = try XCTUnwrap(vtt.components(separatedBy: "\n\n").first { $0.hasPrefix("NOTE") })
        XCTAssertTrue(note.contains("1:00–1:01"))
        XCTAssertFalse(note.contains("-->"))
        XCTAssertEqual(vtt.components(separatedBy: " --> ").count - 1, 2)
        XCTAssertTrue(SubtitleCues.make(marked).allSatisfy { $0.end <= 60_000 || $0.start >= 61_000 })
    }

    func testGapsAtTheEndsAndLongTimesReadWell() {
        let marked = document(gaps: [.init(start: 0, end: 2.4), .init(start: 3_725.2, end: 3_730.6)],
                              words: [.init(start: 3, end: 30, text: "Only. ", timing: .segment)])
        XCTAssertEqual(marked.passages, [.gap(.init(start: 0, end: 2.4)), .turn(0), .gap(.init(start: 3_725.2, end: 3_730.6))])
        // Whole seconds that cover the gap.
        XCTAssertEqual(TranscriptGap(start: 0, end: 2.4).timeRange, "0:00–0:03")
        XCTAssertEqual(TranscriptGap(start: 3_725.2, end: 3_730.6).timeRange, "1:02:05–1:02:11")
    }

    // MARK: - Summary

    func testASummaryRequestSaysWhereSpeechIsMissing() throws {
        let marked = document(gaps: [.init(start: 60, end: 61)], words: spoken), plain = document(gaps: nil, words: spoken)
        let request = try XCTUnwrap(MeetingSummaryPrompt.requests(for: marked, template: .brief).first)
        let lines = request.transcript.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[1].hasPrefix("[") && lines[1].contains("1:00–1:01"))
        XCTAssertTrue(request.profile.instructions.contains("not transcribed"))
        XCTAssertFalse(try XCTUnwrap(MeetingSummaryPrompt.requests(for: plain, template: .brief).first).profile.instructions.contains("not transcribed"))
        // The saved summary says so itself, whatever the model wrote.
        XCTAssertEqual(MeetingSummaryPrompt.combine(["- Done"], for: plain), "- Done")
        XCTAssertTrue(MeetingSummaryPrompt.combine(["- Done"], for: marked).hasPrefix("- Done\n\n"))
    }
}
