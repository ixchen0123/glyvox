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

    /// The system's language for Apple Speech, which installs only while the test is online.
    private final class Language: Sendable {
        let isInstalled = Mutex(false), isOnline = Mutex(false), attempts = Mutex(0)
        /// Holds an installation, or the recognition, until the test has looked at the screen.
        let holdsInstallation = Mutex(false), holdsRecognition = Mutex(false), isRecognizing = Mutex(false)

        func install() async throws {
            attempts.withLock { $0 += 1 }
            while holdsInstallation.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            guard isOnline.withLock({ $0 }) else { throw URLError(.notConnectedToInternet) }
            isInstalled.withLock { $0 = true }
        }

        func recognize() async throws -> Transcript {
            isRecognizing.withLock { $0 = true }
            defer { isRecognizing.withLock { $0 = false } }
            while holdsRecognition.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            return Transcript(text: "Open the door", engine: "apple-speech", latencyMs: 1)
        }
    }

    /// Soniox without a connection: it answers when the test says so, and counts who asks for the key,
    /// which every upload needs first.
    private actor Service {
        private(set) var cleanups = 0
        private(set) var keyReads = 0
        private var waiting: CheckedContinuation<Void, any Error>?
        func readKey() -> String? { keyReads += 1; return nil }
        func cleanUp() async throws {
            cleanups += 1
            try await withCheckedThrowingContinuation { waiting = $0 }
        }
        func answer(_ result: Result<Void, any Error>) async throws {
            for _ in 0..<500 where waiting == nil { try await Task.sleep(for: .milliseconds(10)) }
            try XCTUnwrap(waiting).resume(with: result)
            waiting = nil
        }
    }

    /// The iPhone has no switch that keeps vocabulary out of a request, so the price beside the
    /// model must not suggest one (AD-344).
    func testThePriceWithVocabularyOffersNoWayAroundIt() throws {
        let model = try XCTUnwrap(SpeechModelInfo.offered(for: .assemblyAI).first)
        let text = try XCTUnwrap(model.vocabularyPricing)
        XCTAssertTrue(text.contains(NumberText.dollars(0.21)) && text.contains(NumberText.dollars(0.26)), text)
        XCTAssertTrue(text.contains("because Glyvox always sends them"), text)
        XCTAssertFalse(model.billing.contains("turn off"), model.billing)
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
        let activities = FixtureActivities()

        init(_ folder: URL, history: HistoryStore? = nil, service: Service? = nil, titles: RecordingTitle = .localized,
             factory: EngineFactory = EngineFactory(status: EngineStatus())) throws {
            let history = try history ?? HistoryStore(directory: folder)
            self.history = history
            let defaults = PhoneScratch.defaults(in: folder)
            weak var launch: Launch?
            let clock = clock
            var cleanup: MediaJobRunner.RemoteCleanup?
            if let service { cleanup = { _ in try await service.cleanUp() } }
            // Never the simulator's Keychain, which refuses an unsigned build such as the one CI tests.
            let runner = MediaJobRunner(history: history, directory: folder, factory: factory,
                                        credentialReader: { _ in await service?.readKey() }, remoteCleanup: cleanup)
            controller = TranscribeController(
                history: history, factory: factory, directory: folder, speech: ASRConfig(),
                defaults: defaults, runner: runner, recorder: recorder, requestMicrophone: { launch?.allowsMicrophone == true },
                makeRecording: { directory, onFailure in
                    let recording = try MicrophoneRecording(directory: directory, disk: RecordingDisk(), now: { clock.seconds.withLock { $0 } }, onFailure: onFailure)
                    launch?.fail = { onFailure(recording.id, $0) }
                    return recording
                }, activity: LiveActivityController(system: activities), recordingTitles: titles)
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
            XCTAssertEqual(launch.activities.shown?.situation(isStale: false), .recording)
            XCTAssertEqual(launch.activities.shown?.recordingStartedAt, launch.controller.recordingStartedAt)
            launch.recorder.play(seconds: 3)
            if let cause = cause as? AudioRecorderError { launch.recorder.interruptionHandler?(cause) } else { launch.fail?(cause) }
            try await launch.settle()
            XCTAssertFalse(launch.controller.isRecording)
            XCTAssertFalse(launch.recorder.isRecording, "The microphone closes at once")
            XCTAssertTrue(launch.activities.open.isEmpty, "The Live Activity never outlives the microphone (AD-352)")
            XCTAssertEqual(launch.controller.issue, sentence + " What you recorded until then is saved.")
            let document = try XCTUnwrap(launch.controller.documents.first)
            let asset = try XCTUnwrap(launch.history.recording(id: XCTUnwrap(document.recordingID)))
            XCTAssertEqual(asset.duration, 3, accuracy: 0.001)
            XCTAssertEqual(asset.captureIssue, sentence)
            XCTAssertNoThrow(try AVAudioFile(forReading: XCTUnwrap(launch.history.audioURL(for: asset))))
            let kept = await launch.controller.recording(of: document)
            XCTAssertEqual(kept?.note, sentence)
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
        // Allowed, but a dictation or its keyboard session has the microphone (AD-352).
        launch.recorder.refuses = false
        launch.controller.dictationHoldsMicrophone = { true }
        await launch.controller.startRecording()
        XCTAssertFalse(launch.controller.isRecording || launch.recorder.isRecording)
        XCTAssertEqual(launch.controller.issue, "End the keyboard session or dictation before recording.")
        launch.controller.dictationHoldsMicrophone = { false }
        XCTAssertEqual(launch.activities.requests, 0, "Nothing recorded, nothing to show")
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
        let defaults = PhoneScratch.defaults(in: folder)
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
        let kept = await next.controller.recording(of: recovered)
        XCTAssertEqual(kept?.note, "Recovered after recording was interrupted; the final audio may be incomplete.", "iPhone records no app audio")

        // A deleted transcript never comes back, and a refused deletion keeps its row.
        let deleted = await next.controller.delete(recovered)
        XCTAssertTrue(deleted)
        let last = try Launch(folder, history: first.history)
        last.controller.recoverInterrupted()
        await last.controller.recovery?.value
        await last.controller.reload()
        XCTAssertEqual(last.controller.documents.map(\.recordingID), [unlisted.id])
        XCTAssertNil(last.controller.issue)
        try await first.history.dbQueue.write {
            try $0.execute(sql: "CREATE TRIGGER refuse BEFORE DELETE ON mediaDocument BEGIN SELECT RAISE(ABORT, 'refused'); END")
        }
        let refused = await last.controller.delete(last.controller.documents[0])
        XCTAssertFalse(refused)
        XCTAssertEqual(last.controller.documents.count, 1)
    }

    func testATranscriptGoesWithItsRecordingOrStaysWithIt() async throws {
        let folder = try folder(), launch = try Launch(folder), history = launch.history, controller = launch.controller
        var stops: [String?] = []
        controller.stopPlayback = { stops.append($0) }
        let asset = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000), source: .meeting)
        var document = try history.createDocument(asset: asset, title: "Talk", configuration: MediaConfiguration(engine: .soniox))
        document.remoteFileID = "file"
        document = try history.updateDocument(document)
        await controller.reload()
        let kept = await controller.recording(of: document)
        XCTAssertNotNil(kept?.url)
        XCTAssertEqual(kept?.isShared, false)
        // The online service still holds a copy, and without a key Glyvox cannot delete it.
        let refused = await controller.delete(document)
        XCTAssertFalse(refused)
        XCTAssertEqual(controller.failedDeletion, FailedDeletion(documentID: document.id, reason:
            "The transcript and its recording are still on this iPhone. Add your Soniox API key in Glyvox Settings → Speech model."))
        XCTAssertEqual(controller.documents.count, 1)
        XCTAssertNotNil(history.audioURL(for: asset))
        XCTAssertEqual(stops, [asset.id])

        // A draft that outlived its recording would bring it back at the next launch.
        let drafts = folder.appendingPathComponent("MeetingDrafts/MeetingStaging/\(asset.id)")
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        document.remoteFileID = nil
        document = try history.updateDocument(document)
        let deleted = await controller.delete(document)
        XCTAssertTrue(deleted)
        XCTAssertNil(controller.failedDeletion)
        XCTAssertTrue(controller.documents.isEmpty)
        XCTAssertNil(history.audioURL(for: asset))
        XCTAssertFalse(FileManager.default.fileExists(atPath: drafts.path))
        XCTAssertEqual(stops, [asset.id, asset.id], "Another recording goes on playing")

        // Left by earlier deletions: counted, and deleted only when asked. One still to be listed is not among them.
        let left = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000), source: .meeting)
        let waiting = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000), source: .meeting)
        let defaults = PhoneScratch.defaults(in: folder)
        defaults.set([waiting.id], forKey: "ios.transcribe.unlistedRecordings")
        await controller.measureUnusedRecordings()
        XCTAssertEqual(controller.unusedRecordings.ids, [left.id])
        XCTAssertGreaterThan(controller.unusedRecordings.bytes, 32_000)
        let reason = await controller.deleteUnusedRecordings(controller.unusedRecordings)
        XCTAssertNil(reason)
        XCTAssertEqual(controller.unusedRecordings, UnusedRecordings())
        XCTAssertNotNil(history.audioURL(for: waiting))
        // Recording comes before listening.
        await controller.startRecording()
        XCTAssertTrue(controller.isRecording)
        XCTAssertEqual(stops.count, 3)
        XCTAssertEqual(stops.last, .some(nil), "Whatever plays")
        controller.stopRecording()
        try await launch.settle()
    }

    /// Resume while Soniox is still asked to delete its copy would upload the recording again.
    func testNothingStartsWhileATranscriptIsBeingDeleted() async throws {
        let service = Service(), launch = try Launch(folder(), service: service), history = launch.history, controller = launch.controller
        let asset = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000), source: .meeting)
        var document = try history.createDocument(asset: asset, title: "Talk", configuration: MediaConfiguration(engine: .soniox))
        document.stage = .failed
        document.remoteFileID = "file"
        document = try history.updateDocument(document)
        await controller.reload()
        let saved = try XCTUnwrap(controller.documents.first)

        func deleteWhileResuming() async throws -> Task<Bool, Never> {
            let deletion = Task { await controller.delete(saved) }
            for _ in 0..<500 where !controller.isDeleting(saved) { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(controller.status(of: saved), "Deleting…")
            controller.transcribe(saved)
            XCTAssertEqual(controller.runner?.isBusy, false)
            let again = await controller.delete(saved)
            XCTAssertFalse(again, "It is deleted once")
            XCTAssertNil(controller.failedDeletion)
            return deletion
        }

        // Soniox cannot be reached: everything is as it was, with the reason, and Resume works again.
        var deletion = try await deleteWhileResuming()
        try await service.answer(.failure(URLError(.notConnectedToInternet)))
        var deleted = await deletion.value
        XCTAssertFalse(deleted)
        XCTAssertFalse(controller.isDeleting(saved))
        XCTAssertEqual(controller.status(of: saved), TranscriptDocument.Stage.failed.title)
        XCTAssertEqual(controller.failedDeletion?.documentID, saved.id)
        XCTAssertEqual(controller.failedDeletion?.reason.hasPrefix("The transcript and its recording are still on this iPhone."), true)
        XCTAssertEqual(try history.document(id: saved.id), saved)
        XCTAssertNotNil(history.audioURL(for: asset))
        var keyReads = await service.keyReads
        XCTAssertEqual(keyReads, 0)
        controller.transcribe(saved)
        XCTAssertEqual(controller.runner?.isBusy, true)
        await controller.runner?.finished()
        keyReads = await service.keyReads
        XCTAssertEqual(keyReads, 1)
        await controller.reload()
        document = try XCTUnwrap(history.document(id: saved.id))

        // Soniox answers: nothing is left, there or here.
        let current = document
        deletion = Task { await controller.delete(current) }
        for _ in 0..<500 where !controller.isDeleting(current) { try await Task.sleep(for: .milliseconds(10)) }
        controller.transcribe(current)
        try await service.answer(.success(()))
        deleted = await deletion.value
        XCTAssertTrue(deleted)
        await controller.runner?.finished()
        keyReads = await service.keyReads
        let cleanups = await service.cleanups
        XCTAssertEqual(keyReads, 1, "No new upload")
        XCTAssertEqual(cleanups, 2)
        XCTAssertNil(try history.document(id: saved.id))
        XCTAssertNil(try history.recording(id: asset.id))
        XCTAssertNil(history.audioURL(for: asset))
        XCTAssertTrue(controller.documents.isEmpty)
    }

    /// Before the upload there is nothing to clean online, so only the files' lock holds a deletion up.
    func testNothingStartsWhileOnlyTheFilesWait() async throws {
        let service = Service(), launch = try Launch(folder(), service: service), history = launch.history, controller = launch.controller
        let asset = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000), source: .meeting)
        let document = try history.createDocument(asset: asset, title: "Talk", configuration: MediaConfiguration(engine: .soniox))
        await controller.reload()
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            history.audioLock.withLock {
                held.signal()
                release.wait()
            }
        }
        await withCheckedContinuation { ready in DispatchQueue.global().async { held.wait(); ready.resume() } }
        let deletion = Task { await controller.delete(document) }
        for _ in 0..<500 where !controller.isDeleting(document) { try await Task.sleep(for: .milliseconds(10)) }
        controller.transcribe(document)
        XCTAssertEqual(controller.runner?.isBusy, false)
        release.signal()
        let deleted = await deletion.value
        XCTAssertTrue(deleted)
        let keyReads = await service.keyReads, cleanups = await service.cleanups
        XCTAssertEqual(keyReads, 0)
        XCTAssertEqual(cleanups, 0)
        XCTAssertNil(history.audioURL(for: asset))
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

    /// AD-380: a recording nobody named is saved in English and read, shared and copied in the interface language.
    func testAnUnnamedRecordingReadsInTheInterfaceLanguage() async throws {
        let names = ["en": ("Recording", "Imported Recording"), "es": ("Grabación", "Grabación importada"),
                     "ja": ("録音", "読み込んだ録音"), "zh-Hans": ("录音", "导入的录音"), "zh-Hant": ("錄音", "匯入的錄音")]
        let folder = try folder(), history = try HistoryStore(directory: folder)
        func add(_ title: String, _ source: RecordingAsset.Source) throws -> (id: String, recording: String) {
            let asset = try history.saveRecording(samples: Array(repeating: 0.5, count: 1_600), source: source)
            var document = try history.createDocument(asset: asset, title: title, configuration: .init())
            document.words = [.init(start: 0, end: 1, text: "Hello.")]
            document.rebuildTurns()
            return (try history.updateDocument(document).id, asset.id)
        }
        let recorded = try add("Recording", .meeting), imported = try add("Imported Recording", .imported)
        let dated = try add("Recording · Oct 8, 2026 at 01:36", .meeting), named = try add("Design review", .meeting)
        let fromFile = try add("Recording", .imported), withoutAudio = try add("Recording", .meeting)
        try history.deleteRecording(id: withoutAudio.recording)

        for (language, (recording, importedRecording)) in names {
            let controller = try Launch(folder, history: history, titles: XCTUnwrap(RecordingTitle(language: language), language)).controller
            await controller.reload()
            XCTAssertEqual(controller.documents.count, 6)
            let expected = [recorded.id: recording, imported.id: importedRecording, dated.id: recording, withoutAudio.id: recording,
                            named.id: "Design review", fromFile.id: "Recording"]
            for document in controller.documents {
                let title = try XCTUnwrap(expected[document.id])
                XCTAssertEqual(controller.title(of: document), title, language)
                XCTAssertTrue(controller.text(of: document).hasPrefix(title + "\n\n"), language)
                XCTAssertEqual(RecordingFile(url: folder, title: controller.title(of: document)).name, title + ".wav", language)
            }
        }
        XCTAssertEqual(try history.document(id: recorded.id)?.title, "Recording", "Saved as before")
        XCTAssertEqual(try history.document(id: dated.id)?.title, "Recording · Oct 8, 2026 at 01:36")
    }

    /// The list says how many it leaves out instead of getting shorter without a word (AD-321).
    func testTranscriptsThisVersionCannotReadAreCountedAndStay() async throws {
        let launch = try Launch(folder()), history = launch.history, controller = launch.controller
        for title in ["Read", "Newer", "Newest"] {
            let asset = try history.saveRecording(samples: Array(repeating: 0.5, count: 1_600), source: .meeting)
            _ = try history.createDocument(asset: asset, title: title, configuration: .init())
        }
        let newer = Data("newer".utf8)
        try await history.dbQueue.write { try $0.execute(sql: "UPDATE mediaDocument SET payload = ? WHERE title != 'Read'", arguments: [newer]) }
        await controller.reload()
        XCTAssertEqual(controller.documents.map(\.title), ["Read"])
        XCTAssertEqual(controller.unreadableTranscripts, 2)
        XCTAssertNil(controller.issue, "It is no failure of the list")
        let deleted = await controller.delete(controller.documents[0])
        XCTAssertTrue(deleted)
        await controller.reload()
        XCTAssertEqual(controller.documents, [])
        XCTAssertEqual(controller.unreadableTranscripts, 2)
        let kept = try await history.dbQueue.read { try Data.fetchAll($0, sql: "SELECT payload FROM mediaDocument") }
        XCTAssertEqual(kept, [newer, newer])
    }

    /// AD-370: a list that cannot be read keeps what it showed, and Reload ends the message.
    func testAListThatCannotBeReadKeepsItsTranscriptsUntilItCan() async throws {
        let launch = try Launch(folder()), history = launch.history, controller = launch.controller
        let asset = try history.saveRecording(samples: Array(repeating: 0.5, count: 1_600), source: .meeting)
        _ = try history.createDocument(asset: asset, title: "Kept", configuration: .init())
        await controller.reload()
        XCTAssertNil(controller.listIssue)

        try await history.dbQueue.write { try $0.execute(sql: "ALTER TABLE mediaDocument RENAME TO outOfReach") }
        for _ in 0..<2 {
            await controller.reload()
            let issue = try XCTUnwrap(controller.listIssue)
            XCTAssertTrue(issue.hasPrefix("Your transcripts could not be loaded."), issue)
            XCTAssertFalse(issue.contains("Close Glyvox"), issue)
            XCTAssertEqual(controller.documents.map(\.title), ["Kept"])
        }
        XCTAssertNil(controller.issue, "what happened to a recording is told elsewhere")

        try await history.dbQueue.write { try $0.execute(sql: "ALTER TABLE outOfReach RENAME TO mediaDocument") }
        await controller.reload()
        XCTAssertNil(controller.listIssue)
        XCTAssertEqual(controller.documents.map(\.title), ["Kept"])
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

    /// AD-351: the reason was only in the app that failed, and only above the list.
    func testATranscriptStillSaysWhyItFailedAfterGlyvoxWasClosed() async throws {
        let folder = try folder(), first = try Launch(folder)
        let asset = try first.history.saveRecording(samples: Array(repeating: 0.5, count: 16_000))
        _ = try first.history.createDocument(asset: asset, title: "Talk", configuration: first.controller.configuration)
        await first.controller.reload()
        let ready = try XCTUnwrap(first.controller.documents.first)
        XCTAssertNil(first.controller.notice(for: ready), "Waiting is no problem")
        first.controller.transcribe(ready)
        XCTAssertTrue(first.controller.isRunning(ready), "Its page shows the progress and Cancel at once")
        XCTAssertNil(first.controller.notice(for: ready))
        try await first.settle()
        let reason = try XCTUnwrap(first.controller.runner?.issue)
        let failed = try XCTUnwrap(first.controller.documents.first)
        XCTAssertEqual(first.controller.stage(of: failed), .failed)
        XCTAssertEqual(first.controller.notice(for: failed), TranscriptNotice(text: reason, isProblem: true))
        XCTAssertNil(first.controller.jobIssue, "Said once, beside its transcript")

        let next = try Launch(folder, history: first.history)
        await next.controller.reload()
        let saved = try XCTUnwrap(next.controller.documents.first)
        XCTAssertNil(next.controller.runner?.issue)
        XCTAssertEqual(next.controller.notice(for: saved), TranscriptNotice(text: reason, isProblem: true))
    }

    /// AD-419: Transcribe refused to install the language and sent people to a page without a
    /// download for it. Now it installs it, as a dictation does, and Resume tries again.
    func testTranscribeInstallsTheLanguageOfAppleSpeech() async throws {
        let language = Language()
        let factory = EngineFactory(status: EngineStatus(), transcriberBuilder: { config in
            AppleSpeechTranscriber(locale: config.effectiveAppleLocale, isInstalled: { language.isInstalled.withLock { $0 } },
                                    installer: { try await language.install() }, recognizer: { _ in try await language.recognize() })
        })
        let launch = try Launch(folder(), factory: factory), history = launch.history, controller = launch.controller
        controller.configuration.selectModelChoice("apple")
        controller.configuration.identifySpeakers = false
        let asset = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000))
        _ = try history.createDocument(asset: asset, title: "Talk", configuration: controller.configuration)
        await controller.reload()
        let runner = try XCTUnwrap(controller.runner), installing = "Apple Speech · Installing language…"
        func attempt(_ number: Int) async throws {
            language.holdsInstallation.withLock { $0 = true }
            controller.transcribe(try XCTUnwrap(controller.documents.first))
            for _ in 0..<500 where language.attempts.withLock({ $0 }) < number { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(language.attempts.withLock { $0 }, number)
            XCTAssertEqual(runner.activity, installing)
        }

        // Cancelled on the way.
        try await attempt(1)
        runner.cancel()
        try await launch.settle()
        XCTAssertNotEqual(runner.activity, installing)
        XCTAssertEqual(controller.stage(of: try XCTUnwrap(controller.documents.first)), .paused)

        // Without a connection.
        try await attempt(2)
        language.holdsInstallation.withLock { $0 = false }
        try await launch.settle()
        XCTAssertNotEqual(runner.activity, installing)
        let failed = try XCTUnwrap(controller.documents.first)
        XCTAssertEqual(controller.stage(of: failed), .failed)
        let notice = try XCTUnwrap(controller.notice(for: failed))
        XCTAssertTrue(notice.text.contains("Connect to the internet, then retry to install it."), notice.text)

        // Installed: the usual text is back while the words are recognized.
        language.isOnline.withLock { $0 = true }
        language.holdsRecognition.withLock { $0 = true }
        try await attempt(3)
        language.holdsInstallation.withLock { $0 = false }
        for _ in 0..<500 where !language.isRecognizing.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(language.isRecognizing.withLock { $0 })
        XCTAssertEqual(runner.activity, "Transcribing…")
        language.holdsRecognition.withLock { $0 = false }
        try await launch.settle()
        let finished = try XCTUnwrap(controller.documents.first)
        XCTAssertEqual(controller.stage(of: finished), .completed, controller.runner?.issue ?? "")
        XCTAssertEqual(finished.text, "Open the door")

        // With the language there, nothing is installed and nothing else is shown.
        let next = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000))
        let second = try history.createDocument(asset: next, title: "Next", configuration: controller.configuration)
        await controller.reload()
        language.holdsRecognition.withLock { $0 = true }
        controller.transcribe(second)
        for _ in 0..<500 where !language.isRecognizing.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(runner.activity, "Transcribing…")
        language.holdsRecognition.withLock { $0 = false }
        try await launch.settle()
        XCTAssertEqual(language.attempts.withLock { $0 }, 3)
    }

    func testATranscriptSaysWhyItStoppedAndWhatItMisses() async throws {
        let launch = try Launch(folder()), history = launch.history, controller = launch.controller
        let asset = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000))
        var document = try history.createDocument(asset: asset, title: "Talk", configuration: controller.configuration)
        document.stage = .transcribing
        document = try history.updateDocument(document)
        XCTAssertEqual(controller.notice(for: document),
                       TranscriptNotice(text: "Paused. Resume to continue from the last saved stage.", isProblem: false),
                       "iOS closed Glyvox before it could save a reason")
        document.stage = .completed
        XCTAssertNil(controller.notice(for: document))
        document.gaps = [.init(start: 3, end: 7)]
        XCTAssertEqual(controller.notice(for: document), TranscriptNotice(text: try XCTUnwrap(document.gapNotice), isProblem: true))
    }

    /// Resume cannot begin without the recording, and nothing is written to the transcript then.
    func testResumeWithoutItsRecordingSaysSoBesideTheTranscript() async throws {
        let launch = try Launch(folder()), history = launch.history, controller = launch.controller
        let assets = try (0..<2).map { _ in try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000)) }
        for asset in assets {
            var document = try history.createDocument(asset: asset, title: "Talk", configuration: controller.configuration)
            document.stage = .paused
            document.completedSeconds = 0.5
            _ = try history.updateDocument(document)
        }
        try FileManager.default.removeItem(at: XCTUnwrap(history.audioURL(for: assets[0])))
        await controller.reload()
        let gone = try XCTUnwrap(controller.documents.first { $0.recordingID == assets[0].id })
        let other = try XCTUnwrap(controller.documents.first { $0.id != gone.id })
        controller.transcribe(gone)
        try await launch.settle()
        XCTAssertEqual(controller.notice(for: gone), TranscriptNotice(text: FailureText.reason(MediaError.unavailable), isProblem: true))
        XCTAssertNil(controller.notice(for: other), "The other one did not fail")
        XCTAssertNil(controller.jobIssue)
        XCTAssertEqual(try history.document(id: gone.id), gone)
    }

    /// AD-344: options saved by 0.37 chose Soniox without naming a model, and used v5.
    func testSavedSonioxOptionsKeepTheModelTheyUsed() throws {
        let folder = try folder()
        let defaults = PhoneScratch.defaults(in: folder)
        let history = try HistoryStore(directory: folder)
        func controller(_ speech: ASRConfig) -> TranscribeController {
            TranscribeController(history: history, factory: EngineFactory(status: EngineStatus()), directory: folder, speech: speech,
                                 defaults: defaults, recorder: Recorder(), requestMicrophone: { false })
        }
        // Nothing is chosen for a new user, and a dictation model still missing is not guessed here.
        XCTAssertEqual(controller(ASRConfig(kind: .soniox)).configuration.engine, .local)
        XCTAssertEqual(controller(ASRConfig(kind: .soniox, model: "stt-async-v6")).configuration.asr.engineID, "soniox:stt-async-v6")

        let old = #"{"engine":"soniox","whisperModel":"large-v3-v20240930_turbo","language":"en","identifySpeakers":false,"localModel":"apple"}"#
        defaults.set(Data(old.utf8), forKey: "ios.transcribe.configuration")
        let configuration = controller(ASRConfig()).configuration
        XCTAssertEqual(configuration.selectedModelID, "soniox:stt-async-v5")
        XCTAssertEqual(configuration.asr.engineID, "soniox:stt-async-v5")
        let offered = configuration.sonioxChoices.map(\.id)
        XCTAssertEqual(offered, ["soniox:stt-async-v6", "soniox:stt-async-v5"])
    }

    /// AD-394: every transcript here is timed, so none of them used Vocabulary.
    func testTranscriptsUseVocabulary() async throws {
        let folder = try folder(), history = try HistoryStore(directory: folder)
        let defaults = PhoneScratch.defaults(in: folder)
        let controller = TranscribeController(
            history: history, factory: EngineFactory(status: EngineStatus()), directory: folder, speech: ASRConfig(),
            dictionary: { [DictionaryEntry(term: "Glyvox", aliases: ["glide vox"])] }, defaults: defaults,
            recorder: Recorder(), requestMicrophone: { false })
        let runner = try XCTUnwrap(controller.runner)
        runner.cloudTranscriber = { _, _, _ in [.init(start: 0, end: 1, text: "Open glide vox")] }
        let asset = try history.saveRecording(samples: [Float](repeating: 0.1, count: 16_000), source: .meeting)
        runner.transcribeRecording(asset, configuration: MediaConfiguration(engine: .soniox, identifySpeakers: false))
        await runner.finished()
        XCTAssertEqual(runner.document?.text, "Open Glyvox", runner.issue ?? "")
        XCTAssertEqual(runner.document?.originalText, "Open glide vox")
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
