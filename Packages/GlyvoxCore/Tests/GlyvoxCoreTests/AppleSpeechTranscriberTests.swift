import XCTest
@testable import GlyvoxCore

final class AppleSpeechTranscriberTests: XCTestCase {
    func testCancelledRequestStopsBeforeLanguageAssetLookup() async {
        let engine = AppleSpeechTranscriber(locale: "und-cancellation-fixture")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.transcribe(samples: [0.1], hints: .init())
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled request must not start speech analysis")
        } catch is CancellationError {
            // Cancellation takes precedence over missing or unsupported assets.
        } catch {
            XCTFail("Expected cancellation, got \(error)")
        }
    }

    /// AD-407: the system may never answer, and may ignore cancellation. Nothing here waits for a
    /// real deadline: the test ends each sleep.
    func testTranscriptionThatNeverAnswersEndsAtItsLimit() async throws {
        let system = StalledSystem()
        let timer = ManualTimer()
        let engine = AppleSpeechTranscriber(locale: "en-US", sleep: timer.sleep, recognizer: { _ in await system.answer() })
        let late = Task { try await engine.transcribe(samples: [Float](repeating: 0.1, count: 32_000), hints: .init()) }
        try await waitUntil("The analysis and its limit started") { system.isWaiting && timer.isWaiting }
        XCTAssertEqual(timer.requested, [62], "The limit grows with the recording")
        timer.fire()
        do {
            _ = try await late.value
            XCTFail("Expected the limit to end the wait")
        } catch TranscriberError.appleSpeechTimedOut {}
        XCTAssertTrue(system.isWaiting, "The limit must not wait for the system")

        // The next one has an answer of its own, whatever the first still says, and a
        // limit of its own: the first one's is over and would race the answer.
        let answering = AppleSpeechTranscriber(locale: "en-US", sleep: ManualTimer().sleep, recognizer: { samples in
            Transcript(text: "\(samples.count)", engine: "apple-speech:en-US", latencyMs: 0)
        })
        system.release("Late words")
        let transcript = try await answering.transcribe(samples: [0.1, 0.1], hints: .init())
        XCTAssertEqual(transcript.text, "2")
    }

    func testCancellingDoesNotWaitForTheSystem() async throws {
        let system = StalledSystem()
        defer { system.release("Late words") }
        let engine = AppleSpeechTranscriber(locale: "en-US", sleep: ManualTimer().sleep, recognizer: { _ in await system.answer() })
        let task = Task { try await engine.transcribe(samples: [0.1], hints: .init()) }
        try await waitUntil("The analysis started") { system.isWaiting }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertTrue(system.isWaiting)
    }

    func testErrorsOfTheSystemStayAsTheyAre() async throws {
        let engine = AppleSpeechTranscriber(locale: "en-US", sleep: ManualTimer().sleep, recognizer: { _ in throw TranscriberError.invalidResponse })
        do {
            _ = try await engine.transcribe(samples: [0.1], hints: .init())
            XCTFail("Expected the error")
        } catch TranscriberError.invalidResponse {}
    }

    /// Without an answer the language does not count as missing; transcribing asks again.
    func testReadinessCheckEnds() async throws {
        for installed in [true, false] {
            let ready = await AppleSpeechTranscriber(locale: "en-US", sleep: ManualTimer().sleep, isInstalled: { installed }).isReady()
            XCTAssertEqual(ready, installed)
        }
        for toRecord in [true, false] {
            let system = StalledSystem()
            defer { system.release("") }
            let timer = ManualTimer()
            let engine = AppleSpeechTranscriber(locale: "en-US", sleep: timer.sleep, isInstalled: { _ = await system.answer(); return false })
            let check = Task { toRecord ? await engine.isReadyToRecord() : await engine.isReady() }
            try await waitUntil("The check and its limit started") { system.isWaiting && timer.isWaiting }
            // Cancelling the caller must not turn into an answer.
            check.cancel()
            XCTAssertTrue(timer.isWaiting)
            timer.fire()
            let ready = await check.value
            XCTAssertTrue(ready)
            XCTAssertEqual(timer.requested, [toRecord ? 2 : 10], "Nobody waits long before speaking")
        }
    }

    /// A list without an answer must not look like a Mac without languages.
    func testLanguageListEnds() async throws {
        let answered = try await AppleSpeechTranscriber.answeredLocaleIdentifiers(sleep: ManualTimer().sleep, list: { ["en_US"] })
        XCTAssertEqual(answered, ["en_US"])
        let (system, timer) = (StalledSystem(), ManualTimer())
        defer { system.release("") }
        let list = Task { try await AppleSpeechTranscriber.answeredLocaleIdentifiers(sleep: timer.sleep, list: { _ = await system.answer(); return [] }) }
        try await waitUntil("The question and its limit started") { system.isWaiting && timer.isWaiting }
        timer.fire()
        do {
            _ = try await list.value
            XCTFail("Expected the limit to end the wait")
        } catch TranscriberError.appleSpeechTimedOut {}
        XCTAssertEqual(timer.requested, [5])
    }

    /// AD-123: nil makes the pipeline transcribe the whole capture again.
    func testLiveTextThatNeverFinishesGivesNoTranscript() async throws {
        let capture = [Float](repeating: 0.1, count: 160_000)
        let session = { (timer: ManualTimer, system: StalledSystem) in
            AppleLiveTranscriptSession(locale: "en-US", onText: { _ in XCTFail("No text after release") }, onIssue: { XCTFail($0) },
                                       sleep: timer.sleep, analysis: { await system.answer() })
        }
        do {
            let (timer, system) = (ManualTimer(), StalledSystem())
            let live = session(timer, system)
            live.append(Array(capture.prefix(80_000)))
            let finish = Task { await live.finishTranscript(capture: capture) }
            try await waitUntil("Finishing and its limit started") { system.isWaiting && timer.isWaiting }
            XCTAssertEqual(timer.requested, [11])
            timer.fire()
            let transcript = await finish.value
            XCTAssertNil(transcript)
            XCTAssertTrue(system.isWaiting, "The limit must not wait for the system")
            system.release("Late words")
            let again = await live.finishTranscript(capture: capture)
            XCTAssertNil(again, "Late words belong to nothing")
        }
        do {
            let (timer, system) = (ManualTimer(), StalledSystem())
            defer { system.release("Late words") }
            let live = session(timer, system)
            let finish = Task { await live.finishTranscript(capture: capture) }
            try await waitUntil("Finishing started") { system.isWaiting && timer.isWaiting }
            finish.cancel()
            let transcript = await finish.value
            XCTAssertNil(transcript)
        }
        do {
            let (timer, system) = (ManualTimer(), StalledSystem())
            let live = session(timer, system)
            let finish = Task { await live.finishTranscript(capture: capture) }
            try await waitUntil("Finishing started") { system.isWaiting }
            system.release("Words in time")
            let transcript = await finish.value
            XCTAssertEqual(transcript?.text, "Words in time")
        }
    }

    /// The limits leave room for a Mac that is far slower than any measured, and end before those
    /// of Transcribe, which would otherwise let go of a file while the engine is still held.
    func testLimitsLeaveRoomAndEndBeforeThoseOfTranscribe() {
        let longest = Double(SpeechInputLimits.recordingSecondsRange.upperBound)
        for seconds in [0, 1, 25, 85, longest] as [Double] {
            XCTAssertGreaterThanOrEqual(AppleSpeechDeadline.finishing(recordedSeconds: seconds), 10)
            XCTAssertGreaterThanOrEqual(AppleSpeechDeadline.transcribing(recordedSeconds: seconds), 60 + seconds)
            XCTAssertLessThan(AppleSpeechDeadline.transcribing(recordedSeconds: seconds), MediaJobRunner.sectionTimeout(seconds: seconds))
        }
        XCTAssertGreaterThan(AppleSpeechDeadline.finishing(recordedSeconds: longest), AppleSpeechDeadline.finishing(recordedSeconds: 85))
        // A window of a timed transcript holds at most 25 seconds and may take 180.
        XCTAssertLessThan(AppleSpeechDeadline.readiness + AppleSpeechDeadline.transcribing(recordedSeconds: 25), 180)
    }
}

/// A system that answers only when told to and ignores cancellation.
final class StalledSystem: Sendable {
    private let waiting = Locked<[CheckedContinuation<Transcript, Never>]>([])
    var isWaiting: Bool { !waiting.value.isEmpty }
    func answer() async -> Transcript {
        await withCheckedContinuation { continuation in waiting.withLock { $0.append(continuation) } }
    }
    func release(_ text: String) {
        let all = waiting.withLock { waiting in defer { waiting = [] }; return waiting }
        all.forEach { $0.resume(returning: Transcript(text: text, engine: "apple-speech:en-US", latencyMs: 0)) }
    }
}

/// Sleeps that end when the test says so, or when cancelled.
final class ManualTimer: Sendable {
    private let gate = Locked<(asked: [TimeInterval], fired: Bool, sleeping: Int)>(([], false, 0))
    var requested: [TimeInterval] { gate.value.asked }
    var isWaiting: Bool { gate.value.sleeping > 0 }
    func fire() { gate.withLock { $0.fired = true } }
    func reset() { gate.withLock { $0.fired = false } }
    var sleep: @Sendable (TimeInterval) async throws -> Void {
        { seconds in
            self.gate.withLock { $0.asked.append(seconds); $0.sleeping += 1 }
            defer { self.gate.withLock { $0.sleeping -= 1 } }
            while !self.gate.value.fired { try await Task.sleep(for: .milliseconds(1)) }
        }
    }
}
