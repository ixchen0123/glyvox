import GlyvoxCore
import Observation
import XCTest

@MainActor
final class TranscriptionQueueSummaryTests: XCTestCase {
    @MainActor @Observable final class Gate { var open = false }

    /// Holds each file's setup until the test lets it go, so nothing is decoded.
    @MainActor private final class Setup {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async { await withCheckedContinuation { waiting.append($0) } }
        func release() { let all = waiting; waiting = []; all.forEach { $0.resume() } }
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            guard Date() < deadline else { XCTFail("Timeout: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testTheCardFollowsTheQueueFromWaitingToCancelled() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let gate = Gate(), setup = Setup()
        let queue = TranscriptionQueue(
            history: try XCTUnwrap(isolated.container.history), directory: isolated.root,
            runner: try XCTUnwrap(isolated.container.media),
            resolve: { _ in await setup.wait(); return MediaRequest(configuration: MediaConfiguration(identifySpeakers: false)) },
            allowed: { gate.open },
            sleep: { if $0 > .seconds(60) { try await Task.sleep(for: $0) } })
        queue.start()
        XCTAssertNil(TranscriptionQueueSummary(queue), "No card without a queue")

        try queue.prepareInputsDirectory()
        func stage(_ name: String) throws -> TranscriptionQueue.Input {
            let file = UUID().uuidString + ".wav"
            try Data([0]).write(to: queue.inputsDirectory.appendingPathComponent(file))
            return .staged(file, name: name, output: "out")
        }
        let options = TranscriptionJobOptions(profileID: RefinementProfile.cleanID)
        try queue.submit([stage("One.m4a"), stage("Two.m4a")], options: options)
        try queue.submit([stage("Three.m4a")], options: options)
        XCTAssertEqual(TranscriptionQueueSummary(queue), .init(title: "One.m4a", phase: .waiting, filesAfter: 2))

        gate.open = true
        try await until("running") { queue.activity != nil }
        let running = try XCTUnwrap(TranscriptionQueueSummary(queue))
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(running.title, "One.m4a")
        XCTAssertEqual(running.filesAfter, 2, "Counts every job's files, without the current one")
        XCTAssertNil(running.secondsRemaining, "No time before the speed is measured")

        gate.open = false
        // The queue sees the closed gate on the main actor before its setup returns.
        for _ in 0..<20 { await Task.yield() }
        setup.release()
        try await until("paused") { queue.activity == nil }
        XCTAssertEqual(TranscriptionQueueSummary(queue), .init(title: "One.m4a", phase: .paused, filesAfter: 2))

        queue.cancelAll()
        XCTAssertNil(TranscriptionQueueSummary(queue))
        XCTAssertEqual(queue.jobs.flatMap(\.items).map(\.state), [.cancelled, .cancelled, .cancelled])
    }

    func testEachFinishedJobOffersItsOwnNextStep() async throws {
        struct Broken: LocalizedError { let errorDescription: String? = "Unreadable" }
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let gate = Gate()
        let queue = TranscriptionQueue(
            history: try XCTUnwrap(isolated.container.history), directory: isolated.root,
            runner: try XCTUnwrap(isolated.container.media),
            resolve: { _ in throw Broken() }, allowed: { gate.open },
            sleep: { if $0 > .seconds(60) { try await Task.sleep(for: $0) } })
        queue.start()
        try queue.prepareInputsDirectory()
        func stage(_ name: String) throws -> TranscriptionQueue.Input {
            let file = UUID().uuidString + ".wav"
            try Data([0]).write(to: queue.inputsDirectory.appendingPathComponent(file))
            return .staged(file, name: name, output: "out")
        }
        let options = TranscriptionJobOptions(profileID: RefinementProfile.cleanID)
        let job = try queue.submit([stage("One.m4a"), stage("Two.m4a"), stage("Three.m4a")], options: options)
        XCTAssertEqual(TranscriptionQueueResult.all(queue.jobs), [], "Waiting files need no answer yet")

        try queue.cancel(jobID: job.id, itemID: job.items[2].id)
        XCTAssertEqual(TranscriptionQueueResult.all(queue.jobs).first?.canRemove, false, "The job still has work")

        gate.open = true
        try await until("failed") { queue.remainingCount == 0 }
        let mixed = try XCTUnwrap(TranscriptionQueueResult.all(queue.jobs).first)
        XCTAssertEqual(mixed.outcome, .failed)
        XCTAssertTrue(mixed.canRetry && mixed.canResume && mixed.canRemove)
        XCTAssertFalse(mixed.holdsOnlyCopy)
        XCTAssertEqual(mixed.details, ["One.m4a: Unreadable", "Two.m4a: Unreadable"])

        // Retry leaves the cancelled file alone; Resume leaves the failed ones.
        gate.open = false
        for _ in 0..<20 { await Task.yield() }
        try queue.retry(jobID: job.id)
        XCTAssertEqual(queue.job(job.id)?.items.map(\.state), [.queued, .queued, .cancelled])
        queue.cancelAll()
        let cancelled = try XCTUnwrap(TranscriptionQueueResult.all(queue.jobs).first)
        XCTAssertEqual(cancelled.outcome, .cancelled)
        XCTAssertFalse(cancelled.canRetry)
        XCTAssertTrue(cancelled.canResume)

        // Cancelled news leaves after a day; nothing needs it any more.
        let later = Date().addingTimeInterval(TranscriptionQueue.retention + 60)
        XCTAssertEqual(TranscriptionQueueResult.all(queue.jobs, now: later), [])
        try queue.remove(jobID: job.id)
        XCTAssertEqual(TranscriptionQueueResult.all(queue.jobs), [])
    }

    func testAFailureStaysUntilAnsweredAndNamesItsReason() async throws {
        struct Broken: LocalizedError { let errorDescription: String? = "Unreadable" }
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let queue = TranscriptionQueue(
            history: try XCTUnwrap(isolated.container.history), directory: isolated.root,
            runner: try XCTUnwrap(isolated.container.media),
            resolve: { _ in throw Broken() }, allowed: { true },
            sleep: { if $0 > .seconds(60) { try await Task.sleep(for: $0) } })
        queue.start()
        try queue.prepareInputsDirectory()
        try Data([0]).write(to: queue.inputsDirectory.appendingPathComponent("one.wav"))
        try queue.submit([.staged("one.wav", name: "One.m4a")], options: TranscriptionJobOptions(profileID: RefinementProfile.cleanID))
        try await until("failed") { queue.remainingCount == 0 }
        let later = Date().addingTimeInterval(TranscriptionQueue.retention * 3)
        let row = try XCTUnwrap(TranscriptionQueueResult.all(queue.jobs, now: later).first)
        XCTAssertEqual([row.title, row.status], ["One.m4a", "Unreadable"])
        XCTAssertEqual(row.details, [], "One line already says it")
        XCTAssertTrue(row.canRetry)
    }

    /// Files that wait for a person show why and offer Continue; a file that can run is shown instead (AD-431).
    func testTheCardSaysWhyFilesWaitAndContinuesThem() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let gate = Gate(), refuses = Gate(), setup = Setup()
        gate.open = true
        refuses.open = true
        let online = ProfileSpeechModel(config: ASRConfig(kind: .groq))
        let queue = TranscriptionQueue(
            history: try XCTUnwrap(isolated.container.history), directory: isolated.root,
            runner: try XCTUnwrap(isolated.container.media),
            resolve: { options in
                if refuses.open, options.speechModel != nil { throw TranscriberError.missingAPIKey("Groq") }
                await setup.wait()
                return MediaRequest(configuration: MediaConfiguration(identifySpeakers: false))
            },
            setup: { TranscriptionSetup(speech: ASRConfig(kind: $0.speechModel == nil ? .parakeet : .groq)) },
            allowed: { gate.open },
            sleep: { if $0 > .seconds(60) { try await Task.sleep(for: $0) } })
        queue.start()
        try queue.prepareInputsDirectory()
        func stage(_ name: String) throws -> TranscriptionQueue.Input {
            let file = UUID().uuidString + ".wav"
            try Data([0]).write(to: queue.inputsDirectory.appendingPathComponent(file))
            return .staged(file, name: name, output: "out")
        }
        let job = try queue.submit([stage("One.m4a"), stage("Two.m4a")],
                                   options: TranscriptionJobOptions(profileID: RefinementProfile.cleanID, speechModel: online))
        try await until("held") { queue.activity == nil && queue.hold(jobID: job.id) != nil }
        let held = try XCTUnwrap(TranscriptionQueueSummary(queue))
        XCTAssertEqual([held.title, held.status], ["One.m4a", nil])
        XCTAssertEqual([held.phase == .held, held.filesAfter == 1], [true, true])
        let hold = try XCTUnwrap(held.hold)
        XCTAssertTrue(hold.needsPerson && hold.canContinue)
        XCTAssertTrue(hold.text.hasSuffix(" Once the key is ready in Models, press Continue."), hold.text)
        XCTAssertFalse(hold.text.hasPrefix("Other files"), hold.text)

        // A file on this Mac runs meanwhile.
        try queue.submit([stage("Here.m4a")], options: TranscriptionJobOptions(profileID: RefinementProfile.cleanID))
        try await until("the local file") { queue.activity != nil }
        let beside = try XCTUnwrap(TranscriptionQueueSummary(queue))
        XCTAssertEqual(beside.title, "Here.m4a")
        XCTAssertTrue(beside.isRunning)
        XCTAssertEqual(beside.hold?.text.hasPrefix("Other files are waiting. "), true)

        refuses.open = false
        XCTAssertEqual(try queue.continueHeld(), 2)
        XCTAssertNil(TranscriptionQueueSummary(queue)?.hold)
        gate.open = false
        for _ in 0..<20 { await Task.yield() }
        setup.release()
        try await until("stopped") { queue.activity == nil }
        queue.cancelAll()
    }

    func testWhatHappensNextDependsOnTheReason() {
        let locale = Locale(identifier: "en_US")
        let time = Date(timeIntervalSinceReferenceDate: 52_320)
        let retrying = TranscriptionQueueSummary.Hold(.preview(.rateLimit, nextTry: time), besideOthers: false, locale: locale)
        XCTAssertFalse(retrying.needsPerson)
        XCTAssertTrue(retrying.canContinue, "Nobody has to wait for the next try")
        XCTAssertTrue(retrying.text.hasSuffix(" Next try at \(ClockTime.time(time, locale: locale))."), retrying.text)
        let full = TranscriptionQueueSummary.Hold(.preview(.diskSpace), besideOthers: false, locale: locale)
        XCTAssertTrue(full.text.hasSuffix(" The files wait until you press Continue."), full.text)
        let offline = TranscriptionQueueSummary.Hold(.preview(.offline), besideOthers: false, locale: locale)
        XCTAssertFalse(offline.needsPerson || offline.canContinue)
        XCTAssertEqual(offline.text, "You’re offline. The files continue by themselves when the connection is back.")
    }

    func testWindowsLeaveAQueuedRecordingToTheQueue() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        let history = try XCTUnwrap(container.history), queue = try XCTUnwrap(container.mediaQueue)
        try MediaPreview.seedMeetings(history)
        let entry = try XCTUnwrap(try history.meetings(limit: 20, offset: 0, query: "").first { $0.asset != nil })
        XCTAssertFalse(container.queueOwns(entry))

        // Nothing suspends between submitting and cancelling, so nothing is decoded.
        queue.start()
        let job = try queue.submit([.recording(id: try XCTUnwrap(entry.asset).id, name: entry.title)],
                                   options: TranscriptionJobOptions(profileID: RefinementProfile.cleanID))
        XCTAssertTrue(container.queueOwns(entry))
        try queue.cancel(jobID: job.id)
        XCTAssertFalse(container.queueOwns(entry))
    }
}
