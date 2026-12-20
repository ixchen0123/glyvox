import Foundation

public enum HelpText {
    public static func text(for path: [String], width: Int = 100) -> String {
        if let spec = CommandCatalog.command(path.joined(separator: " ")) { return command(spec, width: width) }
        return path.isEmpty ? overview(width: width) : group(path, width: width)
    }

    static func overview(width: Int) -> String {
        var lines = ["Control Glyvox from the command line.", "", "Usage: glyvox <command> [options]", ""]
        for section in CommandCatalog.sections {
            lines.append(section.title)
            lines += table(section.commands.map { ($0.id, $0.summary) }, width: width)
            lines.append("")
        }
        lines.append("Options for every command")
        lines += table(CommandLineParser.globalOptions.map { (label($0), $0.summary) }, width: width)
        lines += ["", "Run “glyvox help <command>” for a command's arguments, or “glyvox commands --json” for all of them.",
                  "Commands need Settings > Command line and AI agents > Allow command-line control."]
        return lines.joined(separator: "\n")
    }

    static func group(_ path: [String], width: Int) -> String {
        var lines = ["Usage: glyvox \(path.joined(separator: " ")) <command> [options]", ""]
        lines += table(CommandCatalog.commands(under: path).map { ($0.id, $0.summary) }, width: width)
        return lines.joined(separator: "\n")
    }

    static func command(_ spec: CommandSpec, width: Int) -> String {
        var lines = [spec.summary, "", "Usage: \(spec.usage)"]
        if !spec.arguments.isEmpty {
            lines += ["", "Arguments"] + table(spec.arguments.map { ("<\($0.name)>", describe($0)) }, width: width)
        }
        lines += ["", "Options"]
            + table((spec.options + CommandLineParser.globalOptions).map { (label($0), describe($0)) }, width: width)
        var notes: [String] = []
        if let text = spec.notes { notes.append(text) }
        if spec.flags.contains(.destructive) { notes.append("Nothing is removed without --yes.") }
        if spec.flags.contains(.usesMicrophone) { notes.append("Needs Settings > Command line and AI agents > Allow starting recordings.") }
        if !notes.isEmpty { lines += [""] + notes.flatMap { wrap($0, width: width) } }
        if !spec.examples.isEmpty { lines += ["", "Examples"] + spec.examples.map { "  \($0)" } }
        lines += ["", "JSON data: \(spec.result)"]
        return lines.joined(separator: "\n")
    }

    static func label(_ parameter: ParameterSpec) -> String {
        switch parameter.kind {
        case .flag: "--\(parameter.name)"
        case .toggle: "--[no-]\(parameter.name)"
        case .choice(let choices) where choices.count <= 4: "--\(parameter.name) <\(choices.joined(separator: "|"))>"
        default: "--\(parameter.name) <\(parameter.kind.typeName)>"
        }
    }

    static func describe(_ parameter: ParameterSpec) -> String {
        var text = parameter.summary
        switch parameter.kind {
        case .choice(let choices) where choices.count > 4, .list(let choices) where !choices.isEmpty:
            text += " One of: \(choices.joined(separator: ", "))."
        case .integer(let range?): text += " \(range.lowerBound) to \(range.upperBound)."
        default: break
        }
        if parameter.required { text += " Required." }
        if let value = parameter.defaultText { text += " Default: \(value)." }
        if parameter.readsStdin { text += " Read from stdin when left out." }
        return text
    }

    static func table(_ rows: [(String, String)], width: Int) -> [String] {
        let column = min(rows.map(\.0.count).max() ?? 0, 34)
        return rows.flatMap { name, text -> [String] in
            let wrapped = wrap(text, width: max(30, width - column - 4))
            let indent = String(repeating: " ", count: column + 4)
            let padded = "  " + name.padding(toLength: max(column, name.count), withPad: " ", startingAt: 0)
            if name.count > column { return [padded] + wrapped.map { indent + $0 } }
            return [padded + "  " + (wrapped.first ?? "")] + wrapped.dropFirst().map { indent + $0 }
        }
    }

    static func wrap(_ text: String, width: Int) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.split(separator: " ") {
            if !line.isEmpty, line.count + word.count + 1 > width {
                lines.append(line)
                line = ""
            }
            line += (line.isEmpty ? "" : " ") + word
        }
        return line.isEmpty ? lines : lines + [line]
    }
}
