import Foundation

/// Every command, once. Parsing, help, `glyvox commands --json`, the app's handler
/// coverage test and the skill's reference all come from here.
public enum CommandCatalog {
    public static let sections: [(title: String, commands: [CommandSpec])] = [
        ("General", general),
        ("Transcribe", transcription),
        ("Profiles and prompts", profiles),
        ("Dictionary", dictionary),
        ("History and transcripts", library),
        ("Models and providers", models),
        ("Recording", recording),
        ("Settings", settings),
    ]

    public static let all: [CommandSpec] = sections.flatMap(\.commands)

    private static let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    public static func command(_ id: String) -> CommandSpec? { byID[id] }

    /// Commands the app answers; the rest run inside the tool.
    public static var appCommands: [CommandSpec] { all.filter { !$0.flags.contains(.local) } }

    public static func commands(under prefix: [String]) -> [CommandSpec] {
        all.filter { $0.path.starts(with: prefix) }
    }

    /// The longest command the words start with, and how many words it used.
    public static func match(_ words: [String]) -> (spec: CommandSpec, used: Int)? {
        for count in stride(from: min(words.count, 3), to: 0, by: -1) {
            if let spec = byID[words.prefix(count).joined(separator: " ")] { return (spec, count) }
        }
        return nil
    }

    public static func json(_ spec: CommandSpec) -> JSONValue {
        func describe(_ parameter: ParameterSpec, isOption: Bool) -> JSONValue {
            var value: [String: JSONValue] = [
                "name": .string(isOption ? "--\(parameter.name)" : parameter.name),
                "type": .string(parameter.kind.typeName),
                "summary": .string(parameter.summary),
                "required": .bool(parameter.required),
            ]
            if parameter.repeats { value["repeats"] = true }
            if let text = parameter.defaultText { value["default"] = .string(text) }
            if parameter.readsStdin { value["stdin"] = true }
            switch parameter.kind {
            case .choice(let choices), .list(let choices):
                if !choices.isEmpty { value["choices"] = .strings(choices) }
            case .integer(let range?):
                value["minimum"] = .int(range.lowerBound)
                value["maximum"] = .int(range.upperBound)
            case .number(let range?):
                value["minimum"] = .number(range.lowerBound)
                value["maximum"] = .number(range.upperBound)
            case .toggle:
                value["negated"] = .string("--no-\(parameter.name)")
            default: break
            }
            return .object(value)
        }
        var value: [String: JSONValue] = [
            "command": .string(spec.id),
            "usage": .string(spec.usage),
            "summary": .string(spec.summary),
            "arguments": .array(spec.arguments.map { describe($0, isOption: false) }),
            "options": .array(spec.options.map { describe($0, isOption: true) }),
            "result": .string(spec.result),
            "flags": .strings(spec.flags.names),
        ]
        if let notes = spec.notes { value["notes"] = .string(notes) }
        if !spec.examples.isEmpty { value["examples"] = .strings(spec.examples) }
        return .object(value)
    }
}

/// Parameters several commands share, so they read and behave the same everywhere.
enum Shared {
    static let formats = ["txt", "json", "srt", "vtt"]
    static let confirmation = [
        ParameterSpec("yes", .flag, "Confirm the removal."),
        ParameterSpec("dry-run", .flag, "Report what would be removed and change nothing."),
    ]

    static let profile = ParameterSpec("profile", .string, "Profile name or ID. The active profile is left alone.",
                                       defaultText: "the active profile")
    static let model = ParameterSpec("model", .string, "Speech model ID or name, for this run only.",
                                     defaultText: "the profile's speech model")
    static let language = ParameterSpec("language", .string, "Speech language code, or auto, for this run only.",
                                        defaultText: "the saved speech language")
    static let refine = ParameterSpec("refine", .toggle, "Refine the text, or keep the raw transcript.",
                                      defaultText: "the profile's choice")
    static let timestamps = ParameterSpec("timestamps", .flag, "Add times to plain text.")
    static let speakers = ParameterSpec("speakers", .flag, "Tell speakers apart.")
    static let format = ParameterSpec("format", .list(formats), "Result formats.", defaultText: "txt")
    static let outputFolder = ParameterSpec("output-dir", .outputFolder, "Write one file per input and format here.")
    static let overwrite = ParameterSpec("overwrite", .flag, "Replace files that already exist.", clientOnly: true)
    static let detach = ParameterSpec("detach", .flag, "Return the job ID at once instead of waiting.")
    static let limit = ParameterSpec("limit", .integer(1...1000), "Most entries to return.", defaultText: "50")
    static let offset = ParameterSpec("offset", .integer(0...10_000_000), "Entries to skip.", defaultText: "0")

    static func output(_ summary: String) -> ParameterSpec {
        ParameterSpec("output", .outputFile, summary, defaultText: "stdout")
    }

    static func item(_ name: String, _ summary: String, repeats: Bool = false) -> ParameterSpec {
        ParameterSpec(name, .string, summary, required: true, repeats: repeats)
    }
}
