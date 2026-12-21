import Foundation
import NaturalLanguage

/// One place in the text to paste that deserves a look before pasting (AD-190).
/// Ranges address the immutable proposal and the speech transcript it came from.
public struct ReviewMark: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable {
        /// Refinement reworded this part.
        case changed
        /// A changed number or negation, a new name or term, an identifier,
        /// a speech-guard correction or a word the speech model was unsure of.
        case check

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Reason: String, Sendable, CaseIterable {
        case number, negation, name, identifier, recognition, uncertain, rewording, removal
    }

    public var level: Level
    public var reasons: Set<Reason>
    /// Where the mark sits in the proposal. Empty where refinement removed words.
    public var range: NSRange
    /// Where the mark's words sit in the speech transcript, when it had any.
    public var source: NSRange?
    /// The speech transcript's words, "" when refinement added the text.
    public var original: String
    /// The proposal's words, "" when refinement removed them.
    public var proposed: String

    public init(level: Level, reasons: Set<Reason>, range: NSRange, source: NSRange?,
                original: String, proposed: String) {
        self.level = level
        self.reasons = reasons
        self.range = range
        self.source = source
        self.original = original
        self.proposed = proposed
    }
}

/// Compares the speech transcript with the text to paste, word by word, and
/// marks what changed (AD-190). Punctuation, case, width, spacing, fillers,
/// Chinese script and Vocabulary replacements are never marked; numbers compare
/// by value, so 三百 and 300 are the same amount.
public enum ReviewMarks {
    /// At most this many check marks are listed, as many as `HighRiskFlags` stores;
    /// the rest read as changed and are only counted.
    public static let maximumListed = HighRiskFlags.maximumStored

    public struct Result: Sendable, Equatable {
        public var marks: [ReviewMark]
        /// Check marks beyond `maximumListed`, counted but not listed.
        public var hiddenChecks: Int
        /// Refinement rewrote most of the text (a profile task, a translation):
        /// only check marks are shown, never word-by-word changes.
        public var rewritten: Bool
    }

    /// `uncertain` lists ranges of `raw` the speech model was unsure of.
    /// `identifiers` are identifier words from `HighRiskFlags` to mark even when
    /// unchanged; `recognition` marks the start of the text when a speech guard
    /// cut a loop or decoded the audio again. `recentTerms` are the names and
    /// terms refinement received from recent dictations (`<recent_terms>`): the
    /// speaker already used them, so a name refinement brings from there is no
    /// surprise to check, like a Vocabulary spelling.
    public static func compare(raw: String, final: String, uncertain: [NSRange] = [],
                               identifiers: [String] = [], recognition: Bool = false,
                               dictionary: [DictionaryEntry] = [], recentTerms: [String] = []) -> Result {
        let rawText = raw as NSString, finalText = final as NSString
        let old = tokens(in: raw), new = tokens(in: final)
        let vocabulary = Set(DictionaryPostProcessor.vocabulary(dictionary).flatMap { term in
            [fold(term)] + tokens(in: term).map(\.key)
        })
        let recent = Set(recentTerms.flatMap { term in [fold(term)] + tokens(in: term).map(\.key) })
        let names = nameRanges(in: final), spokenNames = nameRanges(in: raw)
        let rawKeys = Set(old.map(\.key))
        // German capitalizes every noun, so capitals say nothing about names there.
        let capitalsMarkNames = NLLanguageRecognizer.dominantLanguage(for: final) != .german

        // Walk both sequences: unchanged tokens pair up, everything else forms hunks.
        let difference = new.map(\.key).difference(from: old.map(\.key))
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        struct Hunk { var old: Range<Int>; var new: Range<Int> }
        var hunks: [Hunk] = []
        var pairs: [Int: Int] = [:]
        var i = 0, j = 0
        while i < old.count || j < new.count {
            let start = (i, j)
            while i < old.count, removed.contains(i) { i += 1 }
            while j < new.count, inserted.contains(j) { j += 1 }
            if start != (i, j) {
                hunks.append(Hunk(old: start.0..<i, new: start.1..<j))
                continue
            }
            guard i < old.count, j < new.count else { break }
            pairs[i] = j
            i += 1
            j += 1
        }

        func span(_ tokens: [Token], _ range: Range<Int>, in text: NSString, after: Int?) -> NSRange {
            guard let first = range.first, let last = range.last else {
                // An empty side sits right after the previous token (or at the start).
                let location = after.map { NSMaxRange(tokens[$0].range) } ?? 0
                return NSRange(location: min(location, text.length), length: 0)
            }
            let start = tokens[first].range.location
            return NSRange(location: start, length: NSMaxRange(tokens[last].range) - start)
        }

        var marks: [ReviewMark] = []
        var changedTokens = 0
        for hunk in hunks {
            let oldTokens = old[hunk.old].filter { !$0.isFiller }
            let newTokens = Array(new[hunk.new])
            let oldKey = oldTokens.map(\.key).joined(), newKey = newTokens.map(\.key).joined()
            guard oldKey != newKey, withoutCJKFillers(oldKey) != newKey else { continue }
            let source = span(old, hunk.old, in: rawText, after: hunk.old.lowerBound > 0 ? hunk.old.lowerBound - 1 : nil)
            let target = span(new, hunk.new, in: finalText, after: hunk.new.lowerBound > 0 ? hunk.new.lowerBound - 1 : nil)
            let before = rawText.substring(with: source), after = finalText.substring(with: target)
            // Joining or splitting words ("swift UI" → SwiftUI) is spacing, except
            // a changed capital inside one identifier (getUserName → getUsername).
            let identifierCase = oldTokens.count == 1 && newTokens.count == 1
                && oldTokens[0].kind == .identifier && newTokens[0].kind == .identifier
            if !identifierCase, loose(before) == loose(after) { continue }
            // A Vocabulary alias replaced by its preferred spelling is the user's own rule.
            if !dictionary.isEmpty, !before.isEmpty,
               tokens(in: DictionaryPostProcessor.apply(before, entries: dictionary)).map(\.key).joined() == newKey {
                continue
            }
            changedTokens += oldTokens.count + newTokens.count
            var reasons = Set<ReviewMark.Reason>()
            if oldTokens.filter({ $0.kind == .number }).map(\.key).sorted()
                != newTokens.filter({ $0.kind == .number }).map(\.key).sorted() { reasons.insert(.number) }
            var negations = negationMarkers(in: before)
            // "Tuesday, no, Wednesday" or "Tom, I mean, Mara": a correction word
            // within six words after what it takes back is a self-correction, which
            // refinement removes with those words while the words after it stay.
            let corrects = newTokens.isEmpty && pairs[hunk.old.upperBound] != nil
                && correctsItself(Array(old[hunk.old].prefix(8)))
            if corrects { negations = negationMarkers(in: withoutCorrectionWords(fold(before))) }
            if negations != negationMarkers(in: after) { reasons.insert(.negation) }
            // Removed names and identifiers matter as much as added ones.
            if newTokens.isEmpty, !corrects {
                for token in oldTokens where !vocabulary.contains(token.key) {
                    let word = rawText.substring(with: token.range)
                    if token.kind == .identifier, HighRiskFlags.isIdentifier(word) { reasons.insert(.identifier) }
                    if token.kind == .word,
                       spokenNames.contains(where: { NSIntersectionRange($0, token.range).length > 0 })
                        || (capitalsMarkNames && HighRiskFlags.isNameLike(word, sentenceStart: startsSentence(token.range, in: rawText))) {
                        reasons.insert(.name)
                    }
                }
            }
            for token in newTokens where !vocabulary.contains(token.key) {
                let word = finalText.substring(with: token.range)
                if token.kind == .identifier, HighRiskFlags.isIdentifier(word) { reasons.insert(.identifier) }
                if !rawKeys.contains(token.key), !recent.contains(token.key), token.kind == .word,
                   names.contains(where: { NSIntersectionRange($0, token.range).length > 0 })
                    || (capitalsMarkNames && HighRiskFlags.isNameLike(word, sentenceStart: startsSentence(token.range, in: finalText))) {
                    reasons.insert(.name)
                }
            }
            // Chinese, Japanese and Korean names show by the title that follows them.
            if !newTokens.isEmpty, !oldTokens.isEmpty, followedByTitle(NSMaxRange(target), in: finalText) {
                reasons.insert(.name)
            }
            if uncertain.contains(where: { NSIntersectionRange($0, source).length > 0 }) { reasons.insert(.uncertain) }
            let level: ReviewMark.Level = reasons.isEmpty ? .changed : .check
            if reasons.isEmpty { reasons.insert(newTokens.isEmpty ? .removal : .rewording) }
            marks.append(ReviewMark(level: level, reasons: reasons, range: target,
                                    source: oldTokens.isEmpty ? (source.length > 0 ? source : nil) : source,
                                    original: before, proposed: after))
        }

        marks = merged(marks, raw: rawText, final: finalText)

        let total = old.filter { !$0.isFiller }.count + new.count
        let rewritten = total >= 12 && Double(changedTokens) / Double(total) > 0.6
        if rewritten {
            // Word-by-word changes mean nothing here. Keep amounts the speech never had.
            let spoken = numberTokens(in: raw).map(\.value)
            var balance = Dictionary(spoken.map { ($0, 1) }, uniquingKeysWith: +)
            marks = numberTokens(in: final).compactMap { number in
                guard balance[number.value, default: 0] <= 0 else {
                    balance[number.value, default: 0] -= 1
                    return nil
                }
                return ReviewMark(level: .check, reasons: [.number], range: number.range, source: nil,
                                  original: "", proposed: finalText.substring(with: number.range))
            }
        } else {
            promoteMovedNegations(raw: raw, final: final, marks: &marks)
            // Unchanged words the speech model was unsure of.
            for range in uncertain {
                let covered = old.indices.filter { NSIntersectionRange(old[$0].range, range).length > 0 }
                let mapped = covered.compactMap { pairs[$0] }
                guard !covered.isEmpty, mapped.count == covered.count, let first = mapped.min(), let last = mapped.max()
                else { continue }
                let target = NSRange(location: new[first].range.location,
                                     length: NSMaxRange(new[last].range) - new[first].range.location)
                add(ReviewMark(level: .check, reasons: [.uncertain], range: target, source: range,
                               original: finalText.substring(with: target), proposed: finalText.substring(with: target)),
                    to: &marks)
            }
        }
        // Identifiers the flags hold, even where refinement kept them.
        let held = Set(identifiers.map { $0.lowercased() })
        let paired = Dictionary(pairs.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        for (index, token) in new.enumerated()
        where token.kind == .identifier && held.contains(finalText.substring(with: token.range).lowercased()) {
            let word = finalText.substring(with: token.range)
            add(ReviewMark(level: .check, reasons: [.identifier], range: token.range,
                           source: paired[index].map { old[$0].range }, original: word, proposed: word), to: &marks)
        }
        if recognition, finalText.length > 0 {
            let words = new.prefix(4)
            let target = words.last.map { NSRange(location: 0, length: NSMaxRange($0.range)) }
                ?? NSRange(location: 0, length: min(24, finalText.length))
            let range = finalText.rangeOfComposedCharacterSequences(for: target)
            add(ReviewMark(level: .check, reasons: [.recognition], range: range, source: nil,
                           original: finalText.substring(with: range), proposed: finalText.substring(with: range)),
                to: &marks)
        }

        marks.sort { ($0.range.location, $0.range.length) < ($1.range.location, $1.range.length) }
        var checks = 0, hidden = 0
        for index in marks.indices where marks[index].level == .check {
            checks += 1
            if checks > maximumListed {
                marks[index].level = .changed
                hidden += 1
            }
        }
        return Result(marks: marks, hiddenChecks: hidden, rewritten: rewritten)
    }

    /// Letters and digits only, folded: what is left when spacing, case and punctuation go.
    private static func loose(_ text: String) -> String {
        fold(String(String.UnicodeScalarView(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })))
    }

    /// Spoken Chinese and Japanese fillers compared character by character.
    private static let cjkFillers = fillers.filter { containsHanOrKana($0) && $0.count > 1 }.sorted { $0.count > $1.count }

    private static func withoutCJKFillers(_ key: String) -> String {
        cjkFillers.reduce(key) { $0.replacingOccurrences(of: $1, with: "") }
    }

    /// Character-level changes in Chinese and Japanese widen to whole words, so
    /// 部屬 → 部署 reads as two words rather than 屬 → 署. Marks that then touch
    /// become one.
    private static func merged(_ marks: [ReviewMark], raw: NSString, final: NSString) -> [ReviewMark] {
        let rawWords = wordRanges(in: raw as String), finalWords = wordRanges(in: final as String)
        func widen(_ range: NSRange, _ words: [NSRange], _ text: NSString) -> (before: Int, after: Int) {
            guard range.length > 0 else { return (0, 0) }
            var lower = range.location, upper = NSMaxRange(range)
            for word in words where NSIntersectionRange(word, range).length > 0 && containsHanOrKana(text.substring(with: word)) {
                lower = min(lower, word.location)
                upper = max(upper, NSMaxRange(word))
            }
            return (range.location - lower, upper - NSMaxRange(range))
        }
        // Both sides widen by the same unchanged characters, so the pair stays aligned.
        func widened(_ mark: ReviewMark) -> ReviewMark {
            guard let source = mark.source, source.length > 0, mark.range.length > 0 else { return mark }
            let target = widen(mark.range, finalWords, final), origin = widen(source, rawWords, raw)
            var before = min(max(target.before, origin.before), source.location, mark.range.location)
            var after = min(max(target.after, origin.after), raw.length - NSMaxRange(source), final.length - NSMaxRange(mark.range))
            func same(_ a: NSRange, _ b: NSRange) -> Bool { fold(raw.substring(with: a)) == fold(final.substring(with: b)) }
            while before > 0, !same(NSRange(location: source.location - before, length: before),
                                     NSRange(location: mark.range.location - before, length: before)) { before -= 1 }
            while after > 0, !same(NSRange(location: NSMaxRange(source), length: after),
                                    NSRange(location: NSMaxRange(mark.range), length: after)) { after -= 1 }
            var copy = mark
            copy.source = NSRange(location: source.location - before, length: source.length + before + after)
            copy.range = NSRange(location: mark.range.location - before, length: mark.range.length + before + after)
            return copy
        }
        var result: [ReviewMark] = []
        for var mark in marks {
            mark = widened(mark)
            if var last = result.last, NSMaxRange(last.range) > mark.range.location
                || (NSMaxRange(last.range) == mark.range.location && last.range.length > 0 && mark.range.length > 0
                    && containsHanOrKana(final.substring(with: mark.range))) {
                let range = NSUnionRange(last.range, mark.range)
                let source: NSRange? = switch (last.source, mark.source) {
                case let (a?, b?): NSUnionRange(a, b)
                case let (a, b): a ?? b
                }
                last.level = max(last.level, mark.level)
                last.reasons.formUnion(mark.reasons)
                if last.level == .check { last.reasons.subtract([.rewording, .removal]) } else { last.reasons = [.rewording] }
                last.range = range
                last.source = source
                last.original = source.map { raw.substring(with: $0) } ?? ""
                last.proposed = final.substring(with: range)
                result[result.count - 1] = last
            } else {
                mark.original = mark.source.map { raw.substring(with: $0) } ?? mark.original
                mark.proposed = final.substring(with: mark.range)
                result.append(mark)
            }
        }
        return result
    }

    /// Joins an overlapping mark instead of adding a second one over the same words.
    private static func add(_ mark: ReviewMark, to marks: inout [ReviewMark]) {
        if let index = marks.firstIndex(where: { overlaps($0.range, mark.range) }) {
            marks[index].level = .check
            marks[index].reasons.formUnion(mark.reasons)
            marks[index].reasons.subtract([.rewording, .removal])
        } else {
            marks.append(mark)
        }
    }

    private static func overlaps(_ a: NSRange, _ b: NSRange) -> Bool {
        if a.length == 0 || b.length == 0 { return a.location >= b.location && a.location <= NSMaxRange(b)
            || b.location >= a.location && b.location <= NSMaxRange(a) }
        return NSIntersectionRange(a, b).length > 0
    }

    /// Titles that follow a name: 王先生, 田中さん, 민수 씨.
    private static let titles = ["先生", "小姐", "女士", "老師", "老师", "經理", "经理", "總", "总", "同學", "同学",
                                 "さん", "様", "さま", "氏", "君", "くん", "ちゃん", "先輩", "部長", "課長", "社長",
                                 "씨", "님", "선생님"]

    private static func followedByTitle(_ location: Int, in text: NSString) -> Bool {
        var index = location
        while index < text.length, text.character(at: index) == 0x20 { index += 1 }
        let rest = text.substring(from: index)
        return titles.contains { rest.hasPrefix($0) }
    }

    private static func startsSentence(_ range: NSRange, in text: NSString) -> Bool {
        var index = range.location - 1
        while index >= 0 {
            guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || "\"(“「'".unicodeScalars.contains(scalar) {
                index -= 1
                continue
            }
            return ".!?。！？:：".unicodeScalars.contains(scalar)
        }
        return true
    }

    // MARK: - Tokens

    struct Token: Equatable {
        enum Kind { case word, number, identifier }
        let range: NSRange
        let key: String
        let kind: Kind
        let isFiller: Bool
    }

    /// Identifiers and numbers are whole tokens; other words come from the
    /// system word tokenizer (Chinese and Japanese by dictionary, one character
    /// at a time where it finds no word).
    static func tokens(in text: String) -> [Token] {
        let ns = text as NSString
        var atoms: [Token] = []
        let all = NSRange(location: 0, length: ns.length)
        for match in HighRiskFlags.latinWord.matches(in: text, range: all)
        where HighRiskFlags.isIdentifier(ns.substring(with: match.range)) {
            // Case matters in code: getUserName and getUsername are different names.
            let word = ns.substring(with: match.range).folding(options: .widthInsensitive, locale: nil)
            atoms.append(Token(range: match.range, key: "`" + word, kind: .identifier, isFiller: false))
        }
        for number in numberTokens(in: text) where !atoms.contains(where: { NSIntersectionRange($0.range, number.range).length > 0 }) {
            atoms.append(Token(range: number.range, key: "#" + number.value, kind: .number, isFiller: false))
        }
        atoms.sort { $0.range.location < $1.range.location }

        // Chinese and Japanese compare character by character: the word
        // tokenizer splits the same phrase differently in different sentences.
        var result = atoms
        for word in wordRanges(in: text) {
            var pieces = [word]
            for atom in atoms where NSIntersectionRange(atom.range, word).length > 0 {
                pieces = pieces.flatMap { piece -> [NSRange] in
                    let lower = NSRange(location: piece.location, length: max(0, min(NSMaxRange(piece), atom.range.location) - piece.location))
                    let upperStart = max(piece.location, NSMaxRange(atom.range))
                    let upper = NSRange(location: upperStart, length: max(0, NSMaxRange(piece) - upperStart))
                    return [lower, upper].filter { $0.length > 0 }
                }
            }
            for piece in pieces {
                let string = ns.substring(with: piece)
                if piece == word, !containsHanOrKana(string) {
                    let key = fold(string)
                    result.append(Token(range: piece, key: key, kind: .word, isFiller: fillers.contains(key)))
                    continue
                }
                ns.enumerateSubstrings(in: piece, options: .byComposedCharacterSequences) { character, range, _, _ in
                    guard let character, character.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) })
                    else { return }
                    let key = fold(character)
                    result.append(Token(range: range, key: key, kind: .word, isFiller: fillers.contains(key)))
                }
            }
        }
        result.sort { $0.range.location < $1.range.location }
        return markingPhraseFillers(mergingSpelledNumbers(result), in: ns)
    }

    /// Fillers of several words ("o sea", "you know") are fillers only together.
    private static func markingPhraseFillers(_ tokens: [Token], in text: NSString) -> [Token] {
        var tokens = tokens
        for phrase in phraseFillers {
            var index = 0
            while index + phrase.count <= tokens.count {
                let run = tokens[index..<(index + phrase.count)]
                let adjacent = zip(run.dropLast(), run.dropFirst()).allSatisfy { left, right in
                    let gap = NSRange(location: NSMaxRange(left.range), length: right.range.location - NSMaxRange(left.range))
                    return gap.length >= 0 && text.substring(with: gap).allSatisfy(\.isWhitespace)
                }
                if adjacent, run.allSatisfy({ $0.kind == .word }), run.map(\.key) == phrase {
                    for offset in index..<(index + phrase.count) {
                        let token = tokens[offset]
                        tokens[offset] = Token(range: token.range, key: token.key, kind: token.kind, isFiller: true)
                    }
                    index += phrase.count
                } else {
                    index += 1
                }
            }
        }
        return tokens
    }

    private static let phraseFillers: [[String]] = fillers
        .filter { $0.contains(" ") }
        .map { $0.split(separator: " ").map { fold(String($0)) } }
        .sorted { $0.count > $1.count }

    /// Word ranges with letters or digits, from the system word tokenizer.
    static func wordRanges(in text: String) -> [NSRange] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        if let language = NLLanguageRecognizer.dominantLanguage(for: text) { tokenizer.setLanguage(language) }
        var ranges: [NSRange] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            if text[range].unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
                ranges.append(NSRange(range, in: text))
            }
            return true
        }
        // Anything the tokenizer skipped still counts, one character at a time.
        let ns = text as NSString
        var covered = IndexSet()
        for range in ranges { covered.insert(integersIn: range.location..<NSMaxRange(range)) }
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byComposedCharacterSequences) { character, range, _, _ in
            guard let character, !covered.contains(range.location),
                  character.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return }
            ranges.append(range)
        }
        return ranges.sorted { $0.location < $1.location }
    }

    static func containsHanOrKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .otherLetter:
                return (0x3040...0x30FF).contains(scalar.value) || (0x3400...0x9FFF).contains(scalar.value)
                    || (0xF900...0xFAFF).contains(scalar.value) || (0x20000...0x3FFFF).contains(scalar.value)
            default:
                return scalar.value == 0x30FC
            }
        }
    }

    /// English and Spanish number words become one number token, so "three
    /// hundred" and 300 (or "tres mil" and 3.000) are the same amount.
    private static func mergingSpelledNumbers(_ tokens: [Token]) -> [Token] {
        var result: [Token] = []
        var index = 0
        while index < tokens.count {
            var end = index, words: [String] = []
            while end < tokens.count, tokens[end].kind == .word {
                let word = tokens[end].key.folding(options: .diacriticInsensitive, locale: nil)
                guard numberWords[word] != nil || scaleWords[word] != nil
                        || (joiners.contains(word) && words.last.map { scaleWords[$0] != nil || (numberWords[$0] ?? 0) >= 20 } == true)
                        || (words.isEmpty && word == "a") else { break }
                words.append(word)
                end += 1
            }
            // Trailing joiners belong to the sentence, not the number.
            while let last = words.last, joiners.contains(last) || last == "a" { words.removeLast(); end -= 1 }
            if !words.isEmpty, !words.allSatisfy({ articles.contains($0) }), let value = spelledValue(words) {
                let first = tokens[index].range, last = tokens[end - 1].range
                result.append(Token(range: NSRange(location: first.location, length: NSMaxRange(last) - first.location),
                                    key: "#\(value)", kind: .number, isFiller: false))
                index = end
            } else {
                result.append(tokens[index])
                index += 1
            }
        }
        return result
    }

    private static let articles: Set<String> = ["a", "un", "una"]
    private static let numberWords: [String: Int] = {
        var words: [String: Int] = [:]
        let english = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                       "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        for (value, word) in english.enumerated() { words[word] = value }
        for (index, word) in ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"].enumerated() {
            words[word] = (index + 2) * 10
        }
        let spanish = ["cero", "uno", "dos", "tres", "cuatro", "cinco", "seis", "siete", "ocho", "nueve", "diez",
                       "once", "doce", "trece", "catorce", "quince", "dieciseis", "diecisiete", "dieciocho", "diecinueve",
                       "veinte", "veintiuno", "veintidos", "veintitres", "veinticuatro", "veinticinco", "veintiseis",
                       "veintisiete", "veintiocho", "veintinueve"]
        for (value, word) in spanish.enumerated() { words[word] = value }
        words["un"] = 1; words["una"] = 1; words["veintiun"] = 21; words["veintiuna"] = 21
        for (index, word) in ["treinta", "cuarenta", "cincuenta", "sesenta", "setenta", "ochenta", "noventa"].enumerated() {
            words[word] = (index + 3) * 10
        }
        words["cien"] = 100; words["ciento"] = 100
        // French, German, Italian, Portuguese and Indonesian, without words that
        // are also articles or common words elsewhere (un, ein, um, due).
        let more: [String: Int] = [
            "deux": 2, "trois": 3, "quatre": 4, "cinq": 5, "sept": 7, "huit": 8, "neuf": 9, "dix": 10,
            "onze": 11, "douze": 12, "treize": 13, "quatorze": 14, "seize": 16, "vingt": 20, "vingts": 20,
            "trente": 30, "quarante": 40, "cinquante": 50, "soixante": 60,
            "zwei": 2, "drei": 3, "vier": 4, "funf": 5, "sechs": 6, "sieben": 7, "acht": 8, "neun": 9,
            "zehn": 10, "zwolf": 12, "zwanzig": 20, "dreissig": 30, "dreißig": 30, "vierzig": 40, "funfzig": 50,
            "tre": 3, "quattro": 4, "cinque": 5, "sette": 7, "otto": 8, "dieci": 10, "undici": 11,
            "dodici": 12, "venti": 20, "trenta": 30, "quaranta": 40, "cinquanta": 50,
            "dois": 2, "duas": 2, "tres": 3, "sete": 7, "oito": 8, "nove": 9, "dez": 10,
            "catorze": 14, "dezesseis": 16, "dezessete": 17, "dezoito": 18, "dezenove": 19, "vinte": 20,
            "trinta": 30, "quarenta": 40, "cinquenta": 50, "sessenta": 60, "oitenta": 80, "noventa": 90,
            "satu": 1, "dua": 2, "tiga": 3, "empat": 4, "lima": 5, "enam": 6, "tujuh": 7, "delapan": 8,
            "sembilan": 9, "sepuluh": 10, "sebelas": 11, "seratus": 100,
            "один": 1, "одна": 1, "два": 2, "две": 2, "три": 3, "четыре": 4, "пять": 5, "шесть": 6,
            "семь": 7, "восемь": 8, "девять": 9, "десять": 10, "одиннадцать": 11, "двенадцать": 12,
            "пятнадцать": 15, "двадцать": 20, "тридцать": 30, "сорок": 40, "пятьдесят": 50, "сто": 100,
            "واحد": 1, "اثنان": 2, "اثنين": 2, "ثلاثة": 3, "ثلاث": 3, "أربعة": 4, "أربع": 4, "خمسة": 5,
            "خمس": 5, "ستة": 6, "ست": 6, "سبعة": 7, "سبع": 7, "ثمانية": 8, "ثماني": 8, "تسعة": 9, "تسع": 9,
            "عشرة": 10, "عشر": 10, "عشرين": 20, "عشرون": 20, "ثلاثين": 30, "مئة": 100, "مائة": 100,
            "एक": 1, "दो": 2, "तीन": 3, "चार": 4, "पांच": 5, "पाँच": 5, "छह": 6, "सात": 7, "आठ": 8,
            "नौ": 9, "दस": 10, "बीस": 20, "सौ": 100,
        ]
        words.merge(more) { first, _ in first }
        for (index, word) in ["doscientos", "trescientos", "cuatrocientos", "quinientos", "seiscientos",
                              "setecientos", "ochocientos", "novecientos"].enumerated() {
            let value = [200, 300, 400, 500, 600, 700, 800, 900][index]
            words[word] = value
            words[String(word.dropLast(2)) + "as"] = value
        }
        return words
    }()
    private static let scaleWords: [String: Int] = [
        "hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000,
        "mil": 1_000, "millon": 1_000_000, "millones": 1_000_000,
        "cent": 100, "cents": 100, "mille": 1_000, "hundert": 100, "tausend": 1_000, "cento": 100,
        "cem": 100, "seribu": 1_000, "ribu": 1_000, "juta": 1_000_000,
        "puluh": 10, "ratus": 100, "belas": 10,
    ]
    /// Scale words that multiply the amount before them (three hundred, dua puluh).
    private static let multipliers: Set<String> = ["hundred", "cent", "cents", "hundert", "cento", "puluh", "ratus"]
    /// Words that join parts of one amount: one hundred and five, treinta y dos.
    private static let joiners: Set<String> = ["and", "y", "et", "e"]

    private static func spelledValue(_ words: [String]) -> Int? {
        var total = 0, current = 0, any = false
        for word in words {
            if (word == "vingt" || word == "vingts"), current % 100 == 4 {
                current += 76
                any = true
            } else if let value = numberWords[word] {
                current += value
                any = true
            } else if word == "belas" {
                current += 10
                any = true
            } else if multipliers.contains(word), let scale = scaleWords[word] {
                // quatre-vingts is four twenties.
                current = max(current, 1) * scale
                any = true
            } else if let scale = scaleWords[word] {
                total += max(current, 1) * scale
                current = 0
                any = true
            }
        }
        return any ? total + current : nil
    }

    /// Case, width, curly apostrophes and Chinese script never count as a change.
    static func fold(_ word: String) -> String {
        let folded = word.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
        return ChineseScriptConverter.convert(folded, to: .simplified)
    }

    /// Spoken fillers refinement may drop without a mark. Removing one is cleanup.
    /// Holds every filler the language notes in `PromptBuilder` tell refinement
    /// to remove, so following those notes never reads as a change.
    static let fillers: Set<String> = [
        "um", "umm", "uh", "uhm", "er", "erm", "ah", "hmm", "mm", "mhm",
        "like", "you know", "i mean", "sort of", "kind of",
        "嗯", "呃", "啊", "欸", "诶", "哦", "喔", "那个", "就是说", "然后",
        "えー", "えーと", "えっと", "ええと", "あの", "あのー", "その", "まあ", "うーん",
        "este", "eh", "em", "mmm", "o sea", "pues", "bueno", "vale",
        "음", "어", "그", "저", "뭐", "이제", "약간", "저기", "그니까", "그러니까",
        "euh", "ben", "bah", "bon", "du coup", "en fait", "genre", "tu vois",
        "äh", "ähm", "also", "halt", "eben", "sozusagen", "quasi",
        "ehm", "cioè", "tipo", "allora", "insomma", "diciamo", "praticamente",
        "hum", "hã", "então", "né", "aí", "quer dizer", "pronto",
        "э", "ну", "вот", "как бы", "типа", "это самое", "значит",
        "إمم", "آه", "يعني", "طيب", "هيك",
        "अं", "हम्म", "मतलब", "यानी", "वो", "तो",
        "anu", "gitu", "kayak", "jadi", "terus", "nah",
    ].reduce(into: Set<String>()) { $0.insert(fold($1)) }

    // MARK: - Names, numbers and negations

    private static func nameRanges(in text: String) -> [NSRange] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var ranges: [NSRange] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag) {
                ranges.append(NSRange(range, in: text))
            }
            return true
        }
        return ranges
    }

    /// A negation that moved to another word ("do not merge, publish" → "Merge, do
    /// not publish") leaves its own words matched: mark the changes in each sentence
    /// where a negation now governs something it did not, or the negation itself.
    private static func promoteMovedNegations(raw: String, final: String, marks: inout [ReviewMark]) {
        guard !marks.contains(where: { $0.reasons.contains(.negation) }) else { return }
        let spoken = Set(negationBindings(in: raw).map(\.key))
        let moved = negationBindings(in: final).filter { !spoken.contains($0.key) }
        guard !moved.isEmpty else { return }
        let text = final as NSString
        for binding in moved {
            let sentence = sentenceRange(around: binding.range.location, in: text)
            var promoted = false
            for index in marks.indices where NSIntersectionRange(marks[index].range, sentence).length > 0
                || (marks[index].range.length == 0 && NSLocationInRange(marks[index].range.location, sentence)) {
                marks[index].level = .check
                marks[index].reasons.remove(.rewording)
                marks[index].reasons.remove(.removal)
                marks[index].reasons.insert(.negation)
                promoted = true
            }
            if !promoted {
                let word = text.substring(with: binding.range)
                marks.append(ReviewMark(level: .check, reasons: [.negation], range: binding.range, source: nil,
                                        original: word, proposed: word))
            }
        }
    }

    private struct NegationBinding { let key: String; let range: NSRange }

    /// Each negating word with the word it governs: "not merge", "不要取消".
    private static func negationBindings(in text: String) -> [NegationBinding] {
        let ns = text as NSString
        return HighRiskFlags.negativeToken.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            var index = NSMaxRange(match.range)
            while index < ns.length, let scalar = Unicode.Scalar(ns.character(at: index)),
                  CharacterSet.whitespaces.contains(scalar) { index += 1 }
            var end = index
            while end < ns.length, let scalar = Unicode.Scalar(ns.character(at: end)),
                  CharacterSet.alphanumerics.contains(scalar) {
                end += 1
                // Chinese and Japanese run on without spaces: two characters name the act.
                if containsHanOrKana(String(Character(scalar))), end - index >= 2 { break }
            }
            let marker = fold(ns.substring(with: match.range))
            let governed = fold(ns.substring(with: NSRange(location: index, length: end - index)))
            return NegationBinding(key: marker + " " + governed, range: match.range)
        }
    }

    private static func sentenceRange(around location: Int, in text: NSString) -> NSRange {
        let stops = CharacterSet(charactersIn: ".!?;。！？；\n")
        var start = location
        while start > 0, let scalar = Unicode.Scalar(text.character(at: start - 1)), !stops.contains(scalar) { start -= 1 }
        var end = location
        while end < text.length, let scalar = Unicode.Scalar(text.character(at: end)), !stops.contains(scalar) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// Chinese script never counts: 沒 and 没 are the same negation.
    private static func negationMarkers(in text: String) -> [String] {
        HighRiskFlags.negativeToken.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .map { fold((text as NSString).substring(with: $0.range)) }
            .sorted()
    }

    /// Standalone words that take back what was just said, in the languages with a
    /// writing note. Only counted after other removed words, never on their own.
    private static let correctionCues: Set<String> = [
        "no", "non", "nein", "nao", "não", "нет", "لا", "नहीं", "bukan", "아니", "아니요", "いや", "不是", "不对",
        "sorry", "actually", "perdón", "perdon", "digo",
    ]

    /// Phrases that do the same, matched across tokens (folded: simplified Chinese).
    private static let correctionPhrases: [String] = [
        "i mean", "mejor dicho", "quiero decir", "我是说", "应该是", "不对", "不是", "じゃなくて", "いや", "아니",
    ]

    /// Folded text with its correction words taken out: their "no" or "不" negates nothing.
    private static func withoutCorrectionWords(_ text: String) -> String {
        var result = " " + text + " "
        for cue in correctionPhrases + correctionCues.sorted(by: { $0.count > $1.count }) {
            if cue.unicodeScalars.contains(where: { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value)
                || (0xAC00...0xD7AF).contains($0.value) }) {
                result = result.replacingOccurrences(of: cue, with: " ")
            } else {
                result = result.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: cue))\\b", with: " ",
                                                     options: .regularExpression)
            }
        }
        return result
    }

    /// A correction word or phrase after the first removed word and within six
    /// words of it.
    private static func correctsItself(_ tokens: [Token]) -> Bool {
        guard tokens.count > 1 else { return false }
        let rest = tokens.dropFirst().prefix(7)
        if rest.prefix(6).contains(where: { correctionCues.contains($0.key) }) { return true }
        let spaced = " " + rest.map(\.key).joined(separator: " ") + " "
        let joined = rest.map(\.key).joined()
        return correctionPhrases.contains { phrase in
            phrase.contains(" ") || phrase.allSatisfy(\.isASCII) ? spaced.contains(" \(phrase) ") : joined.contains(phrase)
        }
    }

    static func numberValues(in text: String) -> [String] {
        numberTokens(in: text).map(\.value).sorted()
    }

    struct NumberToken: Equatable {
        let range: NSRange
        let display: String
        /// The amount, written the same way for 三百, 300, ３００ and 3百.
        let value: String
    }

    private static let chineseDigits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "兩": 2, "两": 2, "三": 3, "四": 4,
        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let smallUnits: [Character: Int] = ["十": 10, "百": 100, "千": 1_000]
    private static let largeUnits: [Character: Int] = ["萬": 10_000, "万": 10_000, "億": 100_000_000, "亿": 100_000_000]
    /// Measure words that make a single numeral an amount (三個, 五天), not part of a word (三明治).
    private static let classifiers = Set("個个次天年月日號号點点時时分秒元塊块円圓位人本張张件條条歲岁歳倍名題题頁页台臺部週周回枚冊匹%％")

    private static let numberPattern = try! NSRegularExpression(pattern:
        #"(?<![0-9０-９])[-−+]?[0-9０-９]+(?:[.,:/][0-9０-９]+)*[%％]?[十百千萬万億亿]*"#
        + #"|[零〇一二兩两三四五六七八九十][零〇一二兩两三四五六七八九十百千萬万億亿]*(?:[點点][零〇一二三四五六七八九]+)?"#)

    static func numberTokens(in text: String) -> [NumberToken] {
        let ns = text as NSString
        return numberPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let display = ns.substring(with: match.range)
            // A list's "1." or "2)" is formatting, not an amount.
            if isListMarker(match.range, in: ns) { return nil }
            let next = NSMaxRange(match.range) < ns.length ? ns.substring(with: NSRange(location: NSMaxRange(match.range), length: 1)) : ""
            guard let value = value(of: display, next: next) else { return nil }
            return NumberToken(range: match.range, display: display, value: value)
        }
    }

    private static func isListMarker(_ range: NSRange, in text: NSString) -> Bool {
        let after = NSMaxRange(range)
        guard after + 1 < text.length || after + 1 == text.length,
              after < text.length, [0x2E, 0x29].contains(text.character(at: after)) else { return false }
        if after + 1 < text.length, !(Unicode.Scalar(text.character(at: after + 1)).map(CharacterSet.whitespaces.contains) ?? false) {
            return false
        }
        var index = range.location - 1
        while index >= 0, text.character(at: index) == 0x20 || text.character(at: index) == 0x09 { index -= 1 }
        return index < 0 || text.character(at: index) == 0x0A
    }

    private static func value(of token: String, next: String) -> String? {
        let ascii = String(token.unicodeScalars.map { scalar -> Character in
            if (0xFF10...0xFF19).contains(scalar.value), let digit = Unicode.Scalar(scalar.value - 0xFF10 + 0x30) {
                return Character(digit)
            }
            if scalar == "％" { return "%" }
            if scalar == "−" { return "-" }
            return Character(scalar)
        })
        guard let first = ascii.first else { return nil }
        if first.isASCII {
            // Arabic digits, possibly with a unit: 3千, 1.5萬.
            var digits = ascii
            var multiplier = Decimal(1)
            while let last = digits.last, let unit = smallUnits[last] ?? largeUnits[last] {
                multiplier *= Decimal(unit)
                digits.removeLast()
            }
            var percent = ""
            if digits.hasSuffix("%") { percent = "%"; digits.removeLast() }
            // 3,000 is 3000; 3,5 stays a decimal comma's own spelling.
            if digits.range(of: #"^[-+]?\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil {
                digits = digits.replacingOccurrences(of: ",", with: "")
            } else if digits.range(of: #"^[-+]?\d{1,3}(\.\d{3})+$"#, options: .regularExpression) != nil {
                // 3.000 written with a thousands dot (Spanish, German).
                digits = digits.replacingOccurrences(of: ".", with: "")
            }
            // 3:00 is three o'clock.
            if digits.range(of: #"^\d{1,2}:00$"#, options: .regularExpression) != nil {
                digits = String(digits.dropLast(3))
            }
            if let number = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")),
               digits.range(of: #"^[-+]?\d+(\.\d+)?$"#, options: .regularExpression) != nil {
                // An explicit plus is said on purpose: +5 is a change, not 5.
                return (digits.hasPrefix("+") ? "+" : "") + "\(number * multiplier)" + percent
            }
            return digits + percent
        }
        // Chinese numerals. A lone 一 or 十 is part of words (一起, 十分);
        // a run must start with a digit, or 十 followed by one (十五).
        let characters = Array(ascii)
        let hasUnit = characters.contains { smallUnits[$0] != nil || largeUnits[$0] != nil || $0 == "點" || $0 == "点" }
        if characters.count == 1 {
            guard first != "一", let classifier = next.first, classifiers.contains(classifier),
                  let digit = chineseDigits[first] ?? smallUnits[first] else { return nil }
            return String(digit)
        }
        if first == "十" {
            guard characters.count > 1, chineseDigits[characters[1]] != nil else { return nil }
        } else if chineseDigits[first] == nil {
            return nil
        }
        let parts = token.split(whereSeparator: { $0 == "點" || $0 == "点" }).map(Array.init)
        guard let integer = parts.first, integer.count <= 12 else { return nil }
        var total = 0, section = 0, number = 0
        if !hasUnit || integer.allSatisfy({ chineseDigits[$0] != nil }) {
            // 二〇二六 reads digit by digit.
            total = integer.reduce(0) { $0 * 10 + (chineseDigits[$1] ?? 0) }
        } else {
            for character in integer {
                if let digit = chineseDigits[character] {
                    number = digit
                } else if let unit = smallUnits[character] {
                    section += (number == 0 ? 1 : number) * unit
                    number = 0
                } else if let unit = largeUnits[character] {
                    total += (section + number) * unit
                    section = 0
                    number = 0
                }
            }
            total += section + number
        }
        guard parts.count > 1, let fraction = parts.last, !fraction.isEmpty else { return String(total) }
        return String(total) + "." + fraction.map { String(chineseDigits[$0] ?? 0) }.joined()
    }
}
