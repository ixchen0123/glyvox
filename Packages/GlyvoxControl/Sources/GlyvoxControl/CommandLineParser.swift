import Foundation

public enum ProgressStyle: String, Sendable, CaseIterable {
    /// Text on a terminal, nothing otherwise.
    case auto
    case json
    case text
    case none
}

public struct GlobalOptions: Sendable, Equatable {
    public var json = false
    public var progress: ProgressStyle = .auto
    public init() {}
}

public struct ParsedCommand: Sendable, Equatable {
    public var spec: CommandSpec
    /// Typed values by parameter name. Files are still the caller's own paths.
    public var values: [String: JSONValue]
    public var global: GlobalOptions

    public func strings(_ name: String) -> [String] {
        switch values[name] {
        case .string(let value)?: [value]
        case .array(let values)?: values.compactMap(\.stringValue)
        default: []
        }
    }

    public func flag(_ name: String) -> Bool { values[name]?.boolValue ?? false }
}

public enum ParsedInvocation: Sendable, Equatable {
    case command(ParsedCommand)
    /// Help for a command, a group of commands, or everything when empty.
    case help([String], GlobalOptions)
}

/// A usage mistake, with the command it belongs to for `--json` output and help.
public struct UsageError: Error, Equatable, Sendable {
    public var error: ControlError
    public var command: String
    public var global: GlobalOptions
}

public enum CommandLineParser {
    /// Options every command accepts, before or after its name.
    public static let globalOptions = [
        ParameterSpec("json", .flag, "Print one JSON object."),
        ParameterSpec("progress", .choice(ProgressStyle.allCases.map(\.rawValue)), "How progress is written to stderr.",
                      defaultText: "auto"),
        ParameterSpec("help", .flag, "Show help for a command."),
    ]

    public static func parse(_ words: [String]) throws(UsageError) -> ParsedInvocation {
        var global = GlobalOptions()
        var command = ""
        do throws(ControlError) {
            return try parse(words, global: &global, command: &command)
        } catch {
            throw UsageError(error: error, command: command, global: global)
        }
    }

    private static func parse(_ words: [String], global: inout GlobalOptions,
                              command: inout String) throws(ControlError) -> ParsedInvocation {
        var rest: [String] = []
        var help = false
        var index = 0
        var literal = false
        // Global options first: they are valid anywhere, and errors need to know about --json.
        while index < words.count {
            let word = words[index]
            index += 1
            if literal { rest.append(word); continue }
            switch word {
            case "--":
                literal = true
                rest.append(word)
            case "--json": global.json = true
            case "--help", "-h": help = true
            case _ where word == "--progress" || word.hasPrefix("--progress="):
                let value: String
                if word == "--progress" {
                    guard index < words.count else { throw .invalid("--progress needs a value: auto, json, text or none.") }
                    value = words[index]
                    index += 1
                } else {
                    value = String(word.dropFirst("--progress=".count))
                }
                guard let style = ProgressStyle(rawValue: value) else {
                    throw .invalid("--progress takes auto, json, text or none.")
                }
                global.progress = style
            default: rest.append(word)
            }
        }
        if rest.first == "--version" { rest[0] = "version" }
        if rest.first == "help" {
            help = true
            rest.removeFirst()
        }
        let path = Array(rest.prefix { !$0.hasPrefix("-") })
        guard let match = CommandCatalog.match(path) else {
            // A group name alone, such as `glyvox profiles`, shows that group's commands.
            let isGroup = !path.isEmpty && !CommandCatalog.commands(under: path).isEmpty
            if help || rest.isEmpty, path.isEmpty || isGroup { return .help(path, global) }
            if isGroup, path.count == rest.count { return .help(path, global) }
            throw unknownCommand(path)
        }
        let spec = match.spec
        command = spec.id
        if help { return .help(spec.path, global) }
        let values = try parseValues(Array(rest.dropFirst(match.used)), spec: spec)
        return .command(ParsedCommand(spec: spec, values: values, global: global))
    }

    private static func unknownCommand(_ path: [String]) -> ControlError {
        guard let first = path.first else {
            return .invalid("Name a command first. Run “glyvox help” for the list.", next: "glyvox help")
        }
        let group = CommandCatalog.commands(under: [first])
        if !group.isEmpty {
            let name = path.dropFirst().first ?? ""
            let near = closest(to: name, in: group.compactMap { $0.path.dropFirst().first })
            return .invalid("“\(first)” has no command “\(name)”." + (near.map { " Did you mean “\(first) \($0)”?" } ?? ""),
                            next: "glyvox help \(first)")
        }
        let near = closest(to: first, in: Array(Set(CommandCatalog.all.map(\.group))).sorted())
        return .invalid("There is no command “\(first)”." + (near.map { " Did you mean “\($0)”?" } ?? ""),
                        next: "glyvox help")
    }

    private static func parseValues(_ words: [String], spec: CommandSpec) throws(ControlError) -> [String: JSONValue] {
        let secret = spec.flags.contains(.readsSecret)
        var values: [String: JSONValue] = [:]
        var positional: [String] = []
        var index = 0
        var literal = false
        while index < words.count {
            let word = words[index]
            index += 1
            if literal || !word.hasPrefix("-") || word == "-" || Double(word) != nil {
                positional.append(word)
                continue
            }
            if word == "--" { literal = true; continue }
            guard word.hasPrefix("--") else {
                throw .invalid(secret ? "This command takes no such option." : "There is no option “\(word)”.",
                               next: "glyvox help \(spec.id)")
            }
            let body = word.dropFirst(2)
            let name = String(body.prefix { $0 != "=" })
            var inline = body.contains("=") ? String(body[body.index(after: body.firstIndex(of: "=")!)...]) : nil
            var option = spec.options.first { $0.name == name }
            var negated = false
            if option == nil, name.hasPrefix("no-"),
               let toggle = spec.options.first(where: { $0.kind == .toggle && "no-\($0.name)" == name }) {
                option = toggle
                negated = true
            }
            guard let option else {
                if secret { throw keyOnCommandLine(spec) }
                let near = closest(to: name, in: spec.options.map(\.name))
                throw .invalid("“\(spec.id)” has no option “--\(name)”." + (near.map { " Did you mean “--\($0)”?" } ?? ""),
                               next: "glyvox help \(spec.id)")
            }
            if option.kind.takesValue {
                if inline == nil {
                    guard index < words.count else { throw .invalid("--\(name) needs a value.", next: "glyvox help \(spec.id)") }
                    inline = words[index]
                    index += 1
                }
                let value = try convert(inline!, parameter: option, label: "--\(name)")
                if let existing = values[option.name] {
                    guard case .array(let old) = existing, case .array(let new) = value else {
                        throw .invalid("--\(name) was given twice.")
                    }
                    values[option.name] = .array(old + new)
                } else {
                    values[option.name] = value
                }
            } else {
                guard inline == nil else { throw .invalid("--\(name) takes no value.") }
                guard values[option.name] == nil else { throw .invalid("--\(option.name) was given twice.") }
                values[option.name] = .bool(!negated)
            }
        }
        try assign(positional, to: spec, values: &values)
        // Two ways to give the same thing, such as --text and --text-file, would hide one of them.
        for (_, group) in Dictionary(grouping: spec.parameters.filter { values[$0.name] != nil }, by: \.key)
        where group.count > 1 {
            throw .invalid("Give only one of \(group.map { "--\($0.name)" }.joined(separator: " and ")).")
        }
        for parameter in spec.parameters where parameter.required && values[parameter.name] == nil && !parameter.readsStdin {
            let isOption = spec.options.contains(parameter)
            throw .invalid("“\(spec.id)” needs \(isOption ? "--\(parameter.name)" : "<\(parameter.name)>").",
                           next: "glyvox help \(spec.id)")
        }
        return values
    }

    private static func assign(_ words: [String], to spec: CommandSpec,
                               values: inout [String: JSONValue]) throws(ControlError) {
        var remaining = words[...]
        for argument in spec.arguments where !remaining.isEmpty {
            if argument.repeats {
                var list: [JSONValue] = []
                for word in remaining { list.append(try convert(word, parameter: argument, label: "<\(argument.name)>")) }
                values[argument.name] = .array(list)
                remaining = []
            } else {
                values[argument.name] = try convert(remaining.removeFirst(), parameter: argument, label: "<\(argument.name)>")
            }
        }
        guard remaining.isEmpty else {
            if spec.flags.contains(.readsSecret) { throw keyOnCommandLine(spec) }
            throw .invalid("“\(spec.id)” takes no argument “\(remaining.first!.prefix(60))”. Quote text that contains spaces.",
                           next: "glyvox help \(spec.id)")
        }
    }

    private static func keyOnCommandLine(_ spec: CommandSpec) -> ControlError {
        .invalid("A key is never accepted on the command line, where other programs can read it. Send it through stdin. If you just typed a real key, replace it.",
                 next: "glyvox \(spec.id) <provider> < key.txt")
    }

    /// Checks one word against its parameter. The app repeats the same checks on what it receives.
    static func convert(_ word: String, parameter: ParameterSpec, label: String) throws(ControlError) -> JSONValue {
        switch parameter.kind {
        case .integer:
            guard let value = Int(word) else { throw .invalid("\(label) needs a whole number.") }
            return try CommandValidator.check(.int(value), parameter: parameter, label: label)
        case .number:
            guard let value = Double(word), value.isFinite else { throw .invalid("\(label) needs a number.") }
            return try CommandValidator.check(.double(value), parameter: parameter, label: label)
        case .list:
            let items = word.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return try CommandValidator.check(.strings(items), parameter: parameter, label: label)
        case .flag, .toggle:
            throw .invalid("\(label) takes no value.")
        default:
            return try CommandValidator.check(.string(word), parameter: parameter, label: label)
        }
    }

    /// A near miss within two edits, for “Did you mean”.
    static func closest(to word: String, in candidates: [String]) -> String? {
        guard word.count > 1 else { return nil }
        let scored = candidates.map { ($0, distance(word, $0)) }.filter { $0.1 <= max(1, min(2, word.count / 3)) }
        return scored.min { $0.1 < $1.1 }?.0
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in a.indices {
            var previous = row[0]
            row[0] = i + 1
            for j in b.indices {
                let current = row[j + 1]
                row[j + 1] = min(previous + (a[i] == b[j] ? 0 : 1), current + 1, row[j] + 1)
                previous = current
            }
        }
        return row[b.count]
    }
}

/// The checks both ends share. The tool runs them for good messages; the app runs them
/// because a request can come from any program of the same user.
public enum CommandValidator {
    public static func check(_ value: JSONValue, parameter: ParameterSpec, label: String) throws(ControlError) -> JSONValue {
        func string() throws(ControlError) -> String {
            guard let text = value.stringValue else { throw .invalid("\(label) needs text.") }
            guard text.count <= ControlProtocol.maximumTextCharacters else {
                throw .invalid("\(label) is longer than \(ControlProtocol.maximumTextCharacters) characters.")
            }
            return text
        }
        switch parameter.kind {
        case .string, .path, .outputFile, .outputFolder:
            let text = try string()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .invalid("\(label) is empty.") }
            guard !text.contains("\0") else { throw .invalid("\(label) contains an invalid character.") }
            return .string(text)
        case .text:
            return .string(try string())
        case .textFile:
            // A whole exported file; the request's own limit bounds it.
            guard value.stringValue != nil else { throw .invalid("\(label) needs text.") }
            return value
        case .integer(let range):
            guard let number = value.intValue else { throw .invalid("\(label) needs a whole number.") }
            if let range, !range.contains(number) {
                throw .invalid("\(label) must be between \(range.lowerBound) and \(range.upperBound).")
            }
            return .int(number)
        case .number(let range):
            guard let number = value.doubleValue else { throw .invalid("\(label) needs a number.") }
            if let range, !range.contains(number) {
                throw .invalid("\(label) must be between \(range.lowerBound.formatted(.number.locale(Locale(identifier: "en_US")))) and \(range.upperBound.formatted(.number.locale(Locale(identifier: "en_US")))).")
            }
            return .double(number)
        case .flag, .toggle:
            guard value.boolValue != nil else { throw .invalid("\(label) is either true or false.") }
            return value
        case .choice(let choices):
            let text = try string()
            guard choices.contains(text) else { throw .invalid("\(label) takes \(sentence(choices)).") }
            return .string(text)
        case .list(let choices):
            guard let items = value.stringsValue, !items.isEmpty else { throw .invalid("\(label) needs at least one value.") }
            if !choices.isEmpty, items.contains(where: { !choices.contains($0) }) {
                throw .invalid("\(label) takes \(sentence(choices)), separated by commas.")
            }
            var seen = Set<String>()
            return .strings(items.filter { seen.insert($0).inserted })
        case .date:
            let text = try string()
            guard ControlDate.parse(text) != nil else {
                throw .invalid("\(label) needs a date such as 2026-01-31 or 2026-01-31T09:00:00Z.")
            }
            return .string(text)
        case .inputFiles:
            // A path in the tool, a staged file in the app.
            if value.stringValue != nil || (try? value.decode(StagedInput.self)) != nil { return value }
            throw .invalid("\(label) needs a file.")
        }
    }

    /// Validates what the app received, keyed by `ParameterSpec.key`. Unknown keys are
    /// refused: an option the app does not know must not be dropped silently.
    public static func validate(_ args: [String: JSONValue], for spec: CommandSpec) throws(ControlError) -> [String: JSONValue] {
        var checked: [String: JSONValue] = [:]
        let parameters = spec.parameters.filter { !$0.clientOnly }
        for (key, value) in args where value != .null {
            if key == secretKey, spec.flags.contains(.readsSecret) {
                checked[key] = try checkSecret(value)
                continue
            }
            guard let parameter = parameters.first(where: { $0.key == key }) else {
                throw .invalid("“\(spec.id)” has no argument “\(key.prefix(60))”.")
            }
            if parameter.repeats || parameter.kind == .inputFiles {
                guard let items = value.arrayValue else { throw .invalid("<\(key)> needs a list.") }
                var list: [JSONValue] = []
                for item in items { list.append(try check(item, parameter: parameter, label: key)) }
                checked[key] = .array(list)
            } else {
                checked[key] = try check(value, parameter: parameter, label: key)
            }
        }
        for parameter in parameters where parameter.required && checked[parameter.key] == nil {
            throw .invalid("“\(spec.id)” needs \(parameter.key).")
        }
        if spec.flags.contains(.readsSecret), checked[secretKey] == nil { _ = try checkSecret(.null) }
        return checked
    }

    /// The argument a `readsSecret` command carries. It is never logged, echoed or returned.
    public static let secretKey = "secret"

    static func checkSecret(_ value: JSONValue) throws(ControlError) -> JSONValue {
        guard let secret = value.stringValue, !secret.isEmpty else {
            throw .invalid("No key arrived on stdin.", next: "glyvox keys set <provider> < key.txt")
        }
        guard secret.count <= 4_096, !secret.contains(where: \.isWhitespace) else {
            throw .invalid("That does not look like one key.")
        }
        return .string(secret)
    }

    static func sentence(_ choices: [String]) -> String {
        guard choices.count > 1, let last = choices.last else { return choices.first ?? "" }
        return choices.dropLast().joined(separator: ", ") + " or " + last
    }
}

public enum ControlDate {
    /// A date alone means midnight in the Mac's time zone.
    public static func parse(_ text: String, timeZone: TimeZone = .current) -> Date? {
        if let date = try? Date(text, strategy: .iso8601) { return date }
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
    }
}
