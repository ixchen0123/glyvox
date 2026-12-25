import os
import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// AD-262: the app holds background time from the end of a recording until its text is
/// delivered, and never leaves Home or the keyboard on "transcribing" when it runs out.
@MainActor
final class BackgroundTimeTests: XCTestCase {
    func testEveryWayARecordingEndsGivesTheTimeBack() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }

        do { // Delivered
            kit.speech.withLock { $0 = .success("hello") }
            kit.controller.start(origin: .app)
            XCTAssertTrue(kit.open.isEmpty, "the open microphone keeps the app running")
            await kit.controller.stop()
            XCTAssertEqual(kit.requested, 1)
            XCTAssertEqual(kit.controller.lastResult?.final, "hello")
            XCTAssertTrue(kit.open.isEmpty)
        }

        do { // Failed
            kit.speech.withLock { $0 = .failure(.init()) }
            kit.controller.start(origin: .app)
            await kit.controller.stop()
            XCTAssertNotNil(kit.dictation.kept)
            XCTAssertTrue(kit.open.isEmpty)
        }

        do { // Cancelled, during a retry
            kit.speech.withLock { $0 = nil }
            let retry = Task { await kit.controller.retry() }
            await kit.processing()
            XCTAssertEqual(kit.open.count, 1)
            kit.controller.cancel()
            XCTAssertTrue(kit.open.isEmpty)
            await retry.value
            XCTAssertNotNil(kit.dictation.kept)
            kit.dictation.discardKept()
        }

        do { // Out of time
            let failures = kit.controller.keptFailures
            kit.controller.start(origin: .app)
            let stop = Task { await kit.controller.stop() }
            await kit.processing()
            for expired in Array(kit.open.values) { expired() }
            XCTAssertTrue(kit.open.isEmpty)
            XCTAssertEqual(kit.dictation.phase, .idle)
            XCTAssertNotNil(kit.dictation.kept)
            XCTAssertNil(kit.controller.origin)
            XCTAssertEqual(kit.controller.keptFailures, failures + 1, "Home shows the recording and says it")
            await stop.value
            XCTAssertEqual(kit.controller.keptFailures, failures + 1, "the late end reports nothing again")
        }
    }

    /// The keyboard hears that the text is being made as that begins. Said later, it could come after the
    /// outcome and take its message away (AD-382).
    func testTheKeyboardHearsAtOnceThatTheTextIsMade() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }

        do { // A recording, stopped while the text is made
            kit.controller.debugShowSession(endingAt: Date().addingTimeInterval(300))
            kit.controller.start(origin: .keyboard(request: UUID()))
            XCTAssertEqual(kit.store.state.phase, .recording)
            let stop = Task { await kit.controller.stop() }
            await kit.processing()
            XCTAssertEqual(kit.store.state.phase, .processing)
            for expired in Array(kit.open.values) { expired() }
            await stop.value
            XCTAssertNotNil(kit.dictation.kept)
        }

        do { // Its retry, which also keeps the session open for longer
            let ends = Date().addingTimeInterval(1)
            kit.controller.debugShowSession(endingAt: ends)
            let retry = Task { await kit.controller.retry() }
            await kit.processing()
            XCTAssertEqual(kit.store.state.phase, .processing)
            XCTAssertGreaterThan(try XCTUnwrap(kit.store.state.endsAt), ends)
            kit.controller.cancel()
            await retry.value
        }

        do { // Silence is over at once, and nothing is written after its outcome
            kit.recorder.level = 0
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.controller.stop()
            let said = kit.store.state
            XCTAssertEqual(said.message, "No sound was heard in this recording.")
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(kit.store.state, said)
        }
    }

    /// AD-265: the keyboard shows four lines at most. Once a recording that reached its limit is
    /// over, it first says where the words are; Home keeps the whole explanation.
    /// The one controller test whose settings are a file: there CI read a state that stayed old (AD-382).
    func testAtTheLimitTheKeyboardFirstSaysWhatBecameOfTheWords() async throws {
        let kit = try ControllerFixture(settingsOnDisk: true)
        defer { kit.remove() }
        let whole = "Recording stopped after 10:00, the recording limit in Glyvox Settings. Anything you said after that wasn’t recorded."
        let short = "Recording stopped at the 10:00 limit."
        kit.reachesLimit.withLock { $0 = true }

        do { // While the text is made
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.until { kit.store.state.phase == .processing }
            await kit.expectMessage(whole)
            kit.controller.cancel()
        }

        do { // Offered to the keyboard, which never confirms it
            kit.speech.withLock { $0 = .success("hello") }
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.until { kit.store.delivery != nil }
            await kit.expectMessage(short)
            for expired in Array(kit.open.values) { expired() }
            await kit.until { !kit.copied.isEmpty }
            XCTAssertEqual(kit.copied, ["hello"])
            await kit.expectMessage("Dictation copied\n" + short)
            XCTAssertEqual(kit.controller.notice, whole + "\nDictation copied")
        }

        do { // Nothing was heard
            kit.recorder.level = 0
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.until { kit.store.state.message?.contains("No sound") == true }
            await kit.expectMessage("No sound was heard in this recording.\n" + short)
            XCTAssertEqual(kit.controller.notice, "No sound was heard in this recording.\n" + whole)
        }
    }

    /// A call, Siri or a failing microphone ends a recording or the keyboard session, and Home and the
    /// keyboard say so, never that the words became text when they did not (AD-367).
    func testAnInterruptionSaysWhatItEnded() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        let short = "Recording stopped because a call, Siri or another app took the microphone."
        let whole = short + " Anything you said after that wasn’t recorded."
        let ended = "The keyboard session ended because a call, Siri or another app took the microphone."
        func interrupt(_ cause: AudioRecorderError = .inputChanged) { kit.input.interruptionHandler?(cause) }

        do { // While the text is made, and once it is there
            kit.controller.debugShowSession(endingAt: Date().addingTimeInterval(300))
            kit.controller.start(origin: .keyboard(request: UUID()))
            interrupt()
            await kit.until { kit.store.state.phase == .processing }
            XCTAssertEqual(kit.store.state.message, whole)
            XCTAssertEqual(kit.controller.notice, whole)
            XCTAssertFalse(kit.controller.isSessionActive)
            kit.controller.cancel()
            XCTAssertNil(kit.controller.interruption)

            kit.speech.withLock { $0 = .success("hello") }
            kit.controller.start(origin: .keyboard(request: UUID()))
            interrupt()
            await kit.until { kit.store.delivery != nil }
            for expired in Array(kit.open.values) { expired() }
            await kit.until { !kit.copied.isEmpty }
            XCTAssertEqual(kit.copied, ["hello"])
            XCTAssertEqual(kit.store.state.message, "Dictation copied\n" + short)
            XCTAssertEqual(kit.store.state.phase, .off)
            XCTAssertEqual(kit.controller.notice, whole + "\nDictation copied")
        }

        do { // On Home, by a microphone that gives nothing any more
            kit.controller.start(origin: .app)
            XCTAssertNil(kit.controller.notice)
            interrupt(.sessionUnavailable(0))
            await kit.until { kit.dictation.phase == .idle && kit.controller.origin == nil }
            XCTAssertEqual(kit.controller.notice,
                           "Recording stopped because no usable sound came from the microphone. Anything you said after that wasn’t recorded.")
        }

        do { // Nothing was heard
            kit.recorder.level = 0
            kit.controller.start(origin: .keyboard(request: UUID()))
            interrupt()
            await kit.until { kit.store.state.message?.contains("No sound") == true }
            XCTAssertEqual(kit.store.state.message, "No sound was heard in this recording.\n" + short)
            XCTAssertEqual(kit.controller.notice, "No sound was heard in this recording.\n" + whole)
            kit.recorder.level = 0.1
        }

        do { // No text: the recording waits, its card says why, and a retry leaves the call behind
            kit.speech.withLock { $0 = .failure(.init()) }
            kit.controller.start(origin: .keyboard(request: UUID()))
            interrupt()
            await kit.until { kit.dictation.kept != nil && kit.store.state.phase == .off && kit.store.state.message != nil }
            XCTAssertEqual(kit.store.state.message, short)
            XCTAssertEqual(kit.controller.notice, whole)
            kit.speech.withLock { $0 = .success("hello") }
            await kit.controller.retry()
            XCTAssertNil(kit.dictation.kept)
            XCTAssertNil(kit.controller.notice)
        }

        do { // In standby
            kit.controller.debugShowSession(endingAt: Date().addingTimeInterval(300))
            interrupt()
            await kit.until { !kit.controller.isSessionActive }
            XCTAssertEqual(kit.store.state.phase, .off)
            XCTAssertEqual(kit.store.state.message, ended)
            XCTAssertEqual(kit.controller.notice, ended)
            interrupt()
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(kit.controller.notice, ended, "said once")
        }

        do { // In standby, while the text waits for the keyboard
            let copied = kit.copied.count
            kit.controller.debugShowSession(endingAt: Date().addingTimeInterval(300))
            kit.controller.start(origin: .keyboard(request: UUID()))
            let stop = Task { await kit.controller.stop() }
            await kit.until { kit.store.delivery != nil }
            interrupt(.sessionUnavailable(0))
            await kit.until { !kit.controller.isSessionActive }
            for expired in Array(kit.open.values) { expired() }
            await stop.value
            XCTAssertEqual(kit.copied.count, copied + 1)
            XCTAssertEqual(kit.store.state.message, "Dictation copied\nThe keyboard session ended because the microphone stopped working.")
        }
    }

    /// The keyboard went away and stopped its recording: nobody takes the text, so it is copied and
    /// saved, and both places say so (AD-367).
    func testARecordingWhoseKeyboardWentAwayIsCopiedAndSaved() async throws {
        let kit = try ControllerFixture(savesHistory: true)
        defer { kit.remove() }
        kit.speech.withLock { $0 = .success("hello") }
        let short = "Recording stopped because a call, Siri or another app took the microphone."

        do { // Its request was withdrawn before the app got to it
            kit.controller.keyboardAskedToStart()
            XCTAssertEqual(kit.dictation.phase, .idle)
            XCTAssertFalse(kit.recorder.isRecording)
            XCTAssertNil(kit.store.state.message)
        }

        do { // Recording
            kit.controller.start(origin: .keyboard(request: UUID()))
            let stop = Task { await kit.controller.stop() }
            await kit.until { kit.store.delivery != nil }
            for expired in Array(kit.open.values) { expired() }
            await stop.value
            XCTAssertEqual(kit.copied, ["hello"])
            XCTAssertEqual(kit.store.state.message, "Dictation copied")
            XCTAssertEqual(kit.controller.notice, "Dictation copied")
            XCTAssertNil(kit.store.delivery)
            XCTAssertEqual(try kit.saved(), ["hello"])
        }

        do { // Together with the call that closed it, whichever comes first
            for callFirst in [true, false] {
                let before = kit.copied.count
                kit.controller.start(origin: .keyboard(request: UUID()))
                if callFirst {
                    kit.input.interruptionHandler?(.inputChanged)
                    await kit.until { kit.controller.interruption != nil }
                }
                async let first: Void = kit.controller.stop()
                async let second: Void = kit.controller.stop()
                if !callFirst { kit.input.interruptionHandler?(.inputChanged) }
                await kit.until { kit.store.delivery != nil }
                for expired in Array(kit.open.values) { expired() }
                _ = await (first, second)
                await kit.until { kit.copied.count > before }
                XCTAssertEqual(kit.copied.count, before + 1)
                XCTAssertEqual(try kit.saved().count, before + 1)
                if callFirst { XCTAssertEqual(kit.store.state.message, "Dictation copied\n" + short) }
                XCTAssertTrue(kit.open.isEmpty)
            }
        }

        do { // Too short, without words: quiet, as an accidental tap
            let before = kit.copied.count
            kit.recorder.level = 0
            kit.recorder.seconds = 1
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.controller.stop()
            XCTAssertNil(kit.store.state.message)
            XCTAssertNil(kit.controller.notice)
            // Longer silence only says so (AD-266).
            kit.recorder.seconds = 10
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.controller.stop()
            XCTAssertEqual(kit.store.state.message, "No sound was heard in this recording.")
            XCTAssertNil(kit.dictation.kept)
            XCTAssertEqual(kit.copied.count, before)
            XCTAssertEqual(try kit.saved().count, before)
        }
    }

    /// A recording stops a moment after the reason to. Discarded and begun again in between, the new recording goes on (AD-382).
    func testALateStopNeverEndsTheNextRecording() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        kit.speech.withLock { $0 = .success("hello") }
        let reasons: [(String, () -> Void)] = [
            ("the limit", { kit.dictation.onAutomaticStop?() }),
            ("the record key", { kit.controller.toggleRecording() }),
            ("the end of the session", { kit.controller.endSession() }),
            ("a call", { kit.input.interruptionHandler?(.inputChanged) }),
        ]
        for (reason, happens) in reasons {
            kit.controller.debugShowSession(endingAt: Date().addingTimeInterval(300))
            kit.controller.start(origin: .app)
            happens()
            kit.controller.discardRecording()
            kit.controller.start(origin: .keyboard(request: UUID()))
            for _ in 0..<100 { await Task.yield() }
            XCTAssertEqual(kit.dictation.phase, .recording, reason)
            XCTAssertTrue(kit.recorder.isRecording, reason)
            let before = kit.controller.lastResult?.id
            kit.controller.discardRecording()

            // Without another recording it stops as ever.
            kit.controller.start(origin: .app)
            happens()
            await kit.until { kit.controller.lastResult?.id != before && kit.controller.origin == nil }
            XCTAssertEqual(kit.controller.lastResult?.final, "hello", reason)
        }
    }

    /// Whatever is cancelled, what begins right after it has everything to itself, and only one thing begins (AD-382).
    func testWhatBeginsRightAfterACancelIsLeftAlone() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }

        do { // A recording on its way to text, then one from the other place
            kit.controller.start(origin: .keyboard(request: UUID()))
            let first = Task { await kit.controller.stop() }
            await kit.processing()
            kit.controller.cancel()
            kit.speech.withLock { $0 = .success("second") }
            kit.controller.start(origin: .app)
            await first.value
            XCTAssertEqual(kit.dictation.phase, .recording)
            XCTAssertEqual(kit.controller.origin, .app)
            XCTAssertNil(kit.controller.notice)
            // The keyboard asks as well: refused, and nothing of the one under way changes.
            kit.controller.start(origin: .keyboard(request: UUID()))
            XCTAssertEqual(kit.controller.origin, .app)
            XCTAssertTrue(kit.recorder.isRecording)
            await kit.controller.stop()
            XCTAssertEqual(kit.controller.lastResult?.final, "second")
            XCTAssertNil(kit.store.delivery)
            XCTAssertTrue(kit.open.isEmpty)
        }

        do { // A retry, then the same retry
            kit.speech.withLock { $0 = .failure(.init()) }
            kit.controller.start(origin: .app)
            await kit.controller.stop()
            XCTAssertNotNil(kit.dictation.kept)
            kit.speech.withLock { $0 = nil }
            let first = Task { await kit.controller.retry() }
            await kit.processing()
            kit.controller.cancel()
            kit.speech.withLock { $0 = .success("again") }
            await kit.controller.retry()
            await first.value
            XCTAssertEqual(kit.controller.lastResult?.final, "again")
            XCTAssertNil(kit.dictation.kept)
            XCTAssertEqual(kit.dictation.phase, .idle)
            XCTAssertTrue(kit.open.isEmpty)
        }

        do { // A start refused while the words of an interrupted recording are made keeps its reason
            kit.speech.withLock { $0 = nil }
            kit.controller.start(origin: .app)
            kit.input.interruptionHandler?(.inputChanged)
            await kit.processing()
            kit.controller.start(origin: .app)
            // Refused before it would open the microphone.
            kit.controller.otherCaptureActive = { true }
            kit.controller.startSession()
            XCTAssertNotNil(kit.controller.interruption)
            kit.controller.cancel()
            XCTAssertNil(kit.controller.interruption)
        }
    }

    /// End Session during a recording stops it like any other, and its text follows (AD-367).
    func testEndingTheSessionKeepsWhatWasSaid() async throws {
        let kit = try ControllerFixture(savesHistory: true)
        defer { kit.remove() }
        kit.speech.withLock { $0 = .success("hello") }
        func startInSession(_ origin: DictationController.Origin) {
            kit.controller.debugShowSession(endingAt: Date().addingTimeInterval(300))
            kit.controller.start(origin: origin)
            XCTAssertTrue(kit.controller.isSessionActive)
        }

        do { // Of the keyboard: offered to it first, then copied
            let request = UUID()
            startInSession(.keyboard(request: request))
            kit.controller.endSession()
            XCTAssertFalse(kit.controller.isSessionActive)
            await kit.until { kit.store.delivery != nil }
            XCTAssertEqual(kit.store.delivery?.requestID, request)
            XCTAssertEqual(kit.requested, 1, "one grant of background time")
            for expired in Array(kit.open.values) { expired() }
            await kit.until { !kit.copied.isEmpty && kit.open.isEmpty }
            XCTAssertEqual(kit.copied, ["hello"])
            XCTAssertEqual(try kit.saved(), ["hello"])
            XCTAssertEqual(kit.store.state.message, "Dictation copied")
        }

        do { // Of Home
            startInSession(.app)
            kit.controller.endSession()
            await kit.until { kit.controller.origin == nil && kit.open.isEmpty }
            XCTAssertEqual(try kit.saved(), ["hello", "hello"])
        }

        do { // Too short, without words
            kit.recorder.level = 0
            kit.recorder.seconds = 1
            startInSession(.app)
            kit.controller.endSession()
            await kit.until { kit.controller.origin == nil && kit.open.isEmpty }
            XCTAssertNil(kit.controller.notice)
            XCTAssertNil(kit.dictation.kept)
            XCTAssertEqual(try kit.saved().count, 2)
        }
    }

    /// Discarding is the one way to drop what was said (AD-371), wherever the recording began.
    func testADiscardedRecordingLeavesNothingBehind() async throws {
        let kit = try ControllerFixture(savesHistory: true)
        defer { kit.remove() }
        kit.speech.withLock { $0 = .success("hello") }
        for origin in [DictationController.Origin.app, .keyboard(request: UUID())] {
            for inSession in [true, false] {
                kit.controller.debugShowSession(endingAt: Date().addingTimeInterval(inSession ? 300 : -1))
                if !inSession { kit.controller.endSession() }
                kit.controller.start(origin: origin)
                XCTAssertTrue(kit.recorder.isRecording)
                kit.controller.discardRecording()
                XCTAssertEqual(kit.dictation.phase, .idle)
                XCTAssertFalse(kit.recorder.isRecording)
                XCTAssertNil(kit.controller.origin)
                XCTAssertEqual(kit.controller.isSessionActive, inSession, "the session goes on")
                XCTAssertNil(kit.store.state.recordingStartedAt)
                XCTAssertEqual(kit.controller.notice, "Recording discarded")
                XCTAssertEqual(kit.store.state.message, "Recording discarded")
                // A stop that arrives late finds nothing to process.
                await kit.controller.stop()
            }
        }
        XCTAssertEqual(kit.requested, 0, "nothing was processed")
        XCTAssertNil(kit.store.delivery)
        XCTAssertNil(kit.controller.lastResult)
        XCTAssertNil(kit.dictation.kept)
        XCTAssertEqual(kit.copied, [])
        XCTAssertEqual(try kit.saved(), [])

        // The next recording works as usual.
        kit.controller.start(origin: .app)
        XCTAssertNil(kit.controller.notice)
        XCTAssertNil(kit.store.state.message)
        await kit.controller.stop()
        XCTAssertEqual(try kit.saved(), ["hello"])
    }

    func testDiscardingLeavesTheRecordingThatWaits() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        kit.speech.withLock { $0 = .failure(.init()) }
        kit.controller.start(origin: .app)
        await kit.controller.stop()
        let kept = try XCTUnwrap(kit.dictation.kept?.id)
        kit.controller.start(origin: .app)
        kit.controller.discardRecording()
        XCTAssertEqual(kit.dictation.kept?.id, kept)
        XCTAssertEqual(kit.store.state.keepsRecording, true)
        XCTAssertEqual(kit.controller.notice, "Recording discarded. The earlier one is still here to retry.")
        XCTAssertEqual(kit.store.state.message, kit.controller.notice)
        kit.controller.discardKept(kept)
        XCTAssertEqual(kit.controller.notice, "Recording discarded", "nothing is left to retry")
    }

    /// Its words may have been sent already, so a late press changes nothing.
    func testDiscardingComesTooLateOnceTheRecordingEnded() async throws {
        let kit = try ControllerFixture(savesHistory: true)
        defer { kit.remove() }
        kit.controller.start(origin: .app)
        let stopping = Task { await kit.controller.stop() }
        await kit.processing()
        kit.controller.discardRecording()
        XCTAssertEqual(kit.dictation.phase, .transcribing)
        XCTAssertEqual(kit.controller.origin, .app)
        for expired in Array(kit.open.values) { expired() }
        await stopping.value
        XCTAssertNotNil(kit.dictation.kept, "what was said still waits")
    }

    /// The session that was ended never opens again by itself, whatever becomes of its recording.
    func testASessionEndedDuringARecordingStaysOver() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        for outcome in [Result<String, FixtureFailure>.success("hello"), .failure(.init())] {
            kit.speech.withLock { $0 = outcome }
            kit.controller.debugShowSession(endingAt: Date().addingTimeInterval(300))
            kit.controller.start(origin: .app)
            kit.controller.endSession()
            await kit.until { kit.controller.origin == nil && kit.open.isEmpty }
            XCTAssertEqual(kit.dictation.phase, .idle)
            XCTAssertFalse(kit.controller.isSessionActive)
            await kit.until { kit.store.state.phase == .off }
            XCTAssertEqual(kit.store.state.phase, .off)
            XCTAssertNil(kit.store.state.endsAt)
            XCTAssertFalse(kit.recorder.isRecording)
            XCTAssertFalse(kit.input.isInputRunning)
        }
        XCTAssertNotNil(kit.dictation.kept, "a failed one waits, as after any stop")
    }

    /// The next recording may be over before the last text's keyboard had its time to answer.
    func testTheNextRecordingNeverLosesTheTextStillWaitingForItsKeyboard() async throws {
        let kit = try ControllerFixture(savesHistory: true)
        defer { kit.remove() }
        kit.speech.withLock { $0 = .success("first") }
        kit.controller.start(origin: .keyboard(request: UUID()))
        let first = Task { await kit.controller.stop() }
        await kit.until { kit.store.delivery != nil }

        kit.speech.withLock { $0 = .success("second") }
        kit.controller.start(origin: .keyboard(request: UUID()))
        await first.value
        XCTAssertEqual(kit.copied, ["first"])
        XCTAssertEqual(kit.dictation.phase, .recording)
        XCTAssertNil(kit.controller.notice, "Home belongs to the new recording")

        let second = Task { await kit.controller.stop() }
        await kit.until { kit.store.delivery?.text == "second" }
        for expired in Array(kit.open.values) { expired() }
        await second.value
        XCTAssertEqual(kit.copied, ["first", "second"])
        XCTAssertEqual(try kit.saved(), ["first", "second"])
    }

    /// Without History, a retried text is only on Home, which says so beside its Copy button.
    func testARetriedTextThatHistoryCannotSaveSaysSo() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        kit.speech.withLock { $0 = .failure(.init()) }
        kit.controller.start(origin: .app)
        await kit.controller.stop()
        XCTAssertNotNil(kit.dictation.kept)
        XCTAssertNil(kit.dictation.unsaved)
        kit.speech.withLock { $0 = .success("hello") }
        await kit.controller.retry()
        XCTAssertNil(kit.dictation.kept)
        XCTAssertEqual(kit.controller.lastResult?.final, "hello")
        XCTAssertEqual(kit.dictation.unsaved?.id, kit.controller.lastResult?.id)
        XCTAssertEqual(kit.dictation.unsaved?.reason,
                       "This dictation isn’t saved in History. Copy the text before you dictate again or close Glyvox.")
    }

    /// AD-352: during a long recording no dictation and no keyboard session starts. Trying a kept
    /// recording again needs no microphone, so it may run, and the one Live Activity stays.
    func testALongRecordingKeepsTheMicrophoneAndTheLiveActivity() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        kit.speech.withLock { $0 = .failure(.init()) }
        kit.controller.start(origin: .app)
        XCTAssertEqual(kit.activities.shown?.situation(isStale: false), .listeningInApp)
        await kit.controller.stop()
        XCTAssertNotNil(kit.dictation.kept)
        XCTAssertTrue(kit.activities.open.isEmpty)

        kit.controller.otherCaptureActive = { true }
        kit.activity.showRecording(since: Date())
        kit.controller.start(origin: .app)
        XCTAssertEqual(kit.dictation.phase, .idle)
        XCTAssertNotNil(kit.controller.notice)
        kit.controller.startSession()
        XCTAssertFalse(kit.controller.isSessionActive)
        XCTAssertNotNil(kit.controller.notice)
        XCTAssertEqual(kit.activities.shown?.situation(isStale: false), .recording)

        kit.speech.withLock { $0 = nil }
        let retry = Task { await kit.controller.retry() }
        await kit.processing()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(kit.activities.shown?.situation(isStale: false), .recording)
        // The recording ends first: the retry is what still runs.
        kit.activity.showRecording(since: nil)
        XCTAssertEqual(kit.activities.shown?.situation(isStale: false), .writingInApp)
        kit.controller.cancel()
        await retry.value
        XCTAssertTrue(kit.activities.open.isEmpty)
    }

    /// AD-367: withdrawn while the speech is on its way: the app stops, keeps the recording and gives its time back.
    func testWithdrawingStopsTheWorkUnderWay() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        let chosen = ASRConfig(kind: .openAICompatible, model: "m", language: "en"), service = try XCTUnwrap(OnlineService(chosen))
        kit.settings.asr = chosen
        kit.controller.start(origin: .app)
        let stopping = Task { await kit.controller.stop() }
        for _ in 0..<2_000 where kit.dictation.phase != .transcribing { try await Task.sleep(for: .milliseconds(5)) }
        kit.agrees.withLock { $0 = false }
        kit.controller.stopSending(to: service)
        await stopping.value
        XCTAssertEqual(kit.dictation.phase, .idle)
        XCTAssertEqual(kit.dictation.kept?.reason, EngineSetupIssue.consentMissing(service).message)
        XCTAssertNil(kit.controller.lastResult)
        XCTAssertTrue(kit.open.isEmpty, "the background time is given back")
    }

    /// AD-367: the app, its links, controls and shortcuts, the keyboard and a retry all meet the same check.
    func testNoWayInReachesAServiceThePersonHasNotAgreedTo() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        let chosen = ASRConfig(kind: .openAICompatible, model: "m", language: "en")
        let reason = EngineSetupIssue.consentMissing(try XCTUnwrap(OnlineService(chosen))).message
        kit.settings.asr = chosen
        kit.agrees.withLock { $0 = false }

        for origin in [DictationController.Origin.app, .keyboard(request: UUID())] {
            kit.controller.start(origin: origin)
            XCTAssertEqual(kit.dictation.phase, .idle)
            XCTAssertFalse(kit.recorder.isRecording)
            XCTAssertEqual(kit.controller.notice?.contains(reason), true, kit.controller.notice ?? "")
            XCTAssertEqual(kit.store.state.message, reason)
        }
        kit.controller.startSession()
        XCTAssertFalse(kit.controller.isSessionActive)
        XCTAssertEqual(kit.controller.notice, reason)

        // Withdrawn while a recording waits: the retry keeps it and says why.
        kit.agrees.withLock { $0 = true }
        kit.speech.withLock { $0 = .failure(.init()) }
        kit.controller.start(origin: .app)
        await kit.controller.stop()
        let kept = try XCTUnwrap(kit.dictation.kept)
        kit.agrees.withLock { $0 = false }
        kit.speech.withLock { $0 = .success("hello") }
        for origin in [DictationController.Origin.app, .keyboard(request: UUID())] {
            await kit.controller.retry(origin: origin)
            XCTAssertEqual(kit.dictation.kept?.id, kept.id)
            XCTAssertEqual(kit.dictation.kept?.reason, reason)
            XCTAssertNil(kit.controller.lastResult)
        }
        XCTAssertEqual(kit.settings.asr.kind, .openAICompatible, "The choice is never replaced")
        kit.agrees.withLock { $0 = true }
        await kit.controller.retry()
        XCTAssertEqual(kit.controller.lastResult?.final, "hello")
    }
}

private struct FixtureFailure: Error {}

/// The app's controller with a scripted engine, no microphone and a fake grant of time.
@MainActor
private final class ControllerFixture {
    /// What the engine returns; nil works until it is cancelled.
    let speech = OSAllocatedUnfairLock<Result<String, FixtureFailure>?>(initialState: nil)
    private(set) var open: [Int: @MainActor @Sendable () -> Void] = [:]
    private(set) var requested = 0
    /// A recording stops by itself at once, instead of never.
    let reachesLimit = OSAllocatedUnfairLock(initialState: false)
    /// Whether the person agreed to online services (AD-367).
    let agrees = OSAllocatedUnfairLock(initialState: true)
    let settings: AppSettings
    let recorder = FixtureRecorder()
    /// The app's own input, never opened here: only its interruptions are used.
    let input = AudioRecorder()
    let store: KeyboardBridge.Store
    private(set) var copied: [String] = []
    let dictation: MobileDictation
    private(set) var controller: DictationController!
    let activities = FixtureActivities()
    let activity: LiveActivityController
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("background-time-\(UUID().uuidString)")

    private let history: HistoryStore?
    private let shared: SharedSettings

    init(savesHistory: Bool = false, settingsOnDisk: Bool = false) throws {
        activity = LiveActivityController(system: activities)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        history = savesHistory ? try HistoryStore(directory: folder) : nil
        // Beside the fixture's data, so removing the folder removes them too.
        let folder = folder
        shared = SharedSettings(name: "path", file: folder.appendingPathComponent("preferences.plist")) {
            settingsOnDisk ? UserDefaults(suiteName: folder.appendingPathComponent("preferences").path) : PhoneScratch.defaults(in: folder)
        }
        let defaults = try XCTUnwrap(shared.open())
        store = try XCTUnwrap(KeyboardBridge.Store(defaults: defaults))
        settings = AppSettings(defaults: defaults)
        let mobile = MobileSettings(defaults: defaults)
        settings.asr = ASRConfig(kind: .apple)
        settings.llm = LLMConfig(kind: .none)
        mobile.copiesResult = false
        let speech = speech, reachesLimit = reachesLimit, agrees = agrees
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }, agreed: { _ in agrees.withLock { $0 } },
                                    transcriberBuilder: { ScriptedSpeech(id: $0.engineID, script: speech) })
        dictation = MobileDictation(settings: settings, profiles: ProfileStore(directory: folder),
                                    dictionary: DictionaryStore(directory: folder), factory: factory, history: history,
                                    recorder: recorder, environment: {
            RecordingPrerequisites.Environment(
                microphoneAuthorized: true, accessibilityAuthorized: false,
                devices: [Microphone(id: 1, uid: "fixture", name: "Fixture")], defaultDeviceID: 1,
                readCredential: { _ in nil }, installed: { _ in true }, appleIntelligenceUnavailable: { nil })
        }, waitForLimit: { limit in
            if !reachesLimit.withLock({ $0 }) { try await Task.sleep(for: limit) }
        })
        let time = BackgroundTime(request: { [unowned self] expired in
            requested += 1
            open[requested] = expired
            return requested
        }, giveBack: { [unowned self] in open[$0] = nil })
        controller = DictationController(dictation: dictation, recorder: input, settings: settings,
                                         mobile: mobile, factory: factory, backgroundTime: time, activity: activity, store: store,
                                         copy: { [unowned self] in copied.append($0) })
    }

    /// The texts in History, oldest first.
    func saved() throws -> [String] { try XCTUnwrap(history).recent().map(\.finalText).reversed() }

    /// What the keyboard says now. When it says something else, the failure tells where that came from.
    func expectMessage(_ expected: String, file: StaticString = #filePath, line: UInt = #line) async {
        guard store.state.message != expected else { return }
        XCTFail(await shared.evidence(store.defaults, key: "bridge.state", expected: expected), file: file, line: line)
    }

    /// Waits for what happens without the test, at most 20 seconds.
    func until(_ happened: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !happened(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Returns once the audio is being processed.
    func processing() async {
        while dictation.phase != .transcribing { await Task.yield() }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private struct ScriptedSpeech: Transcriber {
    let id: String
    let script: OSAllocatedUnfairLock<Result<String, FixtureFailure>?>
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard let outcome = script.withLock({ $0 }) else {
            // Cancelled by the test, never slept through.
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        return Transcript(text: try outcome.get(), language: "en", engine: id, latencyMs: 1)
    }
}

private final class FixtureRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    var level: Float = 0.1
    var seconds = 10
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: level, count: 16_000 * seconds) }
    func cancel() { isRecording = false }
}
