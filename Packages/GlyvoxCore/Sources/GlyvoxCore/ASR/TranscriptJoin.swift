import Foundation

/// The one rule for putting decoded pieces of a recording back together: decode windows,
/// halves of a window, live segments, cloud messages and Transcribe segments (AD-307).
/// It only decides the space at the seam. No word or mark is changed, added or removed.
///
/// - Chinese, Japanese, Thai, Lao, Khmer and Myanmar put no space between their own words.
/// - Full-width marks carry their own spacing, so nothing goes beside them.
/// - A mark that closes a phrase stays with the text before it.
/// - Between those scripts and Latin letters or digits, models differ, but each writes one
///   text consistently (eval/chunk-joins). The seam follows what the text around it does.
/// - Everything else, Korean included, keeps one space.
enum TranscriptJoin {
    static func join(_ parts: [String]) -> String {
        let parts = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard var result = parts.first else { return "" }
        // The whole recording shows the habit, wherever the seam is. Read only if a seam asks.
        lazy var habit = Habit(parts)
        for (previous, part) in zip(parts, parts.dropFirst()) {
            result += separator(previous, part, habit: habit) + part
        }
        return result
    }

    static func join(_ head: String, _ tail: String) -> String { join([head, tail]) }

    /// Transcribe keeps each segment as one `TranscriptWord` and builds passages by putting the
    /// texts together, so a segment ends with whatever separates it from the next one. Decided
    /// from `start` on, once the next segment is known. Word-timed text keeps its own spacing.
    static func separated(_ words: [TranscriptWord], from start: Int = 0) -> [TranscriptWord] {
        var words = words
        for index in words.indices.dropFirst(max(1, start)) {
            let previous = index - 1
            guard words[previous].timing == .segment, words[index].timing == .segment else { continue }
            let head = words[previous].text.trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = words[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Nearby segments are enough, and keep hours of audio cheap.
            let nearby = words[max(0, index - 20)..<min(words.count, index + 20)]
            words[previous].text = head + separator(head, tail, habit: Habit(nearby.map(\.text)))
            words[index].text = tail
        }
        return words
    }

    /// What belongs between two trimmed, non-empty pieces.
    static func separator(_ head: String, _ tail: String, habit: @autoclosure () -> Habit) -> String {
        guard let last = head.last, let first = tail.first else { return "" }
        let before = Side(last), after = Side(first)
        if before == .fullWidthMark || after == .fullWidthMark { return "" }
        if before.isUnspaced, after.isUnspaced { return "" }
        if startsWithClosingMark(tail) || openingMarks.contains(last) || head.hasSuffix("://") { return "" }
        if after.isUnspaced, sentenceMarks.contains(last) { return "" }
        guard before.isUnspaced || after.isUnspaced else { return " " }
        return habit().usesSpace(before, after) ? " " : ""
    }

    /// Which kind of character meets the seam.
    enum Side: Hashable {
        case eastAsian, southeastAsian, fullWidthMark, digit, other

        var isUnspaced: Bool { self == .eastAsian || self == .southeastAsian }

        init(_ character: Character) {
            // A combining mark or variation selector follows the scalar that decides.
            guard let scalar = character.unicodeScalars.first else { self = .other; return }
            if WritingScript.isUnspacedSoutheastAsian(scalar) { self = .southeastAsian; return }
            if (0x30...0x39).contains(scalar.value) || (0xFF10...0xFF19).contains(scalar.value) { self = .digit; return }
            guard AudioChunker.isUnspacedScript(scalar) else { self = .other; return }
            // 々〆〇 are characters. So are the prolonged sound mark and ・ inside kana.
            let isMark = switch scalar.value {
            case 0x3005...0x3007, 0x3021...0x3029: false
            case 0x3000...0x303F, 0xFF01...0xFF65: true
            default: false
            }
            self = isMark ? .fullWidthMark : .eastAsian
        }
    }

    /// Whether a text writes a space where an unspaced script meets letters or digits.
    struct Habit {
        private struct Boundary: Hashable { let entersUnspaced: Bool; let isDigit: Bool }
        /// Spaced boundaries minus unspaced ones.
        private var balance: [Boundary: Int] = [:]

        init(_ texts: [String]) {
            for text in texts {
                var previous: Side?
                var spaced = false
                for character in text {
                    if character.isNewline { previous = nil; continue }
                    if character.isWhitespace { spaced = true; continue }
                    // Marks have their own rules and say nothing about letters.
                    let side: Side? = character.isLetter || character.isNumber ? Side(character) : nil
                    if let previous, let side, previous.isUnspaced != side.isUnspaced {
                        balance[Self.boundary(previous, side), default: 0] += spaced ? 1 : -1
                    }
                    previous = side
                    spaced = false
                }
            }
        }

        private static func boundary(_ before: Side, _ after: Side) -> Boundary {
            Boundary(entersUnspaced: after.isUnspaced, isDigit: before == .digit || after == .digit)
        }

        /// The same direction counts first: FireRedASR2 writes a space before English and none after it.
        /// Without any example, letters are set apart and digits are not, as most models write them.
        func usesSpace(_ before: Side, _ after: Side) -> Bool {
            let seam = Self.boundary(before, after)
            for entersUnspaced in [seam.entersUnspaced, !seam.entersUnspaced] {
                for isDigit in [seam.isDigit, !seam.isDigit] {
                    let value = balance[Boundary(entersUnspaced: entersUnspaced, isDigit: isDigit)] ?? 0
                    if value != 0 { return value > 0 }
                }
            }
            return !seam.isDigit || before == .southeastAsian || after == .southeastAsian
        }
    }

    /// Marks that end a sentence or clause and need no space before an unspaced script.
    private static let sentenceMarks: Set<Character> = [".", ",", "!", "?", ";", ":", "…"]
    private static let openingMarks: Set<Character> = ["(", "[", "{", "¿", "¡", "„"]
    private static let closingMarks: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "%", "…", "’", "”",
                                                       "،", "؛", "؟", "۔", "।", "॥"]

    /// "Done" + ", next", but not "edit" + ".env" or "run" + "%s": a name keeps its own mark.
    private static func startsWithClosingMark(_ text: String) -> Bool {
        guard let first = text.first, closingMarks.contains(first) else { return false }
        guard let next = text.dropFirst().first else { return true }
        return !(next.isLetter || next.isNumber) || Side(next).isUnspaced
    }
}
