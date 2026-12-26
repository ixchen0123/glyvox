import XCTest
@testable import GlyvoxCore

/// AD-267: GPT-4o Transcribe and Mini stop at 2,000 output tokens without
/// saying so. Every request here is answered in-process with a fixture key.
final class CloudOutputCapTests: XCTestCase {
    override func tearDown() {
        CappedSpeechProtocol.handler = nil
        super.tearDown()
    }

    private func session(_ handler: @escaping CappedSpeechProtocol.Handler) -> URLSession {
        CappedSpeechProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CappedSpeechProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// Audible samples whose level names the second they came from.
    private func recording(seconds: Int, extraSamples: Int = 0) -> [Float] {
        var samples: [Float] = []
        samples.reserveCapacity(seconds * 16_000 + extraSamples)
        for second in 0..<seconds {
            samples.append(contentsOf: repeatElement(SpeechUpload.level(at: second), count: 16_000))
        }
        samples.append(contentsOf: repeatElement(0.4, count: extraSamples))
        return samples
    }

    private static func json(_ text: String, tokens: Int) -> String {
        #"{"text":"\#(text)","usage":{"type":"tokens","input_tokens":10,"output_tokens":\#(tokens),"total_tokens":\#(tokens + 10)}}"#
    }

    /// Up to four minutes stays one request; one sample more is divided without losing audio.
    func testOnlyRecordingsOverFourMinutesAreDivided() async throws {
        for model in ["gpt-4o-transcribe", "gpt-4o-mini-transcribe"] {
            for (seconds, extra, requests) in [(3, 0, 1), (240, 0, 1), (240, 1, 2)] {
                let uploads = Locked<[SpeechUpload]>([])
                let s = session { upload, reply in
                    uploads.withLock { $0.append(upload) }
                    reply.send(200, Self.json("ok", tokens: 100))
                }
                defer { s.invalidateAndCancel() }
                let samples = recording(seconds: seconds, extraSamples: extra)
                _ = try await OpenAITranscriber(model: model, apiKey: "key", session: s)
                    .transcribe(samples: samples, hints: .init())
                XCTAssertEqual(uploads.value.count, requests, "\(model) \(seconds) s + \(extra)")
                XCTAssertEqual(uploads.value.map(\.sampleCount).reduce(0, +), samples.count)
                // No sliver of a last part: a few seconds alone transcribe badly.
                XCTAssertGreaterThan(uploads.value.map(\.seconds).min() ?? 0, seconds > 240 ? 100 : 2)
            }
        }
    }

    /// Parts are sent together, and their text and word times keep the recording's order
    /// even when the last part answers first.
    func testPartsAreSentTogetherAndJoinedInOrder() async throws {
        let waiting = Locked<[(SpeechUpload, SpeechReply)]>([])
        let s = session { upload, reply in
            let ready = waiting.withLock { waiting -> [(SpeechUpload, SpeechReply)] in
                waiting.append((upload, reply))
                return waiting.count == 3 ? waiting.sorted { $0.0.startSecond > $1.0.startSecond } : []
            }
            for (upload, reply) in ready {
                let part = upload.startSecond == 0 ? "一" : upload.startSecond < 300 ? "二" : "三"
                reply.send(200, #"{"text":" 第\#(part)段。 ","words":[{"word":"\#(part)","start":1,"end":2}],"usage":{"output_tokens":900}}"#)
            }
        }
        defer { s.invalidateAndCancel() }
        let samples = recording(seconds: 600)
        let result = try await OpenRouterTranscriber(model: "openai/gpt-4o-transcribe", apiKey: "key", session: s)
            .transcribe(samples: samples, hints: .init(language: "zh"))
        XCTAssertEqual(result.text, "第一段。第二段。第三段。")
        XCTAssertEqual(result.language, "zh")
        XCTAssertEqual(result.engine, "openRouter:openai/gpt-4o-transcribe")
        let uploads = waiting.value.map(\.0).sorted { $0.startSecond < $1.startSecond }
        XCTAssertEqual(uploads.map(\.sampleCount).reduce(0, +), samples.count)
        XCTAssertLessThanOrEqual(uploads.map(\.seconds).max() ?? 0, 240)
        // They share the connection, so each gets the time of the whole recording (AD-415).
        for upload in uploads { XCTAssertEqual(upload.timeout, 270, accuracy: 0.001) }
        XCTAssertEqual(result.cues.map(\.text), ["一", "二", "三"])
        guard result.cues.count == 3 else { return }
        XCTAssertEqual(result.cues[0].start, 1, accuracy: 0.001)
        XCTAssertEqual(result.cues[1].start, uploads[0].seconds + 1, accuracy: 0.001)
        XCTAssertEqual(result.cues[2].end, uploads[0].seconds + uploads[1].seconds + 2, accuracy: 0.001)
    }

    /// 1,899 tokens is a whole answer. 1,900 is not: the part is halved and sent again.
    func testAnswersNearTheCapAreHalvedAndSentAgain() async throws {
        for (tokens, requests, text) in [(1_899, 1, "whole"), (1_900, 3, "first second")] {
            let uploads = Locked<[SpeechUpload]>([])
            let s = session { upload, reply in
                uploads.withLock { $0.append(upload) }
                if upload.seconds > 200 {
                    reply.send(200, Self.json("whole", tokens: tokens))
                } else {
                    reply.send(200, Self.json(upload.startSecond == 0 ? "first" : "second", tokens: 1_000))
                }
            }
            defer { s.invalidateAndCancel() }
            let samples = recording(seconds: 240)
            let result = try await OpenAITranscriber(model: "gpt-4o-transcribe", apiKey: "key", session: s)
                .transcribe(samples: samples, hints: .init())
            XCTAssertEqual(result.text, text)
            XCTAssertEqual(uploads.value.count, requests)
            XCTAssertEqual(uploads.value.dropFirst().map(\.sampleCount).reduce(0, +), requests == 1 ? 0 : samples.count)
        }
    }

    /// Still at the cap in parts of about a minute: fail, never hand over part of the text.
    func testAnswerThatStaysAtTheCapFails() async throws {
        let uploads = Locked<[SpeechUpload]>([])
        let s = session { upload, reply in
            uploads.withLock { $0.append(upload) }
            reply.send(200, Self.json("only the beginning", tokens: 2_000))
        }
        defer { s.invalidateAndCancel() }
        do {
            _ = try await OpenAITranscriber(model: "gpt-4o-mini-transcribe", apiKey: "key", session: s)
                .transcribe(samples: recording(seconds: 240), hints: .init())
            XCTFail("A capped answer must not be delivered")
        } catch is CloudOutputCap.IncompleteTranscript {} catch { XCTFail("\(error)") }
        // 240 s, then two halves and four quarters, unless the first failure cancels some unsent.
        XCTAssertTrue((3...7).contains(uploads.value.count), "\(uploads.value.count)")
        XCTAssertGreaterThan(uploads.value.map(\.seconds).min() ?? 0, 50)
    }

    /// One failed part fails the whole recording.
    func testOneFailedPartFailsTheRecording() async throws {
        let s = session { upload, reply in
            if upload.startSecond == 0 { reply.send(200, Self.json("first", tokens: 100)) }
            else { reply.send(500, "{}") }
        }
        defer { s.invalidateAndCancel() }
        do {
            _ = try await OpenAITranscriber(model: "gpt-4o-transcribe", apiKey: "key", session: s)
                .transcribe(samples: recording(seconds: 300), hints: .init())
            XCTFail("A failed part must fail the recording")
        } catch TranscriberError.http(let status, _) { XCTAssertEqual(status, 500) } catch { XCTFail("\(error)") }
    }

    /// AD-431: a refused half does not make the first answer free, so nothing sends the recording again by itself.
    func testAnAnswerBeforeARefusalStaysCharged() async throws {
        let s = session { upload, reply in
            if upload.seconds > 200 { reply.send(200, Self.json("whole", tokens: 1_900)) } else { reply.send(429, "{}") }
        }
        defer { s.invalidateAndCancel() }
        let samples = recording(seconds: 240), charges = SpeechUploads()
        do {
            _ = try await SpeechUploads.$current.withValue(charges) {
                try await OpenAITranscriber(model: "gpt-4o-transcribe", apiKey: "key", session: s).transcribe(samples: samples, hints: .init())
            }
            XCTFail("A refused half must fail the recording")
        } catch TranscriberError.http(let status, _) { XCTAssertEqual(status, 429) } catch { XCTFail("\(error)") }
        XCTAssertTrue(charges.mayHaveCharged)
    }

    /// Cancelling stops every part, including after some have answered.
    func testCancellationReturnsNoText() async throws {
        let sent = expectation(description: "both parts sent")
        sent.expectedFulfillmentCount = 2
        let s = session { upload, reply in
            if upload.startSecond == 0 { reply.send(200, Self.json("first", tokens: 100)) }
            sent.fulfill()
        }
        defer { s.invalidateAndCancel() }
        let engine = OpenAITranscriber(model: "gpt-4o-transcribe", apiKey: "key", session: s)
        let samples = recording(seconds: 300)
        let task = Task { try await engine.transcribe(samples: samples, hints: .init()) }
        await fulfillment(of: [sent], timeout: 30)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Should cancel")
        } catch is CancellationError {} catch { XCTFail("\(error)") }
    }

    /// A part without speech is never sent, and later parts keep their times.
    func testSilentPartsAreNotSent() async throws {
        for (seconds, silence, text) in [(600, 190..<410, "start end"), (300, 140..<300, "start")] {
            let uploads = Locked<[SpeechUpload]>([])
            let s = session { upload, reply in
                uploads.withLock { $0.append(upload) }
                let word = upload.startSecond == 0 ? "start" : "end"
                reply.send(200, #"{"text":"\#(word)","words":[{"word":"\#(word)","start":20,"end":21}]}"#)
            }
            defer { s.invalidateAndCancel() }
            var samples = recording(seconds: seconds)
            for index in (silence.lowerBound * 16_000)..<(silence.upperBound * 16_000) { samples[index] = 0 }
            let result = try await OpenRouterTranscriber(model: "openai/gpt-4o-mini-transcribe", apiKey: "key", session: s)
                .transcribe(samples: samples, hints: .init())
            XCTAssertEqual(result.text, text)
            XCTAssertEqual(uploads.value.count, text.split(separator: " ").count)
            XCTAssertEqual(result.cues.first?.start ?? 0, 20, accuracy: 0.001)
            if let last = uploads.value.first(where: { $0.startSecond != 0 }) {
                XCTAssertEqual(result.cues.last?.start ?? 0, Double(seconds) - last.seconds + 20, accuracy: 0.001)
            }
        }
    }

    /// Other models are never divided or judged by token count, and a usage
    /// object the app does not understand never costs the transcript.
    func testOtherModelsAndUnknownUsageKeepOneRequest() async throws {
        // Only the first case needs a recording long enough to be divided.
        let usages = [(300, #""usage":{"output_tokens":5000}"#), (1, #""usage":{"type":"duration","seconds":1.5}"#),
                      (1, #""usage":"unknown""#), (1, #""usage":null"#), (1, #""usage":{"output_tokens":"many"}"#)]
        let count = Locked(0)
        for (seconds, usage) in usages {
            let samples = recording(seconds: seconds)
            let s = session { _, reply in
                count.withLock { $0 += 1 }
                reply.send(200, "{\"text\":\"done\",\(usage)}")
            }
            defer { s.invalidateAndCancel() }
            let engines: [any Transcriber] = [OpenAITranscriber(apiKey: "key", session: s),
                                              OpenRouterTranscriber(apiKey: "key", session: s)]
            for engine in engines {
                count.value = 0
                let result = try await engine.transcribe(samples: samples, hints: .init())
                XCTAssertEqual(result.text, "done")
                XCTAssertEqual(count.value, 1, "\(engine.id) \(usage)")
            }
        }
    }

    func testOnlyTheTwoGPT4oModelsAreCapped() {
        for model in ["gpt-4o-transcribe", "gpt-4o-mini-transcribe", "openai/gpt-4o-transcribe",
                      "openai/gpt-4o-mini-transcribe", "gpt-4o-mini-transcribe-2025-12-15"] {
            XCTAssertTrue(CloudOutputCap.applies(to: model), model)
        }
        for model in ["gpt-transcribe", "openai/gpt-transcribe", "whisper-1", "openai/whisper-1",
                      "openai/whisper-large-v3-turbo", "qwen/qwen3-asr-1.7b", "gpt-4o-transcribe-diarize"] {
            XCTAssertFalse(CloudOutputCap.applies(to: model), model)
        }
    }
}

/// What a request carried, read back from its 16-bit WAV.
private struct SpeechUpload: Sendable {
    let startSecond: Int
    let sampleCount: Int
    let timeout: TimeInterval
    var seconds: Double { Double(sampleCount) / 16_000 }

    static func level(at second: Int) -> Float { Float(second + 1) / 2_000 }

    init?(_ request: URLRequest) {
        timeout = request.timeoutInterval
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let audio = (json["input_audio"] as? [String: Any])?["data"] as? String {
            body = Data(base64Encoded: audio) ?? Data()
        }
        guard let header = body.range(of: Data("RIFF".utf8)), body.count >= header.lowerBound + 46 else { return nil }
        let wav = [UInt8](body[header.lowerBound..<(header.lowerBound + 46)])
        let bytes = (0..<4).reduce(0) { $0 | Int(wav[40 + $1]) << (8 * $1) }
        let first = Int16(bitPattern: UInt16(wav[44]) | UInt16(wav[45]) << 8)
        sampleCount = bytes / 2
        startSecond = Int((Double(first) / Double(Int16.max) * 2_000).rounded()) - 1
    }
}

/// Answers one request, now or later. `URLProtocol` is not declared Sendable;
/// each instance is only used by its own request, which is answered once.
private struct SpeechReply: @unchecked Sendable {
    let loader: URLProtocol

    func send(_ status: Int, _ json: String) {
        let response = HTTPURLResponse(url: loader.request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        loader.client?.urlProtocol(loader, didReceive: response, cacheStoragePolicy: .notAllowed)
        loader.client?.urlProtocol(loader, didLoad: Data(json.utf8))
        loader.client?.urlProtocolDidFinishLoading(loader)
    }
}

private final class CappedSpeechProtocol: URLProtocol {
    typealias Handler = @Sendable (SpeechUpload, SpeechReply) -> Void
    private static let callback = Locked<Handler?>(nil)
    static var handler: Handler? {
        get { callback.value }
        set { callback.value = newValue }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler, let upload = SpeechUpload(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        handler(upload, SpeechReply(loader: self))
    }
    override func stopLoading() {}
}
