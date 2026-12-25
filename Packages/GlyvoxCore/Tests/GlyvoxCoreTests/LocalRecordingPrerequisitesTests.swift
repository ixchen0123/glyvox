import XCTest
@testable import GlyvoxCore

@MainActor
final class LocalRecordingPrerequisitesTests: XCTestCase {
    func testInstalledModelLoadsOnceBeforeTheMicrophoneOpens() async throws {
        // An unloaded model shows Loading, then starts recording.
        do {
            let fixture = try StartupFixture()
            defer { fixture.cleanUp() }
            var states: [PipelineState] = []
            fixture.pipeline.onStateChange = { states.append($0) }
            let start = Task { try await fixture.pipeline.startFromAutomation() }
            try await fixture.speech.waitForPreparation()
            XCTAssertEqual(fixture.pipeline.state, .preparingModel)
            XCTAssertEqual(fixture.recorder.starts, 0)
            XCTAssertEqual(fixture.microphoneRequests, 0)
            await fixture.speech.finishPreparation()
            try await start.value
            XCTAssertEqual(states, [.preparingModel, .recording])
            XCTAssertEqual(fixture.recorder.starts, 1)
            XCTAssertEqual(fixture.microphoneRequests, 1)
            XCTAssertNil(fixture.pipeline.lastIssue)
        }

        // An already loaded model starts without the Loading HUD.
        do {
            let fixture = try StartupFixture(ready: true)
            defer { fixture.cleanUp() }
            var states: [PipelineState] = []
            fixture.pipeline.onStateChange = { states.append($0) }
            try await fixture.pipeline.startFromAutomation()
            XCTAssertEqual(states, [.recording])
            let loads = await fixture.speech.loads
            XCTAssertEqual(loads, 0)
            XCTAssertEqual(fixture.recorder.starts, 1)
        }

        // Dictation joins an existing model load.
        do {
            let fixture = try StartupFixture()
            defer { fixture.cleanUp() }
            let load = Task { try await fixture.factory.prepare(fixture.settings.asr) }
            try await fixture.speech.waitForPreparation()
            let start = Task { try await fixture.pipeline.startFromAutomation() }
            try await waitUntil("dictation joins the load") { fixture.pipeline.state == .preparingModel }
            await fixture.speech.finishPreparation()
            try await load.value
            try await start.value
            let loads = await fixture.speech.loads
            XCTAssertEqual(loads, 1)
            XCTAssertEqual(fixture.recorder.starts, 1)
        }
    }

    /// AD-407: the person is about to speak, so a silent system gets two seconds and not ten.
    func testAppleSpeechWithoutAnAnswerHoldsUpTheMicrophoneOnlyBriefly() async throws {
        let (system, timer, checks) = (StalledSystem(), ManualTimer(), Locked(0))
        let (installs, isOnline, installed) = (Locked(0), Locked(false), Locked(false))
        defer { system.release("") }
        let fixture = try StartupFixture(apple: {
            AppleSpeechTranscriber(locale: $0, sleep: timer.sleep, isInstalled: {
                if checks.withLock({ $0 += 1; return $0 }) == 1 { _ = await system.answer() }
                return installed.value
            }, installer: {
                installs.withLock { $0 += 1 }
                if !isOnline.value { throw URLError(.notConnectedToInternet) }
                installed.value = true
            }, recognizer: { _ in Transcript(text: "Kept words", engine: "apple-speech:en-US", latencyMs: 0) })
        })
        defer { fixture.cleanUp() }
        let start = Task { try await fixture.pipeline.startFromAutomation() }
        try await waitUntil("The check and its limit started") { system.isWaiting && timer.isWaiting }
        XCTAssertEqual(fixture.recorder.starts, 0)
        timer.fire()
        try await start.value
        XCTAssertEqual(timer.requested, [2])
        XCTAssertEqual(fixture.recorder.starts, 1)
        XCTAssertTrue(fixture.pipeline.isRecording)
        XCTAssertEqual(installs.value, 0, "No answer is no reason to download")

        // The language was missing after all. The recording is kept, and nothing is downloaded for it.
        timer.reset()
        fixture.recorder.captured = [Float](repeating: 0.125, count: 16_000)
        fixture.pipeline.stopAndProcess()
        try await waitUntil("The recording is kept") { fixture.pipeline.pendingRecordings.count == 1 }
        let missing = "Connect to the internet, then retry to install it."
        XCTAssertTrue(fixture.pipeline.lastIssue?.contains(missing) == true, fixture.pipeline.lastIssue ?? "No issue")
        XCTAssertEqual(checks.value, 2)
        XCTAssertEqual(installs.value, 0, "Speech never waits for a download by itself")

        // Retry does what that message says, and keeps the recording until it works.
        fixture.pipeline.retryRecording()
        try await waitUntil("The retry failed without a connection") { installs.value == 1 && !fixture.pipeline.isBusy }
        XCTAssertEqual(fixture.pipeline.pendingRecordings.count, 1)
        XCTAssertTrue(fixture.pipeline.lastIssue?.contains(missing) == true, fixture.pipeline.lastIssue ?? "No issue")
        isOnline.value = true
        fixture.pipeline.retryRecording()
        try await waitUntil("The retry installed the language") { fixture.pipeline.lastOutcome != nil && !fixture.pipeline.isBusy }
        XCTAssertEqual(installs.value, 2)
        XCTAssertEqual(fixture.pipeline.lastOutcome?.raw, "Kept words")
        XCTAssertTrue(fixture.pipeline.pendingRecordings.isEmpty)
        XCTAssertEqual(fixture.recorder.starts, 1)
    }

    /// AD-407: an app rule or a profile shortcut can choose Apple Speech in a language that nobody
    /// loaded in Models, and there was no other moment to install it.
    func testAMissingAppleSpeechLanguageIsInstalledBeforeTheMicrophoneOpens() async throws {
        for usesAppRule in [false, true] { // InstallsThenRecords
            let (system, installed) = (StalledSystem(), Locked(false))
            defer { system.release("") }
            let fixture = try StartupFixture(boundApple: {
                AppleSpeechTranscriber(locale: $0, isInstalled: { installed.value }, installer: {
                    _ = await system.answer()
                    installed.value = true
                })
            }, usesAppRule: usesAppRule)
            defer { fixture.cleanUp() }
            XCTAssertEqual(fixture.request.profileID == nil, usesAppRule)
            let start = Task { try await fixture.pipeline.startFromAutomation(fixture.request) }
            try await waitUntil("The installation started") { system.isWaiting }
            XCTAssertEqual(fixture.pipeline.state, .preparingModel)
            XCTAssertEqual(fixture.recorder.starts, 0)
            XCTAssertEqual(fixture.microphoneRequests, 0)
            system.release("")
            try await start.value
            XCTAssertTrue(installed.value)
            XCTAssertEqual(fixture.recorder.starts, 1)
            let otherLoads = await fixture.speech.loads
            XCTAssertEqual(otherLoads, 0, "The app default is another model")
        }

        do { // WithoutAConnectionItSaysWhy
            let fixture = try StartupFixture(boundApple: {
                AppleSpeechTranscriber(locale: $0, isInstalled: { false }, installer: { throw URLError(.notConnectedToInternet) })
            })
            defer { fixture.cleanUp() }
            do { try await fixture.pipeline.startFromAutomation(fixture.request); XCTFail("Nothing can recognize this speech") }
            catch { XCTAssertTrue(error.localizedDescription.contains("The language for Apple Speech isn't installed."), error.localizedDescription) }
            XCTAssertEqual(fixture.recorder.starts, 0)
            XCTAssertEqual(fixture.microphoneRequests, 0)
        }

        do { // CancelledDuringTheInstallationItNeverStartsLater
            let system = StalledSystem()
            defer { system.release("") }
            let fixture = try StartupFixture(boundApple: {
                AppleSpeechTranscriber(locale: $0, isInstalled: { false }, installer: { _ = await system.answer() })
            })
            defer { fixture.cleanUp() }
            let start = Task { try await fixture.pipeline.startFromAutomation(fixture.request) }
            try await waitUntil("The installation started") { system.isWaiting }
            fixture.pipeline.cancel()
            do { try await start.value; XCTFail("A cancelled start must stay cancelled") }
            catch is CancellationError {}
            system.release("")
            await fixture.factory.unloadAll()
            XCTAssertEqual(fixture.pipeline.state, .idle)
            XCTAssertEqual(fixture.recorder.starts, 0)
            XCTAssertEqual(fixture.microphoneRequests, 0)
            XCTAssertNil(fixture.pipeline.lastIssue)
        }
    }

    func testReleaseSetupChangeOrLoadFailureDuringLoadingNeverOpensTheMicrophone() async throws {
        // Release during loading cancels without starting the microphone.
        do {
            let fixture = try StartupFixture()
            defer { fixture.cleanUp() }
            let start = Task { try await fixture.pipeline.startFromAutomation() }
            try await fixture.speech.waitForPreparation()
            fixture.pipeline.stopAndProcess()
            await fixture.speech.finishPreparation()
            do { try await start.value; XCTFail("Released startup must stay cancelled") }
            catch is CancellationError {}
            XCTAssertEqual(fixture.pipeline.state, .idle)
            XCTAssertEqual(fixture.recorder.starts, 0)
            XCTAssertEqual(fixture.microphoneRequests, 0)
            XCTAssertNil(fixture.pipeline.lastIssue)
        }

        // A setup change during loading cannot start the old recording.
        do {
            let fixture = try StartupFixture()
            defer { fixture.cleanUp() }
            let start = Task { try await fixture.pipeline.startFromAutomation() }
            try await fixture.speech.waitForPreparation()
            fixture.settings.asr.kind = .senseVoice
            await fixture.speech.finishPreparation()
            do { try await start.value; XCTFail("Changed setup must reject the old request") }
            catch { XCTAssertTrue(error.localizedDescription.contains("setup changed")) }
            XCTAssertEqual(fixture.recorder.starts, 0)
            XCTAssertEqual(fixture.microphoneRequests, 0)
        }

        // A load failure reports its reason without opening the microphone.
        do {
            let fixture = try StartupFixture()
            defer { fixture.cleanUp() }
            let start = Task { try await fixture.pipeline.startFromAutomation() }
            try await fixture.speech.waitForPreparation()
            await fixture.speech.finishPreparation(fail: true)
            do { try await start.value; XCTFail("Load failure must stop startup") }
            catch { XCTAssertTrue(error.localizedDescription.contains("Fixture model failed to load")) }
            XCTAssertEqual(fixture.recorder.starts, 0)
            XCTAssertEqual(fixture.microphoneRequests, 0)
        }
    }

    func testPrerequisitesBlockBeforeCaptureOnlyWhenTheyApply() async throws {
        // Unavailable local prerequisites block before capture.
        do {
            let cases: [(String, (inout RecordingPrerequisites.Environment) -> Void)] = [
                ("microphone", { $0.microphoneAuthorized = false }),
                ("insert text", { $0.accessibilityAuthorized = false }),
                ("unavailable", { $0.devices = [] }),
                ("speech model", { $0.installed = { _ in false } }),
            ]
            for (message, modify) in cases {
                var environment = environment()
                modify(&environment)
                let snapshot = environment
                let suite = "glyvox.local-prerequisites.\(UUID().uuidString)"
                let defaults = TestScratch.defaults(suite)
                let directory = TestScratch.directory.appendingPathComponent(suite)
                defer {
                    TestScratch.removeDefaults(suite)
                    try? FileManager.default.removeItem(at: directory)
                }
                let settings = AppSettings(defaults: defaults)
                settings.asr = ASRConfig(kind: .parakeet)
                settings.llm = LLMConfig(kind: .none)
                settings.useAppContext = false
                settings.livePreviewEnabled = false
                settings.hudStyle = .none
                let recorder = LocalPrerequisiteRecorder()
                let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
                    XCTFail("Blocked recording must not access credentials")
                    return nil
                })
                let pipeline = DictationPipeline(settings: settings,
                    dictionary: DictionaryStore(directory: directory), profiles: ProfileStore(directory: directory),
                    history: nil, factory: factory, recorder: recorder,
                    recordingPreflight: { asr, llm, refining, microphone, insertion in
                        try RecordingPrerequisites.check(asr: asr, llm: llm, refinementEnabled: refining,
                            microphone: microphone, insertionEnabled: insertion, environment: snapshot)
                    }, requestMicrophoneAccess: {
                        XCTFail("A failed prerequisite must stop before requesting the microphone")
                        return true
                    })
                var blockedCount = 0
                pipeline.onRecordingBlocked = { blockedCount += 1 }

                do {
                    try await pipeline.startFromAutomation()
                    XCTFail("Missing \(message) must block recording")
                } catch {}

                XCTAssertEqual(recorder.starts, 0)
                XCTAssertEqual(blockedCount, 1)
                XCTAssertFalse(pipeline.isBusy)
                XCTAssertFalse(pipeline.isRecording)
                XCTAssertNil(pipeline.recordingStartedAt)
                XCTAssertTrue(pipeline.lastIssue?.localizedCaseInsensitiveContains(message) == true,
                              pipeline.lastIssue ?? "Missing issue")
                pipeline.cancel()
            }
        }

        // Invalid channels are rejected without choosing another input.
        do {
            for channel in [-1, 2] {
                XCTAssertThrowsError(try RecordingPrerequisites.check(asr: .init(kind: .parakeet),
                    llm: .init(kind: .none), refinementEnabled: false,
                    microphone: .init(uid: "local-test-input", name: "Test input", channelIndex: channel),
                    insertionEnabled: false, environment: environment())) { error in
                    XCTAssertTrue(error.localizedDescription.contains("Input channel unavailable"))
                }
            }
        }

        // Script output does not require Accessibility permission.
        do {
            var environment = environment()
            environment.accessibilityAuthorized = false
            try RecordingPrerequisites.check(asr: .init(kind: .parakeet), llm: .init(kind: .none),
                refinementEnabled: false, microphone: .systemDefault, insertionEnabled: false,
                environment: environment)
        }

        // Apple refinement availability only blocks profiles that use it.
        do {
            var environment = environment()
            environment.appleIntelligenceUnavailable = { "Apple model not ready" }
            XCTAssertThrowsError(try RecordingPrerequisites.check(asr: .init(kind: .apple),
                llm: .init(kind: .appleIntelligence), refinementEnabled: true,
                microphone: .systemDefault, insertionEnabled: true, environment: environment))
            try RecordingPrerequisites.check(asr: .init(kind: .apple), llm: .init(kind: .appleIntelligence),
                refinementEnabled: false, microphone: .systemDefault, insertionEnabled: true,
                environment: environment)
            environment.appleIntelligenceUnavailable = { nil }
            try RecordingPrerequisites.check(asr: .init(kind: .apple), llm: .init(kind: .appleIntelligence),
                refinementEnabled: true, microphone: .systemDefault, insertionEnabled: true,
                environment: environment)
        }
    }

    private func environment() -> RecordingPrerequisites.Environment {
        .init(microphoneAuthorized: true, accessibilityAuthorized: true,
              devices: [.init(id: 7, uid: "local-test-input", name: "Test input", inputChannelCount: 2)],
              defaultDeviceID: 7,
              readCredential: { _ in XCTFail("Local recording must not access credentials"); return nil },
              installed: { _ in true }, appleIntelligenceUnavailable: { nil })
    }

}

@MainActor
private final class StartupFixture {
    let suite = "glyvox.model-startup.\(UUID().uuidString)"
    let directory: URL
    let defaults: UserDefaults
    let settings: AppSettings
    let speech: StartupSpeech
    let factory: EngineFactory
    let recorder = LocalPrerequisiteRecorder()
    var microphoneRequests = 0
    var pipeline: DictationPipeline!
    var request = RecordingRequest()

    /// `apple` builds the engine for its locale and makes Apple Speech the model. `boundApple` leaves
    /// the app default alone and binds Apple Speech to a profile, which `request` names or, with
    /// `usesAppRule`, a rule for the frontmost app chooses.
    init(ready: Bool = false, apple: ((String) -> AppleSpeechTranscriber)? = nil,
         boundApple: ((String) -> AppleSpeechTranscriber)? = nil, usesAppRule: Bool = false) throws {
        defaults = TestScratch.defaults(suite)
        directory = TestScratch.directory.appendingPathComponent(suite)
        settings = AppSettings(defaults: defaults)
        settings.asr = apple == nil ? ASRConfig(kind: .parakeet) : ASRConfig(kind: .apple, appleLocale: "en-US")
        settings.llm = LLMConfig(kind: .none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        let bound = ASRConfig(kind: .apple, appleLocale: "en-US")
        let system = apple?(settings.asr.effectiveAppleLocale) ?? boundApple?(bound.effectiveAppleLocale)
        let profiles = ProfileStore(directory: directory)
        if boundApple != nil {
            let profile = profiles.add(RefinementProfile(name: "Apple", usesLLM: false, instructions: "",
                                                         speechModel: ProfileSpeechModel(config: bound)))
            if usesAppRule {
                profiles.setChoosesProfileByApp(true)
                profiles.addAppRule(.app(bundleID: "test.rule-app"), profileID: profile.id)
            } else {
                request.profileID = profile.id
            }
        }
        speech = StartupSpeech(id: settings.asr.engineID, ready: ready)
        factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
            XCTFail("Local model startup must not access credentials"); return nil
        }, transcriberBuilder: { [speech] config in
            if let system, config.kind == .apple { return system }
            return speech
        })
        pipeline = DictationPipeline(settings: settings,
            dictionary: DictionaryStore(directory: directory), profiles: profiles,
            history: nil, factory: factory, recorder: recorder,
            recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { [weak self] in
                await MainActor.run { self?.microphoneRequests += 1 }
                return true
            })
        pipeline.insertionEnabled = false
        pipeline.frontmostBundleID = { "test.rule-app" }
    }

    func cleanUp() {
        pipeline.cancel()
        TestScratch.removeDefaults(suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor StartupSpeech: Transcriber {
    nonisolated let id: String
    private var ready: Bool
    private(set) var loads = 0
    private var continuation: CheckedContinuation<Void, Error>?

    init(id: String, ready: Bool) { self.id = id; self.ready = ready }
    func isReady() -> Bool { ready }
    func prepare() async throws {
        loads += 1
        try await withCheckedThrowingContinuation { continuation = $0 }
        ready = true
    }
    func waitForPreparation() async throws {
        try await waitUntil("model preparation starts") { continuation != nil }
    }
    func finishPreparation(fail: Bool = false) {
        if fail { continuation?.resume(throwing: RecordingPrerequisiteError("Fixture model failed to load")) }
        else { continuation?.resume() }
        continuation = nil
    }
    func unload() async { ready = false }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: "Fixture speech", engine: id, latencyMs: 0)
    }
}

/// Unchecked: test double driven only by the MainActor pipeline under test;
/// it never touches its fields or handlers from another thread.
private final class LocalPrerequisiteRecorder: AudioRecording, @unchecked Sendable {
    var starts = 0
    var captured: [Float] = []
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { starts += 1; isRecording = true }
    func stop() -> [Float] { isRecording = false; return captured }
    func cancel() { isRecording = false }
}
