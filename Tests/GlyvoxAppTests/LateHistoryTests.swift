import GlyvoxControl
@testable import GlyvoxCore
import Synchronization
import XCTest

/// History that could not be opened at launch and opens later (AD-345). Recording, importing and
/// the queue used to need a new launch then, so a cleanup left the copies at the speech provider and
/// the queue's files behind without a word.
@MainActor
final class LateHistoryTests: ControlTestCase {
    /// What the providers were asked to do.
    private final class Desk: Sendable {
        let removed = Mutex<[String]>([])
        let transcribed = Mutex(0)
        let holdsSummary = Mutex(false)
    }
    private struct Speech: Transcriber {
        let id: String
        let desk: Desk
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            desk.transcribed.withLock { $0 += 1 }
            return Transcript(text: "Words", engine: id, latencyMs: 1)
        }
    }
    private struct Summary: Refiner {
        let id = "summary"
        let desk: Desk
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            while desk.holdsSummary.withLock(\.self) { try await Task.sleep(for: .milliseconds(5)) }
            return RefineResult(text: "They agreed on Monday.", engine: id, latencyMs: 1, promptVersion: "fixture")
        }
    }
    private var desk = Desk()
    /// Soniox names its jobs with UUIDs, and the list of copies takes nothing else.
    private static let job = "0f8fad5b-d9cb-469f-a165-70867728950e"
    private static let secondJob = "7c9e6679-7425-40de-944b-e07fc1f90ae7"
    private static let newerJob = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"

    override func tearDown() async throws {
        await container.mediaQueue?.suspendWork()
        await container.typedCharactersTask?.value
        await container.finishedTranscriptsTask?.value
        try await super.tearDown()
    }

    /// A database with one Soniox transcript whose job is still at the provider, set aside behind a
    /// folder of the same name, so that launch cannot open it.
    private func launchWithoutHistory(_ fill: (URL) throws -> Void = { _ in }) {
        fixture.tearDown()
        desk = Desk()
        let desk = desk
        // A factory of its own does not get the container's list. This one has no key, so it only keeps the copies.
        let list = TestScratch.directory.appendingPathComponent("cloud-copies-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: list) }
        let copies = CloudCopies(file: list, credentialReader: { _ in nil })
        fixture = IsolatedContainer(seed: { data in
            let files = FileManager.default
            try files.createDirectory(at: data, withIntermediateDirectories: true)
            let history = try HistoryStore(directory: data)
            let asset = try history.saveRecording(samples: [0.1, -0.1], source: .imported)
            var document = try history.createDocument(asset: asset, title: "Cloud", configuration: .init(engine: .soniox))
            document.words = [.init(start: 0, end: 0.4, text: "Hello", speaker: "1")]
            document.rebuildTurns()
            document.stage = .completed
            document.remoteJobID = Self.job
            _ = try history.updateDocument(document)
            try history.close()
            let held = Self.held(data)
            try files.createDirectory(at: held, withIntermediateDirectories: true)
            for name in try files.contentsOfDirectory(atPath: data.path) where name.hasPrefix("history.sqlite") {
                try files.moveItem(at: data.appendingPathComponent(name), to: held.appendingPathComponent(name))
            }
            try files.createDirectory(at: data.appendingPathComponent("history.sqlite"), withIntermediateDirectories: true)
            try fill(data)
        }, remoteCleanup: { saved in desk.removed.withLock { $0.append(saved.remoteJobID ?? "") } },
           transcriber: { Speech(id: $0.engineID, desk: desk) },
           makeFactory: { status in
               EngineFactory(status: status, credentialReader: { _ in nil }, cloudCopies: copies, transcriberBuilder: { Speech(id: $0.engineID, desk: desk) },
                             refinerBuilder: { _ in Summary(desk: desk) })
           })
        container.settings.commandLineEnabled = true
        container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
        container.pipeline.mediaPreflight = { _, _, _ in }
        XCTAssertNil(container.history)
        XCTAssertTrue(container.media == nil && container.mediaQueue == nil && container.meeting == nil)
    }

    private static func held(_ data: URL) -> URL { data.deletingLastPathComponent().appendingPathComponent("held") }

    /// The disk works again.
    private func putBack() throws {
        let files = FileManager.default, data = container.dataDirectory, held = Self.held(data)
        try files.removeItem(at: data.appendingPathComponent("history.sqlite"))
        for name in try files.contentsOfDirectory(atPath: held.path) {
            try files.moveItem(at: held.appendingPathComponent(name), to: data.appendingPathComponent(name))
        }
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: container.dataDirectory.appendingPathComponent(name).path)
    }

    private var removed: [String] { desk.removed.withLock { $0 } }
    private var transcribed: Int { desk.transcribed.withLock { $0 } }

    private func until(_ what: String, _ condition: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while try !condition() {
            guard Date() < deadline else { return XCTFail("Timeout: \(what)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - Set up once, whichever way History opens

    func testEveryWayToOpenHistorySetsUpTranscribeOnce() async throws {
        let ways: [(String, () async throws -> Void)] = [
            ("Retry", { await self.container.pipeline.retryHistorySave() }),
            ("a cleanup's count", { _ = try await self.container.cleanupPreview() }),
            ("glyvox doctor --retry", { _ = try await self.data("doctor", ["retry": true]) }),
        ]
        for (index, (way, open)) in ways.enumerated() {
            launchWithoutHistory()
            await container.pipeline.retryHistorySave()
            XCTAssertNil(container.meeting, "\(way): still blocked")
            try putBack()
            try await open()
            XCTAssertNotNil(container.history, way)
            let media = try XCTUnwrap(container.media, way), queue = try XCTUnwrap(container.mediaQueue, way)
            let meeting = try XCTUnwrap(container.meeting, way)

            // Wired like at launch: dictation waits for both, and live text has its source.
            meeting.onBusyChanged?(true)
            XCTAssertTrue(container.pipeline.isCapturingMeeting, way)
            meeting.onBusyChanged?(false)
            media.onBusyChanged?(true)
            XCTAssertTrue(container.pipeline.isProcessingMedia, way)
            media.onBusyChanged?(false)
            XCTAssertFalse(container.pipeline.isBusy, way)
            XCTAssertTrue(media.keepAwake != nil && queue.keepAwake != nil, way)
            XCTAssertTrue(meeting.livePreviewStarter != nil && meeting.onUnexpectedStop != nil && queue.onChange != nil, way)

            // The other ways, and this one again, keep what a recording may be using.
            for step in 1...ways.count { try await ways[(index + step) % ways.count].1() }
            XCTAssertTrue(container.media === media && container.mediaQueue === queue && container.meeting === meeting, way)
        }
    }

    func testASummaryWorksOnceHistoryOpens() async throws {
        launchWithoutHistory()
        try putBack()
        await container.pipeline.retryHistorySave()
        let document = try XCTUnwrap(try container.history?.documents().first)
        // The editor's button.
        container.media?.summarize(id: document.id, configuration: LLMConfig(kind: .openAI, model: "fixture"), template: .default)
        await container.media?.finished()
        XCTAssertNil(container.media?.issue)
        XCTAssertEqual(try container.history?.document(id: document.id)?.summary?.contains("They agreed on Monday."), true)
    }

    // MARK: - Deleting

    func testACleanupThatOpensHistoryStillEndsCopiesAndTheQueue() async throws {
        for scope in [DataCleanupScope.history, .historyAndAudio, .reset] {
            launchWithoutHistory { data in
                for name in ["TranscriptionInputs", "TranscriptionResults"] {
                    let folder = data.appendingPathComponent(name)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Data("fixture".utf8).write(to: folder.appendingPathComponent("left"))
                }
            }
            try putBack()
            _ = try await container.cleanupPreview(allowUnavailable: scope == .reset)
            XCTAssertNotNil(container.history)
            await container.performCleanup(scope)
            XCTAssertEqual(container.cleanup.finishedScope, scope, container.cleanup.error ?? "")
            XCTAssertEqual(removed, [Self.job], "\(scope)")
            XCTAssertFalse(exists("TranscriptionResults"), "\(scope)")
            if scope.removesAudio { XCTAssertFalse(exists("TranscriptionInputs"), "\(scope)") }
        }
    }

    func testDeletingOneTranscriptAlsoDeletesTheProvidersCopy() async throws {
        launchWithoutHistory()
        try putBack()
        await container.pipeline.retryHistorySave()
        var document = try XCTUnwrap(try container.history?.documents().first)
        try await container.deleteTranscript(document)
        XCTAssertEqual(removed, [Self.job], "In the window")
        XCTAssertEqual(try container.history?.documents().count, 0)

        launchWithoutHistory()
        try putBack()
        _ = try await data("doctor", ["retry": true])
        document = try XCTUnwrap(try container.history?.documents().first)
        _ = try await data("transcripts delete", ["transcript": [.string(document.id)], "version": .string(document.id), "yes": true])
        XCTAssertEqual(removed, [Self.job], "By the command")
        XCTAssertEqual(try container.history?.documents().count, 0)
    }

    /// Should the parts ever be missing beside an open History, nothing is deleted and nobody is told it was.
    func testNothingIsDeletedWithoutThePartsThatKnowTheCopies() async throws {
        launchWithoutHistory()
        container.pipeline.onHistoryOpened = nil
        try putBack()
        await container.pipeline.retryHistorySave()
        let history = try XCTUnwrap(container.history)
        XCTAssertNil(container.media)
        let document = try XCTUnwrap(try history.documents().first)
        for scope in DataCleanupScope.allCases {
            await container.performCleanup(scope)
            XCTAssertNil(container.cleanup.finishedScope, "\(scope)")
            XCTAssertEqual(container.cleanup.refusedScope, scope)
            XCTAssertNotNil(container.cleanup.error, "\(scope)")
            XCTAssertFalse(container.cleanup.blocksWork, "\(scope): it can be asked for again")
        }
        do {
            try await container.deleteTranscript(document)
            XCTFail("The provider still has a copy")
        } catch {}
        let refusal = await error("transcripts delete", ["transcript": [.string(document.id)], "version": .string(document.id), "yes": true])
        XCTAssertNotNil(refusal)
        XCTAssertEqual(try history.documents().map(\.remoteJobID), [Self.job])
        XCTAssertEqual(removed, [])
    }

    // MARK: - What the app then does by itself

    /// A file that waits to be transcribed, and a result that expired six hours ago.
    private func seedQueue(_ data: URL) throws {
        let options = TranscriptionJobOptions(profileID: RefinementProfile.cleanID, refine: false)
        let inputs = data.appendingPathComponent("TranscriptionInputs"), results = data.appendingPathComponent("TranscriptionResults")
        for folder in [inputs, results] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try WAVEncoder.encode(samples: (0..<16_000).map { sinf(Float($0) * 0.09) * 0.3 }).write(to: inputs.appendingPathComponent("waiting.wav"))
        try Data("expired".utf8).write(to: results.appendingPathComponent("old-item.json"))
        var old = TranscriptionItem(id: "old-item", name: "old.wav", output: nil, input: nil, recordingID: nil)
        old.state = .done; old.holdsResult = true
        old.finishedAt = Date().addingTimeInterval(-TranscriptionQueue.retention - 6 * 60 * 60)
        let waiting = TranscriptionItem(id: "waiting-item", name: "waiting.wav", output: nil, input: "waiting.wav", recordingID: nil)
        let jobs = [TranscriptionJob(id: "old", createdAt: Date(), options: options, items: [old]),
                    TranscriptionJob(id: "waiting", createdAt: Date(), options: options, items: [waiting])]
        try (Data(#"{"version":1,"jobs":"#.utf8) + JSONEncoder().encode(jobs) + Data("}".utf8))
            .write(to: data.appendingPathComponent("transcription-queue.json"))
    }

    /// Longer than the work needs to begin when nothing holds it back.
    private func assertNothingStarts(_ moment: String, line: UInt = #line) async throws {
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(transcribed, 0, moment, line: line)
        XCTAssertTrue(exists("TranscriptionResults/old-item.json"), "\(moment): an expired result was removed", line: line)
        XCTAssertNil(container.typedCharactersTask, moment, line: line)
        if removed.isEmpty { XCTAssertEqual(try jobsAtProvider() ?? [Self.job], [Self.job], moment, line: line) }
    }
    /// The provider's jobs that transcripts still name; nil while History is closed.
    private func jobsAtProvider() throws -> [String]? { try container.history?.documents().compactMap(\.remoteJobID) }

    /// A finished transcript hands the provider's copy to the list on disk (AD-353), also when History
    /// opens after launch, and only once.
    func testAHistoryOpenedLaterSettlesFinishedTranscriptsOnce() async throws {
        launchWithoutHistory()
        container.startHistoryWork() // As at launch.
        XCTAssertNil(container.finishedTranscriptsTask)
        try putBack()
        await container.pipeline.retryHistorySave()
        try await until("the transcript") { try jobsAtProvider() == [] }
        await container.finishedTranscriptsTask?.value
        XCTAssertEqual(removed, [], "The list deletes it")

        let history = try XCTUnwrap(container.history)
        var document = try XCTUnwrap(try history.documents().first)
        XCTAssertEqual(document.stage, .completed)
        document.remoteJobID = Self.newerJob
        _ = try history.updateDocument(document)
        for _ in 1...3 { container.startHistoryWork(); container.startDataUpkeep() }
        await container.finishedTranscriptsTask?.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try jobsAtProvider(), [Self.newerJob], "Once per launch")
    }

    /// Work in the window delays the settling and does not count as having done it. A cleanup asked
    /// for meanwhile is refused at once instead of waiting for that work.
    func testWorkInTheWindowOnlyDelaysTheSettlingOfFinishedTranscripts() async throws {
        launchWithoutHistory()
        try putBack()
        await container.pipeline.retryHistorySave()
        let media = try XCTUnwrap(container.media), id = try XCTUnwrap(try container.history?.documents().first?.id)
        desk.holdsSummary.withLock { $0 = true }
        media.summarize(id: id, configuration: LLMConfig(kind: .openAI, model: "fixture"), template: .default)
        XCTAssertTrue(media.isBusy)
        container.startHistoryWork()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try jobsAtProvider(), [Self.job])
        await container.performCleanup(.audio)
        XCTAssertEqual(container.cleanup.refusedScope, .audio)
        XCTAssertTrue(media.isBusy, "The refusal did not wait")

        desk.holdsSummary.withLock { $0 = false }
        await media.finished()
        try await until("the finished transcript") { try jobsAtProvider() == [] }
        XCTAssertEqual(try container.history?.document(id: id)?.summary?.contains("They agreed on Monday."), true)
        XCTAssertEqual(removed, [])
    }

    /// A cleanup waits for the transcript at hand, and the others are left to it.
    func testACleanupEndsTheSettlingOfFinishedTranscripts() async throws {
        launchWithoutHistory()
        try putBack()
        await container.pipeline.retryHistorySave()
        let history = try XCTUnwrap(container.history), media = try XCTUnwrap(container.media)
        let asset = try history.saveRecording(samples: [0.1, -0.1], source: .imported)
        var second = try history.createDocument(asset: asset, title: "Second", configuration: .init(engine: .soniox))
        second.stage = .completed; second.remoteJobID = Self.secondJob
        _ = try history.updateDocument(second)
        let handed = Mutex<[String]>([]), gate = Mutex(false)
        media.handsOver = { copies in
            handed.withLock { $0 += copies.map(\.id) }
            while !gate.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
            return true
        }
        container.startHistoryWork()
        try await until("the first transcript") { !handed.withLock { $0.isEmpty } }
        let cleaning = Task { await container.performCleanup(.audio) }
        try await until("the cleanup") { container.cleanup.isRunning }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(removed, [], "It waits")
        gate.withLock { $0 = true }
        await cleaning.value
        XCTAssertEqual(container.cleanup.finishedScope, .audio, container.cleanup.error ?? "")
        XCTAssertEqual(handed.withLock { $0.count }, 1)
        XCTAssertEqual(Set(handed.withLock { $0 } + removed), [Self.job, Self.secondJob])
        XCTAssertEqual(removed.count, 1)
        XCTAssertEqual(try jobsAtProvider(), [])
        XCTAssertNil(container.finishedTranscriptsTask, "What a cleanup cut short can go on")
    }

    func testTheQueueGoesOnWhenHistoryOpens() async throws {
        launchWithoutHistory(seedQueue)
        container.startHistoryWork() // As at launch.
        try await assertNothingStarts("History is closed")
        try putBack()
        await container.pipeline.retryHistorySave()
        try await until("the waiting file") { container.mediaQueue?.job("waiting")?.items.first?.state == .done }
        XCTAssertFalse(exists("TranscriptionResults/old-item.json"))
        XCTAssertNotNil(container.typedCharactersTask)
    }

    /// Asking for a cleanup opens History. Until the person has answered, and until the cleanup has
    /// ended, the queue neither transcribes nor removes anything.
    func testAHistoryOpenedForACleanupStartsNothingBeforeItEnds() async throws {
        launchWithoutHistory(seedQueue)
        container.startHistoryWork()
        try putBack()
        await container.cleanupRequest.ask(.audio, in: container)
        XCTAssertTrue(container.cleanupRequest.isConfirming)
        XCTAssertNotNil(container.mediaQueue)
        XCTAssertNil(container.finishedTranscriptsTask)
        try await assertNothingStarts("The question is on screen")
        // The alert closes itself before its button's action runs.
        container.cleanupRequest.isConfirming = false
        container.navigation.isConfirmingCleanup = false
        try await assertNothingStarts("The answer is on its way")

        var running = false
        container.cleanup.onStep = { _, _ in
            running = true
            XCTAssertEqual(self.transcribed, 0)
            XCTAssertNil(self.container.typedCharactersTask)
        }
        await container.cleanupRequest.confirm(in: container)
        XCTAssertTrue(running)
        XCTAssertEqual(container.cleanup.finishedScope, .audio, container.cleanup.error ?? "")
        XCTAssertEqual(container.mediaQueue?.job("waiting")?.items.map(\.state), [.cancelled])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(transcribed, 0, "Its audio is gone")

        // Nobody wanted the cleanup after all.
        launchWithoutHistory(seedQueue)
        container.startHistoryWork()
        try putBack()
        await container.cleanupRequest.ask(.audio, in: container)
        try await assertNothingStarts("The question is on screen again")
        container.cleanupRequest.cancel(in: container)
        try await until("the waiting file") { container.mediaQueue?.job("waiting")?.items.first?.state == .done }
        try await until("the finished transcript") { try jobsAtProvider() == [] }
    }
}
