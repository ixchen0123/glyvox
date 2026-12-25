#if os(macOS)
import XCTest
@testable import GlyvoxCore

/// AD-288: Transcribe follows a model through its windows and says how long the rest
/// takes once it has measured that. Decoders are scripted and the clock is manual.
@MainActor
final class TranscriptionProgressTests: XCTestCase {
    /// Lets the test release one decode at a time.
    private actor Gate {
        private var permits = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func open() { if waiting.isEmpty { permits += 1 } else { waiting.removeFirst().resume() } }
        func pass() async {
            if permits > 0 { permits -= 1; return }
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    /// Decodes through `AudioChunker` like the app's local engines; loading takes 100 s and each window 10 s.
    private struct Speech: Transcriber {
        let id = "progress-fixture"
        let gate: Gate
        let clock: Locked<Double>
        func isReady() async -> Bool { false }
        func prepare() async throws { clock.withLock { $0 += 100 } }
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            let text = try await AudioChunker.transcribeAsync(samples, maxSeconds: 25) { _ in
                await gate.pass()
                clock.withLock { $0 += 10 }
                return "word"
            }
            return Transcript(text: text, engine: id, latencyMs: 1)
        }
    }

    private func fixture() throws -> (URL, AppSettings, HistoryStore) {
        let suite = "transcription-progress-\(UUID())"
        let root = TestScratch.directory.appendingPathComponent(suite)
        let history = try HistoryStore(directory: root)
        addTeardownBlock {
            try history.close()
            try FileManager.default.removeItem(at: root)
            TestScratch.removeDefaults(suite)
        }
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet, language: "en")
        return (root, settings, history)
    }

    private func recording(_ history: HistoryStore, seconds: Int) throws -> RecordingAsset {
        try history.saveRecording(samples: Array(repeating: 0.125, count: seconds * 16_000), source: .meeting)
    }

    private func runner(_ history: HistoryStore, _ root: URL, clock: Locked<Double>, factory: EngineFactory? = nil,
                        decode: @escaping MediaJobRunner.WindowDecoder = { _, _, _ in [] }) -> MediaJobRunner {
        MediaJobRunner(history: history, directory: root,
                       factory: factory ?? EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil }),
                       credentialReader: { _ in XCTFail(); return nil }, windowDecoder: decode, now: { clock.value })
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !condition() {
            guard Date() < deadline else { XCTFail("Timed out waiting for \(what)"); throw MediaError.busy }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func selection(refinement: String? = nil) -> MediaDictationSelection {
        .init(profileID: RefinementProfile.cleanID, engineID: "e", model: "Model", language: "en", chineseScript: .auto,
              uploadsAudio: false, refinement: refinement)
    }

    // MARK: - Windows and speed

    func testTheChunkerReportsEachFinishedWindowAndNothingAfterCancellation() async throws {
        let samples = [Float](repeating: 0.1, count: 60 * 16_000)
        let ends = AudioChunker.split(samples, maxSeconds: 25).reduce(into: [0]) { $0.append($0.last! + $1.samples.count) }
        let shares = ends.map { Double($0) / Double(samples.count) }
        let heard = Locked<[Double]>([])
        let report: @Sendable (Double) -> Void = { share in heard.withLock { $0.append(share) } }
        let text = try DecodeProgress.$report.withValue(report) { try AudioChunker.transcribe(samples, maxSeconds: 25) { _ in "a" } }
        XCTAssertEqual(heard.value, shares)
        XCTAssertGreaterThan(shares.count, 3)
        heard.value = []
        let same = try await DecodeProgress.$report.withValue(report) { try await AudioChunker.transcribeAsync(samples, maxSeconds: 25) { _ in "a" } }
        XCTAssertEqual(heard.value, shares)
        XCTAssertEqual(text, same)
        // Dictation binds nothing, and its text is the same.
        heard.value = []
        XCTAssertEqual(try AudioChunker.transcribe(samples, maxSeconds: 25) { _ in "a" }, text)
        XCTAssertEqual(heard.value, [])

        let cancelled = Task {
            try await DecodeProgress.$report.withValue(report) {
                try await AudioChunker.transcribeAsync(samples, maxSeconds: 25) { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return "a"
                }
            }
        }
        do { _ = try await cancelled.value; XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(heard.value, [0])
    }

    func testTheTimeLeftNeedsAMeasuredSpeed() {
        var pace = TranscriptionPace()
        XCTAssertNil(pace.secondsRemaining(of: 600))
        pace.begin(at: 0, now: 0)
        // The model loaded in the meantime.
        pace.begin(at: 0, now: 50)
        // The first window is the slowest.
        pace.add(20, at: 54)
        XCTAssertNil(pace.secondsRemaining(of: 600), "Four seconds say too little")
        pace.add(80, at: 58)
        XCTAssertEqual(pace.secondsRemaining(of: 600)!, 52, accuracy: 0.001)
        // A window decoded again neither moves the start nor counts twice.
        pace.begin(at: 0, now: 59)
        pace.add(20, at: 60)
        XCTAssertEqual(pace.secondsRemaining(of: 600)!, 52, accuracy: 0.001)
        // Silence is passed over, not decoded.
        pace.skip(to: 300, now: 61)
        XCTAssertNil(pace.secondsRemaining(of: 600))
        pace.add(310, at: 71)
        XCTAssertEqual(pace.secondsRemaining(of: 600)!, 290, accuracy: 0.001)
        // The recent speed counts, not the average since the start.
        for step in 1...20 { pace.add(310 + Double(step), at: 71 + Double(step) * 10) }
        XCTAssertEqual(pace.secondsRemaining(of: 600)!, 2_700, accuracy: 1)
    }

    // MARK: - Jobs

    func testAShortFileShowsProgressThroughTheRealPipelineAndLoadingIsNotSpeed() async throws {
        let (root, settings, history) = try fixture()
        let gate = Gate(), clock = Locked(1_000.0)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil },
                                    transcriberBuilder: { _ in Speech(gate: gate, clock: clock) })
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: root),
                                         profiles: ProfileStore(directory: root), history: nil, factory: factory)
        let runner = runner(history, root, clock: clock, factory: factory)
        let asset = try recording(history, seconds: 90)
        let windows = AudioChunker.split([Float](repeating: 0.125, count: 90 * 16_000), maxSeconds: 25).map { Double($0.samples.count) / 16_000 }
        runner.transcribeRecording(asset, configuration: .init(), dictation: pipeline.mediaDictation(refine: false))
        try await until("the stage") { runner.document?.stage == .transcribing }
        XCTAssertNil(runner.progress, "Nothing is measured yet")
        XCTAssertNil(runner.secondsRemaining)

        var decoded = 0.0
        for (index, window) in windows.dropLast().enumerated() {
            await gate.open()
            decoded += window
            try await until("window \(index)") { (runner.progress ?? 0) >= decoded / 90 - 0.001 }
            XCTAssertEqual(try XCTUnwrap(runner.progress), decoded / 90, accuracy: 0.001)
            // 10 s per window, without the 100 s of loading.
            XCTAssertEqual(try XCTUnwrap(runner.secondsRemaining), (90 - decoded) * Double(index + 1) * 10 / decoded, accuracy: 0.01)
        }
        await gate.open()
        await runner.finished()
        XCTAssertEqual(runner.document?.stage, .completed, runner.issue ?? "")
        XCTAssertNil(runner.progress)
        XCTAssertNil(runner.secondsRemaining)
    }

    func testResumeStartsWhereTheCheckpointEndedAndIgnoresTheEarlierRun() async throws {
        let (root, _, history) = try fixture()
        let clock = Locked(0.0), gate = Gate()
        let runner = runner(history, root, clock: clock)
        var plain = MediaConfiguration(identifySpeakers: false)
        plain.dictation = selection()
        var saved = try history.createDocument(asset: recording(history, seconds: 60), title: "Paused", configuration: plain)
        saved.stage = .paused; saved.completedSeconds = 30
        saved = try history.updateDocument(saved)
        let reports = Locked<[@Sendable (Double) -> Void]>([])
        let request = MediaDictationRequest(selection: selection(), recognize: { samples in
            XCTAssertEqual(samples.count, 30 * 16_000, "Only the unfinished part")
            if let report = DecodeProgress.report { reports.withLock { $0.append(report) } }
            await gate.pass()
            try Task.checkCancellation()
            return .init(raw: "rest", text: "rest")
        }, refine: { .init(text: $0) })
        runner.resume(id: saved.id, dictation: request)
        try await until("the first run") { reports.value.count == 1 }
        XCTAssertEqual(runner.progress, 0.5)
        XCTAssertNil(runner.secondsRemaining, "The finished half says nothing about this run's speed")
        reports.value[0](0)
        clock.value = 10
        reports.value[0](0.5)
        try await until("a report") { runner.progress == 0.75 }
        XCTAssertEqual(try XCTUnwrap(runner.secondsRemaining), 10, accuracy: 0.001)
        // A second decode of the same audio never moves the bar back.
        reports.value[0](0)
        reports.value[0](0.2)
        reports.value[0](0.6)
        try await until("later audio") { (runner.progress ?? 0) > 0.75 }
        XCTAssertEqual(try XCTUnwrap(runner.progress), 0.8, accuracy: 0.001)

        runner.cancel()
        await gate.open()
        await runner.finished()
        XCTAssertEqual(runner.document?.completedSeconds, 30, "A report is not a checkpoint")
        XCTAssertNil(runner.progress)

        runner.resume(id: saved.id, dictation: request)
        try await until("the second run") { reports.value.count == 2 }
        reports.value[0](1)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(runner.progress, 0.5, "A late report from the paused run")
        await gate.open()
        await runner.finished()
        XCTAssertEqual(runner.document?.stage, .completed, runner.issue ?? "")
    }

    func testARefinedTranscriptShowsNoTimeLeft() async throws {
        let (root, _, history) = try fixture()
        let clock = Locked(0.0), gate = Gate()
        let runner = runner(history, root, clock: clock)
        let request = MediaDictationRequest(selection: selection(refinement: "openAI/model"), recognize: { _ in
            DecodeProgress.report?(0)
            clock.value = 20
            DecodeProgress.report?(0.5)
            await gate.pass()
            DecodeProgress.report?(1)
            return .init(raw: "a", text: "a", refinement: .init(run: {
                await gate.pass()
                return .init(text: "a")
            }))
        }, refine: { .init(text: $0) })
        runner.transcribeRecording(try recording(history, seconds: 10), configuration: .init(), dictation: request)
        try await until("half") { runner.progress == 0.5 }
        XCTAssertNil(runner.secondsRemaining, "Nobody knows how long refinement takes")
        await gate.open()
        try await until("refining") { runner.isRefining }
        XCTAssertTrue(runner.canPause, "The words are saved, and Resume refines them (AD-413)")
        XCTAssertNil(runner.secondsRemaining)
        await gate.open()
        await runner.finished()
        XCTAssertEqual(runner.outcome.map { if case .completed = $0 { true } else { false } }, true)
    }

    func testATimedJobResumesItsBarAndMeasuresFromTheDecoder() async throws {
        let (root, _, history) = try fixture()
        let clock = Locked(0.0), gate = Gate()
        let runner = runner(history, root, clock: clock) { samples, offset, _ in
            // Loading, then decoding at two and a half times real time.
            if offset == 25 { clock.withLock { $0 += 60 } }
            DecodeProgress.report?(0)
            await gate.pass()
            clock.withLock { $0 += Double(samples.count) / 16_000 / 2.5 }
            DecodeProgress.report?(1)
            return [.init(start: offset, end: offset + Double(samples.count) / 16_000, text: "a ", timing: .segment)]
        }
        let configuration = MediaConfiguration(language: "en", identifySpeakers: false, localModel: .qwenLarge)
        var saved = try history.createDocument(asset: recording(history, seconds: 100), title: "Timed", configuration: configuration)
        saved.stage = .paused; saved.completedSeconds = 25
        saved.words = [.init(start: 0, end: 25, text: "a ", timing: .segment)]
        saved.rebuildTurns()
        saved = try history.updateDocument(saved)
        runner.resume(id: saved.id)
        try await until("the saved part") { runner.progress != nil }
        XCTAssertEqual(runner.progress, 0.25)
        XCTAssertNil(runner.secondsRemaining)
        await gate.open()
        try await until("one window") { (runner.document?.completedSeconds ?? 0) > 25 }
        let done = try XCTUnwrap(runner.document?.completedSeconds)
        try await until("its progress") { abs((runner.progress ?? 0) - done / 100) < 0.0001 }
        XCTAssertEqual(try XCTUnwrap(runner.secondsRemaining), (100 - done) / 2.5, accuracy: 0.001)
        for _ in 0..<4 { await gate.open() }
        await runner.finished()
        XCTAssertEqual(runner.document?.stage, .completed, runner.issue ?? "")
    }
}
#endif
