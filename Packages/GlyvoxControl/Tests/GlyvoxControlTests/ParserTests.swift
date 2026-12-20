import Foundation
import XCTest
@testable import GlyvoxControl

final class ParserTests: XCTestCase {
    private func command(_ words: String...) throws -> ParsedCommand {
        guard case .command(let parsed) = try CommandLineParser.parse(words) else {
            throw ControlError.invalid("help")
        }
        return parsed
    }

    private func failure(_ words: String...) -> UsageError? {
        do { _ = try CommandLineParser.parse(words); return nil } catch { return error }
    }

    func testTypesListsAndGlobalOptions() throws {
        let parsed = try command("--json", "transcribe", "a.mp3", "b.mp3", "--format=txt,srt", "--format", "vtt",
                                 "--no-refine", "--detach", "--progress", "json")
        XCTAssertEqual(parsed.values["path"], ["a.mp3", "b.mp3"])
        XCTAssertEqual(parsed.values["format"], ["txt", "srt", "vtt"])
        XCTAssertEqual(parsed.values["refine"], false)
        XCTAssertEqual(parsed.values["detach"], true)
        XCTAssertTrue(parsed.global.json)
        XCTAssertEqual(parsed.global.progress, .json)
        XCTAssertEqual(try command("refinement", "set", "--timeout", "12.5").values["timeout"], 12.5)
        XCTAssertEqual(try command("history", "list", "--limit", "5").values["limit"], 5)
    }

    func testDoubleDashAndStdinMarkersAreArguments() throws {
        XCTAssertEqual(try command("refine", "--", "--json").values["text"], "--json")
        XCTAssertEqual(try command("profiles", "import", "-").values["file"], "-")
        XCTAssertEqual(try command("settings", "set", "output.delay", "-5").values["value"], "-5")
    }

    func testUsageErrorsNameTheProblem() {
        XCTAssertEqual(failure("profile", "list")?.error.message, "There is no command “profile”. Did you mean “profiles”?")
        XCTAssertEqual(failure("profiles", "lst")?.error.next, "glyvox help profiles")
        XCTAssertTrue(failure("models", "list", "--instaled")?.error.message.contains("--installed") ?? false)
        XCTAssertEqual(failure("profiles", "show")?.error.message, "“profiles show” needs <profile>.")
        XCTAssertEqual(failure("--json", "open", "nowhere")?.global.json, true)
        XCTAssertEqual(failure("open", "nowhere")?.command, "open")
        XCTAssertNotNil(failure("history", "list", "--limit", "0"))
        XCTAssertNotNil(failure("history", "list", "--since", "yesterday"))
        XCTAssertNotNil(failure("transcribe", "a.mp3", "--format", "docx"))
        XCTAssertNotNil(failure("profiles", "create", "A", "--instructions", "x", "--instructions-file", "y"))
        XCTAssertNotNil(failure("profiles", "use", "A", "B"))
        XCTAssertEqual(failure("open", "nowhere")?.error.code.exitCode, .usage)
    }

    func testAKeyOnTheCommandLineIsRefusedWithoutRepeatingIt() {
        for words in [["keys", "set", "openai", "sk-hidden"], ["keys", "set", "openai", "--key", "sk-hidden"],
                      ["keys", "set", "openai", "--sk-hidden"], ["keys", "set", "openai", "-sk-hidden"]] {
            do {
                _ = try CommandLineParser.parse(words)
                XCTFail("accepted \(words)")
            } catch {
                XCTAssertEqual(error.error.code, .invalidArgument)
                XCTAssertFalse(error.error.message.contains("hidden"))
            }
        }
    }

    func testHelpForEverythingGroupsAndCommands() throws {
        XCTAssertEqual(try CommandLineParser.parse([]), .help([], GlobalOptions()))
        XCTAssertEqual(try CommandLineParser.parse(["profiles"]), .help(["profiles"], GlobalOptions()))
        XCTAssertEqual(try CommandLineParser.parse(["help", "profiles", "edit"]), .help(["profiles", "edit"], GlobalOptions()))
        XCTAssertEqual(try CommandLineParser.parse(["profiles", "edit", "--help"]), .help(["profiles", "edit"], GlobalOptions()))
        XCTAssertEqual(try command("--version").spec.id, "version")
        for spec in CommandCatalog.all {
            let text = HelpText.text(for: spec.path)
            XCTAssertTrue(text.contains(spec.usage))
            for parameter in spec.options { XCTAssertTrue(text.contains(parameter.name), "\(spec.id) \(parameter.name)") }
        }
        let overview = HelpText.text(for: [])
        for spec in CommandCatalog.all { XCTAssertTrue(overview.contains(spec.id)) }
    }

    func testTheAppRefusesWhatTheToolWouldNotSend() throws {
        let spec = try XCTUnwrap(CommandCatalog.command("profiles create"))
        let checked = try CommandValidator.validate(["name": "A", "refine": false, "instructions": .null], for: spec)
        XCTAssertEqual(checked, ["name": "A", "refine": false])
        XCTAssertThrowsError(try CommandValidator.validate(["name": "A", "surprise": 1], for: spec))
        XCTAssertThrowsError(try CommandValidator.validate([:], for: spec))
        XCTAssertThrowsError(try CommandValidator.validate(["name": 4], for: spec))
        let long = String(repeating: "a", count: ControlProtocol.maximumTextCharacters + 1)
        XCTAssertThrowsError(try CommandValidator.validate(["name": "A", "instructions": .string(long)], for: spec))
        let transcribe = try XCTUnwrap(CommandCatalog.command("transcribe"))
        let staged = try JSONValue(encoding: StagedInput(staged: "x", name: "a.mp3", output: "a", bytes: 1))
        XCTAssertNoThrow(try CommandValidator.validate(["path": [staged]], for: transcribe))
        XCTAssertThrowsError(try CommandValidator.validate(["path": [staged], "output-dir": "/tmp"], for: transcribe))
        let keys = try XCTUnwrap(CommandCatalog.command("keys set"))
        XCTAssertThrowsError(try CommandValidator.validate(["provider": "openai"], for: keys))
        XCTAssertNoThrow(try CommandValidator.validate(["provider": "openai", "secret": "abc"], for: keys))
        XCTAssertThrowsError(try CommandValidator.validate(["name": "A", "secret": "abc"], for: spec))
    }

    func testDates() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Taipei"))
        XCTAssertEqual(ControlDate.parse("2026-01-31", timeZone: zone), ControlDate.parse("2026-01-30T16:00:00Z"))
        XCTAssertNotNil(ControlDate.parse("2026-01-31T09:00:00.250Z"))
        XCTAssertNil(ControlDate.parse("31/01/2026"))
    }
}
