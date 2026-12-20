import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// The `glyvox` command's side of the app: the rules every command passes through, and
/// the socket it arrives on.
@MainActor
final class ControlServerTests: XCTestCase {
    private var fixture: IsolatedContainer!
    private var container: AppContainer { fixture.container }

    override func setUp() async throws {
        fixture = IsolatedContainer()
        container.settings.commandLineEnabled = true
    }

    override func tearDown() async throws {
        container.controlServer.stop()
        fixture.tearDown()
        fixture = nil
    }

    private func run(_ command: String, _ args: [String: JSONValue] = [:],
                     client: Int = ControlProtocol.version) async -> ControlReply {
        let request = ControlRequest(v: client, command: command, args: args)
        let staging = ControlStaging(directory: ControlPaths(dataDirectory: container.dataDirectory).staging)
        return await ControlRouter(container: container, staging: staging)
            .perform(request, cancellation: ControlCancellation()) { _ in }
    }

    private func data(_ command: String, _ args: [String: JSONValue] = [:]) async throws -> [String: JSONValue] {
        switch await run(command, args) {
        case .result(let result): return result.data
        case .failure(let error): throw error
        case .event: throw ControlError(.internal, "An event is not a reply.")
        }
    }

    private func error(_ command: String, _ args: [String: JSONValue] = [:],
                       client: Int = ControlProtocol.version) async -> ControlError? {
        if case .failure(let error) = await run(command, args, client: client) { error } else { nil }
    }

    // MARK: Rules

    func testEveryCatalogCommandHasAHandlerOrIsPending() {
        let handled = Set(ControlRouter.handlers.keys)
        XCTAssertEqual(handled.intersection(ControlRouter.pending), [])
        XCTAssertEqual(handled.union(ControlRouter.pending), Set(CommandCatalog.appCommands.map(\.id)))
    }

    func testRequestsTheAppMustRefuse() async {
        var refusal = await error("status", client: ControlProtocol.version + 1)
        XCTAssertEqual(refusal?.code, .versionMismatch)
        XCTAssertEqual(refusal?.details["app"], .int(ControlProtocol.version))
        refusal = await error("no such command")
        XCTAssertEqual(refusal?.code, .unsupported)
        // The tool answers these itself.
        refusal = await error("install")
        XCTAssertEqual(refusal?.code, .unsupported)
        refusal = await error("profiles list", ["surprise": "x"])
        XCTAssertEqual(refusal?.code, .invalidArgument)

        XCTAssertFalse(container.settings.commandLineRecordingEnabled)
        refusal = await error("dictate start")
        XCTAssertTrue([.recordingDisabled, .unsupported].contains(refusal?.code))

        container.settings.commandLineEnabled = false
        refusal = await error("status")
        XCTAssertEqual(refusal?.code, .cliDisabled)
        XCTAssertEqual(refusal?.next, ControlTarget.settingsPage)
    }

    func testDestructiveCommandsPreviewUntilConfirmed() async throws {
        let made = container.profiles.add(RefinementProfile(name: "Scratch", instructions: "x"))
        let refusal = await error("profiles delete", ["profile": ["scratch"]])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        XCTAssertEqual(refusal?.details["preview"]?.objectValue?["removed"]?.arrayValue?.count, 1)
        _ = try await data("profiles delete", ["profile": ["scratch"], "dry-run": true])
        XCTAssertTrue(container.profiles.profiles.contains { $0.id == made.id })
        _ = try await data("profiles delete", ["profile": ["scratch"], "yes": true])
        XCTAssertFalse(container.profiles.profiles.contains { $0.id == made.id })
    }

    // MARK: Socket

    private func connect() throws -> ControlClient {
        try ControlClient(connection: ControlConnection.connect(to: ControlPaths(dataDirectory: container.dataDirectory).socket.path))
    }

    private func status(over client: ControlClient) async throws -> ControlResult {
        try await Task.detached { try client.perform(command: "status", args: [:], version: "test") { _ in } }.value
    }

    func testListensOnlyWhileTheSwitchIsOn() async throws {
        container.settings.commandLineEnabled = false
        container.controlServer.start()
        XCTAssertFalse(container.controlServer.isListening)
        XCTAssertThrowsError(try connect())

        container.settings.commandLineEnabled = true
        try await waitUntil { self.container.controlServer.isListening }
        let result = try await status(over: connect())
        XCTAssertEqual(result.data["activity"], "idle")
        XCTAssertEqual(result.data["recordingAllowed"], false)

        container.settings.commandLineEnabled = false
        try await waitUntil { !self.container.controlServer.isListening }
        XCTAssertThrowsError(try connect())
    }

    func testStartingRemovesWhatAnEarlierCopyStaged() throws {
        let paths = ControlPaths(dataDirectory: container.dataDirectory)
        try paths.prepare()
        let file = fixture.root.appendingPathComponent("a.wav")
        try Data("a".utf8).write(to: file)
        let staging = ControlStaging(directory: paths.staging)
        let name = try staging.add(file)
        container.controlServer.start()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.staging.appendingPathComponent(name).path))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    // MARK: Profiles

    func testProfilesFromCreationToDeletion() async throws {
        let clean = container.profiles.activeProfileID
        var profile = try await data("profiles create", [
            "name": "Release notes", "instructions": "Short bullets.", "send-to": "file", "file": "/tmp/{date}.md", "use": true,
        ])["profile"]?.objectValue
        XCTAssertEqual(profile?["instructions"], "Short bullets.")
        XCTAssertEqual(profile?["file"], "/tmp/{date}.md")
        XCTAssertEqual(profile?["active"], true)
        XCTAssertNotEqual(container.profiles.activeProfileID, clean)

        // What is left out stays.
        profile = try await data("profiles edit", ["profile": "release NOTES", "refine": false, "send-to": "copy"])["profile"]?.objectValue
        XCTAssertEqual(profile?["refine"], false)
        XCTAssertEqual(profile?["instructions"], "Short bullets.")
        XCTAssertEqual(profile?["sendTo"], "copy")
        XCTAssertNil(profile?["file"]?.stringValue)

        let duplicate = await error("profiles create", ["name": "Clean"])
        XCTAssertEqual(duplicate?.code, .invalidArgument)
        let noFile = await error("profiles edit", ["profile": "Clean", "send-to": "file"])
        XCTAssertEqual(noFile?.code, .invalidArgument)
        let nothing = await error("profiles edit", ["profile": "Clean"])
        XCTAssertEqual(nothing?.code, .invalidArgument)
        let unknown = await error("profiles use", ["profile": "Nobody"])
        XCTAssertEqual(unknown?.code, .notFound)
        XCTAssertEqual(unknown?.next, "glyvox profiles list")

        _ = try await data("profiles rename", ["profile": "Release notes", "name": "Notes"])
        let copy = try await data("profiles duplicate", ["profile": "Notes"])["profile"]?.objectValue
        XCTAssertEqual(copy?["sendTo"], "copy")
        let builtIn = await error("profiles delete", ["profile": ["Notes", "Clean"], "yes": true])
        XCTAssertEqual(builtIn?.code, .invalidArgument)
        // Nothing was removed, because one name did not fit.
        XCTAssertTrue(container.profiles.profiles.contains { $0.name == "Notes" })
    }

    func testResetRestoresABuiltInProfile() async throws {
        _ = try await data("profiles edit", ["profile": "Clean", "instructions": "Mine."])
        var outcome = try await data("profiles reset", ["profile": "Clean", "yes": true])
        XCTAssertEqual(outcome["changed"], true)
        XCTAssertTrue(container.profiles.isDefault(container.profiles.activeProfile))
        outcome = try await data("profiles reset", ["profile": "Clean", "yes": true])
        XCTAssertEqual(outcome["changed"], false)
    }

    func testExportedProfilesComeBackTheSame() async throws {
        _ = try await data("profiles create", ["name": "Notes", "instructions": "Short.", "speech-model": "soniox/stt-async-v5",
                                               "send-to": "copy", "review": true])
        guard case .result(let exported) = await run("profiles export"), let text = exported.artifacts.first?.text else {
            return XCTFail("Nothing exported")
        }
        let before = container.profiles.profiles
        // Importing what is already there changes nothing.
        var actions = try await imported(text, "error")
        XCTAssertEqual(Set(actions), ["skipped"])
        XCTAssertEqual(container.profiles.profiles, before)

        _ = try await data("profiles edit", ["profile": "Notes", "instructions": "Changed."])
        let refused = await error("profiles import", ["file": .string(text)])
        XCTAssertEqual(refused?.code, .invalidArgument)
        actions = try await imported(text, "rename")
        XCTAssertEqual(actions.filter { $0 == "renamed" }.count, 1)
        XCTAssertTrue(container.profiles.profiles.contains { $0.name == "Notes 2" && $0.instructions == "Short." })
        _ = try await imported(text, "replace")
        XCTAssertEqual(container.profiles.profiles.first { $0.name == "Notes" }, before.first { $0.name == "Notes" })
        let garbage = await error("profiles import", ["file": "{}"])
        XCTAssertEqual(garbage?.code, .invalidArgument)
    }

    private func imported(_ text: String, _ conflict: String) async throws -> [String] {
        try await data("profiles import", ["file": .string(text), "on-conflict": .string(conflict)])["imported"]?
            .arrayValue?.compactMap { $0.objectValue?["action"]?.stringValue } ?? []
    }

    // MARK: Status

    func testStatusAndDoctorNameWhatToFix() async throws {
        fixture.tearDown()
        fixture = IsolatedContainer(microphoneAllowed: false, accessibilityAllowed: false)
        container.settings.commandLineEnabled = true
        let status = try await data("status")
        XCTAssertEqual(status["ready"], false)
        XCTAssertEqual(status["permissions"], ["microphone": "denied", "accessibility": "denied"])
        let doctor = try await data("doctor")
        XCTAssertEqual(doctor["ok"], false)
        let problems = (doctor["checks"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["state"] == "problem" }
        XCTAssertTrue(problems.contains { $0["id"] == "microphone" })
        XCTAssertTrue(problems.allSatisfy { $0["next"]?.stringValue?.isEmpty == false })
    }

    func testEverySpeechModelIDLeadsBackToItsModel() throws {
        let resolver = SpeechModelResolver(container)
        let ids = resolver.choices.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        for choice in resolver.choices {
            XCTAssertEqual(SpeechModelResolver.id(of: choice.config), choice.id)
            XCTAssertEqual(try resolver.resolve(choice.id).id, choice.id)
        }
    }
}
