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
        XCTAssertNotNil(running.startedAt)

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
}
