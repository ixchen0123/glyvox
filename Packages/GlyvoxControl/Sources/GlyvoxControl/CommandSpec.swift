import Foundation

/// How one argument or option is written, checked and sent.
public enum ParameterKind: Sendable, Equatable {
    case string
    /// Up to `ControlProtocol.maximumTextCharacters` characters.
    case text
    case integer(ClosedRange<Int>?)
    case number(ClosedRange<Double>?)
    /// Present or absent: `--detach`.
    case flag
    /// `--name` or `--no-name`; leaving it out keeps the current or default choice.
    case toggle
    case choice([String])
    /// Comma separated, and the option may repeat. Empty choices accept any word.
    case list([String])
    /// An ISO 8601 date (`2026-01-31`) or date and time.
    case date
    /// A path the app stores but the tool never opens; sent as an absolute path.
    case path
    /// Files (and folders) the tool stages for the app. Sent as `StagedInput` objects.
    case inputFiles
    /// A file the tool reads, or `-` for stdin, and sends as text.
    case textFile
    /// Where the tool writes the single result. Never sent.
    case outputFile
    /// The folder the tool writes results into. Never sent.
    case outputFolder

    /// Handled by the tool alone; the app never sees the value.
    public var staysInClient: Bool {
        switch self {
        case .outputFile, .outputFolder: true
        default: false
        }
    }

    /// Whether the option stands alone, without a value after it.
    public var takesValue: Bool {
        switch self {
        case .flag, .toggle: false
        default: true
        }
    }

    public var typeName: String {
        switch self {
        case .string: "string"
        case .text: "text"
        case .integer: "integer"
        case .number: "number"
        case .flag: "flag"
        case .toggle: "toggle"
        case .choice: "choice"
        case .list: "list"
        case .date: "date"
        case .path: "path"
        case .inputFiles: "input-file"
        case .textFile: "text-file"
        case .outputFile: "output-file"
        case .outputFolder: "output-folder"
        }
    }
}

public struct ParameterSpec: Sendable, Equatable {
    public var name: String
    public var kind: ParameterKind
    public var summary: String
    public var required: Bool
    /// The last argument may take several values; an option may repeat.
    public var repeats: Bool
    public var defaultText: String?
    /// The key sent to the app when it differs from `name`, so `--text-file` fills `text`.
    public var fills: String?
    /// Only the tool uses it, such as `--overwrite`.
    public var clientOnly: Bool
    /// A missing argument is read from stdin.
    public var readsStdin: Bool

    public init(_ name: String, _ kind: ParameterKind = .string, _ summary: String, required: Bool = false,
                repeats: Bool = false, defaultText: String? = nil, fills: String? = nil, clientOnly: Bool = false,
                readsStdin: Bool = false) {
        self.name = name
        self.kind = kind
        self.summary = summary
        self.required = required
        self.repeats = repeats
        self.defaultText = defaultText
        self.fills = fills
        self.clientOnly = clientOnly || kind.staysInClient
        self.readsStdin = readsStdin
    }

    public var key: String { fills ?? name }
}

public struct CommandFlags: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Removes something; needs `--yes`, and `--dry-run` reports it.
    public static let destructive = CommandFlags(rawValue: 1 << 0)
    /// Needs the second switch, Allow starting recordings.
    public static let usesMicrophone = CommandFlags(rawValue: 1 << 1)
    /// May send progress events before its result.
    public static let streams = CommandFlags(rawValue: 1 << 2)
    /// Ends in a confirmation only a person can give, in the app.
    public static let confirmInApp = CommandFlags(rawValue: 1 << 3)
    /// Runs inside the tool, without the app and regardless of the switch.
    public static let local = CommandFlags(rawValue: 1 << 4)
    /// Reads a secret from stdin. Nothing typed on its command line is echoed back.
    public static let readsSecret = CommandFlags(rawValue: 1 << 5)

    public var names: [String] {
        [(CommandFlags.destructive, "destructive"), (.usesMicrophone, "usesMicrophone"), (.streams, "streams"),
         (.confirmInApp, "confirmInApp"), (.local, "local"), (.readsSecret, "readsSecret")]
            .filter { contains($0.0) }.map(\.1)
    }
}

public struct CommandSpec: Sendable, Equatable, Identifiable {
    public var path: [String]
    public var summary: String
    public var arguments: [ParameterSpec]
    public var options: [ParameterSpec]
    /// What `data` holds, in one line, such as `profiles[]: id, name, active`.
    public var result: String
    public var flags: CommandFlags
    /// What a person should know before using it.
    public var notes: String?
    public var examples: [String]

    public init(_ path: String, _ summary: String, arguments: [ParameterSpec] = [], options: [ParameterSpec] = [],
                result: String, flags: CommandFlags = [], notes: String? = nil, examples: [String] = []) {
        self.path = path.split(separator: " ").map(String.init)
        self.summary = summary
        self.arguments = arguments
        self.options = options
        self.result = result
        self.flags = flags
        self.notes = notes
        self.examples = examples
        if flags.contains(.destructive) {
            self.options += [
                ParameterSpec("yes", .flag, "Confirm the removal."),
                ParameterSpec("dry-run", .flag, "Report what would be removed and change nothing."),
            ]
        }
    }

    /// The protocol's `command`, such as `profiles list`.
    public var id: String { path.joined(separator: " ") }
    public var group: String { path[0] }
    public var parameters: [ParameterSpec] { arguments + options }

    public var usage: String {
        var words = ["glyvox"] + path
        for argument in arguments {
            let name = "<\(argument.name)>" + (argument.repeats ? "…" : "")
            words.append(argument.required ? name : "[\(name)]")
        }
        if !options.isEmpty { words.append("[options]") }
        return words.joined(separator: " ")
    }
}

/// An input file after the tool staged it.
public struct StagedInput: Codable, Equatable, Sendable {
    /// The name in the staging folder. The app accepts nothing else.
    public var staged: String
    /// The file's own name, for titles.
    public var name: String
    /// The relative name without an extension that results of this file are written as.
    public var output: String
    public var bytes: Int

    public init(staged: String, name: String, output: String, bytes: Int) {
        self.staged = staged
        self.name = name
        self.output = output
        self.bytes = bytes
    }
}
