import AVFoundation
import Synchronization
import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// Long recordings on iPhone survive whatever ends them (AD-317). The recorder plays samples from
/// the test, so no microphone opens, and every transcription fails at once for want of a model.
@MainActor
final class TranscribeControllerTests: XCTestCase {
    private final class Recorder: AudioRecording, @unchecked Sendable {
        var isRecording = false
        var refuses = false
        var levelHandler: (@Sendable (Float) -> Void)?
        var samplesHandler: (@Sendable ([Float]) -> Void)?
        var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
        func start(microphone: MicrophonePreference) throws {
            if refuses { throw AudioRecorderError.sessionUnavailable(1) }
            isRecording = true
        }
        func stop() -> [Float] { isRecording = false; return [] }
        func cancel() { isRecording = false }
        func play(seconds: Int) {
            for _ in 0..<seconds { samplesHandler?(Array(repeating: 0.5, count: 16_000)) }
        }
    }

    private final class Clock: Sendable {
        let seconds = Mutex(0.0)
        func set(_ value: Double) { seconds.withLock { $0 = value } }
    }

    /// One app launch over the same folder, history and settings as the one before it.
    @MainActor
    private final class Launch {
        let recorder = Recorder()
        let history: HistoryStore
        let controller: TranscribeController
        var fail: ((any Error) -> Void)?
        var allowsMicrophone = true
        let clock = Clock()

        init(_ folder: URL, history: HistoryStore? = nil) throws {
            self.history = try history ?? HistoryStore(directory: folder)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
            weak var launch: Launch?
            let clock = clock
            controller = TranscribeController(
                history: self.history, factory: EngineFactory(status: EngineStatus()), directory: folder, speech: ASRConfig(),
                defaults: defaults, recorder: recorder, requestMicrophone: { launch?.allowsMicrophone == true },
                makeRecording: { directory, onFailure in
                    let recording = try MicrophoneRecording(directory: directory, disk: RecordingDisk(), now: { clock.seconds.withLock { $0 } }, onFailure: onFailure)
                    launch?.fail = { onFailure(recording.id, $0) }
                    return recording
                })
            controller.configuration.selectModelChoice("gguf:whisper-base")
            launch = self
        }

        func settle() async throws {
            // The failure crosses to the main actor before saving starts.
            for _ in 0..<500 where controller.isRecording { try await Task.sleep(for: .milliseconds(10)) }
            await controller.saving?.value
            await controller.runner?.finished()
            await controller.reload()
        }
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Transcribe-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func drafts(in folder: URL) throws -> Int {
        try MeetingAudioStore.drafts(in: folder.appendingPathComponent("MeetingDrafts")).count
    }

    func testARecordingThatStopsByItselfIsKeptAndSaysWhy() async throws {
        let causes: [(any Error, String)] = [
            (MeetingError.diskSpace, "Recording stopped because your iPhone is almost out of storage."),
            (MediaError.tooLong, "Recording stopped at the two-hour limit."),
            (AudioRecorderError.inputChanged, "Recording stopped because a call, Siri or another app took the microphone."),
            (AudioRecorderError.noAudio(""), "Recording stopped because no usable sound came from the microphone."),
        ]
        for (cause, sentence) in causes {
            let folder = try folder(), launch = try Launch(folder)
            await launch.controller.startRecording()
            XCTAssertTrue(launch.controller.isRecording, launch.controller.issue ?? "")
            launch.recorder.play(seconds: 3)
            if let cause = cause as? AudioRecorderError { launch.recorder.interruptionHandler?(cause) } else { launch.fail?(cause) }
            try await launch.settle()
            XCTAssertFalse(launch.controller.isRecording)
            XCTAssertFalse(launch.recorder.isRecording, "The microphone closes at once")
            XCTAssertEqual(launch.controller.issue, sentence + " What you recorded until then is saved.")
            let document = try XCTUnwrap(launch.controller.documents.first)
            let asset = try XCTUnwrap(launch.history.recording(id: XCTUnwrap(document.recordingID)))
            XCTAssertEqual(asset.duration, 3, accuracy: 0.001)
            XCTAssertEqual(asset.captureIssue, sentence)
            XCTAssertNoThrow(try AVAudioFile(forReading: XCTUnwrap(launch.history.audioURL(for: asset))))
            let note = await launch.controller.recordingNote(for: document)
            XCTAssertEqual(note, sentence)
            XCTAssertEqual(try drafts(in: folder), 0)
        }
    }

    func testNothingRecordedSaysSoAndLeavesNothing() async throws {
        let folder = try folder(), launch = try Launch(folder)
        // Denied: the reason names the iPhone's Settings app, and no microphone opens.
        launch.allowsMicrophone = false
        await launch.controller.startRecording()
        XCTAssertTrue(launch.controller.microphoneDenied)
        XCTAssertFalse(launch.controller.isRecording)
        XCTAssertEqual(launch.controller.issue, "Recording didn’t start. Allow Glyvox to use the microphone in the iPhone’s Settings app.")
        // Allowed, but iOS refuses the input.
        launch.allowsMicrophone = true
        launch.recorder.refuses = true
        await launch.controller.startRecording()
        XCTAssertFalse(launch.controller.microphoneDenied)
        XCTAssertFalse(launch.controller.isRecording)
        XCTAssertEqual(try drafts(in: folder), 0)
        // Open without sound for longer than a headset needs to connect.
        launch.recorder.refuses = false
        await launch.controller.startRecording()
        launch.clock.set(10)
        launch.controller.checkForAudio()
        XCTAssertTrue(launch.controller.isRecording)
        launch.clock.set(11)
        launch.controller.checkForAudio()
        try await launch.settle()
        XCTAssertEqual(launch.controller.issue, "Recording stopped because no usable sound came from the microphone. Nothing was recorded.")
        XCTAssertTrue(launch.controller.documents.isEmpty)
        XCTAssertEqual(try drafts(in: folder), 0)
        XCTAssertFalse(launch.controller.isPreparing)
    }

    func testTheNextLaunchListsWhatTheLastOneCouldNotFinish() async throws {
        let folder = try folder(), first = try Launch(folder)
        // iOS ends the app in the middle of one recording; another never received a sound.
        let drafts = folder.appendingPathComponent("MeetingDrafts")
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        let writer = try MeetingAudioWriter(directory: drafts, microphone: true)
        try writer.append(Array(repeating: 0.5, count: 32_000), track: .microphone, at: 0)
        _ = try MeetingAudioWriter(directory: drafts, microphone: true)
        // A third was saved, but the app closed before it was listed.
        let unlisted = try first.history.saveRecording(samples: Array(repeating: 0.5, count: 16_000))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        defaults.set([unlisted.id], forKey: "ios.transcribe.unlistedRecordings")

        let next = try Launch(folder, history: first.history)
        next.controller.recoverInterrupted()
        await next.controller.recovery?.value
        XCTAssertEqual(Set(next.controller.documents.map(\.recordingID)), [writer.id, unlisted.id])
        XCTAssertEqual(next.controller.issue, "Interrupted recordings were saved and are ready to transcribe. Their ends may be missing.")
        XCTAssertTrue(next.controller.documents.allSatisfy { $0.stage == .ready }, "Nothing starts by itself after a crash")
        XCTAssertEqual(next.controller.runner?.isBusy, false)
        XCTAssertEqual(try self.drafts(in: folder), 0)
        let recovered = try XCTUnwrap(next.controller.documents.first { $0.recordingID == writer.id })
        let note = await next.controller.recordingNote(for: recovered)
        XCTAssertEqual(note, "Recovered after recording was interrupted; the final audio may be incomplete.", "iPhone records no app audio")

        // A deleted transcript never comes back, and a refused deletion keeps its row.
        XCTAssertNil(next.controller.delete(recovered))
        let last = try Launch(folder, history: first.history)
        last.controller.recoverInterrupted()
        await last.controller.recovery?.value
        await last.controller.reload()
        XCTAssertEqual(last.controller.documents.map(\.recordingID), [unlisted.id])
        XCTAssertNil(last.controller.issue)
        try await first.history.dbQueue.write {
            try $0.execute(sql: "CREATE TRIGGER refuse BEFORE DELETE ON mediaDocument BEGIN SELECT RAISE(ABORT, 'refused'); END")
        }
        XCTAssertNotNil(last.controller.delete(last.controller.documents[0]))
        XCTAssertEqual(last.controller.documents.count, 1)
    }

    func testAnUnreadableRecordingIsMentionedOnceAndNeverDeleted() async throws {
        let folder = try folder(), launch = try Launch(folder)
        let broken = folder.appendingPathComponent("MeetingDrafts/MeetingStaging/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        launch.controller.recoverInterrupted()
        await launch.controller.recovery?.value
        XCTAssertEqual(launch.controller.issue, "An interrupted recording can’t be read, so Glyvox can’t recover it.")
        let next = try Launch(folder, history: launch.history)
        next.controller.recoverInterrupted()
        await next.controller.recovery?.value
        XCTAssertNil(next.controller.issue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: broken.path))
    }

    func testAnInterruptedTranscriptionCanGoOn() async throws {
        let folder = try folder(), launch = try Launch(folder)
        let asset = try launch.history.saveRecording(samples: Array(repeating: 0.5, count: 16_000))
        var document = try launch.history.createDocument(asset: asset, title: "Talk", configuration: launch.controller.configuration)
        document.stage = .transcribing
        document = try launch.history.updateDocument(document)
        XCTAssertEqual(launch.controller.stage(of: document), .paused, "The app that was transcribing is gone")
        // Nothing is transcribed yet, so it takes the options chosen now.
        launch.controller.configuration.selectModelChoice("gguf:whisper-small")
        launch.controller.transcribe(document)
        try await launch.settle()
        XCTAssertEqual(try launch.history.document(id: document.id)?.configuration.ggufModel, "whisper-small")
    }

    func testAnImportThatFailsSaysTheOriginalIsUnchanged() async throws {
        let folder = try folder(), launch = try Launch(folder)
        launch.controller.importFile(folder.appendingPathComponent("gone.m4a"))
        XCTAssertEqual(launch.controller.issue?.hasPrefix("The file could not be imported. The original is unchanged, so you can import it again. ("), true,
                       launch.controller.issue ?? "")
        let imports = FileManager.default.temporaryDirectory.appendingPathComponent("Imports")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: imports.path)) ?? [], [], "Half a copy would take up space")
    }
}
