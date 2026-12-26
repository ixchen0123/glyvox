import Foundation
@testable import GlyvoxCore
import SQLite3
import Synchronization
import XCTest

/// Cleanup of a data folder whose transcription queue is at work, on disposable
/// directories with a fake speech engine. Nothing reads real data or credentials.
@MainActor
final class QueueCleanupTests: XCTestCase {
    private var fixture: IsolatedContainer!
    private var container: AppContainer { fixture.container }
    private var queue: TranscriptionQueue { get throws { try XCTUnwrap(container.mediaQueue) } }
    private let engine = Engine()
    private static let options = TranscriptionJobOptions(profileID: RefinementProfile.cleanID, refine: false)

    /// Holds every file in recognition until it is released or cancelled.
    private final class Engine: Sendable {
        let held = Mutex(false)
        let calls = Mutex(0)
        /// What a cancelled request still does before it ends, such as noting a copy at its provider.
        let lettingGo = Mutex<(@Sendable () async -> Void)?>(nil)
        let mayEnd = Mutex(false)
        let hasEnded = Mutex(false)
    }
    private struct Speech: Transcriber {
        var id = "queue-cleanup-speech"
        let engine: Engine
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            // As `TranscriptionHTTP.upload` does once everything was sent.
            let uploads = SpeechUploads.current, request = try uploads?.begin()
            defer { if let request { uploads?.ended(request) } }
            if let request { uploads?.sent(request) }
            engine.calls.withLock { $0 += 1 }
            do {
                while engine.held.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            } catch {
                await engine.lettingGo.withLock { $0 }?()
                throw error
            }
            return Transcript(text: "Words", engine: id, latencyMs: 1)
        }
    }

    private func open(seed: (URL) throws -> Void = { _ in }, remoteCleanup: MediaJobRunner.RemoteCleanup? = nil) {
        let engine = engine
        fixture = IsolatedContainer(seed: seed, remoteCleanup: remoteCleanup, transcriber: { config in
            config.kind.isLocal ? Speech(id: config.engineID, engine: engine) : Speech(engine: engine)
        })
        // A cleanup restarts model upkeep, which has nothing to load for a cloud model.
        container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
        container.settings.llm = LLMConfig(kind: .none)
        container.pipeline.mediaPreflight = { _, _, _ in }
    }

    override func tearDown() async throws {
        engine.held.withLock { $0 = false }
        engine.mayEnd.withLock { $0 = true }
        await container.mediaQueue?.suspendWork()
        fixture.tearDown()
        fixture = nil
    }

    @discardableResult
    private static func submit(_ names: [String], to queue: TranscriptionQueue) throws -> TranscriptionJob {
        try queue.prepareInputsDirectory()
        return try queue.submit(names.map { name in
            let staged = UUID().uuidString + ".wav"
            try WAVEncoder.encode(samples: (0..<16_000).map { sinf(Float($0) * 0.09) * 0.3 })
                .write(to: queue.inputsDirectory.appendingPathComponent(staged))
            return .staged(staged, name: name)
        }, options: options)
    }

    private func until(_ what: String, _ condition: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while try !condition() {
            guard Date() < deadline else { XCTFail("Timeout: \(what)"); throw MediaError.busy }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func states(_ id: String) throws -> [TranscriptionItem.State] { try queue.job(id)?.items.map(\.state) ?? [] }
    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: container.dataDirectory.appendingPathComponent(name).path)
    }

    /// Two files, the first in recognition and the second waiting.
    private func startBatch() async throws -> TranscriptionJob {
        engine.held.withLock { $0 = true }
        try queue.start()
        let job = try Self.submit(["one.wav", "two.wav"], to: queue)
        let before = engine.calls.withLock { $0 }
        try await until("recognition") { engine.calls.withLock { $0 } > before }
        XCTAssertNotNil(try queue.activity)
        return job
    }

    func testARunningBatchNeverRefusesACleanupAndContinuesAfterIt() async throws {
        open()
        let job = try await startBatch()
        await container.performCleanup(.history)
        XCTAssertEqual(container.cleanup.finishedScope, .history, container.cleanup.error ?? "")
        XCTAssertFalse(try states(job.id).contains(.cancelled), "Files still to be transcribed stay")
        engine.held.withLock { $0 = false }
        try await until("batch") { try states(job.id) == [.done, .done] }
        XCTAssertEqual(try container.history?.documents().count, 2)
    }

    func testRemovingAudioEndsWaitingFilesAndKeepsTheJobAndItsText() async throws {
        open()
        try queue.start()
        let done = try Self.submit(["done.wav"], to: queue)
        try await until("first job") { try states(done.id) == [.done] }
        let job = try await startBatch()
        await container.performCleanup(.audio)
        XCTAssertEqual(container.cleanup.finishedScope, .audio, container.cleanup.error ?? "")
        XCTAssertEqual(try states(job.id), [.cancelled, .cancelled])
        XCTAssertFalse(exists("TranscriptionInputs"))
        XCTAssertEqual(try queue.document(jobID: done.id, itemID: done.items[0].id).text, "Words")

        // The queue accepts new work at once.
        engine.held.withLock { $0 = false }
        let next = try Self.submit(["next.wav"], to: queue)
        try await until("next job") { try states(next.id) == [.done] }
    }

    func testRemovingHistoryAndAudioEmptiesTheQueue() async throws {
        open()
        _ = try await startBatch()
        await container.performCleanup(.historyAndAudio)
        XCTAssertEqual(container.cleanup.finishedScope, .historyAndAudio, container.cleanup.error ?? "")
        XCTAssertTrue(try queue.jobs.isEmpty)
        XCTAssertFalse(exists("TranscriptionInputs"))
        XCTAssertFalse(exists("TranscriptionResults"))
        XCTAssertFalse(exists("transcription-queue.json"))
        XCTAssertEqual(try container.cleanupPreviewSync().audioBytes, 0)
    }

    func testAFailedPreparationLetsTheBatchContinue() async throws {
        struct Refused: Error {}
        open(remoteCleanup: { _ in throw Refused() })
        let history = try XCTUnwrap(container.history)
        let asset = try history.saveRecording(samples: [0.1, -0.1], source: .imported)
        var document = try history.createDocument(asset: asset, title: "Cloud", configuration: .init(engine: .soniox))
        document.remoteJobID = "fixture-job"
        _ = try history.updateDocument(document)
        let job = try await startBatch()
        await container.performCleanup(.historyAndAudio)
        XCTAssertNotNil(container.cleanup.error)
        XCTAssertFalse(container.cleanup.blocksWork, "Nothing was deleted, so nothing is pending")
        engine.held.withLock { $0 = false }
        try await until("batch") { try states(job.id) == [.done, .done] }
    }

    /// AD-319: a transcript whose provider IDs nobody can read is removed with the rest, and the
    /// person hears that the provider may keep its audio.
    func testACleanupFinishesWithATranscriptThatCannotBeRead() async throws {
        open(remoteCleanup: { _ in XCTFail("There is no ID to ask with") })
        let history = try XCTUnwrap(container.history)
        let asset = try history.saveRecording(samples: [0.1, -0.1], source: .imported)
        _ = try history.createDocument(asset: asset, title: "Cloud", configuration: .init(engine: .soniox))
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(container.dataDirectory.appendingPathComponent("history.sqlite").path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_exec(database, "UPDATE mediaDocument SET payload = CAST('{\"remoteFileID\":7}' AS BLOB)", nil, nil, nil), SQLITE_OK)
        await container.performCleanup(.history)
        XCTAssertNil(container.cleanup.error)
        XCTAssertEqual(container.cleanup.finishedScope, .history)
        XCTAssertEqual(container.cleanup.notes.sonioxMayKeepAudio, true)
        XCTAssertEqual(try history.transcripts().total, 1, "Only the recording is left")
        await container.performCleanup(.historyAndAudio)
        XCTAssertEqual(container.cleanup.notes.sonioxMayKeepAudio, false)
    }

    /// AD-324: a dictation's copy that a provider still has outlives a cleanup, so it is still
    /// deleted later. Reset ends that and says who may keep it.
    func testACopyAtAProviderHoldsUpNoCleanupAndIsNamedAfterReset() async throws {
        open(seed: { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let now = Date().timeIntervalSinceReferenceDate
            let copy: [String: Any] = ["copy": ["kind": "sonioxFile", "id": UUID().uuidString], "since": now, "refusals": 0, "next": now]
            try JSONSerialization.data(withJSONObject: ["version": 1, "copies": [copy]])
                .write(to: directory.appendingPathComponent("cloud-copies.json"))
        })
        await container.performCleanup(.historyAndAudio)
        XCTAssertEqual(container.cleanup.finishedScope, .historyAndAudio, container.cleanup.error ?? "")
        XCTAssertTrue(exists("cloud-copies.json"))
        await container.performCleanup(.reset)
        XCTAssertEqual(container.cleanup.finishedScope, .reset, container.cleanup.error ?? "")
        XCTAssertFalse(exists("cloud-copies.json"))
        XCTAssertEqual(container.cleanup.notes.copiesLeft.count, 1)
        XCTAssertTrue(container.cleanup.notes.copiesLeft.first?.contains("Soniox") == true)
    }

    func testAFailedStepHoldsTheBatchUntilTheRetrySucceeds() async throws {
        open()
        let job = try await startBatch()
        // A folder that cannot be emptied stops the queue's own step.
        let inputs = try queue.inputsDirectory
        let mode = { (value: Int) in try FileManager.default.setAttributes([.posixPermissions: value], ofItemAtPath: inputs.path) }
        try mode(0o500)
        await container.performCleanup(.audio)
        XCTAssertNotNil(container.cleanup.error)
        XCTAssertEqual(container.cleanup.pendingScope, .audio)
        XCTAssertFalse(container.cleanup.completedSteps.contains("transcriptionQueue"))
        engine.held.withLock { $0 = false }
        let calls = engine.calls.withLock { $0 }
        XCTAssertNil(try queue.activity)
        XCTAssertThrowsError(try queue.submit([.staged("a.wav", name: "a.wav")], options: Self.options), "Still fenced")

        try mode(0o700)
        await container.performCleanup(.audio)
        XCTAssertEqual(container.cleanup.finishedScope, .audio, container.cleanup.error ?? "")
        XCTAssertEqual(engine.calls.withLock { $0 }, calls, "Nothing ran between the two attempts")
        XCTAssertEqual(try states(job.id), [.cancelled, .cancelled])
        let next = try Self.submit(["next.wav"], to: queue)
        try await until("next job") { try states(next.id) == [.done] }
    }

    /// The app quit after History was cleaned and before the queue was.
    func testAnInterruptedCleanupLoadsTheSavedJobsAndStartsTheQueue() async throws {
        for scope in [DataCleanupScope.audio, .history] {
            var saved: TranscriptionJob?
            open(seed: { directory in
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let history = try HistoryStore(directory: directory)
                let runner = MediaJobRunner(history: history, directory: directory, factory: EngineFactory(status: EngineStatus()),
                                            credentialReader: { _ in nil })
                let queue = TranscriptionQueue(history: history, directory: directory, runner: runner,
                                               resolve: { _ in throw MediaError.busy }, allowed: { false })
                queue.start()
                saved = try Self.submit(["one.wav"], to: queue)
                try history.close()
                try JSONSerialization.data(withJSONObject: ["version": 1, "scope": scope.rawValue, "completed": ["pending", "history"]])
                    .write(to: directory.appendingPathComponent("cleanup.json"))
            })
            let id = try XCTUnwrap(saved?.id)
            XCTAssertEqual(container.cleanup.pendingScope, scope)
            XCTAssertTrue(try queue.jobs.isEmpty, "Launch held the queue back")
            await container.performCleanup(scope)
            XCTAssertEqual(container.cleanup.finishedScope, scope, container.cleanup.error ?? "")
            if scope == .audio {
                XCTAssertEqual(try states(id), [.cancelled], "The list outlives its audio")
            } else {
                try await until("saved job") { try states(id) == [.done] }
            }
            let next = try Self.submit(["next.wav"], to: queue)
            try await until("next job") { try states(next.id) == [.done] }
            if scope == .audio { await container.mediaQueue?.suspendWork(); fixture.tearDown() }
        }
    }

    func testThePreviewCountsTheAudioTheQueueHolds() async throws {
        open()
        container.pipeline.isCapturingMeeting = true
        defer { container.pipeline.isCapturingMeeting = false }
        let before = try await container.cleanupPreview()
        try queue.start()
        let job = try Self.submit(["one.wav", "two.wav"], to: queue)
        let inputs = try ManagedDataFiles.bytes(in: queue.inputsDirectory)
        XCTAssertGreaterThan(inputs, 64_000)
        let after = try await container.cleanupPreview()
        XCTAssertEqual(after.audioBytes - before.audioBytes, inputs)
        XCTAssertEqual(try ManagedDataFiles.audioBytes(in: container.dataDirectory), after.audioBytes,
                       "The count without a readable History is the same")
        try queue.cancel(jobID: job.id)
    }

    /// AD-423: a cancelled request that learns only now which copy its provider keeps can still list it,
    /// so Reset names that provider. Its list closes after the request has ended.
    func testResetWaitsForACancelledOnlineRequestBeforeItClosesTheListOfCopies() async throws {
        open()
        let copies = container.cloudCopies
        engine.lettingGo.withLock { $0 = { [engine] in
            // Cancelled, so it cannot sleep.
            while !engine.mayEnd.withLock({ $0 }) { await Task.yield() }
            await copies.add(CloudCopy(.sonioxFile, UUID().uuidString))
        } }
        _ = try await startBatch()
        let reset = Task { await container.performCleanup(.reset) }
        try await until("the step that closes the list") { container.cleanup.completedSteps.contains("meetingDrafts") }
        try await Task.sleep(for: .milliseconds(100)) // Without the wait, the list closes now.
        engine.mayEnd.withLock { $0 = true }
        await reset.value
        XCTAssertEqual(container.cleanup.finishedScope, .reset, container.cleanup.error ?? "")
        XCTAssertEqual(container.cleanup.notes.copiesLeft.count, 1)
        XCTAssertTrue(container.cleanup.notes.copiesLeft.first?.contains("Soniox") == true)
    }

    /// AD-423: quitting ends the requests to online services, not only the models on this Mac.
    func testQuittingWaitsForACancelledOnlineRequest() async throws {
        open()
        engine.lettingGo.withLock { $0 = { [engine] in
            try? await Task.detached { try await Task.sleep(for: .milliseconds(500)) }.value
            engine.hasEnded.withLock { $0 = true }
        } }
        let job = try await startBatch()
        container.beginShutdown()
        await container.finishShutdown()
        XCTAssertTrue(engine.hasEnded.withLock { $0 })
        XCTAssertFalse(try states(job.id).contains { $0.isFinished }, "The next launch goes on with it")
    }

    /// AD-423: a service that has a whole section may finish it beside a recording or a dictation.
    /// Quitting, a cleanup and Reset end that wait at once.
    func testQuittingAndCleanupEndTheWaitForAService() async throws {
        let scopes: [DataCleanupScope?] = [nil, .history, .audio, .reset]
        for (index, scope) in scopes.enumerated() {
            open()
            engine.hasEnded.withLock { $0 = false }
            engine.lettingGo.withLock { $0 = { [engine] in engine.hasEnded.withLock { $0 = true } } }
            let job = try await startBatch()
            container.pipeline.isCapturingMeeting = true
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(try states(job.id), [.running, .queued], "The service may finish")
            XCTAssertFalse(engine.hasEnded.withLock { $0 })
            container.pipeline.isCapturingMeeting = false

            // Without an end, the calls below would wait for the service.
            let watchdog = Task { [engine] in
                try await Task.sleep(for: .seconds(20))
                engine.held.withLock { $0 = false }
            }
            if let scope {
                await container.performCleanup(scope)
                XCTAssertEqual(container.cleanup.finishedScope, scope, container.cleanup.error ?? "")
            } else {
                container.beginShutdown()
                await container.finishShutdown()
            }
            watchdog.cancel()
            XCTAssertTrue(engine.hasEnded.withLock { $0 }, String(describing: scope))
            if index < scopes.count - 1 {
                engine.held.withLock { $0 = false }
                await container.mediaQueue?.suspendWork()
                fixture.tearDown()
            }
        }
    }

    /// A normal quit leaves the window's transcription paused, not cut off.
    func testQuittingWaitsUntilTheWindowsTranscriptionIsSavedAsPaused() async throws {
        open()
        engine.held.withLock { $0 = true }
        let history = try XCTUnwrap(container.history), media = try XCTUnwrap(container.media)
        let asset = try history.saveRecording(samples: (0..<16_000).map { sinf(Float($0) * 0.09) * 0.3 }, source: .imported)
        media.transcribeRecording(asset, configuration: MediaConfiguration(identifySpeakers: false),
                                  dictation: container.pipeline.mediaDictation(refine: false))
        try await until("recognition") { engine.calls.withLock { $0 } > 0 }
        // The disk is slow: saving takes longer than ending everything else.
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(container.dataDirectory.appendingPathComponent("history.sqlite").path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 2_000)
        XCTAssertEqual(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        let connection = database
        let slowDisk = Task {
            try? await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(sqlite3_exec(connection, "COMMIT", nil, nil, nil), SQLITE_OK)
        }
        container.beginShutdown()
        await container.finishShutdown()
        XCTAssertFalse(media.isBusy, "Quitting waited until it was saved")
        await slowDisk.value
        await media.finished()
        XCTAssertEqual(try history.documents().first?.stage, .paused)
    }

    /// AD-423: an online service may work for hours and leaves the model on this Mac loaded, so memory
    /// pressure has to free it meanwhile. A dictation or a recording still keeps every model.
    func testMemoryPressureFreesAnIdleModelDuringAnOnlineBatch() async throws {
        open()
        let model = ASRConfig(kind: .parakeet)
        let isLoaded = { [container] in container.engineStatus.state(for: model.engineID) == .ready }
        container.models.start(preloadsSpeech: false)
        try await container.factory.prepare(model)
        // Used long ago.
        container.engineStatus.touch(model.engineID, at: Date(timeIntervalSinceNow: -3_600))
        let job = try await startBatch()
        container.refreshModelBusyState()
        XCTAssertTrue(container.models.dictationBusy)
        XCTAssertTrue(isLoaded(), "The online service leaves the model alone")
        var result = await container.models.respondToMemoryPressure(.critical)
        XCTAssertFalse(isLoaded())
        XCTAssertEqual(result, .deferred, "LM Studio's turn comes after the batch")
        try queue.cancel(jobID: job.id)

        try await container.factory.prepare(model)
        container.engineStatus.touch(model.engineID, at: Date(timeIntervalSinceNow: -3_600))
        container.pipeline.isCapturingMeeting = true
        defer { container.pipeline.isCapturingMeeting = false }
        container.refreshModelBusyState()
        result = await container.models.respondToMemoryPressure(.critical)
        XCTAssertEqual(result, .deferred)
        XCTAssertTrue(isLoaded(), "A recording keeps it")
    }

    /// The window's runner and a recording end while a batch file still runs.
    func testModelsStayBusyWhileABatchFileRuns() async throws {
        open()
        _ = try await startBatch()
        for report in [container.meeting?.onBusyChanged, container.media?.onBusyChanged] {
            let report = try XCTUnwrap(report)
            report(false)
            XCTAssertTrue(container.models.dictationBusy)
        }
        try queue.cancel(jobID: try XCTUnwrap(queue.jobs.first).id)
        try await until("stop") { try queue.activity == nil }
        container.media?.onBusyChanged?(false)
        XCTAssertFalse(container.models.dictationBusy)
    }
}

private extension AppContainer {
    func cleanupPreviewSync() throws -> CleanupPreview {
        try XCTUnwrap(history).cleanupPreview()
    }
}
