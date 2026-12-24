import Foundation
@testable import GlyvoxCore
import XCTest
#if canImport(WhisperKit)
import WhisperKit
#endif

final class WordConfidenceTests: XCTestCase {
    /// Measurement harness for eval/asr-confidence (AD-190), skipped unless
    /// GLYVOX_CONFIDENCE_EVAL names a job file. It transcribes each recording
    /// with one engine and writes the text and word cues as JSON lines, so the
    /// thresholds come from real recordings rather than a guess. Models load
    /// from GLYVOX_E2E_MODEL_ROOT (Debug), never downloaded here.
    func testDumpCuesForEvaluation() async throws {
        guard let jobPath = ProcessInfo.processInfo.environment["GLYVOX_CONFIDENCE_EVAL"] else {
            throw XCTSkip("Set GLYVOX_CONFIDENCE_EVAL to an eval/asr-confidence job file")
        }
        struct Job: Decodable { let engine: String; let corpus: String; let output: String; let corpora: [String]? }
        struct Item: Decodable { let id: String; let corpus: String; let language: String?; let path: String }
        struct Row: Encodable {
            struct Word: Encodable { let text: String; let start: Double; let end: Double; let confidence: Double?; let uncertain: Bool }
            let id: String; let engine: String; let text: String; let latencyMs: Int; let words: [Word]; let error: String?
        }
        // Without a folder of its own the run measures nothing.
        guard TestModelFolder.chosen != nil else { return XCTFail("Set GLYVOX_E2E_MODEL_ROOT to the folder of the models to measure") }
        let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: URL(fileURLWithPath: jobPath)))
        let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: URL(fileURLWithPath: job.corpus)))
            .filter { job.corpora?.contains($0.corpus) ?? true }
        let transcriber = try Self.transcriber(job.engine)
        // Apple Speech assets are system downloads: measure only installed ones.
        if job.engine.hasPrefix("apple") {
            guard await transcriber.isReady() else { throw XCTSkip("Apple Speech assets for \(job.engine) are not installed") }
        } else {
            try await transcriber.prepare()
        }
        FileManager.default.createFile(atPath: job.output, contents: nil)
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: job.output))
        defer { try? output.close() }
        let encoder = JSONEncoder()
        for item in items {
            let language = item.language == "auto" ? nil : item.language
            let row: Row
            do {
                let samples = try AudioFile.load(path: item.path)
                let transcript = try await transcriber.transcribe(samples: samples, hints: TranscriptionHints(language: language))
                row = Row(id: item.id, engine: transcript.engine, text: transcript.text, latencyMs: transcript.latencyMs,
                          words: transcript.cues.map { .init(text: $0.text, start: $0.start, end: $0.end,
                                                             confidence: $0.confidence, uncertain: $0.uncertain) },
                          error: nil)
            } catch {
                row = Row(id: item.id, engine: job.engine, text: "", latencyMs: 0, words: [], error: String(describing: error))
            }
            try output.write(contentsOf: encoder.encode(row) + Data("\n".utf8))
        }
    }

    private static func transcriber(_ spec: String) throws -> any Transcriber {
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        // "-plain" runs the decode without word confidence, to check the text
        // is the same either way.
        case "coreml": return FluidAudioTranscriber(modelID: value)
        case "gguf": return GGUFTranscriber(modelID: value, readsWords: true)
        case "gguf-plain": return GGUFTranscriber(modelID: value, readsWords: false)
        case "whisperkit": return WhisperKitTranscriber(variant: value)
        case "qwen3": return Qwen3ASRTranscriber(modelId: value, scoresWords: true)
        case "qwen3-plain": return Qwen3ASRTranscriber(modelId: value, scoresWords: false)
        case "apple": return AppleSpeechTranscriber(locale: value, readsConfidence: true)
        case "apple-plain": return AppleSpeechTranscriber(locale: value, readsConfidence: false)
        case "sherpa":
            guard let model = SherpaTranscriber.Model(rawValue: value) else { throw XCTSkip("Unknown sherpa model \(value)") }
            return SherpaTranscriber(model: model)
        default: throw XCTSkip("Unknown engine \(spec)")
        }
    }

    /// Qwen3-ASR's score costs decoding time, so it runs only for a measured
    /// model and only when the request asks for it (review before pasting).
    func testQwenScoresOnlyMeasuredModelsWhenAsked() async {
        let measured = Qwen3ASRTranscriber(modelId: "aufklarer/Qwen3-ASR-1.7B-MLX-5bit")
        let unmeasured = Qwen3ASRTranscriber(modelId: "aufklarer/Qwen3-ASR-0.6B-MLX-4bit")
        let asked = TranscriptionHints(scoresWords: true)
        let measuredDefault = await measured.scores(TranscriptionHints())
        let measuredAsked = await measured.scores(asked)
        let unmeasuredAsked = await unmeasured.scores(asked)
        XCTAssertFalse(measuredDefault)
        XCTAssertTrue(measuredAsked)
        XCTAssertFalse(unmeasuredAsked)
        XCTAssertNotNil(WordConfidence.thresholds[measured.id])
    }

    /// Qwen3-ASR is scored by re-reading its own transcript, which must be
    /// split the way Qwen2's pre-tokenizer splits it, and a Chinese character
    /// spread over byte-level tokens keeps the lowest of their probabilities.
    func testQwenTranscriptSplitsLikeQwenAndJoinsByteTokens() throws {
        XCTAssertEqual(Qwen3TokenConfidence.pretokens("Hello, world 12 it's 你好"),
                       ["Hello", ",", " world", " ", "1", "2", " it", "'s", " 你好"])

        let folder = TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Byte-level forms: "Ġ" is a space; "ä½" and "ł" are the bytes E4 BD and A0 of 你.
        let vocab = ["Hello": 0, "Ġworld": 1, "ä½": 2, "ł": 3]
        let url = folder.appendingPathComponent("vocab.json")
        try JSONSerialization.data(withJSONObject: vocab).write(to: url)
        let tokenizer = try XCTUnwrap(Qwen3TokenConfidence.tokenizer(vocabulary: url))

        let pieces = Qwen3TokenConfidence.pieces([0, 1, 2, 3], probabilities: [0.9, 0.8, 0.3, 0.7], tokenizer: tokenizer)
        XCTAssertEqual(pieces, [.init(text: "Hello", tokens: 0..<1, probability: 0.9),
                                .init(text: " world", tokens: 1..<2, probability: 0.8),
                                .init(text: "你", tokens: 2..<4, probability: 0.3)])
        let words = WordConfidence.words(pieces.map { .init(text: $0.text, start: 0, end: 1, probability: $0.probability) })
        XCTAssertEqual(words.map(\.text), ["Hello", "world", "你"])
        XCTAssertEqual(words.map(\.confidence), [0.9, 0.8, 0.3])
    }

    private func token(_ text: String, _ start: Double, _ probability: Double?) -> WordConfidence.Token {
        .init(text: text, start: start, end: start + 0.1, probability: probability)
    }

    /// Sub-word tokens join into words at "▁" or a space, each word keeping its
    /// least confident token; punctuation and control tokens are no words, and
    /// unspaced scripts give one word per character.
    func testTokensGroupIntoWordsAtTheirLowestProbability() {
        let english = WordConfidence.words([
            token("<|en|>", 0, 0.99), token("▁Gly", 0, 0.9), token("v", 0.1, 0.4), token("ox", 0.2, 0.8),
            token("▁ships", 0.3, 0.95), token(",", 0.4, 0.2), token(" today", 0.5, 0.7), token(".", 0.6, 0.1),
        ])
        XCTAssertEqual(english.map(\.text), ["Glyvox", "ships", "today"])
        XCTAssertEqual(english.map(\.confidence), [0.4, 0.95, 0.7])
        XCTAssertEqual(english[0].start, 0)
        XCTAssertEqual(english[0].end, 0.3, accuracy: 1e-9)
        XCTAssertTrue(english.allSatisfy { !$0.uncertain && !$0.isApproximate })

        let mixed = WordConfidence.words([token("我們", 0, 0.6), token("用", 0.2, 0.3), token("▁AI", 0.3, 0.9),
                                          token("模型", 0.4, 0.5), token("。", 0.5, 0.1)])
        XCTAssertEqual(mixed.map(\.text), ["我", "們", "用", "AI", "模", "型"])
        XCTAssertEqual(mixed.map(\.confidence), [0.6, 0.6, 0.3, 0.9, 0.5, 0.5])

        // Whole-word engines: every entry is a word, its punctuation trimmed.
        let spoken = WordConfidence.spokenWords([token("Hello,", 0, 0.9), token("world.", 0.5, 2), token("—", 0.8, 0.1)])
        XCTAssertEqual(spoken.map(\.text), ["Hello", "world"])
        XCTAssertEqual(spoken.map(\.confidence), [0.9, 1], "probabilities are clamped to 0...1")
        XCTAssertNil(WordConfidence.words([token("▁ok", 0, nil)]).first?.confidence)

        // Marks inside a word stay in it and carry no confidence of their own, so
        // the cue is still a substring of the transcript ("president's", "10:30").
        let inner = WordConfidence.words([token("▁president", 0, 0.9), token("'", 0.1, 0.05), token("s", 0.2, 0.8),
                                          token("▁at", 0.3, 0.9), token("▁10", 0.4, 0.7), token(":", 0.5, 0.01),
                                          token("30", 0.6, 0.6), token(".", 0.7, 0.01)])
        XCTAssertEqual(inner.map(\.text), ["president's", "at", "10:30"])
        XCTAssertEqual(inner.map(\.confidence), [0.8, 0.9, 0.6])
    }

    /// Only a measured threshold marks words; an engine without one reports its
    /// confidences and marks nothing.
#if canImport(WhisperKit) && os(macOS)
    /// Review checks the last cue for a caption decoded from padding, so a
    /// known subtitle phrase stays one cue while other segments split into words.
    func testWhisperKitKeepsAKnownSubtitlePhraseWhole() {
        let caption = TranscriptionSegment(start: 0.2, end: 0.7, text: " Thank you for watching.", tokens: [7, 8],
                                           tokenLogProbs: [[7: log(0.5)], [8: log(0.9)]], avgLogprob: -0.4)
        let cue = WhisperKitTranscriber.cues(of: caption, tokenizer: nil, offset: 0.8)
        XCTAssertEqual(cue.map(\.text), [" Thank you for watching."])
        XCTAssertEqual(cue.first?.start ?? 0, 1.0, accuracy: 1e-6)
        XCTAssertEqual(cue.first?.isApproximate, false)
        XCTAssertEqual(cue.first?.confidence ?? 0, 0.5, accuracy: 1e-6)

        var transcript = Transcript(text: "Hello there. Thank you for watching.", engine: "whisperkit:test", latencyMs: 1)
        transcript.cues = [.init(text: "Hello", start: 0, end: 0.9), .init(text: "there.", start: 0, end: 0.9)] + cue
        XCTAssertEqual(DictationReview.unsupportedEnding(in: transcript, sampleCount: 16_000), 2)
    }
#endif

    func testOnlyAMeasuredThresholdMarksWords() {
        let cues = WordConfidence.words([token("▁sure", 0, 0.9), token("▁maybe", 0.5, 0.2), token("▁unknown", 1, nil)])
        XCTAssertEqual(WordConfidence.marked(cues, threshold: 0.5).map(\.uncertain), [false, true, false])
        XCTAssertEqual(WordConfidence.marked(cues, threshold: nil).map(\.uncertain), [false, false, false])
        XCTAssertEqual(WordConfidence.marked(cues, engine: "no-such-engine"), cues)
        for (engine, threshold) in WordConfidence.thresholds {
            XCTAssertTrue((0...1).contains(threshold), engine)
        }
    }

    /// Every threshold is one eval/asr-confidence adopted, and nothing it
    /// rejected or did not measure has one.
    func testThresholdsMatchTheMeasurement() throws {
        struct Summary: Decodable {
            struct Engine: Decodable { struct Cut: Decodable { let threshold: Double }; let adopted: Bool; let chosen: Cut? }
            let engines: [String: Engine]
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../eval/asr-confidence/results/summary.json")
        let summary = try JSONDecoder().decode(Summary.self, from: Data(contentsOf: root.standardizedFileURL))
        let adopted = summary.engines.compactMapValues { $0.adopted ? $0.chosen?.threshold : nil }
        XCTAssertEqual(WordConfidence.thresholds, adopted)
    }

    /// Cloud replies keep their text and add one cue per reported word with
    /// the provider's own confidence.
    func testCloudRepliesReportWordConfidence() async throws {
        defer { WordConfidenceURLProtocol.handler = nil }
        func session(_ body: String) -> URLSession {
            WordConfidenceURLProtocol.handler = { _ in (200, body) }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [WordConfidenceURLProtocol.self]
            return URLSession(configuration: config)
        }
        let samples: [Float] = [0, 0.2, -0.2]
        let hints = TranscriptionHints(language: "en")

        let scribe = try await ElevenLabsTranscriber(apiKey: "key", session: session(#"""
        {"text":" Hello, world. ","language_code":"en","words":[
         {"text":"Hello,","start":0.1,"end":0.4,"type":"word","logprob":-0.105},
         {"text":" ","start":0.4,"end":0.5,"type":"spacing","logprob":0},
         {"text":"world.","start":0.5,"end":0.9,"type":"word","logprob":-1.2},
         {"text":"(laughs)","start":1,"end":1.2,"type":"audio_event","logprob":-3}]}
        """#)).transcribe(samples: samples, hints: hints)
        XCTAssertEqual(scribe.text, "Hello, world.")
        XCTAssertEqual(scribe.cues.map(\.text), ["Hello", "world"])
        XCTAssertEqual(scribe.cues[0].confidence ?? 0, exp(-0.105), accuracy: 1e-9)
        XCTAssertEqual(scribe.cues[1].confidence ?? 0, exp(-1.2), accuracy: 1e-9)
        XCTAssertEqual(scribe.cues[1].start, 0.5)

        // A word the app cannot read is skipped; the transcript still arrives.
        let odd = try await ElevenLabsTranscriber(apiKey: "key", session: session(#"""
        {"text":"one two","words":[{"text":"one","start":"soon","end":0.2,"type":"word"},
         {"text":"two","start":0.3,"end":0.6,"type":"word","logprob":-0.5}]}
        """#)).transcribe(samples: samples, hints: hints)
        XCTAssertEqual(odd.text, "one two")
        XCTAssertEqual(odd.cues.map(\.text), ["two"])
        let unlisted = try await ElevenLabsTranscriber(apiKey: "key", session: session(#"""
        {"text":"one two","words":{"unexpected":true}}
        """#)).transcribe(samples: samples, hints: hints)
        XCTAssertEqual(unlisted.text, "one two")
        XCTAssertTrue(unlisted.cues.isEmpty)

        let nova = try await DeepgramTranscriber(apiKey: "key", session: session(#"""
        {"results":{"channels":[{"alternatives":[{"transcript":"ship it","words":[
         {"word":"ship","start":0,"end":0.3,"confidence":0.98},{"word":"it","start":0.3,"end":0.5,"confidence":0.41}]}]}]}}
        """#)).transcribe(samples: samples, hints: hints)
        XCTAssertEqual(nova.text, "ship it")
        XCTAssertEqual(nova.cues.map(\.confidence), [0.98, 0.41])
        let deepgramThreshold = WordConfidence.threshold(for: nova.engine)
        XCTAssertEqual(nova.cues.map(\.uncertain), nova.cues.map { cue in deepgramThreshold.map { (cue.confidence ?? 1) < $0 } ?? false })

        let routed = try await OpenRouterTranscriber(model: "m", apiKey: "key", session: session(#"""
        {"text":"hi there","words":[{"word":"hi","start":0,"end":0.2,"confidence":0.7},{"word":"there","start":0.2,"end":0.6}]}
        """#)).transcribe(samples: samples, hints: hints)
        XCTAssertEqual(routed.cues.map(\.text), ["hi", "there"])
        XCTAssertEqual(routed.cues.map(\.confidence), [0.7, nil])

        let job = "11111111-2222-3333-4444-555555555555"
        WordConfidenceURLProtocol.handler = { request in
            if request.httpMethod == "DELETE" { return (200, "{}") }
            switch request.url?.path {
            case "/v1/files": return (200, "{\"id\":\"\(job)\"}")
            case "/v1/transcriptions": return (200, "{\"id\":\"\(job)\",\"status\":\"completed\"}")
            default: return (200, #"""
                {"text":"Hello world","tokens":[
                 {"text":"Hel","start_ms":100,"end_ms":200,"confidence":0.9,"language":"en"},
                 {"text":"lo","start_ms":200,"end_ms":300,"confidence":0.6},
                 {"text":" world","start_ms":400,"end_ms":700,"confidence":0.95}]}
                """#)
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WordConfidenceURLProtocol.self]
        let soniox = try await SonioxTranscriber(apiKey: "key", session: URLSession(configuration: config), pollInterval: 0.01)
            .transcribe(samples: samples, hints: hints)
        XCTAssertEqual(soniox.cues.map(\.text), ["Hello", "world"])
        XCTAssertEqual(soniox.cues.map(\.confidence), [0.6, 0.95])
        XCTAssertEqual(soniox.cues[0].start, 0.1, accuracy: 1e-9)
        XCTAssertEqual(soniox.cues[0].end, 0.3, accuracy: 1e-9)

        WordConfidenceURLProtocol.handler = { request in
            if request.httpMethod == "DELETE" { return (200, "{}") }
            switch request.url?.path {
            case "/v2/upload": return (200, #"{"upload_url":"https://cdn.assemblyai.com/upload/fixture"}"#)
            case "/v2/transcript": return (200, "{\"id\":\"\(job)\",\"status\":\"queued\"}")
            default: return (200, "{\"id\":\"\(job)\",\"status\":\"completed\",\"text\":\"Ship it.\",\"words\":["
                             + #"{"text":"Ship","start":0,"end":300,"confidence":0.97},{"text":"it.","start":300,"end":500,"confidence":0.52}]}"#)
            }
        }
        let assembly = try await AssemblyAITranscriber(apiKey: "key", session: URLSession(configuration: config), pollInterval: 0.01)
            .transcribe(samples: samples, hints: hints)
        XCTAssertEqual(assembly.text, "Ship it.")
        XCTAssertEqual(assembly.cues.map(\.text), ["Ship", "it"])
        XCTAssertEqual(assembly.cues.map(\.confidence), [0.97, 0.52])
        XCTAssertEqual(assembly.cues[1].end, 0.5, accuracy: 1e-9)
        XCTAssertFalse(assembly.cues.contains(where: \.uncertain), "unmeasured cloud engines mark nothing")
    }
}

private final class WordConfidenceURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, String)
    private static let callback = Locked<Handler?>(nil)
    static var handler: Handler? {
        get { callback.value }
        set { callback.value = newValue }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.unknown) }
            let (status, json) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
