import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// A command that waits for something asks again before it saves. Reset may have begun meanwhile, and
/// what is saved then would outlive it or end up in an app that has to be opened again (AD-483).
@MainActor
final class ControlDuringResetTests: ControlTestCase {
    private let config = ASRConfig(kind: .parakeet)
    private var restoreModels: () -> Void = {}

    override func setUp() async throws {
        fixture = IsolatedContainer(downloads: ModelDownloadStore(
            download: { _, _ in XCTFail("A download began during Reset") }, downloadNewer: { _, _, _ in XCTFail("A download began during Reset") }))
        container.settings.commandLineEnabled = true
        restoreModels = TestScratch.useModels(in: container.dataDirectory.appendingPathComponent("Models"))
    }

    override func tearDown() async throws {
        try await super.tearDown()
        restoreModels()
    }

    func testASettingIsNotSaved() async throws {
        let before = container.settings.audioRetention
        let wanted = try XCTUnwrap(AudioRetention.allCases.first { $0 != before && $0.cutoff() != nil })
        await refused("settings set", ["key": "audio.keep", "value": .string(wanted.rawValue), "yes": true])
        XCTAssertEqual(container.settings.audioRetention, before)
    }

    func testASpeechModelIsNotChosen() async throws {
        try SetupMac.install(config)
        container.settings.asr = ASRConfig(kind: .senseVoice)
        await refused("models use", ["model": "sherpa:parakeet"])
        XCTAssertEqual(container.settings.asr.kind, .senseVoice)
    }

    func testAModelIsNotDownloaded() async {
        await refused("models download", ["model": "sherpa:parakeet", "use": true])
        XCTAssertTrue(container.downloads.jobs.isEmpty)
    }

    func testRefinementIsNotChanged() async {
        container.settings.llm = LLMConfig(kind: .openAI, model: "gpt-6-luna")
        let before = container.settings.llm
        await refused("refinement set", ["effort": "low"])
        XCTAssertEqual(container.settings.llm, before)
    }

    func testWordsAreNotImported() async {
        await refused("dictionary import", ["file": "Glyvox\nTypeScript"])
        XCTAssertEqual(container.dictionary.entries, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: container.dataDirectory.appendingPathComponent("dictionary.json").path))
    }

    func testAKeyIsNotSaved() async throws {
        let keychain = container.controlKeychain
        await refused("keys set", ["provider": "llm.openai", "secret": "sk-test-do-not-print"])
        XCTAssertNil(try keychain.read("llm.openai"))
    }

    func testAFileIsNotQueued() async throws {
        try ControlPaths(dataDirectory: container.dataDirectory).prepare()
        container.pipeline.mediaPreflight = { _, _, _ in await Task.detached {}.value }
        let file = container.dataDirectory.appendingPathComponent("one.wav")
        try Data("audio".utf8).write(to: file)
        let staging = ControlStaging(directory: ControlPaths(dataDirectory: container.dataDirectory).staging)
        let input = StagedInput(staged: try staging.add(file), name: "one.wav", output: "one", bytes: 5)
        await refused("transcribe", ["path": [try JSONValue(encoding: input)], "detach": true])
        XCTAssertEqual(container.mediaQueue?.jobs.count ?? 0, 0)
    }

    /// Reset begins as soon as the command waits for the first time: both start here, one after the other.
    private func refused(_ name: String, _ args: [String: JSONValue], file: StaticString = #filePath, line: UInt = #line) async {
        let command = Task { await run(name, args) }
        let reset = Task { await container.performCleanup(.reset) }
        let reply = await command.value
        await reset.value
        XCTAssertEqual(container.cleanup.finishedScope, .reset, container.cleanup.error ?? "", file: file, line: line)
        guard case .failure(let error) = reply else { return XCTFail("\(name) was done during Reset: \(reply)", file: file, line: line) }
        XCTAssertEqual(error.code, .busy, error.message, file: file, line: line)
    }
}
