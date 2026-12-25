import XCTest
@testable import GlyvoxCore

/// AD-353: a transcript whose words are saved stays finished, whatever happens to the copy its provider
/// still holds. The copy's IDs are always on disk somewhere: in the transcript or in the list (AD-324).
@MainActor
final class FinishedTranscriptTests: XCTestCase {
    private static let fileID = "11111111-1111-4111-8111-111111111111"
    private static let jobID = "22222222-2222-4222-8222-222222222222"
    private struct Refused: LocalizedError { var errorDescription: String? { "Choose another model." } }

    private var root: URL!
    private var history: HistoryStore!
    private var list: URL!

    override func setUp() async throws {
        root = TestScratch.directory.appendingPathComponent("FinishedTranscript-\(UUID())")
        history = try HistoryStore(directory: root)
    }
    override func tearDown() async throws {
        try? history.close()
        try? FileManager.default.removeItem(at: root)
    }

    /// A list of its own, since an earlier one may still write. Without a key nothing reaches a provider.
    /// One that cannot be saved has a missing folder.
    private func copies(canBeSaved: Bool = true) -> CloudCopies {
        list = (canBeSaved ? root : root.appendingPathComponent("missing")).appendingPathComponent("copies-\(UUID()).json")
        return CloudCopies(file: list, credentialReader: { _ in nil })
    }

    private func runner(_ copies: CloudCopies?, cleanup: @escaping MediaJobRunner.RemoteCleanup = { _ in XCTFail("Asked the provider") }) -> MediaJobRunner {
        let runner = MediaJobRunner(history: history, directory: root,
                                    factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }, cloudCopies: copies), remoteCleanup: cleanup)
        runner.cloudTranscriber = { _, _, checkpoint in
            try await checkpoint(Self.fileID, Self.jobID)
            return [TranscriptWord(start: 0, end: 1, text: "Hello")]
        }
        return runner
    }

    private func recording() throws -> RecordingAsset {
        let url = root.appendingPathComponent("original.wav")
        try WAVEncoder.encode(samples: Array(repeating: 0.125, count: 16_000)).write(to: url)
        return try history.importRecording(from: url)
    }

    private func transcribe(_ runner: MediaJobRunner) async throws -> TranscriptDocument {
        runner.transcribeRecording(try recording(), configuration: .init(engine: .soniox))
        try await finish(runner)
        return try XCTUnwrap(history.document(id: XCTUnwrap(runner.document?.id)))
    }
    /// A job that waits for its provider fails the test instead of holding it up.
    private func finish(_ runner: MediaJobRunner) async throws {
        for _ in 0..<4_000 where runner.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        if runner.isBusy { XCTFail("Still waiting for the provider") }
        runner.cancel()
        await runner.finished()
    }

    private func assertFinished(_ document: TranscriptDocument?, _ runner: MediaJobRunner, namesCopy: Bool, _ message: String = "",
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(document?.stage, .completed, message, file: file, line: line)
        XCTAssertEqual(document?.text, "Hello", message, file: file, line: line)
        XCTAssertNil(document?.issue, message, file: file, line: line)
        XCTAssertNil(runner.issue, message, file: file, line: line)
        XCTAssertEqual(document?.remoteFileID, namesCopy ? Self.fileID : nil, message, file: file, line: line)
        XCTAssertEqual(document?.remoteJobID, namesCopy ? Self.jobID : nil, message, file: file, line: line)
        if let outcome = runner.outcome {
            guard case .completed = outcome else { return XCTFail("\(message) \(outcome)", file: file, line: line) }
        }
    }
    private func assertListed(_ listed: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let text = (try? String(contentsOf: list, encoding: .utf8)) ?? ""
        for id in [Self.fileID, Self.jobID] { XCTAssertEqual(text.contains(id), listed, message, file: file, line: line) }
    }

    // MARK: - With the list

    /// The list takes the copy, so neither the text nor its state waits for the provider.
    func testTheListTakesTheCopyOfAFinishedTranscript() async throws {
        let runner = runner(copies())
        assertFinished(try await transcribe(runner), runner, namesCopy: false)
        assertListed(true)
    }

    /// The IDs leave the transcript only after the file names them.
    func testTheTranscriptNamesTheCopyUntilTheListIsSaved() async throws {
        let runner = runner(copies())
        let named = Locked<[Bool]>([]), history = history!, takeOver = runner.handsOver
        runner.handsOver = { copies in
            let ids = try? history.remoteDocumentIDs()
            named.withLock { $0.append(ids?.count == 1) }
            return await takeOver(copies)
        }
        assertFinished(try await transcribe(runner), runner, namesCopy: false)
        XCTAssertEqual(named.value, [true])
    }

    // MARK: - Without the list

    func testATranscriptStaysFinishedWhenItsCopyCannotBeDeleted() async throws {
        for (name, error) in [("offline", URLError(.notConnectedToInternet) as any Error), ("refused", Refused()), ("cancelled", CancellationError())] {
            for hasList in [false, true] {
                let refuses = Locked(true)
                let runner = runner(hasList ? copies(canBeSaved: false) : nil) { _ in if refuses.value { throw error } }
                let document = try await transcribe(runner)
                assertFinished(document, runner, namesCopy: true, name)

                // Deleting it is still the person's to repeat: a refusal stops that, as before.
                do { try await runner.cleanRemote(documentID: document.id); XCTFail("\(name): the provider still holds its audio") } catch {}
                assertFinished(try history.document(id: document.id), runner, namesCopy: true, name)
                refuses.withLock { $0 = false }
                try await runner.cleanRemote(documentID: document.id)
                assertFinished(try history.document(id: document.id), runner, namesCopy: false, name)
            }
        }
    }

    func testAProviderThatNeverAnswersHoldsNothingUp() async throws {
        let runner = runner(nil) { _ in try await Task.sleep(for: .seconds(3_600)) }
        runner.copyDeletionTimeout = 0.05
        assertFinished(try await transcribe(runner), runner, namesCopy: true)
    }

    func testCancellingWhileTheCopyIsDeletedKeepsTheTranscriptFinished() async throws {
        let asked = expectation(description: "Asked the provider")
        let runner = runner(nil) { _ in
            asked.fulfill()
            try await Task.sleep(for: .seconds(3_600))
        }
        runner.copyDeletionTimeout = 600
        runner.transcribeRecording(try recording(), configuration: .init(engine: .soniox))
        await fulfillment(of: [asked], timeout: 30)
        runner.cancel()
        await runner.finished()
        assertFinished(try history.document(id: XCTUnwrap(runner.document?.id)), runner, namesCopy: true)
    }

    /// Pausing keeps the copy: going on must not upload, and pay for, the same audio again.
    func testPausingKeepsTheCopyForLater() async throws {
        let runner = runner(copies())
        let waits = Locked(true), seen = Locked<[String?]>([]), handed = Locked(0), takeOver = runner.handsOver
        runner.handsOver = { copies in handed.withLock { $0 += 1 }; return await takeOver(copies) }
        runner.cloudTranscriber = { _, document, checkpoint in
            seen.withLock { $0 += [document.remoteFileID, document.remoteJobID] }
            guard waits.value else { return [TranscriptWord(start: 0, end: 1, text: "Hello")] }
            try await checkpoint(Self.fileID, Self.jobID)
            try await Task.sleep(for: .seconds(3_600))
            return []
        }
        runner.transcribeRecording(try recording(), configuration: .init(engine: .soniox))
        for _ in 0..<4_000 where runner.document?.remoteJobID == nil { try await Task.sleep(for: .milliseconds(5)) }
        let id = try XCTUnwrap(runner.document?.id)
        runner.cancel()
        await runner.finished()
        let paused = try XCTUnwrap(history.document(id: id))
        XCTAssertEqual(paused.stage, .paused)
        XCTAssertEqual([paused.remoteFileID, paused.remoteJobID], [Self.fileID, Self.jobID])
        XCTAssertEqual(handed.value, 0)
        assertListed(false)

        waits.value = false
        runner.resume(id: id)
        try await finish(runner)
        XCTAssertEqual(seen.value, [nil, nil, Self.fileID, Self.jobID], "goes on with the copy that is there")
        assertFinished(try history.document(id: id), runner, namesCopy: false)
        assertListed(true)
    }

    /// A job that failed at the provider leaves the transcript; the upload stays for Resume (AD-412).
    func testAFailedProviderJobIsNotResumed() async throws {
        let runner = runner(copies())
        let fails = Locked(true), seen = Locked<[String?]>([])
        runner.cloudTranscriber = { _, document, checkpoint in
            seen.withLock { $0 += [document.remoteFileID, document.remoteJobID] }
            try await checkpoint(Self.fileID, Self.jobID)
            guard fails.value else { return [TranscriptWord(start: 0, end: 1, text: "Hello")] }
            try await checkpoint(Self.fileID, nil)
            throw TranscriberError.jobFailed("Soniox", "Out of capacity")
        }
        let failed = try await transcribe(runner)
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertEqual([failed.remoteFileID, failed.remoteJobID], [Self.fileID, nil])
        XCTAssertTrue(failed.issue?.contains("Out of capacity") == true, failed.issue ?? "")

        fails.withLock { $0 = false }
        runner.resume(id: failed.id)
        try await finish(runner)
        XCTAssertEqual(seen.value, [nil, nil, Self.fileID, nil])
        assertFinished(try history.document(id: failed.id), runner, namesCopy: false)
    }

    // MARK: - The next launch

    /// What a crash and versions before AD-353 left: every word, a state that says otherwise, and the IDs.
    func testTheNextLaunchFinishesWhatAlreadyHasItsWords() async throws {
        let asset = try recording()
        func saved(_ stage: TranscriptDocument.Stage, complete: Bool = true, engine: MediaConfiguration.Engine = .soniox) throws -> String {
            var document = try history.createDocument(asset: asset, title: "Saved", configuration: .init(engine: engine))
            document.stage = stage; document.issue = stage == .completed ? nil : "Choose another model."
            document.words = [TranscriptWord(start: 0, end: 1, text: "Hello")]; document.rebuildTurns()
            document.transcriptionComplete = complete
            if engine == .soniox { document.remoteFileID = Self.fileID; document.remoteJobID = Self.jobID }
            return try history.updateDocument(document).id
        }
        for stage in [TranscriptDocument.Stage.failed, .paused, .transcribing, .completed] {
            // Nowhere to leave the copy: finished all the same, and the transcript goes on naming it.
            let id = try saved(stage)
            var runner = runner(nil)
            await runner.settleFinished()
            assertFinished(try history.document(id: id), runner, namesCopy: true, "\(stage)")
            runner = self.runner(copies())
            await runner.settleFinished()
            assertFinished(try history.document(id: id), runner, namesCopy: false, "\(stage)")
            assertListed(true, "\(stage)")
        }
        // Words are missing, or a local model still has speakers to find: both stay as they are.
        let partial = try saved(.failed, complete: false), local = try saved(.failed, engine: .local)
        let before = try [partial, local].map { try history.document(id: $0) }
        await runner(copies()).settleFinished()
        XCTAssertEqual(try [partial, local].map { try history.document(id: $0) }, before)
        assertListed(false)
    }

    /// Going on with such a transcript needs neither its audio nor the provider.
    func testResumingATranscriptThatHasItsWordsOnlyFinishesIt() async throws {
        let refuses = Locked(true)
        let first = runner(nil) { _ in if refuses.value { throw Refused() } }
        var document = try await transcribe(first)
        document.stage = .failed; document.issue = "Choose another model."
        document = try history.updateDocument(document)
        let runner = runner(copies())
        runner.cloudTranscriber = { _, _, _ in XCTFail("Transcribed again"); throw Refused() }
        runner.resume(id: document.id)
        try await finish(runner)
        assertFinished(try history.document(id: document.id), runner, namesCopy: false)
        assertListed(true)
    }

    // MARK: - Queued files

    #if os(macOS)
    /// A queued file is done, too. One that was not to keep its transcript keeps it for as long as nothing
    /// else names the copy, says so, and removes it once the list took the copy.
    func testAQueuedFileIsDoneAndKeepsWhatStillNamesTheCopy() async throws {
        for keep in [TranscriptionJobOptions.Keep.all, .text, .none] {
            let first = queue(runner(nil) { _ in throw Refused() })
            first.start()
            try first.prepareInputsDirectory()
            try WAVEncoder.encode(samples: Array(repeating: 0.125, count: 16_000)).write(to: first.inputsDirectory.appendingPathComponent("a.wav"))
            let id = try first.submit([.staged("a.wav", name: "a.wav")],
                                      options: .init(profileID: RefinementProfile.cleanID, timestamps: true, keep: keep)).id
            for _ in 0..<6_000 where first.job(id)?.isFinished != true { try await Task.sleep(for: .milliseconds(5)) }
            let item = try XCTUnwrap(first.job(id)?.items.first)
            XCTAssertEqual(item.state, .done, "\(keep) \(item.error?.message ?? "")")
            let document = try XCTUnwrap(item.documentID)
            XCTAssertEqual(try history.document(id: document)?.remoteFileID, Self.fileID, "\(keep)")
            XCTAssertEqual(first.issue != nil, keep == .none, "\(keep)")
            if keep == .none {
                // The job alone remembers that the transcript was to go, and other work does not hide it.
                XCTAssertThrowsError(try first.remove(jobID: id)) { XCTAssertEqual($0 as? TranscriptionQueueError, .copyRemains) }
                try first.cancel(jobID: id)
                XCTAssertNotNil(first.issue)
            }
            await first.suspendWork()

            let runner = runner(copies()), next = queue(runner)
            next.start()
            XCTAssertEqual(next.issue != nil, keep == .none, "\(keep)")
            await runner.settleFinished()
            next.removeFinished()
            XCTAssertNil(next.issue, "\(keep)")
            XCTAssertEqual(try history.document(id: document) == nil, keep == .none, "\(keep)")
            assertListed(true, "\(keep)")
            await next.suspendWork()
            try next.remove(jobID: id)
        }
    }

    private func queue(_ runner: MediaJobRunner) -> TranscriptionQueue {
        TranscriptionQueue(history: history, directory: root, runner: runner,
                           resolve: { _ in MediaRequest(configuration: .init(engine: .soniox)) }, allowed: { true },
                           sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
    }
    #endif
}
