import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// Reset deletes the models and quitting ends the app, so no model may begin to load once either has
/// unloaded them. A command loads models on its own, and nothing else ends it (AD-480).
@MainActor
final class ResetPendingLoadTests: ControlTestCase {
    private let loads = ModelGate(), speech = ModelGate(), memory = ModelSequenceMemory()
    private let config = ASRConfig(kind: .parakeet)
    private var restoreModels: () -> Void = {}

    override func setUp() async throws {
        let loads = loads, speech = speech, memory = memory
        fixture = IsolatedContainer(makeFactory: { status in
            EngineFactory(status: status, credentialReader: { _ in nil }, transcriberBuilder: { config in
                let engine = ModelSequenceEngine(config, loads: loads, speech: speech,
                                                 isStubborn: { memory.isStubborn.load(ordering: .sequentiallyConsistent) }, pause: { nil })
                memory.engines.withLock { $0.append(engine) }
                return engine
            })
        })
        container.settings.commandLineEnabled = true
        container.settings.asr = config
        // Where the app keeps them, so Reset deletes them.
        restoreModels = TestScratch.useModels(in: container.dataDirectory.appendingPathComponent("Models"))
        try SetupMac.install(config)
    }

    override func tearDown() async throws {
        memory.isStubborn.store(false, ordering: .sequentiallyConsistent)
        for _ in 0..<loads.count { loads.answer(false) }
        try await super.tearDown()
        restoreModels()
    }

    /// The fault itself: the command went on together with Reset and opened the model it was deleting.
    func testAModelIsNotLoadedAgainWhileResetDeletesIt() async throws {
        let command = try await commandBehindAStoppedLoad()
        let reset = Task { await container.performCleanup(.reset) }
        try await wait("Reset to unload the models") { container.cleanup.completedSteps.contains("cloudCopies") }
        loads.answer(true)
        await reset.value
        XCTAssertEqual(container.cleanup.finishedScope, .reset)
        XCTAssertFalse(LocalModels.isInstalled(config))
        assertNothingLoadedAgain()
        for _ in 0..<loads.count { loads.answer(true) }
        try await wait("the command") { command.reply != nil }
        assertNothingLoadedAgain()
    }

    func testResetEndsACommandThatWaitsForAStoppedLoad() async throws {
        let command = try await commandBehindAStoppedLoad()
        let reset = Task { await container.performCleanup(.reset) }
        try await wait("the command to end before the stopped load does") { command.reply != nil }
        XCTAssertEqual(loads.count, 1, "The stopped load still reads its files")
        XCTAssertTrue(LocalModels.isInstalled(config), "Reset waits for the stopped load before it deletes the files")

        loads.answer(true)
        await reset.value
        XCTAssertNil(container.cleanup.error)
        XCTAssertEqual(container.cleanup.finishedScope, .reset)
        assertNothingLoadedAgain()
        guard case .failure(let error) = command.reply else { return XCTFail("\(String(describing: command.reply))") }
        XCTAssertEqual(error.code, .busy)
        XCTAssertTrue(error.message.contains("being reset"), error.message)
    }

    /// Nothing may wait for a load that nobody needs any more, and Reset gives up after 30 seconds.
    func testResetEndsTheLoadOfACommand() async throws {
        let command = self.command()
        try await wait("the load") { loads.count == 1 }
        let reset = Task { await container.performCleanup(.reset) }
        try await wait("the command") { command.reply != nil }
        await reset.value
        XCTAssertEqual(container.cleanup.finishedScope, .reset)
        assertNothingLoadedAgain()
    }

    func testQuittingEndsACommandThatWaitsForAStoppedLoad() async throws {
        let command = try await commandBehindAStoppedLoad()
        let quit = Task { await container.finishShutdown() }
        try await wait("the command to end before the stopped load does") { command.reply != nil }
        loads.answer(true)
        _ = await quit.value
        assertNothingLoadedAgain()
    }

    func testACommandSaysThatADictationNeededAnotherModel() async throws {
        let command = try await commandBehindAStoppedLoad()
        let pin = await container.factory.pinForSession("another-model", recordingSeconds: 60)
        container.models.setDictationBusy(true)
        loads.answer(true)
        try await wait("the command") { command.reply != nil }
        await container.factory.releaseSessionPin(pin)
        assertNothingLoadedAgain()
        guard case .failure(let error) = command.reply else { return XCTFail("\(String(describing: command.reply))") }
        XCTAssertEqual(error.code, .busy)
        XCTAssertTrue(error.message.contains("a dictation with another model began"), error.message)
    }

    // MARK: -

    private final class Command { var reply: ControlReply? }

    private func command() -> Command {
        let command = Command()
        Task { command.reply = await run("models load", ["model": "sherpa:parakeet"]) }
        return command
    }

    /// The model was chosen and left again while it loaded, and its native code goes on.
    private func commandBehindAStoppedLoad() async throws -> Command {
        memory.isStubborn.store(true, ordering: .sequentiallyConsistent)
        container.models.loadSpeechModel()
        try await wait("the first load") { loads.count == 1 }
        container.models.unloadSpeechModels()
        try await wait("the load to be given up") { container.engineStatus.isRetiring(config.engineID) }
        memory.isStubborn.store(false, ordering: .sequentiallyConsistent)
        let command = command()
        try await wait("the command to wait") { await container.factory.pendingRequests.waiting == 1 }
        return command
    }

    private func assertNothingLoadedAgain(file: StaticString = #filePath, line: UInt = #line) {
        let engines = memory.engines.withLock { $0 }
        XCTAssertEqual(engines.count, 1, "The model was opened again", file: file, line: line)
        XCTAssertEqual(engines.filter { $0.current != .empty }.count, 0, "A model is in memory", file: file, line: line)
        XCTAssertEqual(loads.count, 0, "A model loads", file: file, line: line)
    }

    private func wait(_ what: String, _ condition: () async -> Bool) async throws {
        struct TimedOut: Error { let what: String }
        let deadline = ContinuousClock.now + .seconds(10)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw TimedOut(what: what) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}
