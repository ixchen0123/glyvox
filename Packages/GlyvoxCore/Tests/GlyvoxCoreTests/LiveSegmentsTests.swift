import XCTest
@testable import GlyvoxCore

/// AD-421: live text that becomes the transcript is what transcribing the whole recording gives.
/// The engine below decodes, joins, normalizes and scores like `SherpaTranscriber`, through the same
/// shared code, and what it hears depends only on the samples. Both ways go through the factory.
@MainActor
final class LiveSegmentsTests: XCTestCase {
    private let clock = FakePreviewClock()
    private let issues = Locked<[String]>([])

    // MARK: - The same windows

    /// Any length, delivered in any pieces and released at any moment. 30 and 33 seconds are where the
    /// last windows are cut differently.
    func testEveryLengthGivesTheWholeTranscript() async throws {
        var random = SeededGenerator(seed: 421)
        var lengths = [1, 29.9, 30, 30.01, 32.99, 33, 33.01, 60, 63, 66.5]
        for _ in 0..<(LongTests.enabled ? 60 : 6) { lengths.append(Double.random(in: 25...130, using: &random)) }
        for length in lengths {
            let capture = speech(length, using: &random)
            let engine = TwinSpeech()
            let live = try await transcripts(engine, ASRConfig(kind: .senseVoiceMultilingual, language: "zh"), capture: capture,
                                             commits: Int.random(in: 0...commits(in: capture), using: &random), using: &random)
            XCTAssertEqual(live.live, live.whole, "\(length) s")
            XCTAssertEqual(live.liveWindows, live.wholeWindows, "\(length) s: each window is decoded once")
        }
    }

    /// A window that is not what the recording holds there is never used.
    func testOtherSamplesAreTranscribedAgain() async throws {
        var random = SeededGenerator(seed: 7)
        let capture = speech(70, using: &random)
        var moved = capture
        moved.removeSubrange(100_000..<100_060)
        for heard in [moved, capture + capture] {
            let engine = TwinSpeech()
            let session = session(engine, ASRConfig(kind: .parakeet))
            defer { session.cancel() }
            session.append(heard)
            try await waitUntil { session.metrics.commits >= 2 }
            // The second time, live text got more than the recording kept.
            let finished = await session.finishTranscript(capture: heard.count > capture.count ? Array(capture.prefix(480_000)) : capture)
            XCTAssertNil(finished)
        }
    }

    // MARK: - One text

    /// One window in another script is not another language; the whole text decides, and only then
    /// everything is decoded again in the person's language.
    func testTheWholeTextDecidesAboutTheLanguage() async throws {
        var random = SeededGenerator(seed: 11)
        let capture = speech(70, using: &random)
        let split = AudioChunker.split(capture, maxSeconds: SherpaTranscriber.chunkSeconds)
        XCTAssertEqual(split.count, 3)
        let config = ASRConfig(kind: .senseVoiceMultilingual, language: "")
        let expected = LocalASROutputGuard.expectedLanguages(preferred: SystemLanguages.preferred)
        // A script no one who runs this test expects.
        let foreign = expected.contains("ko") ? "これはなんですか" : "안녕하세요여러분"
        for (scripts, retries) in [([foreign, "good morning everyone here", "see you all again tomorrow then"], false),
                                   ([foreign, foreign, "ok"], true)] {
            let engine = TwinSpeech()
            engine.says.value = Dictionary(uniqueKeysWithValues: zip(split.map { TwinSpeech.key($0.samples) }, scripts))
            engine.saysInALanguage.value = "good morning"
            let live = try await transcripts(engine, config, capture: capture, commits: 2, using: &random)
            XCTAssertEqual(live.whole.adjustments.contains(.languageRetried), retries)
            if retries {
                XCTAssertNil(live.live, "Transcribing the recording decides, as without live text")
            } else {
                XCTAssertEqual(live.live, live.whole)
            }
            XCTAssertEqual(LocalASROutputGuard.decodesAgain(engine.first.value ?? live.whole, hints: .init(), config: config), retries)
        }
    }

    /// The last 30 to 33 seconds are two windows. Their seam follows the whole recording's spacing too.
    func testTwoLastWindowsAreJoinedWithTheOthers() async throws {
        var random = SeededGenerator(seed: 13)
        let capture = speech(24.5 + 32, using: &random, pauseAt: 24.5)
        let split = AudioChunker.split(capture, maxSeconds: SherpaTranscriber.chunkSeconds)
        XCTAssertEqual(split.count, 3)
        let engine = TwinSpeech()
        engine.says.value = Dictionary(uniqueKeysWithValues: zip(split.map { TwinSpeech.key($0.samples) },
                                                                 ["我們用GLYVOX做DEMO然後開ISSUE給", "大家看", "GLYVOX"]))
        let live = try await transcripts(engine, ASRConfig(kind: .senseVoiceMultilingual, language: "zh"), capture: capture, commits: 1, using: &random)
        XCTAssertEqual(live.live, live.whole)
        // Only the first window shows how this recording is spaced; the last two alone would get a space.
        XCTAssertTrue(live.whole.text.lowercased().contains("大家看g"), live.whole.text)
    }

    /// Words the model was unsure of keep their mark and their place in the recording. A correction made
    /// in two windows is one correction.
    func testUnsureWordsAndCorrectionsAreKept() async throws {
        var random = SeededGenerator(seed: 17)
        let capture = speech(70, using: &random)
        let engine = TwinSpeech()
        engine.repeats.value = true
        let live = try await transcripts(engine, ASRConfig(kind: .parakeet), capture: capture, commits: 2, using: &random)
        let result = try XCTUnwrap(live.live)
        XCTAssertEqual(result, live.whole)
        XCTAssertEqual(result.adjustments, [.repetitionTrimmed])
        XCTAssertTrue(result.cues.contains { $0.uncertain && $0.start > 40 })
        XCTAssertEqual(result.cues.map(\.start), result.cues.map(\.start).sorted())
    }

    /// Whole transcription hears a last window of zeros as well, and the engine may write something.
    func testSilentLastWindowIsHeardToo() async throws {
        var random = SeededGenerator(seed: 19)
        // Cut in the silence, which begins inside the first window.
        let capture = speech(28, using: &random) + [Float](repeating: 0, count: 128_000)
        let last = try XCTUnwrap(AudioChunker.split(capture, maxSeconds: SherpaTranscriber.chunkSeconds).last)
        XCTAssertTrue(last.startSeconds > 0 && last.samples.allSatisfy { $0 == 0 })
        let zeros = [Float](repeating: 0, count: 16_000)
        for audio in [capture, zeros] {
            let engine = TwinSpeech()
            let live = try await transcripts(engine, ASRConfig(kind: .parakeet), capture: audio, commits: commits(in: audio), using: &random)
            XCTAssertEqual(live.live, live.whole)
        }
    }

    // MARK: - Released during a decode

    /// The window being decoded at the release is used, not decoded again.
    func testWindowInFlightAtTheReleaseIsUsed() async throws {
        var random = SeededGenerator(seed: 23)
        let capture = speech(34, using: &random)
        let engine = TwinSpeech()
        let whole = try await factory(engine).transcribe(capture, hints: .init(), config: ASRConfig(kind: .parakeet))
        let windows = engine.heard.value
        engine.heard.value = []
        let release = try await finish(engine, capture: capture) { _ in }
        XCTAssertEqual(release.map(comparable), comparable(whole))
        XCTAssertEqual(engine.heard.value, windows)
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(engine.requests.value, 1 + windows.count, "The whole recording, then each window once")
        XCTAssertEqual(issues.value, [])
    }

    /// Everything else falls back: the engine failed, was too slow, or the person cancelled. Nothing is
    /// shown, since the recording is transcribed as usual.
    func testWindowInFlightThatCannotBeUsedGivesNothing() async throws {
        var random = SeededGenerator(seed: 29)
        let capture = speech(34, using: &random)
        let failing = TwinSpeech()
        let failed = try await finish(failing, capture: capture) { _ in failing.fails.value = true }
        XCTAssertNil(failed)
        let slow = try await finish(TwinSpeech(), capture: capture) { _ in self.clock.advance(ModelPreviewPolicy.standard.slowDecodeSeconds + 0.5) }
        XCTAssertNil(slow)
        let engine = TwinSpeech()
        let cancelled = try await finish(engine, capture: capture) { $0.cancel() }
        XCTAssertNil(cancelled)
        XCTAssertLessThanOrEqual(engine.heard.value.count, 1, "The rest is not decoded")
        XCTAssertEqual(issues.value, [])
    }

    /// Work that needs the engine stops the window, so it is decoded with the rest.
    func testWindowStoppedByOtherWorkIsDecodedAtTheEnd() async throws {
        var random = SeededGenerator(seed: 31)
        let capture = speech(34, using: &random)
        let engine = TwinSpeech()
        let whole = try await factory(engine).transcribe(capture, hints: .init(), config: ASRConfig(kind: .parakeet))
        engine.stopsOnce.value = true
        let release = try await finish(engine, capture: capture) { _ in }
        XCTAssertEqual(release.map(comparable), comparable(whole))
    }

    // MARK: - With an installed model

    /// Opt in with an isolated model root, the engine and a folder of recordings. No downloads. The
    /// engine above answers for the shared code; this is whether a real one hears a window the same twice.
    func testInstalledModelGivesTheWholeTranscript() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let name = environment["GLYVOX_LIVE_SEGMENTS_ENGINE"], let folder = environment["GLYVOX_LIVE_SEGMENTS_AUDIO"],
              TestModelFolder.chosen != nil else { throw XCTSkip("Requires an isolated model root, an engine and recordings") }
        let config = ASRConfig(kind: try XCTUnwrap(ASRProviderKind(rawValue: name)), language: environment["GLYVOX_LIVE_SEGMENTS_LANGUAGE"] ?? "")
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.sorted { $0.path < $1.path }
        XCTAssertFalse(files.isEmpty)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("Read a credential"); return nil })
        try await factory.prepare(config)
        for file in files {
            let capture = try AudioFile.load(path: file.path)
            let whole = try await factory.transcribe(capture, hints: .init(), config: config)
            let again = try await factory.transcribe(capture, hints: .init(), config: config)
            let certain = commits(in: capture)
            for committed in Set([0, certain / 2, certain]).sorted() {
                let session = session(factory, config)
                defer { session.cancel() }
                // Only what makes this many windows certain has arrived; the rest comes with the release.
                let windows = AudioChunker.split(capture, maxSeconds: SherpaTranscriber.chunkSeconds)
                let arrived = committed == 0 ? 16_000 : committed == certain ? capture.count
                    : Int((windows[committed - 1].startSeconds + SherpaTranscriber.chunkSeconds + AudioChunker.minimumTailSeconds) * 16_000) + 1
                session.append(Array(capture.prefix(arrived)))
                let end = ContinuousClock.now + .seconds(120)
                while session.metrics.commits < committed, session.isActive, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertEqual(session.metrics.commits, committed, file.lastPathComponent)
                let live = await session.finishTranscript(capture: capture)
                print("LIVE \(name) \(file.lastPathComponent) \(Double(capture.count) / 16_000) s windows=\(windows.count) committed=\(committed)",
                      "characters=\(whole.text.count) cues=\(whole.cues.count) sameTwice=\(comparable(whole) == comparable(again))",
                      "same=\(live.map(comparable) == comparable(whole)) sameText=\(live?.text == whole.text) none=\(live == nil)")
                // Decoded again in another language: the recording is transcribed as without live text.
                if live == nil, whole.adjustments.contains(.languageRetried) { continue }
                XCTAssertEqual(live?.text, whole.text, "\(file.lastPathComponent), \(committed) windows")
                XCTAssertEqual(live.map(comparable), comparable(whole), "\(file.lastPathComponent), \(committed) windows")
            }
        }
        await factory.unloadAll()
        XCTAssertEqual(issues.value, [])
    }

    // MARK: - Helpers

    private typealias Both = (live: Transcript?, whole: Transcript, liveWindows: [Int], wholeWindows: [Int])

    /// `capture` transcribed whole, and as live text that had committed `commits` windows at the release.
    private func transcripts(_ engine: TwinSpeech, _ config: ASRConfig, capture: [Float], commits: Int,
                             using random: inout SeededGenerator) async throws -> Both {
        let whole = try await factory(engine).transcribe(capture, hints: .init(), config: config)
        let wholeWindows = engine.heard.value
        engine.heard.value = []
        let session = session(engine, config)
        defer { session.cancel() }
        var start = 0
        while start < capture.count {
            let end = min(capture.count, start + Int.random(in: 1...160_000, using: &random))
            session.append(Array(capture[start..<end]))
            start = end
        }
        try await waitUntil { session.metrics.commits >= commits }
        let live = await session.finishTranscript(capture: capture)
        return (live.map(comparable), comparable(whole), engine.heard.value, wholeWindows)
    }

    /// Releases while the first window is being decoded, and lets that decode end after `meanwhile`.
    private func finish(_ engine: TwinSpeech, capture: [Float], meanwhile: (ModelPreviewSession) -> Void) async throws -> Transcript? {
        let session = session(engine, ASRConfig(kind: .parakeet))
        let gate = engine.hold()
        session.append(capture)
        try await waitUntil { gate.isWaiting }
        async let finished = session.finishTranscript(capture: capture)
        try await waitUntil { session.isFinishing }
        meanwhile(session)
        gate.open()
        return await finished
    }

    private func factory(_ engine: TwinSpeech) -> EngineFactory {
        EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }, transcriberBuilder: { engine.with($0) })
    }

    private func session(_ engine: TwinSpeech, _ config: ASRConfig) -> ModelPreviewSession { session(factory(engine), config) }

    /// Provisional text is off: only what becomes the transcript is decoded.
    private func session(_ factory: EngineFactory, _ config: ASRConfig) -> ModelPreviewSession {
        var finals = ModelSpeechPreview.finals(factory: factory, request: .init(asr: config, hints: .init()))
        let segment = finals.segment
        finals.segment = { samples in
            // The dictation loaded its model before the microphone opened.
            _ = await factory.transcriber(for: config)
            return try await segment(samples)
        }
        return ModelSpeechPreview.start(decode: { _ in "" }, finals: finals, onText: { _ in },
                                        onIssue: { [issues] issue in issues.withLock { $0.append(issue) } },
                                        now: { [clock] in clock.now }, sleep: { [clock] in try await clock.sleep($0) })
    }

    /// Everything but the time it took.
    private func comparable(_ transcript: Transcript) -> Transcript {
        var copy = transcript
        copy.latencyMs = 0
        return copy
    }

    /// How many windows are certain before the recording ends.
    private func commits(in capture: [Float]) -> Int {
        AudioChunker.split(capture, maxSeconds: SherpaTranscriber.chunkSeconds)
            .count { Double(capture.count) / 16_000 - $0.startSeconds > SherpaTranscriber.chunkSeconds + AudioChunker.minimumTailSeconds }
    }

    /// A new level every 20 ms, so no two windows are alike and a shift of one sample shows.
    private func speech(_ seconds: Double, using random: inout SeededGenerator, pauseAt pause: Double? = nil) -> [Float] {
        let count = Int(seconds * 16_000)
        var audio: [Float] = []
        audio.reserveCapacity(count + 320)
        while audio.count < count { audio.append(contentsOf: repeatElement(Float.random(in: 0.05...0.4, using: &random), count: 320)) }
        audio.removeLast(audio.count - count)
        if let pause {
            let middle = Int(pause * 16_000)
            for index in max(0, middle - 3_200)..<min(count, middle + 3_200) { audio[index] = 0 }
        }
        return audio
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// `SherpaTranscriber` without its runtime.
private final class TwinSpeech: Transcriber {
    /// Holds one decode until it is opened.
    final class Gate: Sendable {
        private let state = Locked((waiter: CheckedContinuation<Void, Never>?.none, isOpen: false))
        var isWaiting: Bool { state.value.waiter != nil }
        func wait() async {
            await withCheckedContinuation { continuation in
                let isOpen = state.withLock { state in
                    if !state.isOpen { state.waiter = continuation }
                    return state.isOpen
                }
                if isOpen { continuation.resume() }
            }
        }
        func open() {
            state.withLock { state in
                defer { state = (nil, true) }
                return state.waiter
            }?.resume()
        }
    }

    let id: String
    /// Shared by the copies `with` makes.
    let heard: Locked<[Int]>
    /// Every time it was asked to transcribe, also when that was stopped before anything was heard.
    let requests: Locked<Int>
    let says: Locked<[Int: String]>
    let saysInALanguage: Locked<String?>
    let first: Locked<Transcript?>
    let repeats: Locked<Bool>
    let fails: Locked<Bool>
    let stopsOnce: Locked<Bool>
    private let gate: Locked<Gate?>
    private let isSenseVoice: Bool

    init() {
        id = ""; isSenseVoice = false
        heard = Locked([]); requests = Locked(0); says = Locked([:]); saysInALanguage = Locked(nil); first = Locked(nil)
        repeats = Locked(false); fails = Locked(false); stopsOnce = Locked(false); gate = Locked(nil)
    }
    private init(_ other: TwinSpeech, _ config: ASRConfig) {
        id = config.engineID; isSenseVoice = config.kind == .senseVoiceMultilingual
        heard = other.heard; requests = other.requests; says = other.says; saysInALanguage = other.saysInALanguage; first = other.first
        repeats = other.repeats; fails = other.fails; stopsOnce = other.stopsOnce; gate = other.gate
    }
    func with(_ config: ASRConfig) -> TwinSpeech { TwinSpeech(self, config) }
    func hold() -> Gate {
        let new = Gate()
        gate.value = new
        return new
    }

    static func key(_ samples: [Float]) -> Int {
        var hasher = Hasher()
        samples.withUnsafeBytes { hasher.combine(bytes: $0) }
        return hasher.finalize()
    }

    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        requests.withLock { $0 += 1 }
        if let held = gate.withLock({ gate in defer { gate = nil }; return gate }) { await held.wait() }
        if stopsOnce.withLock({ stops in defer { stops = false }; return stops }) { throw CancellationError() }
        if fails.value { throw TranscriberError.invalidResponse }
        var tokens: [WordConfidence.Token] = []
        let recovery = LocalASRRecovery(repeats: .cutImpossible)
        var text = try AudioChunker.transcribe(samples, maxSeconds: SherpaTranscriber.chunkSeconds) { window in
            try recovery.decode(window, using: { part in
                heard.withLock { $0.append(Self.key(part)) }
                return decode(part, isForced: hints.language != nil)
            }, onPart: { tokens += $0.tokens })
        }
        let joined = text
        var adjustments: [TranscriptAdjustment] = []
        if isSenseVoice { (text, adjustments) = SpokenTextNormalizer.normalizeCapitalizedOutput(text, vocabulary: hints.vocabulary) }
        var transcript = Transcript(text: text, language: hints.language, engine: id, latencyMs: 1, adjustments: adjustments)
        recovery.report(in: &transcript)
        if isSenseVoice { transcript.textBeforeNormalization = joined }
        transcript.tokens = tokens
        transcript.cues = WordConfidence.marked(WordConfidence.words(tokens), engine: id)
        first.withLock { if $0 == nil { $0 = transcript } }
        return transcript
    }

    /// What was said, or a word for each second. Every fifth word is unsure, and a word that runs on
    /// starts each window, as a cut inside a word leaves it.
    private func decode(_ samples: [Float], isForced: Bool) -> LocalASRDecode {
        if isForced, let said = saysInALanguage.value { return LocalASRDecode(text: said) }
        if let said = says.value[Self.key(samples)] { return LocalASRDecode(text: said) }
        let words = stride(from: 0, to: samples.count, by: 16_000).map { start in
            (start: Double(start) / 16_000, level: Int(samples[start] * 10_000))
        }
        let tokens = words.enumerated().map { index, word in
            WordConfidence.Token(text: (index == 0 ? "" : "▁") + "w\(word.level)", start: word.start, end: word.start + 0.4,
                                 probability: index % 5 == 4 ? 0.1 : 0.95)
        }
        var text = tokens.map { $0.text.replacingOccurrences(of: "▁", with: " ") }.joined()
        // Nobody says this many in one window.
        if repeats.value { text += String(repeating: " again", count: 700) }
        return LocalASRDecode(text: text, tokens: tokens)
    }
}
