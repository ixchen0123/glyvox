import Foundation
import XCTest
@testable import GlyvoxControl

final class CatalogTests: XCTestCase {
    /// docs/cli.md's Commands table. A command leaves or joins the public contract only here.
    private static let documented: [String: [String]] = [
        "": ["status", "doctor", "version", "commands", "stats", "open", "install", "transcribe", "refine", "permissions"],
        "updates": ["status", "check", "set"],
        "skill": ["install", "path", "print"],
        "jobs": ["list", "show", "wait", "cancel", "resume", "retry", "export", "remove"],
        "profiles": ["list", "show", "create", "duplicate", "rename", "edit", "use", "reset", "delete", "export", "import"],
        "rules": ["list", "add", "set", "remove", "enable", "disable"],
        "prompts": ["show", "set", "reset"],
        "dictionary": ["list", "add", "edit", "remove", "export", "import"],
        "history": ["list", "search", "show", "export", "retranscribe", "delete", "audio"],
        "transcripts": ["list", "show", "export", "transcribe", "summarize", "speakers", "rename", "edit", "delete", "audio"],
        "transcripts speaker-names": ["list", "forget"],
        "models": ["list", "show", "download", "cancel", "delete", "load", "unload", "use", "pin", "unpin", "test"],
        "refinement": ["show", "providers", "models", "set", "test", "off", "load", "unload"],
        "keys": ["list", "set", "remove"],
        "dictate": ["start", "stop", "cancel", "last"],
        "dictate recordings": ["list", "retry", "discard"],
        "record": ["start", "stop", "status", "sources", "drafts", "recover"],
        "settings": ["list", "get", "set", "reset", "describe"],
        "microphones": ["list", "use"],
        "cleanup": ["preview", "request"],
        "experiments": ["list", "set"],
    ]

    func testCatalogHasExactlyTheDocumentedCommands() {
        let expected = Set(Self.documented.flatMap { group, names in names.map { group.isEmpty ? $0 : "\(group) \($0)" } })
        XCTAssertEqual(Set(CommandCatalog.all.map(\.id)), expected)
        XCTAssertEqual(CommandCatalog.all.count, expected.count, "a command is listed twice")
    }

    func testEveryCommandFollowsTheRules() {
        let reserved = Set(CommandLineParser.globalOptions.map(\.name))
        for spec in CommandCatalog.all {
            let id = spec.id
            XCTAssertTrue(spec.summary.hasSuffix("."), id)
            XCTAssertFalse(spec.result.isEmpty, id)
            let names = spec.parameters.map(\.name)
            XCTAssertEqual(Set(names).count, names.count, "\(id) repeats a name")
            XCTAssertTrue(reserved.isDisjoint(with: names), "\(id) shadows a global option")
            for parameter in spec.parameters {
                XCTAssertTrue(parameter.summary.hasSuffix("."), "\(id) \(parameter.name)")
                XCTAssertNotNil(parameter.name.wholeMatch(of: /[a-z]+(-[a-z]+)*/), "\(id) \(parameter.name)")
                XCTAssertFalse(parameter.name.hasPrefix("no-"), "\(id) \(parameter.name)")
                // A key must never have a place on the command line.
                XCTAssertFalse(["key", "api-key", "token", "secret", "password"].contains(parameter.name) && spec.group != "settings",
                               "\(id) \(parameter.name)")
                if let target = parameter.fills {
                    XCTAssertTrue(spec.parameters.contains { $0.name == target }, "\(id) \(parameter.name)")
                }
            }
            for argument in spec.arguments.dropLast() { XCTAssertFalse(argument.repeats, "\(id) \(argument.name)") }
            let optional = spec.arguments.drop { $0.required }
            XCTAssertTrue(optional.allSatisfy { !$0.required }, "\(id) has a required argument after an optional one")
            // Settings decide by value: only a shorter audio retention deletes anything.
            XCTAssertEqual(spec.flags.contains(.destructive) || ["settings set", "settings reset"].contains(id),
                           names.contains("yes") && names.contains("dry-run"), id)
            XCTAssertLessThanOrEqual(spec.parameters.filter(\.readsStdin).count, 1, id)
            let folder = spec.parameters.contains { $0.kind == .outputFolder || $0.kind == .outputFile }
            XCTAssertEqual(folder, names.contains("overwrite"), "\(id) writes files without --overwrite")
        }
        // Removing and deleting always ask.
        for spec in CommandCatalog.all where ["remove", "delete"].contains(spec.path.last!) {
            XCTAssertTrue(spec.flags.contains(.destructive), spec.id)
        }
        XCTAssertEqual(CommandCatalog.all.filter { $0.flags.contains(.usesMicrophone) }.map(\.id), ["dictate start", "record start"])
        XCTAssertEqual(CommandCatalog.all.filter { $0.flags.contains(.confirmInApp) }.map(\.id), ["cleanup request"])
        XCTAssertEqual(CommandCatalog.all.filter { $0.flags.contains(.readsSecret) }.map(\.id), ["keys set"])
    }

    func testExamplesParse() throws {
        for spec in CommandCatalog.all {
            for example in spec.examples {
                let words = Self.words(example)
                let start = try XCTUnwrap(words.firstIndex(of: "glyvox"), example)
                let rest = words[(start + 1)...].prefix { $0 != "<" && $0 != "|" }
                guard case .command(let parsed) = try CommandLineParser.parse(Array(rest)) else {
                    XCTFail(example)
                    continue
                }
                XCTAssertEqual(parsed.spec.id, spec.id, example)
            }
        }
    }

    func testJSONDescribesArgumentsAndFlags() throws {
        let value = CommandCatalog.json(try XCTUnwrap(CommandCatalog.command("profiles delete")))
        XCTAssertEqual(value["command"], "profiles delete")
        XCTAssertEqual(value["flags"], ["destructive"])
        XCTAssertEqual(value["arguments"]?[0]?["repeats"], true)
        let options = value["options"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(options, ["--yes", "--dry-run"])
        let create = CommandCatalog.json(try XCTUnwrap(CommandCatalog.command("profiles create")))
        let refine = create["options"]?.arrayValue?.first { $0["name"] == "--refine" }
        XCTAssertEqual(refine?["negated"], "--no-refine")
    }

    /// Splits like a shell, for quoted examples.
    private static func words(_ line: String) -> [String] {
        var words: [String] = [], word = "", quote: Character?, started = false
        for character in line {
            if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character == " " {
                if started || !word.isEmpty { words.append(word) }
                word = ""
                started = false
            } else { word.append(character) }
        }
        return started || !word.isEmpty ? words + [word] : words
    }

    func testSettingsFollowTheRules() {
        let keys = SettingsCatalog.all.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
        for spec in SettingsCatalog.all {
            XCTAssertNotNil(spec.key.wholeMatch(of: /[a-z]+(-[a-z]+)*\.[a-z]+(-[a-z]+)*/), spec.key)
            XCTAssertTrue(spec.summary.hasSuffix("."), spec.key)
            guard let standard = spec.defaultValue else { continue }
            switch spec.kind {
            case .boolean: XCTAssertNotNil(standard.boolValue, spec.key)
            case .choice(let values): XCTAssertTrue(values.contains(standard.stringValue ?? ""), spec.key)
            case .integer(let range): XCTAssertTrue(range.contains(standard.intValue ?? .min), spec.key)
            case .number(let range): XCTAssertTrue(range.contains(standard.doubleValue ?? -1), spec.key)
            case .shortcut(let optional): XCTAssertEqual(standard == .null, optional, spec.key)
            case .profile: XCTAssertEqual(standard, .null, spec.key)
            case .text, .language: XCTAssertNotNil(standard.stringValue, spec.key)
            }
        }
        XCTAssertEqual(SettingsCatalog.all.filter { !$0.writable }.map(\.key), ["command-line.enabled", "command-line.recording"])
    }
}
