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

    /// AD-265: the keyboard shows four lines at most. Once a recording that reached its limit is
    /// over, it first says where the words are; Home keeps the whole explanation.
    func testAtTheLimitTheKeyboardFirstSaysWhatBecameOfTheWords() async throws {
        let kit = try ControllerFixture()
        defer { kit.remove() }
        let whole = "Recording stopped after 10:00, the recording limit in Glyvox Settings. Anything you said after that wasn’t recorded."
        let short = "Recording stopped at the 10:00 limit."
        kit.reachesLimit.withLock { $0 = true }

        do { // While the text is made
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.until { kit.store.state.phase == .processing }
            XCTAssertEqual(kit.store.state.message, whole)
            kit.controller.cancel()
        }

        do { // Offered to the keyboard, which never confirms it
            kit.speech.withLock { $0 = .success("hello") }
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.until { kit.store.delivery != nil }
            XCTAssertEqual(kit.store.state.message, short)
            for expired in Array(kit.open.values) { expired() }
            await kit.until { !kit.copied.isEmpty }
            XCTAssertEqual(kit.copied, ["hello"])
            XCTAssertEqual(kit.store.state.message, "Dictation copied\n" + short)
            XCTAssertEqual(kit.controller.notice, whole)
        }

        do { // Nothing was heard
            kit.recorder.level = 0
            kit.controller.start(origin: .keyboard(request: UUID()))
            await kit.until { kit.store.state.message?.contains("No sound") == true }
            XCTAssertEqual(kit.store.state.message, "No sound was heard in this recording.\n" + short)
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
            XCTAssertEqual(kit.controller.notice, whole)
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

    init() throws {
        activity = LiveActivityController(system: activities)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Beside the fixture's data, so removing the folder removes them too.
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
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
                                    dictionary: DictionaryStore(directory: folder), factory: factory, history: nil,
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
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: level, count: 16_000 * 10) }
    func cancel() { isRecording = false }
}
