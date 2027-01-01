import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// The `glyvox` command's side of the app: the rules every command passes through, and
/// the socket it arrives on.
@MainActor
final class ControlServerTests: ControlTestCase {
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

        container.settings.commandLineRecordingEnabled = true
        container.pipeline.hasPersonLeft = { true }
        for command in ["dictate start", "record start"] {
            refusal = await error(command)
            XCTAssertEqual(refusal?.code, .userAway, command)
        }
        container.settings.commandLineRecordingEnabled = false

        container.settings.commandLineEnabled = false
        refusal = await error("status")
        XCTAssertEqual(refusal?.code, .cliDisabled)
        XCTAssertEqual(refusal?.next, ControlTarget.settingsPage)
    }

    func testDestructiveCommandsPreviewUntilConfirmed() async throws {
        let made = container.profiles.add(RefinementProfile(name: "Scratch", instructions: "x"))
        container.settings.profileHotkeys = [ProfileHotkey(profileID: made.id)]
        defer { container.settings.profileHotkeys = [] }
        let refusal = await error("profiles delete", ["profile": ["scratch"]])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        let preview = refusal?.details["preview"]?["removed"]
        XCTAssertEqual(preview?.arrayValue?.count, 1)
        XCTAssertEqual(preview?[0]?["shortcuts"], 1)
        XCTAssertEqual(preview?[0]?["wasActive"], .bool(container.profiles.activeProfileID == made.id))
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

    /// One connection too many hears why, and that nothing ran, instead of a lost connection (AD-359).
    func testTooManyConnectionsAreToldToWait() throws {
        let sessions = ControlSessions()
        let ends = try (0..<ControlProtocol.maximumConnections).map { _ in try ControlConnection.pair() }
        for end in ends { sessions.serve(end.1) { _, _, _ in .result(ControlResult()) } }
        defer { sessions.close(ControlError(.appUnavailable, "Done.")) }
        XCTAssertEqual(sessions.count, ControlProtocol.maximumConnections)
        func refusal() throws -> ControlError? {
            let (near, far) = try ControlConnection.pair()
            sessions.serve(far) { _, _, _ in XCTFail("Not served"); return .result(ControlResult()) }
            do { _ = try ControlClient(connection: near).perform(command: "status", args: [:], version: "test") { _ in }; return nil } catch { return error }
        }
        let full = try refusal()
        XCTAssertEqual(full?.code, .busy)
        XCTAssertNil(full?.details["mayHaveRun"])
        // Turned off or quitting is another matter than being full.
        sessions.close(ControlError(.appUnavailable, "Done."))
        XCTAssertEqual(try refusal()?.code, .appUnavailable)
    }

    /// A suspended tool, or one whose output nobody takes, fills its connection. Commands report from the
    /// main thread, and turning commands off or quitting answers from there.
    func testAToolThatStopsReadingHoldsUpNothing() throws {
        let sessions = ControlSessions()
        let (near, far) = try ControlConnection.pair()
        near.setReadTimeout(30)
        defer { near.finish() }
        func request(_ id: String) throws { try near.send(ControlLine.encode(ControlRequest(id: id, command: "status"))) }
        func answer() throws -> (events: [String], last: ControlReply) {
            var events: [String] = []
            while true {
                let line = try XCTUnwrap(near.readLine(maximumBytes: ControlProtocol.maximumReplyBytes))
                let reply = try ControlLine.decode(ControlReplyLine.self, from: line).reply
                guard case .event(let event) = reply else { return (events, reply) }
                events.append(event.message ?? "")
            }
        }
        let reported = [expectation(description: "first command"), expectation(description: "second command")]
        let text = String(repeating: "a", count: 1_000)
        sessions.serve(far) { request, _, report in
            for step in 0..<1_000 { report(.progress("\(step) \(text)")) }
            reported[request.id == "first" ? 0 : 1].fulfill()
            if request.id == "second" { try? await Task.sleep(for: .seconds(600)) }
            return .result(ControlResult(["done": true]))
        }

        try request("first")
        wait(for: [reported[0]], timeout: 8)
        // Once it reads again, it learns the newest state and the result, and no line is cut off.
        let first = try answer()
        XCTAssertEqual(first.last, .result(ControlResult(["done": true])))
        XCTAssertEqual(first.events.first, "0 \(text)")
        XCTAssertEqual(first.events.last, "999 \(text)")
        XCTAssertLessThan(first.events.count, 1_000, "What waits for the tool has a limit")

        try request("second")
        wait(for: [reported[1]], timeout: 8)
        let closed = expectation(description: "closed")
        Thread.detachNewThread {
            sessions.close(ControlError(.appUnavailable, "Glyvox is quitting."))
            closed.fulfill()
        }
        wait(for: [closed], timeout: 8)
        guard case .failure(let error) = try answer().last else { return XCTFail("No reason given") }
        XCTAssertEqual(error.code, .appUnavailable)
        XCTAssertEqual(error.details[ControlError.mayHaveRun], true)
        XCTAssertNil(try near.readLine(maximumBytes: 10), "The connection ends after the reason")
    }

    /// The tool drops a longer line, and could only say that the connection was lost (AD-359).
    func testAnAnswerThatIsTooLargeSaysSo() throws {
        let sessions = ControlSessions(maximumReplyBytes: 2_000)
        defer { sessions.close(ControlError(.appUnavailable, "Done.")) }
        func ask(_ length: Int) throws(ControlError) -> ControlResult {
            guard let (near, far) = try? ControlConnection.pair() else { throw ControlError(.internal, "pair") }
            sessions.serve(far) { _, _, _ in .result(ControlResult(["text": .string(String(repeating: "a", count: length))])) }
            return try ControlClient(connection: near).perform(command: "history export", args: [:], version: "test") { _ in }
        }
        XCTAssertEqual(try ask(1_000).data["text"]?.stringValue?.count, 1_000)
        XCTAssertThrowsError(try ask(3_000)) { error in
            XCTAssertEqual((error as? ControlError)?.code, .unsupported)
            XCTAssertNil((error as? ControlError)?.details["mayHaveRun"])
        }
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
        _ = try await data("profiles edit", ["profile": "Notes", "review": true])
        for extra: [String: JSONValue] in [[:], ["name": "Notes again"]] {
            let copy = try await data("profiles duplicate", extra.merging(["profile": "Notes"]) { $1 })["profile"]?.objectValue
            XCTAssertEqual(copy?["sendTo"], "copy")
            XCTAssertEqual(copy?["review"], false, "A copy starts without review, as in the app")
        }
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
        fixture = IsolatedContainer(microphoneAllowed: false, accessibility: .none)
        container.settings.commandLineEnabled = true
        let status = try await data("status")
        XCTAssertEqual(status["ready"], false)
        XCTAssertEqual(status["permissions"], ["microphone": "denied", "accessibility": "denied"])
        let doctor = try await data("doctor")
        XCTAssertEqual(doctor["ok"], false)
        let problems = (doctor["checks"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["state"] == "problem" }
        XCTAssertTrue(problems.contains { $0["id"] == "microphone" })
        XCTAssertTrue(problems.allSatisfy { $0["next"]?.stringValue?.isEmpty == false })

        // Access to only some apps is a problem of its own, with the page this macOS shows.
        fixture.tearDown()
        fixture = IsolatedContainer(accessibility: .someApps)
        container.settings.commandLineEnabled = true
        container.settings.outputDestination = .cursor
        let partial = try await data("status")
        XCTAssertEqual(partial["permissions"], ["microphone": "granted", "accessibility": "partial"])
        let checks = (try await data("doctor")["checks"]?.arrayValue ?? []).compactMap(\.objectValue)
        let output = try XCTUnwrap(checks.first { $0["id"] == "output" })
        XCTAssertEqual(output["state"], "warning")
        XCTAssertEqual(output["message"], "Text can be inserted only in the apps macOS lets Glyvox control.")
        XCTAssertEqual(output["next"], .string(AccessibilityPage.current.path))
    }

    /// The interface says Apple 智能 in Simplified Chinese; commands keep the names scripts already read (AD-463).
    func testCommandsKeepOneNameForAnEngine() async throws {
        container.settings.llm.select(.appleIntelligence)
        try await EngineNameWord.$language.withValue("zh-Hans") {
            XCTAssertEqual(container.settings.llm.displayName, "Apple 智能")
            let status = try await data("status")
            XCTAssertEqual(status["refinement"]?.objectValue?["provider"], "appleIntelligence")
            XCTAssertEqual(status["refinement"]?.objectValue?["name"], "Apple Intelligence")
            let shown = try await data("refinement show")
            XCTAssertEqual(shown["name"], "Apple Intelligence")
            let providers = (try await data("refinement providers")["providers"]?.arrayValue ?? []).compactMap(\.objectValue)
            XCTAssertEqual(providers.first { $0["id"] == "appleIntelligence" }?["name"], "Apple Intelligence")
            let checks = (try await data("doctor")["checks"]?.arrayValue ?? []).compactMap(\.objectValue)
            let refinement = try XCTUnwrap(checks.first { $0["id"] == "refinement" })
            XCTAssertEqual(refinement["message"]?.stringValue?.hasPrefix("Apple Intelligence is "), true, "\(refinement)")

            container.settings.llm.select(.claudeCode)
            container.settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "", model: "")
            XCTAssertEqual(container.settings.asr.displayName, "自定义服务器")
            let unnamed = try await data("status")
            XCTAssertEqual(unnamed["refinement"]?.objectValue?["name"], "Claude Code · Default model")
            XCTAssertEqual(unnamed["speech"]?.objectValue?["name"], "Custom server")
            XCTAssertEqual(try SpeechModelResolver(container).resolve("custom/whisper").config.fixedName, "whisper · Custom server")
        }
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
