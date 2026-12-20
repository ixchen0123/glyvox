import Foundation

/// Plain text for people when a command gives no text of its own: keys first, then tables.
public enum HumanOutput {
    private static let first = ["id", "name", "title", "term", "key", "state", "value"]

    public static func text(_ data: [String: JSONValue]) -> String {
        // A single object, such as `{"profile": {…}}`, reads better without its wrapper.
        if data.count == 1, let only = data.first?.value.objectValue { return text(only) }
        let keys = ordered(data.keys)
        var blocks: [String] = []
        let scalars = keys.filter { isScalar(data[$0]!) }
        if !scalars.isEmpty {
            blocks.append(scalars.map { "\(label($0)): \(scalar(data[$0]!))" }.joined(separator: "\n"))
        }
        for key in keys where !isScalar(data[key]!) {
            switch data[key]! {
            case .array(let items) where items.isEmpty: blocks.append("\(label(key)): none")
            case .array(let items):
                let rows = items.compactMap(\.objectValue)
                blocks.append((data.count == 1 ? "" : label(key) + "\n")
                    + (rows.count == items.count ? table(rows) : items.map { scalar($0) }.joined(separator: "\n")))
            case .object(let object): blocks.append(label(key) + "\n" + indent(text(object)))
            default: break
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    static func table(_ rows: [[String: JSONValue]]) -> String {
        let keys = ordered(Set(rows.flatMap(\.keys))).filter { key in
            rows.allSatisfy { $0[key].map(isScalar) ?? true } && rows.contains { ($0[key] ?? .null) != .null }
        }
        let cells = rows.map { row in keys.map { key in clip(scalar(row[key] ?? .null)) } }
        let header = keys.map { label($0) }
        let widths = keys.indices.map { column in ([header] + cells).map { columns($0[column]) }.max() ?? 0 }
        return ([header] + cells).map { row in
            row.indices.map { $0 == row.count - 1 ? row[$0] : row[$0] + String(repeating: " ", count: widths[$0] - columns(row[$0])) }
                .joined(separator: "  ").trimmingCharacters(in: CharacterSet(charactersIn: " "))
        }.joined(separator: "\n")
    }

    private static func ordered(_ keys: some Sequence<String>) -> [String] {
        keys.sorted { (first.firstIndex(of: $0) ?? first.count, $0) < (first.firstIndex(of: $1) ?? first.count, $1) }
    }

    private static func isScalar(_ value: JSONValue) -> Bool {
        switch value {
        case .array(let items): !items.isEmpty && items.allSatisfy { $0.stringValue != nil } && items.count <= 6
        case .object: false
        default: true
        }
    }

    static func scalar(_ value: JSONValue) -> String {
        switch value {
        case .null: "-"
        case .bool(let value): value ? "yes" : "no"
        case .int(let value): String(value)
        case .double(let value): value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(format: "%.2f", value)
        case .string(let value): value
        case .array(let values): values.map(scalar).joined(separator: ", ")
        case .object: value.text()
        }
    }

    /// `speechModel` becomes `speech model`.
    static func label(_ key: String) -> String {
        key.reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) }
    }

    private static func clip(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 60 ? line.prefix(59) + "…" : line
    }

    /// Terminal columns: East Asian characters take two.
    private static func columns(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { total, scalar in
            switch scalar.value {
            case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0x1F300...0x1FAFF:
                total + 2
            default: total + (scalar.properties.generalCategory == .nonspacingMark ? 0 : 1)
            }
        }
    }

    private static func indent(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n")
    }
}
