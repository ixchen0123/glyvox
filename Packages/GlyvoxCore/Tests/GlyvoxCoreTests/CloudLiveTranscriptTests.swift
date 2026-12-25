import XCTest
@testable import GlyvoxCore

/// AD-123: cloud live text against a scripted connection. No test reaches a
/// provider; keys are fake and must never appear in a URL.
final class CloudLiveTranscriptTests: XCTestCase {
    private func speech(_ seconds: Double, level: Float = 0.2) -> [Float] {
        [Float](repeating: level, count: Int(seconds * 16_000))
    }

    func testSonioxStreamsEveryFrameAndItsFinalTextBecomesTheTranscript() async throws {
        let server = FakeStreamingServer()
        let events = CloudEventLog()
        let provider = SonioxStreaming(hints: TranscriptionHints(language: "en", vocabulary: ["Glyvox"]), engineID: "soniox:stt-async-v5")
        let session = CloudLiveTranscriptSession(provider: provider, apiKey: "fake-key", connector: server.connector,
                                                 onText: { events.text($0) }, onIssue: { events.issue($0) })
        XCTAssertTrue(session.reusesForTranscript)
        // Audio arrives before the connection opens and is kept.
        let early = speech(0.5)
        session.append(early)
        server.openConnection()
        try await waitUntil { server.sent.count >= 2 }
        let request = try XCTUnwrap(server.request)
        XCTAssertEqual(request.url?.absoluteString, "wss://stt-rt.soniox.com/transcribe-websocket")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake-key")
        XCTAssertFalse(request.url!.absoluteString.contains("fake-key"))
        let config = try XCTUnwrap(server.sent.first?.jsonObject)
        XCTAssertEqual(config["model"] as? String, "stt-rt-v5")
        XCTAssertEqual(config["audio_format"] as? String, "pcm_s16le")
        XCTAssertEqual(config["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(config["language_hints"] as? [String], ["en"])
        XCTAssertEqual((config["context"] as? [String: Any])?["terms"] as? [String], ["Glyvox"])

        server.reply(.text(#"{"tokens":[{"text":"Hello","is_final":true,"language":"en"},{"text":" wor","is_final":false}]}"#))
        try await waitUntil { events.texts.last == "Hello wor" }
        let late = speech(0.3)
        session.append(late)

        // At release the capture also holds 0.2 s the session never received.
        let capture = early + late + speech(0.2)
        let finishing = Task { await session.finishTranscript(capture: capture) }
        try await waitUntil { server.sent.last == .text("") }
        let audioBytes = server.sent.compactMap { frame -> Int? in if case .data(let data) = frame { return data.count } else { return nil } }
        XCTAssertEqual(audioBytes.reduce(0, +), capture.count * 2, "Every sample is sent once as PCM16")
        server.reply(.text(#"{"tokens":[{"text":" world","is_final":true},{"text":"<fin>","is_final":true}]}"#))
        server.reply(.text(#"{"tokens":[],"finished":true}"#))
        let finished = await finishing.value
        let transcript = try XCTUnwrap(finished)
        XCTAssertEqual(transcript.text, "Hello world")
        XCTAssertEqual(transcript.language, "en")
        XCTAssertEqual(transcript.engine, "soniox:stt-async-v5")
        XCTAssertTrue(server.closed)
        XCTAssertTrue(events.issues.isEmpty)
    }

    func testProviderErrorsDisplayOnlyModelsDeadlinesAndCancelGiveNoTranscript() async throws {
        do { // ProviderErrorStopsLiveTextWithOneIssue
            let server = FakeStreamingServer()
            let events = CloudEventLog()
            let session = CloudLiveTranscriptSession(provider: SonioxStreaming(hints: TranscriptionHints(), engineID: "soniox"),
                                                     apiKey: "fake-key", connector: server.connector,
                                                     onText: { events.text($0) }, onIssue: { events.issue($0) })
            server.openConnection()
            try await waitUntil { !server.sent.isEmpty }
            server.reply(.text(#"{"error_code":401,"error_type":"unauthenticated","error_message":"Invalid API key"}"#))
            try await waitUntil { events.issues.count == 1 }
            XCTAssertTrue(events.issues[0].contains("Invalid API key"))
            let result = await session.finishTranscript(capture: speech(0.2))
            XCTAssertNil(result)
        }

        do { // DisplayOnlyModelNeverStandsIn
            let server = FakeStreamingServer()
            let session = CloudLiveTranscriptSession(provider: DisplayOnlyStreaming(), apiKey: "fake-key", connector: server.connector,
                                                     onText: { _ in }, onIssue: { _ in })
            XCTAssertFalse(session.reusesForTranscript)
            server.openConnection()
            try await waitUntil { server.request != nil }
            let result = await session.finishTranscript(capture: speech(0.2))
            XCTAssertNil(result)
            try await waitUntil { server.closed }
        }

        do { // SilentProviderMissesTheDeadline
            let server = FakeStreamingServer()
            let session = CloudLiveTranscriptSession(provider: SonioxStreaming(hints: TranscriptionHints(), engineID: "soniox"),
                                                     apiKey: "fake-key", connector: server.connector, finishSeconds: 0.2,
                                                     onText: { _ in }, onIssue: { _ in })
            server.openConnection()
            let result = await session.finishTranscript(capture: speech(0.2))
            XCTAssertNil(result, "Release does not wait past the deadline")
            try await waitUntil { server.closed }
        }

        do { // CancelStopsCallbacks
            let server = FakeStreamingServer()
            let events = CloudEventLog()
            let session = CloudLiveTranscriptSession(provider: SonioxStreaming(hints: TranscriptionHints(), engineID: "soniox"),
                                                     apiKey: "fake-key", connector: server.connector,
                                                     onText: { events.text($0) }, onIssue: { events.issue($0) })
            server.openConnection()
            try await waitUntil { !server.sent.isEmpty }
            session.cancel()
            server.reply(.text(#"{"tokens":[{"text":"late","is_final":true}]}"#))
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(events.texts.isEmpty)
            XCTAssertTrue(events.issues.isEmpty)
            let result = await session.finishTranscript(capture: speech(0.2))
            XCTAssertNil(result)
        }
    }

    // MARK: Ending a session (AD-411)

    /// AssemblyAI bills the time a session is open, so every path tells it to stop, once,
    /// before the connection closes.
    func testAssemblyAIIsToldToStopOnceOnEveryPath() async throws {
        let terminate = StreamingFrame.json(["type": "Terminate"])
        let audio = speech(0.3)
        let paths: [(name: String, stop: @Sendable (CloudLiveTranscriptSession, FakeStreamingServer) async -> Void, issues: Int)] = [
            ("released", { session, _ in _ = await session.finishTranscript(capture: audio) }, 0),
            ("cancelled", { session, _ in session.cancel() }, 0),
            ("cancelled, released and cancelled again", { session, _ in
                session.cancel()
                _ = await session.finishTranscript(capture: audio)
                session.cancel()
            }, 0),
            ("the service reports an error", { _, server in server.reply(.text(#"{"type":"Error","error":"Too busy"}"#)) }, 1),
            ("an error and a release", { session, server in
                server.reply(.text(#"{"type":"Error","error":"Too busy"}"#))
                try? await waitUntil { server.closed }
                _ = await session.finishTranscript(capture: audio)
            }, 1),
        ]
        for path in paths {
            let server = FakeStreamingServer()
            let events = CloudEventLog()
            let session = assemblyAI(server, events)
            server.openConnection()
            session.append(audio)
            try await waitUntil { server.sent.count == 1 }
            await path.stop(session, server)
            try await waitUntil { server.closed }
            XCTAssertEqual(server.sent, [.data(CloudLiveTranscript.pcm16(audio)), terminate], path.name)
            XCTAssertEqual(server.closes, 1, path.name)
            XCTAssertEqual(events.issues.count, path.issues, path.name)
        }

        do { // Cancelled while the connection opens
            let server = FakeStreamingServer()
            let session = assemblyAI(server, CloudEventLog())
            session.append(audio)
            try await waitUntil { server.request != nil }
            session.cancel()
            XCTAssertFalse(server.closed)
            server.openConnection()
            try await waitUntil { server.closed }
            XCTAssertEqual(server.sent, [terminate], "No audio follows a cancelled recording")
            XCTAssertEqual(server.closes, 1)
        }
    }

    func testStoppingNeverHoldsUpTheDictationAndIsLimited() async throws {
        let terminate = StreamingFrame.json(["type": "Terminate"])
        do { // Nothing gets through any more
            let server = FakeStreamingServer()
            let limits = Locked([TimeInterval]()), isOver = Locked(false)
            let session = CloudLiveTranscriptSession(
                provider: AssemblyAIStreaming(batchModel: "universal-3-5-pro", hints: TranscriptionHints(), engineID: "a"),
                apiKey: "fake-key", connector: server.connector,
                stopSleep: { seconds in
                    limits.withLock { $0.append(seconds) }
                    while !isOver.value { try await Task.sleep(for: .milliseconds(1)) }
                }, onText: { _ in }, onIssue: { _ in })
            server.holdSends()
            server.openConnection()
            session.append(speech(0.3))
            try await waitUntil { server.held.count == 1 }
            let result = await session.finishTranscript(capture: speech(0.3))
            XCTAssertNil(result)
            try await waitUntil { limits.value == [CloudLiveTranscript.stopSeconds] }
            XCTAssertFalse(server.closed, "The release returned while the connection was still ending")
            isOver.withLock { $0 = true }
            try await waitUntil { server.closed }
            XCTAssertEqual(server.closes, 1)
            XCTAssertTrue(server.sent.isEmpty)
        }

        do { // Audio already on its way goes first, and no more follows
            let server = FakeStreamingServer()
            let session = assemblyAI(server, CloudEventLog())
            server.holdSends()
            server.openConnection()
            session.append(speech(0.3))
            try await waitUntil { server.held.count == 1 }
            session.append(speech(0.2))
            session.cancel()
            XCTAssertFalse(server.closed)
            server.releaseSends()
            try await waitUntil { server.closed }
            XCTAssertEqual(server.sent, [.data(CloudLiveTranscript.pcm16(speech(0.3))), terminate])
        }
    }

    /// The end frames of a session whose text becomes the transcript already end it.
    func testStopFramesAreOnlySentWithoutEndFrames() async throws {
        func session(_ server: FakeStreamingServer, seconds: Double = 20) -> CloudLiveTranscriptSession {
            CloudLiveTranscriptSession(provider: StoppingStreaming(), apiKey: "fake-key", connector: server.connector,
                                       finishSeconds: seconds, onText: { _ in }, onIssue: { _ in })
        }
        let audio = StreamingFrame.data(CloudLiveTranscript.pcm16(speech(0.2)))
        do { // Finished
            let server = FakeStreamingServer()
            let live = session(server)
            live.append(speech(0.2))
            server.openConnection()
            let capture = speech(0.2)
            let finishing = Task { await live.finishTranscript(capture: capture) }
            try await waitUntil { server.sent.count == 2 }
            server.reply(.text(#"{"tokens":[{"text":"Hello","is_final":true}],"finished":true}"#))
            let transcript = await finishing.value
            XCTAssertEqual(transcript?.text, "Hello")
            XCTAssertEqual(server.sent, [audio, .text("end")])
            XCTAssertEqual(server.closes, 1)
        }
        do { // No answer in time
            let server = FakeStreamingServer()
            let live = session(server, seconds: 0.2)
            live.append(speech(0.2))
            server.openConnection()
            try await waitUntil { server.sent.count == 1 }
            let transcript = await live.finishTranscript(capture: speech(0.2))
            XCTAssertNil(transcript)
            try await waitUntil { server.closed }
            XCTAssertEqual(server.sent.filter { $0 == .text("end") || $0 == .text("stop") }.count, 1)
            XCTAssertEqual(server.closes, 1)
        }
        do { // The recording holds less than was streamed
            let server = FakeStreamingServer()
            let live = session(server)
            live.append(speech(0.2))
            server.openConnection()
            try await waitUntil { server.sent.count == 1 }
            let transcript = await live.finishTranscript(capture: speech(0.1))
            XCTAssertNil(transcript)
            try await waitUntil { server.closed }
            XCTAssertEqual(server.sent, [audio, .text("stop")])
        }
        do { // Cancelled before the request was ready: no session is opened
            let server = FakeStreamingServer()
            let isAsked = Locked(false), isPrepared = Locked(false)
            let live = CloudLiveTranscriptSession(
                provider: StoppingStreaming(prepare: {
                    isAsked.withLock { $0 = true }
                    while !Task.isCancelled { await Task.yield() }
                    isPrepared.withLock { $0 = true }
                }), apiKey: "fake-key", connector: server.connector, onText: { _ in }, onIssue: { _ in })
            server.openConnection()
            try await waitUntil { isAsked.value }
            live.cancel()
            try await waitUntil { isPrepared.value }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertNil(server.request)
        }
    }

    func testOnlyAssemblyAINeedsToBeToldAndTheOthersCloseAtOnce() async throws {
        var told: Set<ASRProviderKind> = [], streamed: Set<ASRProviderKind> = []
        for kind in ASRProviderKind.allCases {
            for model in SpeechModelInfo.models(for: kind) {
                let config = ASRConfig(kind: kind, model: model.id, language: "en")
                guard let provider = CloudStreaming.provider(for: config, hints: TranscriptionHints(language: "en")) else { continue }
                streamed.insert(kind)
                guard let stop = provider.stopFrames().last else { continue }
                told.insert(kind)
                XCTAssertEqual(provider.endFrames().last, stop, "The end frames end the session too")
            }
        }
        XCTAssertGreaterThan(streamed.count, 5)
        XCTAssertEqual(told, [.assemblyAI])

        let server = FakeStreamingServer()
        let session = CloudLiveTranscriptSession(provider: SonioxStreaming(hints: TranscriptionHints(), engineID: "soniox"),
                                                 apiKey: "fake-key", connector: server.connector,
                                                 onText: { _ in }, onIssue: { _ in })
        server.openConnection()
        try await waitUntil { server.sent.count == 1 }
        session.cancel()
        XCTAssertTrue(server.closed)
        XCTAssertEqual(server.closes, 1)
        XCTAssertEqual(server.sent.count, 1, "Only the configuration was sent")
    }

    private func assemblyAI(_ server: FakeStreamingServer, _ events: CloudEventLog) -> CloudLiveTranscriptSession {
        CloudLiveTranscriptSession(
            provider: AssemblyAIStreaming(batchModel: "universal-3-5-pro", hints: TranscriptionHints(), engineID: "assemblyAI:universal-3-5-pro"),
            apiKey: "fake-key", connector: server.connector, onText: { events.text($0) }, onIssue: { events.issue($0) })
    }

    func testRegistryAndPCMConversion() {
        XCTAssertTrue(CloudStreaming.supports(ASRConfig(kind: .soniox, model: "stt-async-v5")))
        XCTAssertTrue(CloudStreaming.becomesTranscript(ASRConfig(kind: .soniox, model: "stt-async-v5")))
        XCTAssertFalse(CloudStreaming.supports(ASRConfig(kind: .groq)))
        XCTAssertFalse(CloudStreaming.supports(ASRConfig(kind: .openRouter)))
        XCTAssertTrue(ModelSpeechPreview.showsLiveText(ASRConfig(kind: .soniox, model: "stt-async-v5")))
        XCTAssertNil(ModelSpeechPreview.unavailableReason(for: ASRConfig(kind: .soniox, model: "stt-async-v5"), installed: false))

        let data = CloudLiveTranscript.pcm16([0, 1, -1, 2, .nan])
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Int16(littleEndian: $0) }
        XCTAssertEqual(values, [0, 32_767, -32_767, 32_767, 0])
        XCTAssertEqual(CloudLiveTranscript.resample([Float](repeating: 0.5, count: 16_000), to: 24_000).count, 24_000)
    }

    // MARK: The wait at release (AD-415)

    func testTheWaitFollowsTheAudioStillToBeSent() async throws {
        let second = 16_000
        XCTAssertEqual(CloudLiveTranscript.extraSeconds(sent: 0, of: 600 * second), 0, "Nothing is lost yet")
        XCTAssertEqual(CloudLiveTranscript.extraSeconds(sent: 600 * second, of: 600 * second), 0)
        XCTAssertEqual(CloudLiveTranscript.extraSeconds(sent: 10 * second, of: 20 * second), 4.5, accuracy: 0.001)
        XCTAssertEqual(CloudLiveTranscript.extraSeconds(sent: second, of: 600 * second), CloudLiveTranscript.longestExtraSeconds)

        // 10 seconds of audio left at release allow 4.5 seconds more than the 0.1 given here.
        let server = FakeStreamingServer()
        let session = CloudLiveTranscriptSession(provider: SonioxStreaming(hints: TranscriptionHints(), engineID: "soniox"),
                                                 apiKey: "fake-key", connector: server.connector, finishSeconds: 0.1,
                                                 onText: { _ in }, onIssue: { _ in })
        server.openConnection()
        session.append(speech(0.5))
        try await waitUntil { server.sent.count == 2 }
        // The frame is counted just after the server has it.
        try await Task.sleep(for: .milliseconds(50))
        let capture = speech(10.5)
        let finishing = Task { await session.finishTranscript(capture: capture) }
        try await waitUntil { server.sent.last == .text("") }
        try await Task.sleep(for: .milliseconds(300))
        server.reply(.text(#"{"tokens":[{"text":"Hello","is_final":true}],"finished":true}"#))
        let transcript = await finishing.value
        XCTAssertEqual(transcript?.text, "Hello")
    }

    /// A provider that says it finished has the whole recording only when all of it, and the end
    /// of the input, were sent.
    func testAFinishedAnswerCountsOnlyWhenEverythingWasSent() async {
        for (failing, expected) in [(nil, "Hello"), (1, nil), (2, nil)] as [(Int?, String?)] {
            let connection = FinishedConnection(failing: failing)
            let session = CloudLiveTranscriptSession(provider: SonioxStreaming(hints: TranscriptionHints(), engineID: "soniox"),
                                                     apiKey: "fake-key", connector: { _ in connection },
                                                     onText: { _ in }, onIssue: { _ in })
            let transcript = await session.finishTranscript(capture: speech(0.2))
            XCTAssertEqual(transcript?.text, expected, "Failing frame: \(String(describing: failing))")
        }
    }
}

/// A provider whose streaming model is not the batch model.
private struct DisplayOnlyStreaming: StreamingSpeechProvider {
    var matchesBatchModel: Bool { false }
    var engineID: String { "display-only" }
    func request(apiKey: String) async throws -> URLRequest {
        var request = URLRequest(url: URL(string: "wss://example.invalid/stream")!)
        request.setValue(apiKey, forHTTPHeaderField: "X-Key")
        return request
    }
    func startFrames() -> [StreamingFrame] { [] }
    func audioFrame(_ pcm16: Data) -> StreamingFrame { .data(pcm16) }
    func endFrames() -> [StreamingFrame] { [] }
    func makeParser() -> any StreamingParser { SonioxStreaming.Parser() }
}

/// Ends its sessions with "end" and stops them with "stop"; its text becomes the transcript.
private struct StoppingStreaming: StreamingSpeechProvider {
    var prepare: @Sendable () async -> Void = {}
    var matchesBatchModel: Bool { true }
    var engineID: String { "stopping" }
    func request(apiKey: String) async throws -> URLRequest {
        await prepare()
        return URLRequest(url: URL(string: "wss://example.invalid/stream")!)
    }
    func startFrames() -> [StreamingFrame] { [] }
    func audioFrame(_ pcm16: Data) -> StreamingFrame { .data(pcm16) }
    func endFrames() -> [StreamingFrame] { [.text("end")] }
    func stopFrames() -> [StreamingFrame] { [.text("stop")] }
    func makeParser() -> any StreamingParser { SonioxStreaming.Parser() }
}

final class CloudEventLog: Sendable {
    private let state = Locked((texts: [String](), issues: [String]()))
    var texts: [String] { state.value.texts }
    var issues: [String] { state.value.issues }
    func text(_ value: String) { state.withLock { $0.texts.append(value) } }
    func issue(_ value: String) { state.withLock { $0.issues.append(value) } }
}

/// One scripted connection: the test opens it, sees every frame sent and replies.
final class FakeStreamingServer: Sendable {
    private struct State {
        var request: URLRequest?
        var sent: [StreamingFrame] = []
        var replies: [StreamingFrame] = []
        var receiver: CheckedContinuation<StreamingFrame, Error>?
        var opener: CheckedContinuation<Void, Never>?
        var open = false
        var closes = 0
        var closed: Bool { closes > 0 }
        var holdsSends = false
        var held: [(frame: StreamingFrame, sender: CheckedContinuation<Void, Error>)] = []
    }
    private let state = Locked(State())
    var request: URLRequest? { state.value.request }
    var sent: [StreamingFrame] { state.value.sent }
    var closed: Bool { state.value.closed }
    var closes: Int { state.value.closes }
    /// Frames whose sending has begun and not ended.
    var held: [StreamingFrame] { state.withLock { $0.held.map(\.frame) } }

    /// From now on a frame stays on its way until `releaseSends` or the connection closes.
    func holdSends() { state.withLock { $0.holdsSends = true } }

    func releaseSends() {
        let senders = state.withLock { state -> [CheckedContinuation<Void, Error>] in
            state.holdsSends = false
            state.sent += state.held.map(\.frame)
            defer { state.held = [] }
            return state.held.map(\.sender)
        }
        senders.forEach { $0.resume() }
    }

    var connector: StreamingConnector {
        { [self] request in
            await withCheckedContinuation { continuation in
                let ready = state.withLock { state -> Bool in
                    state.request = request
                    if state.open { return true }
                    state.opener = continuation
                    return false
                }
                if ready { continuation.resume() }
            }
            return Connection(server: self)
        }
    }

    func openConnection() {
        let opener = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.open = true
            defer { state.opener = nil }
            return state.opener
        }
        opener?.resume()
    }

    func reply(_ frame: StreamingFrame) {
        let receiver = state.withLock { state -> CheckedContinuation<StreamingFrame, Error>? in
            guard let receiver = state.receiver else { state.replies.append(frame); return nil }
            state.receiver = nil
            return receiver
        }
        receiver?.resume(returning: frame)
    }

    fileprivate func send(_ frame: StreamingFrame) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let immediate = state.withLock { state -> Result<Void, Error>? in
                if state.closed { return .failure(StreamingError.closed) }
                if state.holdsSends { state.held.append((frame, continuation)); return nil }
                state.sent.append(frame)
                return .success(())
            }
            if let immediate { continuation.resume(with: immediate) }
        }
    }

    fileprivate func receive() async throws -> StreamingFrame {
        try await withCheckedThrowingContinuation { continuation in
            let immediate = state.withLock { state -> Result<StreamingFrame, Error>? in
                if state.closed { return .failure(StreamingError.closed) }
                if !state.replies.isEmpty { return .success(state.replies.removeFirst()) }
                state.receiver = continuation
                return nil
            }
            if let immediate { continuation.resume(with: immediate) }
        }
    }

    fileprivate func close() {
        let (receiver, senders) = state.withLock { state -> (CheckedContinuation<StreamingFrame, Error>?, [CheckedContinuation<Void, Error>]) in
            state.closes += 1
            defer { state.receiver = nil; state.held = [] }
            return (state.receiver, state.held.map(\.sender))
        }
        receiver?.resume(throwing: StreamingError.closed)
        senders.forEach { $0.resume(throwing: StreamingError.closed) }
    }

    private struct Connection: StreamingConnection {
        let server: FakeStreamingServer
        func send(_ frame: StreamingFrame) async throws { try await server.send(frame) }
        func receive() async throws -> StreamingFrame { try await server.receive() }
        func close() { server.close() }
    }
}

/// Says at once that it finished. The frame with the number `failing` cannot be sent: 0 is the
/// configuration, 1 the audio and 2 the end of the input.
private final class FinishedConnection: StreamingConnection {
    private let failing: Int?
    private let count = Locked(0)
    init(failing: Int?) { self.failing = failing }
    func send(_ frame: StreamingFrame) async throws {
        let number = count.withLock { count in defer { count += 1 }; return count }
        if number == failing { throw StreamingError.closed }
    }
    func receive() async throws -> StreamingFrame {
        .text(#"{"tokens":[{"text":"Hello","is_final":true}],"finished":true}"#)
    }
    func close() {}
}
