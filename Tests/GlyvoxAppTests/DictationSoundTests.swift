@testable import GlyvoxCore
import Synchronization
import XCTest

/// AD-457 as the app puts it together. The speakers exist only in memory.
@MainActor
final class DictationSoundTests: XCTestCase {
    private func container(_ speakers: FakeSpeakers, seed: (URL) throws -> Void = { _ in }) -> IsolatedContainer {
        let isolated = IsolatedContainer(seed: seed, transcriber: { _ in SoundSpeech() }, recorder: SoundRecorder(), outputs: speakers.system)
        isolated.container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
        isolated.container.settings.llm.select(.none)
        var profile = isolated.container.profiles.activeProfile
        profile.output = ProfileOutput(kind: .copy)
        isolated.container.profiles.update(profile)
        return isolated
    }

    func testOnlyAPersonsChoiceMutesTheMacWhileADictationRecords() async throws {
        let speakers = FakeSpeakers()
        let isolated = container(speakers)
        defer { isolated.tearDown() }
        let app = isolated.container
        XCTAssertFalse(app.settings.mutesOtherSounds, "Off until somebody turns it on")
        for isOn in [false, true] {
            app.settings.mutesOtherSounds = isOn
            try await app.pipeline.startFromAutomation()
            await app.outputs.finish()
            XCTAssertEqual(speakers.isMuted, isOn)
            app.pipeline.cancel()
            await app.outputs.finish()
            XCTAssertFalse(speakers.isMuted)
        }
        XCTAssertEqual(AppSettings(defaults: isolated.defaults).mutesOtherSounds, true, "The choice is saved")
    }

    func testQuittingDuringADictationTurnsTheSoundOnFirst() async throws {
        let speakers = FakeSpeakers()
        let isolated = container(speakers)
        defer { isolated.tearDown() }
        let app = isolated.container
        app.settings.mutesOtherSounds = true
        try await app.pipeline.startFromAutomation()
        await app.outputs.finish()
        XCTAssertTrue(speakers.isMuted)
        app.beginShutdown()
        await app.finishShutdown()
        XCTAssertFalse(speakers.isMuted)
    }

    /// Core Audio can hang, for example with a driver that crashed.
    func testAnOutputThatNeverAnswersDoesNotHoldUpQuitting() async throws {
        let speakers = FakeSpeakers()
        let isolated = container(speakers)
        defer { isolated.tearDown() }
        let app = isolated.container
        app.settings.mutesOtherSounds = true
        try await app.pipeline.startFromAutomation()
        await app.outputs.finish()
        speakers.hangs.withLock { $0 = true }
        app.quitSoundSeconds = 0.01
        app.beginShutdown()
        await app.finishShutdown()
        XCTAssertTrue(speakers.isMuted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.dataDirectory.appendingPathComponent("muted-outputs.json").path),
                      "The next launch restores it")
        speakers.hangs.withLock { $0 = false }
        await app.outputs.finish()
    }

    func testALaunchRestoresWhatTheLastOneLeftMuted() async throws {
        let speakers = FakeSpeakers()
        speakers.muted.withLock { $0 = true }
        let isolated = container(speakers, seed: { data in
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            try JSONEncoder().encode([OutputMark(uid: "speakers", volume: 0.5, mutedAt: Date().addingTimeInterval(-60))])
                .write(to: data.appendingPathComponent("muted-outputs.json"))
        })
        defer { isolated.tearDown() }
        isolated.container.outputs.recover()
        await isolated.container.outputs.finish()
        XCTAssertFalse(speakers.isMuted)
    }

    func testACopyWithoutTheDataLeaseMutesNothing() async throws {
        let speakers = FakeSpeakers()
        var lease: DataDirectoryLease?
        let isolated = container(speakers, seed: { lease = try DataDirectoryLease(directory: $0) })
        defer { isolated.tearDown() }
        XCTAssertNil(isolated.container.dataLease)
        isolated.container.outputs.mute()
        await isolated.container.outputs.finish()
        XCTAssertFalse(speakers.isMuted)
        withExtendedLifetime(lease) {}
    }
}

private final class FakeSpeakers: Sendable {
    let muted = Mutex(false)
    let hangs = Mutex(false)
    var isMuted: Bool { muted.withLock { $0 } }

    var system: OutputSystem {
        OutputSystem(current: { "speakers" },
                     device: { [self] in $0 == "speakers" ? .init(id: 1, isMuted: isMuted, canMute: true, volume: 0.5) : nil },
                     setMuted: { [self] _, isMuted in
                         while hangs.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
                         muted.withLock { $0 = isMuted }
                         return true
                     },
                     onDevicesChange: { _ in {} }, onMuteChange: { _, _ in {} }, now: { Date() }, later: { _, _ in })
    }
}

/// Unchecked: used only by the main-actor pipeline under test.
private final class SoundRecorder: AudioRecording, @unchecked Sendable {
    var levelHandler: (@Sendable (Float) -> Void)?
    var samplesHandler: (@Sendable ([Float]) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    private(set) var isRecording = false
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return Array(repeating: 0.1, count: 16_000) }
    func cancel() { isRecording = false }
}

private struct SoundSpeech: Transcriber {
    let id = "sound.fixture"
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: "Words", engine: id, latencyMs: 1)
    }
}
