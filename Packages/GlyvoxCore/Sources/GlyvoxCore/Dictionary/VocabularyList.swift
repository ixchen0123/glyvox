import Foundation

/// A list of words as a person pastes it or another app exports it (AD-458). The app and the
/// `glyvox` command both read it here.
///
/// A line holds one word, or what is misheard and then what to write, with →, -> or => between
/// them. Spreadsheets put a tab or, in a CSV file, a comma there. A replacement made by mistake
/// changes ordinary speech from then on, so a line that could be something else stays one word.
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

    /// What a file holds, up to one byte more than is allowed; nil when it cannot be read. On a thread of
    /// its own: a network drive that does not answer would keep one of the few that Swift shares (AD-332).
    public static func data(in file: URL) async -> Data? {
        await withTaskExecutorPreference(BlockingWorkQueue(label: "com.ixchen.glyvox.word-list")) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            // Nothing at all at the end of an empty file.
            do { return try handle.read(upToCount: maximumBytes + 1) ?? Data() } catch { return nil }
        }
    }

    /// JSON is never a list of words: read as one, every line of it would become a word.
    public static func isJSON(_ text: String) -> Bool {
        text.first { !$0.isWhitespace && $0 != "\u{FEFF}" }.map("{[".contains) ?? false
    }

    /// Without `isCSV`, commas separate columns only in several lines with exactly two each, and none
    /// followed by a space: "Chen, Felix" and "Portland, OR" are not misheard.
    public static func lines(in text: String, isCSV: Bool = false) -> [Line] {
        var characters = Array(text)
        if characters.first == "\u{FEFF}" { characters.removeFirst() }
        var rows = rows(in: characters, isCSV: isCSV)
        guard let first = rows.first else { return [] }
        let named = isCSV || first.count > 1 ? Columns(namedBy: first) : nil
        // No app writes a space after the commas of its columns, so these are names in a file, too.
        if isCSV, named == nil, !characters.contains("\""), rows.allSatisfy({ $0.count == 2 }),
           characters.split(whereSeparator: \.isNewline).filter({ !$0.allSatisfy(\.isWhitespace) }).allSatisfy(hasCommaInText) {
            return lines(in: text)
        }
        // Words beside each other instead of below each other.
        if named == nil, rows.count == 1, first.count > 2 { rows = first.map { [$0] } }
        let columns = named ?? Columns(of: rows)
        return rows.enumerated().compactMap { index, row in
            var line = columns.line(row)
            line.isHeader = index == 0 && named != nil
            return line.heard.isEmpty && line.word.isEmpty ? nil : line
        }
    }

    // MARK: - Columns

    private static let arrows = ["→", "->", "=>"]

    /// Which cells of a row say what. The others say nothing about the word.
    private struct Columns {
        var heard: Int?
        var word: Int?
        /// A word alone may stand in either column.
        var isLoose = false

        /// What other apps call a column of what is misheard, of what to write instead, and of words,
        /// which are the misheard ones only beside a column of the second kind.
        private static let heardNames: Set<String> = [
            "misheard", "misheard as", "heard", "misspelling", "misspelled", "wrong", "incorrect", "聽錯", "聽錯的說法", "听错", "听错的说法", "聞き間違い",
        ]
        private static let correctNames: Set<String> = [
            "replacement", "replacement text", "replace with", "replace", "correct", "correction", "corrected", "spelling", "preferred spelling",
            "written", "to", "after", "output", "正確", "正確的寫法", "正確寫法", "取代為", "正确", "正确的写法", "正确写法", "替换为",
            "正しい表記", "置換後", "reemplazo", "reemplazar con",
        ]
        private static let wordNames: Set<String> = [
            "word", "words", "term", "terms", "vocabulary", "phrase", "phrases", "keyword", "keywords", "text", "original", "original text", "spoken",
            "from", "find", "before", "input", "trigger", "name", "full name", "first name", "last name", "given name", "family name",
            "詞彙", "字詞", "原文", "姓名", "名稱", "词汇", "单词", "名称", "単語", "置換前", "名前", "palabra", "buscar", "nombre",
        ]

        /// Nil when the first row names no column that is known.
        init?(namedBy row: [String]) {
            let names = row.map { $0.lowercased().replacing("_", with: " ") }
            let correct = names.firstIndex(where: Self.correctNames.contains), plain = names.firstIndex(where: Self.wordNames.contains)
            if let misheard = names.firstIndex(where: Self.heardNames.contains) {
                (heard, word) = (misheard, correct ?? plain)
            } else if let correct, let plain {
                (heard, word, isLoose) = (plain, correct, true)
            } else if let only = correct ?? plain {
                word = only
            } else { return nil }
        }

        /// Without names, only exactly two columns are what is misheard and what to write. A column of
        /// numbers counts or orders the words, and a table with more columns says something about them.
        init(of rows: [[String]]) {
            guard rows.contains(where: { $0.count > 1 }) else { word = 0; return }
            func holdsNumbers(_ column: Int) -> Bool {
                let cells = rows.compactMap { $0.indices.contains(column) && !$0[column].isEmpty ? $0[column] : nil }
                return !cells.isEmpty && cells.allSatisfy { $0.contains(where: \.isNumber) && !$0.contains(where: \.isLetter) }
            }
            let width = rows.map(\.count).max() ?? 0
            // A stray separator in a few rows makes no column.
            let isTable = (2..<max(width, 2)).contains { column in rows.count { $0.indices.contains(column) && !$0[column].isEmpty } * 2 > rows.count }
            let words = (0..<width).filter { !holdsNumbers($0) }
            if !isTable, words.starts(with: [0, 1]) { (heard, word, isLoose) = (0, 1, true) } else { word = words.first }
        }

        func line(_ row: [String]) -> Line {
            func cell(_ column: Int?) -> String { column.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? "" }
            let first = cell(heard), second = cell(word)
            guard first.isEmpty || second.isEmpty else { return Line(heard: first, word: second) }
            // What is misheard, without what to write, is no word.
            guard isLoose || first.isEmpty else { return Line(heard: first, word: "") }
            let text = first + second
            guard let arrow = arrows.compactMap({ text.firstRange(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else { return Line(word: text) }
            return Line(heard: trimmed(text[..<arrow.lowerBound]), word: trimmed(text[arrow.upperBound...]))
        }
    }

    // MARK: - Rows

    private static func rows(in text: [Character], isCSV: Bool) -> [[String]] {
        if isCSV { return rows(in: text, separatedBy: separator(ofFirstRowIn: text)) }
        var text = text
        var lines = text.split(whereSeparator: \.isNewline).map { trimmed($0) }.filter { !$0.isEmpty }
        if let plain = withoutMarkers(lines) {
            lines = plain
            text = Array(plain.joined(separator: "\n"))
        }
        if lines.contains(where: { $0.contains("\t") }) { return rows(in: text, separatedBy: "\t") }
        let commasAreText = lines.contains { line in
            arrows.contains { line.contains($0) } || hasCommaInText(line)
        }
        if lines.count > 1, !commasAreText {
            let rows = rows(in: text, separatedBy: ",")
            if rows.allSatisfy({ $0.count == 2 && !$0[0].isEmpty && !$0[1].isEmpty }) { return rows }
        }
        return lines.map { [$0] }
    }

    private static func hasCommaInText(_ line: some Collection<Character>) -> Bool {
        zip(line, line.dropFirst()).contains { $0 == "," && $1.isWhitespace }
    }

    /// The bullets or numbers of a list in someone's notes. Nil unless every line has one: "1. FC Köln"
    /// among other names is a name.
    private static func withoutMarkers(_ lines: [String]) -> [String]? {
        guard let first = lines.first?.first else { return nil }
        var plain: [String] = []
        if first.isASCII, first.isNumber {
            guard lines.count > 1 else { return nil }
            for (index, line) in lines.enumerated() {
                let number = line.prefix { $0.isASCII && $0.isNumber }, rest = line.dropFirst(number.count)
                guard Int(number) == index + 1, let mark = rest.first, ".)、．".contains(mark) else { return nil }
                let text = rest.dropFirst()
                guard text.isEmpty || text.first!.isWhitespace || "、．".contains(mark) else { return nil }
                plain.append(trimmed(text))
            }
        } else {
            for line in lines {
                guard let mark = line.first, "•‣◦▪●○・-–—*+·".contains(mark) else { return nil }
                let text = line.dropFirst()
                // A sign that is also written in words needs a space after it.
                guard text.isEmpty || text.first!.isWhitespace || "•‣◦▪●○".contains(mark) else { return nil }
                let word = trimmed(text), box = ["[ ]", "[x]", "[X]"].first(where: word.hasPrefix)
                plain.append(box.map { trimmed(word.dropFirst($0.count)) } ?? word)
            }
        }
        return plain.filter { !$0.isEmpty }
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
