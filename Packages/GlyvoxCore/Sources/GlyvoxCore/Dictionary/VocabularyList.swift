import Foundation

/// A list of words as a person pastes it or another app exports it (AD-458). The app and the
/// `glyvox` command both read it here.
///
/// A line holds one word, or what is misheard and then what to write, with →, -> or => between
/// them. Spreadsheets put a tab or, in a CSV file, a comma there.
public enum VocabularyList {
    public struct Line: Equatable, Sendable {
        /// What is misheard; empty when the line holds only a word.
        public var heard: String
        /// What to write; empty when nothing follows the arrow.
        public var word: String
        /// The first row of a spreadsheet, which names its columns.
        public var isHeader: Bool

        public init(heard: String = "", word: String, isHeader: Bool = false) {
            (self.heard, self.word, self.isHeader) = (heard, word, isHeader)
        }
    }

    /// The largest file that is read, which is also what a command can send.
    public static let maximumBytes = 1 << 20

    /// JSON is never a list of words: read as one, every line of it would become a word.
    public static func isJSON(_ text: String) -> Bool {
        text.first { !$0.isWhitespace && $0 != "\u{FEFF}" }.map("{[".contains) ?? false
    }

    /// Without `isCSV`, commas separate columns only when every line has exactly two.
    public static func lines(in text: String, isCSV: Bool = false) -> [Line] {
        var characters = Array(text)
        if characters.first == "\u{FEFF}" { characters.removeFirst() }
        let rows = rows(in: characters, isCSV: isCSV)
        guard let first = rows.first else { return [] }

        let names = first.prefix(2).map { $0.lowercased().replacing("_", with: " ") }
        let hasHeader = names.allSatisfy { heardNames.contains($0) || wordNames.contains($0) } && (isCSV || names.count == 2)
        let isReversed = hasHeader && names.count == 2 && wordNames.contains(names[0]) && heardNames.contains(names[1])
        return rows.enumerated().compactMap { index, row in
            var line = line(row)
            if isReversed, !line.heard.isEmpty { swap(&line.heard, &line.word) }
            line.isHeader = index == 0 && hasHeader
            return line.heard.isEmpty && line.word.isEmpty ? nil : line
        }
    }

    // MARK: - Columns

    private static let arrows = ["→", "->", "=>"]
    /// What other apps call the two columns.
    private static let heardNames: Set<String> = [
        "original", "original text", "misheard", "misheard as", "heard", "misspelling", "misspelled", "wrong", "incorrect", "spoken", "phrase",
        "from", "find", "before", "input", "trigger", "聽錯", "聽錯的說法", "原文", "听错", "听错的说法", "聞き間違い", "置換前", "buscar",
    ]
    private static let wordNames: Set<String> = [
        "replacement", "replacement text", "replace with", "replace", "correct", "correction", "corrected", "word", "words", "term", "terms",
        "vocabulary", "spelling", "preferred spelling", "written", "to", "after", "output", "text",
        "正確", "正確的寫法", "正確寫法", "取代為", "詞彙", "字詞", "正确", "正确的写法", "正确写法", "替换为", "词汇", "单词",
        "正しい表記", "置換後", "単語", "reemplazo", "reemplazar con", "palabra",
    ]

    /// Columns after the second say nothing about the word.
    private static func line(_ row: [String]) -> Line {
        guard row.count > 1 else {
            let text = row[0]
            guard let arrow = arrows.compactMap({ text.firstRange(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else { return Line(word: text) }
            return Line(heard: trimmed(text[..<arrow.lowerBound]), word: trimmed(text[arrow.upperBound...]))
        }
        // An empty cell beside a word leaves only the word.
        return row[0].isEmpty || row[1].isEmpty ? Line(word: row[0] + row[1]) : Line(heard: row[0], word: row[1])
    }

    private static func rows(in text: [Character], isCSV: Bool) -> [[String]] {
        if isCSV { return rows(in: text, separatedBy: separator(ofFirstRowIn: text)) }
        if text.contains("\t") { return rows(in: text, separatedBy: "\t") }
        let lines = text.split(whereSeparator: \.isNewline).map { trimmed($0) }.filter { !$0.isEmpty }
        if !lines.contains(where: { line in arrows.contains { line.contains($0) } }) {
            let rows = rows(in: text, separatedBy: ",")
            if rows.allSatisfy({ $0.count == 2 && !$0[0].isEmpty && !$0[1].isEmpty }) { return rows }
        }
        return lines.map { [$0] }
    }

    /// Spreadsheets write semicolons where a comma is the decimal sign.
    private static func separator(ofFirstRowIn text: [Character]) -> Character {
        var found: Set<Character> = [], isQuoted = false
        for character in text {
            if character == "\"" { isQuoted.toggle() }
            if isQuoted { continue }
            if character.isNewline, !found.isEmpty { break }
            if "\t,;".contains(character) { found.insert(character) }
        }
        return ["\t", ","].first(where: found.contains) ?? (found.isEmpty ? "," : ";")
    }

    /// A cell in quotes may hold the separator, a line break and, doubled, a quote.
    private static func rows(in text: [Character], separatedBy separator: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], index = 0, quotesClose = true
        while true {
            if quotesClose, let (cell, end) = quotedCell(in: text, at: index, separatedBy: separator, &quotesClose) {
                row.append(cell)
                index = end
            } else {
                let end = text[index...].firstIndex { $0 == separator || $0.isNewline } ?? text.count
                row.append(trimmed(text[index..<end]))
                index = end
            }
            let isLast = index == text.count
            if isLast || text[index].isNewline {
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                row = []
            }
            if isLast { return rows }
            index += 1
        }
    }

    /// Nil when this cell has no quotes around it. A quote that nothing closes is an ordinary
    /// character, and then no later one is closed either.
    private static func quotedCell(in text: [Character], at start: Int, separatedBy separator: Character, _ quotesClose: inout Bool) -> (String, end: Int)? {
        func skippingSpaces(_ index: Int) -> Int { text[index...].firstIndex { $0 != " " } ?? text.count }
        var index = skippingSpaces(start)
        guard index < text.count, text[index] == "\"" else { return nil }
        index += 1
        var cell: [Character] = []
        while index < text.count {
            if text[index] != "\"" {
                cell.append(text[index])
                index += 1
            } else if index + 1 < text.count, text[index + 1] == "\"" {
                cell.append("\"")
                index += 2
            } else {
                let end = skippingSpaces(index + 1)
                return end == text.count || text[end] == separator || text[end].isNewline ? (trimmed(cell), end) : nil
            }
        }
        quotesClose = false
        return nil
    }

    private static func trimmed(_ text: some Sequence<Character>) -> String { String(text).trimmingCharacters(in: .whitespacesAndNewlines) }
}
