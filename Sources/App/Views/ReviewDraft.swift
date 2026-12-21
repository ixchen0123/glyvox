import AppKit
import GlyvoxCore

/// The answers chosen before pasting (AD-190): one row per place to check, and
/// the text those answers make. Every answer is a snapshot, so Undo returns it.
struct ReviewDraft: Equatable {
    enum Choice: Equatable {
        /// The refined words, chosen until the user answers otherwise.
        case proposed
        /// The dictated words.
        case original
        /// Words the user typed.
        case typed(String)
    }

    struct Row: Equatable {
        let item: DictationReview.Item
        var choice = Choice.proposed
        /// The user answered this row, so 1 and 2 move past it.
        var answered = false

        var words: String {
            switch choice {
            case .proposed: item.proposed
            case .original: item.original
            case .typed(let text): text
            }
        }

        /// The panel offers a field rather than two answers: the speech model was
        /// unsure and refinement kept its words, so there is nothing else to offer.
        var typesAnswer: Bool { item.answer == .type && item.mayBeMisheard }
        /// Identifiers refinement kept: only the edit button applies.
        var editsOnly: Bool { item.answer == .type && !item.mayBeMisheard }
    }

    let proposed: String
    private(set) var rows: [Row]
    private var undoStack: [[Row]] = []
    private var redoStack: [[Row]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    init(proposed: String, items: [DictationReview.Item]) {
        self.proposed = proposed
        let ns = proposed as NSString
        var rows: [Row] = []
        var end = 0
        // Only a range that still names its own words may change text, and ranges
        // never overlap: a later answer must not rewrite an earlier one's words.
        for item in items.sorted(by: { $0.range.location < $1.range.location }) {
            let range = item.range
            guard range.location >= end, range.length >= 0, NSMaxRange(range) <= ns.length,
                  ns.substring(with: range) == item.proposed else { continue }
            rows.append(Row(item: item))
            end = NSMaxRange(range)
        }
        self.rows = rows
    }

    init(review: DictationReview) {
        self.init(proposed: review.proposed, items: review.items)
    }

    // MARK: Text

    /// The text to paste and where each row's words sit in it.
    var composed: (text: String, ranges: [NSRange]) {
        let source = proposed as NSString
        var output = ""
        var cursor = 0
        var ranges: [NSRange] = []
        for row in rows {
            let range = row.item.range
            output += source.substring(with: NSRange(location: cursor, length: range.location - cursor))
            var words = row.words
            if range.length == 0, !words.isEmpty {
                words = Self.spaced(words, after: output, before: Self.character(in: source, at: range.location))
            }
            if words.isEmpty, range.length > 0, output.hasSuffix(" "),
               Self.closesGap(Self.character(in: source, at: NSMaxRange(range))) {
                // Removing words leaves one space, never two or a space before punctuation.
                output.removeLast()
            }
            let start = (output as NSString).length
            // Leading spaces added for the script are not part of the answer.
            let leading = words.prefix { $0 == " " }.count
            let answer = (row.words as NSString).length
            ranges.append(NSRange(location: start + (leading > 0 && answer > 0 ? leading : 0),
                                  length: words.isEmpty ? 0 : answer))
            output += words
            cursor = NSMaxRange(range)
        }
        output += source.substring(from: cursor)
        return (output, ranges)
    }

    var text: String { composed.text }
    var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: Answers

    /// Sets a row's answer; choosing what it already holds still marks it answered.
    mutating func choose(_ index: Int, _ choice: Choice) {
        guard rows.indices.contains(index) else { return }
        var choice = choice
        if case .typed(let typed) = choice {
            if typed == rows[index].item.proposed { choice = .proposed } else if typed == rows[index].item.original { choice = .original }
        }
        guard rows[index].choice != choice || !rows[index].answered else { return }
        push()
        rows[index].choice = choice
        rows[index].answered = true
    }

    /// The first unanswered row after `index`, if any.
    func nextOpen(after index: Int) -> Int? {
        rows.indices.first { $0 > index && !rows[$0].answered }
    }

    mutating func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(rows)
        rows = last
    }

    mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(rows)
        rows = next
    }

    private mutating func push() {
        undoStack.append(rows)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    // MARK: Spacing

    private static func character(in text: NSString, at index: Int) -> Unicode.Scalar? {
        index < text.length ? Unicode.Scalar(text.character(at: index)) : nil
    }

    private static func closesGap(_ next: Unicode.Scalar?) -> Bool {
        guard let next else { return true }
        return CharacterSet.whitespacesAndNewlines.contains(next) || CharacterSet.punctuationCharacters.contains(next)
    }

    /// Words put back where refinement removed them get the spaces their script uses.
    static func spaced(_ words: String, after preceding: String, before next: Unicode.Scalar?) -> String {
        guard !words.isEmpty, !words.unicodeScalars.contains(where: isUnspaced) else { return words }
        var result = words
        if let before = preceding.unicodeScalars.last,
           !CharacterSet.whitespacesAndNewlines.contains(before), !"([{“‘\"'".unicodeScalars.contains(before),
           !words.hasPrefix(" ") {
            result = " " + result
        }
        if let next, CharacterSet.alphanumerics.contains(next), !isUnspaced(next), !words.hasSuffix(" ") {
            result += " "
        }
        return result
    }

    /// Han, kana and Thai-like scripts write words without spaces between them.
    static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F,
             0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF:
            return true
        default:
            return false
        }
    }
}

/// Up to two lines of the text around one place to check, cut at word boundaries,
/// with an ellipsis only at an end that was cut.
struct ReviewExcerpt: Equatable {
    var before: String
    var mark: String
    var after: String
    /// The mark shows words no longer in the text: a removal.
    var struck = false
    /// How many lines the excerpt takes at the width it was cut for.
    var lines = 1

    var plain: String { before + mark + after }

    /// `ghost` is shown at an empty range in place of words the answer removes.
    static func make(text: String, range: NSRange, ghost: String = "", width: CGFloat,
                     font: NSFont, markFont: NSFont, lines: Int = 2) -> ReviewExcerpt {
        var display = text as NSString
        var mark = range
        var struck = false
        if range.length == 0, !ghost.isEmpty {
            let next = range.location < display.length ? Unicode.Scalar(display.character(at: range.location)) : nil
            let words = ReviewDraft.spaced(ghost, after: display.substring(to: range.location), before: next)
            let leading = words.prefix { $0 == " " }.count
            display = display.replacingCharacters(in: NSRange(location: range.location, length: 0), with: words) as NSString
            mark = NSRange(location: range.location + leading, length: (ghost as NSString).length)
            struck = true
        }
        let length = display.length
        guard mark.location >= 0, NSMaxRange(mark) <= length else {
            return ReviewExcerpt(before: "", mark: "", after: "")
        }

        var stops: Set<Int> = [0, length, mark.location, NSMaxRange(mark)]
        display.enumerateSubstrings(in: NSRange(location: 0, length: length),
                                    options: [.byWords, .substringNotRequired]) { _, word, _, _ in
            stops.insert(word.location)
            stops.insert(NSMaxRange(word))
        }
        let sorted = stops.sorted()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let limit = CGFloat(lines) * lineHeight + CGFloat(lines - 1) * 3 + 1

        func excerpt(_ low: Int, _ high: Int) -> ReviewExcerpt {
            func clean(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: " ") }
            var before = clean(display.substring(with: NSRange(location: low, length: mark.location - low)))
            var after = clean(display.substring(with: NSRange(location: NSMaxRange(mark), length: high - NSMaxRange(mark))))
            if low > 0 { before = "…" + before.drop { $0 == " " } }
            if high < length { after = String(after.reversed().drop { $0 == " " }.reversed()) + "…" }
            return ReviewExcerpt(before: before, mark: clean(display.substring(with: mark)), after: after, struck: struck)
        }
        func height(_ candidate: ReviewExcerpt) -> CGFloat {
            let string = NSMutableAttributedString(string: candidate.before,
                                                   attributes: [.font: font, .paragraphStyle: paragraph])
            string.append(NSAttributedString(string: candidate.mark, attributes: [.font: markFont, .paragraphStyle: paragraph]))
            string.append(NSAttributedString(string: candidate.after, attributes: [.font: font, .paragraphStyle: paragraph]))
            let bounds = string.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading])
            return ceil(bounds.height)
        }
        func fits(_ candidate: ReviewExcerpt) -> Bool { height(candidate) <= limit }

        var low = mark.location, high = NSMaxRange(mark)
        var best = excerpt(low, high)
        var grows = true
        // Alternating sides keeps the place to check near the middle.
        while grows {
            grows = false
            if let next = sorted.last(where: { $0 < low }), case let candidate = excerpt(next, high), fits(candidate) {
                low = next
                best = candidate
                grows = true
            }
            if let next = sorted.first(where: { $0 > high }), case let candidate = excerpt(low, next), fits(candidate) {
                high = next
                best = candidate
                grows = true
            }
        }
        best.lines = height(best) > lineHeight * 1.5 ? 2 : 1
        return best
    }
}
