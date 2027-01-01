import Foundation
import NaturalLanguage

/// One place in the text to paste that deserves a look before pasting (AD-190).
/// Ranges address the immutable proposal and the speech transcript it came from.
public struct ReviewMark: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable {
        /// Refinement reworded this part.
        case changed
        /// A changed number, day or negation, a new name or term, an identifier,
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
                               dictionary: [DictionaryEntry] = [], recentTerms: [String] = [], speechLanguages: [String] = []) -> Result {
        let rawText = raw as NSString, finalText = final as NSString
        let numbers = SpokenNumbers.match(raw: raw, final: final, speechLanguages: speechLanguages), days = SpokenDays.match(raw: raw, final: final, numbers: numbers)
        let (old, new) = tokens(raw: raw, final: final, numbers: numbers)
        var vocabulary = VocabularyWords(dictionary)
        let spoken = entries(dictionary, in: raw)
        let recent = Set(recentTerms.flatMap { term in [fold(term)] + tokens(in: term).map(\.key) })
        let isTimed = numbers.raw.contains { $0.stated != nil } && numbers.final.contains { $0.stated != nil }
        let spokenHalves = isTimed ? SpokenNumbers.halvesOfDay(in: raw) : []
        let writtenHalves = isTimed ? SpokenNumbers.halvesOfDay(in: final) : []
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
        struct Hunk {
            var old: Range<Int>, new: Range<Int>
            /// What the hunk holds besides its tokens: the $ of $500.
            var oldPlace: NSRange?, newPlace: NSRange?
        }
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

        // 五百公克 → 500 公斤 is one place: taking only the 五百 back would leave 公斤, which nobody said. The place grows over
        // the whole unit on both sides, with the words both texts share in between.
        struct Place { let tokens: Range<Int>, range: NSRange, unit: String, isChanged: Bool }
        func place(_ range: NSRange, _ tokens: [Token], unit: String, isChanged: Bool) -> Place? {
            let covered = tokens.indices.filter { NSIntersectionRange(tokens[$0].range, range).length > 0 }
            guard let first = covered.first, let last = covered.last else { return nil }
            return Place(tokens: first..<(last + 1), range: range, unit: unit, isChanged: isChanged)
        }
        func places(_ amounts: [SpokenNumbers.Amount], _ tokens: [Token], in text: NSString, isChanged: (Int) -> Bool) -> [Place] {
            amounts.indices.compactMap { index in
                let amount = amounts[index]
                let before = NSRange(location: amount.place.location, length: amount.range.location - amount.place.location)
                let after = NSRange(location: NSMaxRange(amount.range), length: NSMaxRange(amount.place) - NSMaxRange(amount.range))
                let unit = [before, after].map { fold(text.substring(with: $0)).filter { !$0.isWhitespace } }.joined(separator: "#")
                return place(amount.place, tokens, unit: unit, isChanged: isChanged(index))
            }
        }
        // The 天 that 明天 and 昨天 share belongs to the day.
        let oldPlaces = places(numbers.raw, old, in: rawText, isChanged: numbers.isMissing) + days.changes.compactMap { place($0.said.range, old, unit: "said", isChanged: true) }
        let newPlaces = places(numbers.final, new, in: finalText, isChanged: numbers.isAdded) + days.changes.compactMap { place($0.written.range, new, unit: "written", isChanged: true) }
        let origins = Dictionary(uniqueKeysWithValues: pairs.map { ($0.value, $0.key) })
        func union(_ a: NSRange?, _ b: NSRange?) -> NSRange? { a.map { a in b.map { NSUnionRange(a, $0) } ?? a } ?? b }
        func union(_ a: Range<Int>, _ b: Range<Int>) -> Range<Int> { a.isEmpty ? b : b.isEmpty ? a : min(a.lowerBound, b.lowerBound)..<max(a.upperBound, b.upperBound) }
        for index in hunks.indices.reversed() where !(numbers.added.isEmpty && numbers.missing.isEmpty && days.changes.isEmpty) && hunks.indices.contains(index) {
            var hunk = hunks[index]
            while true {
                let said = oldPlaces.filter { $0.tokens.overlaps(hunk.old) }, wrote = newPlaces.filter { $0.tokens.overlaps(hunk.new) }
                guard (said + wrote).contains(where: \.isChanged), said.map(\.unit).filter({ $0 != "#" }) != wrote.map(\.unit).filter({ $0 != "#" }) else { break }
                var next = hunk
                for place in said { (next.old, next.oldPlace) = (union(next.old, place.tokens), union(next.oldPlace, place.range)) }
                for place in wrote { (next.new, next.newPlace) = (union(next.new, place.tokens), union(next.newPlace, place.range)) }
                for token in next.old { if let pair = pairs[token] { next.new = union(next.new, pair..<(pair + 1)) } }
                for token in next.new { if let pair = origins[token] { next.old = union(next.old, pair..<(pair + 1)) } }
                for other in hunks where other.old.overlaps(next.old) || other.new.overlaps(next.new) {
                    next = Hunk(old: union(next.old, other.old), new: union(next.new, other.new), oldPlace: union(next.oldPlace, other.oldPlace), newPlace: union(next.newPlace, other.newPlace))
                }
                let isGrown = next.old != hunk.old || next.new != hunk.new
                hunk = next
                if !isGrown { break }
            }
            let first = hunks.firstIndex { $0.old.overlaps(hunk.old) || $0.new.overlaps(hunk.new) } ?? index
            let last = hunks.lastIndex { $0.old.overlaps(hunk.old) || $0.new.overlaps(hunk.new) } ?? index
            hunks.replaceSubrange(first...last, with: [hunk])
        }

        func span(_ tokens: [Token], _ range: Range<Int>, in text: NSString, after: Int?, with place: NSRange?) -> NSRange {
            guard let first = range.first, let last = range.last else {
                // An empty side sits right after the previous token (or at the start).
                let location = after.map { NSMaxRange(tokens[$0].range) } ?? 0
                return NSRange(location: min(location, text.length), length: 0)
            }
            let covered = NSUnionRange(tokens[first].range, tokens[last].range)
            return place.map { NSUnionRange(covered, $0) } ?? covered
        }

        let corrections = SpokenCorrections(raw: raw, final: final, numbers: numbers, days: days)
        // Another negation that went along is still a change: 不要約星期一不對不要約星期二 is no 約星期二.
        let untaken = NSMutableString(string: raw)
        for correction in corrections.resolved.sorted(by: { $0.taken.location > $1.taken.location }) where NSMaxRange(correction.taken) <= untaken.length {
            untaken.deleteCharacters(in: correction.taken)
        }
        let keepsNegations = !corrections.resolved.isEmpty && negationMarkers(in: untaken as String) == negationMarkers(in: final)
        var marks: [ReviewMark] = []
        var changedTokens = 0
        for hunk in hunks {
            let oldTokens = old[hunk.old].filter { !$0.isFiller }
            let newTokens = Array(new[hunk.new])
            let oldKey = oldTokens.map(\.key).joined(), newKey = newTokens.map(\.key).joined()
            guard oldKey != newKey, withoutCJKFillers(oldKey) != newKey else { continue }
            let source = span(old, hunk.old, in: rawText, after: hunk.old.lowerBound > 0 ? hunk.old.lowerBound - 1 : nil, with: hunk.oldPlace)
            let target = span(new, hunk.new, in: finalText, after: hunk.new.lowerBound > 0 ? hunk.new.lowerBound - 1 : nil, with: hunk.newPlace)
            let before = rawText.substring(with: source), after = finalText.substring(with: target)
            // Joining or splitting words ("swift UI" → SwiftUI) is spacing, except
            // a changed capital inside one identifier (getUserName → getUsername).
            let identifierCase = oldTokens.count == 1 && newTokens.count == 1
                && oldTokens[0].kind == .identifier && newTokens[0].kind == .identifier
            let oldNumbers = oldTokens.filter { $0.kind == .number }.map(\.key).sorted()
            let newNumbers = newTokens.filter { $0.kind == .number }.map(\.key).sorted()
            // 50% → 50 and 3.5 → 35 are more than punctuation.
            let changesNumber = before != after && !oldNumbers.isEmpty && !newNumbers.isEmpty && oldNumbers != newNumbers
            if !identifierCase, !changesNumber, loose(before) == loose(after) { continue }
            // A Vocabulary alias replaced by its preferred spelling is the user's own rule.
            if !spoken.isEmpty, !before.isEmpty,
               tokens(in: DictionaryPostProcessor.apply(before, entries: spoken)).map(\.key).joined() == newKey {
                continue
            }
            // The words both texts share inside a place are no change.
            changedTokens += hunk.old.filter { pairs[$0] == nil && !old[$0].isFiller }.count + hunk.new.filter { origins[$0] == nil }.count
            var reasons = Set<ReviewMark.Reason>()
            let isTakenBack = newTokens.isEmpty && keepsNegations && corrections.resolved.contains { NSIntersectionRange($0.whole, source) == source }
            if oldNumbers != newNumbers, !isTakenBack { reasons.insert(.number) }
            if days.changes.contains(where: { NSIntersectionRange($0.written.range, target).length > 0 }) { reasons.insert(.number) }
            // 下午的會議三點 → 上午的會議三點: the hour is written alike, so the changed word is marked.
            // 저녁 일곱 시 and 오후 7시 are one time.
            if !numbers.added.isEmpty || !numbers.missing.isEmpty,
               let spoken = spokenHalves.first(where: { NSIntersectionRange($0.range, source).length > 0 }),
               let written = writtenHalves.first(where: { NSIntersectionRange($0.range, target).length > 0 }),
               spoken.hour != written.hour { reasons.insert(.number) }
            var negations = negationMarkers(in: before)
            // "Tuesday, no, Wednesday" or "Tom, I mean, Mara": a correction word
            // within six words after what it takes back is a self-correction, which
            // refinement removes with those words while the words after it stay.
            let corrects = isTakenBack || (newTokens.isEmpty && pairs[hunk.old.upperBound] != nil
                && correctsItself(Array(old[hunk.old].prefix(8))))
            if isTakenBack { negations = negationMarkers(in: after) } else if corrects { negations = negationMarkers(in: withoutCorrectionWords(fold(before))) }
            if negations != negationMarkers(in: after) { reasons.insert(.negation) }
            // Removed names and identifiers matter as much as added ones.
            if newTokens.isEmpty, !corrects {
                for token in oldTokens {
                    let word = rawText.substring(with: token.range)
                    if token.kind == .identifier, HighRiskFlags.isIdentifier(word), !vocabulary.contains(token) { reasons.insert(.identifier) }
                    if token.kind == .word,
                       spokenNames.contains(where: { NSIntersectionRange($0, token.range).length > 0 })
                        || (capitalsMarkNames && HighRiskFlags.isNameLike(word, sentenceStart: startsSentence(token.range, in: rawText))),
                       !vocabulary.contains(token) {
                        reasons.insert(.name)
                    }
                }
            }
            for token in newTokens {
                let word = finalText.substring(with: token.range)
                if numbers.isSaidUnit(word, at: token.range) { continue }
                if token.kind == .identifier, HighRiskFlags.isIdentifier(word), !vocabulary.contains(token) { reasons.insert(.identifier) }
                if !rawKeys.contains(token.key), !recent.contains(token.key), token.kind == .word,
                   names.contains(where: { NSIntersectionRange($0, token.range).length > 0 })
                    || (capitalsMarkNames && HighRiskFlags.isNameLike(word, sentenceStart: startsSentence(token.range, in: finalText))),
                   !vocabulary.contains(token) {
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
            // Word-by-word changes mean nothing here. Keep amounts the speech never had, and beside the same number in
            // another unit (700 MB → 700 GB) what was said. The 5 of 3–5 kg is listed with the 3.
            var missing = numbers.missing, listed = 0
            marks = numbers.added.compactMap { number in
                guard number.range.location >= listed else { return nil }
                guard let index = missing.firstIndex(where: { SpokenNumbers.isSameNumber($0, number) }) else {
                    return ReviewMark(level: .check, reasons: [.number], range: number.range, source: nil, original: "", proposed: number.display)
                }
                let source = missing.remove(at: index).place
                listed = NSMaxRange(number.place)
                return ReviewMark(level: .check, reasons: [.number], range: number.place, source: source,
                                  original: rawText.substring(with: source), proposed: finalText.substring(with: number.place))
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
        // In a text that was rewritten, and where no change of words holds the day.
        for change in days.changes where !marks.contains(where: { $0.level == .check && $0.reasons.contains(.number) && NSIntersectionRange($0.range, change.written.range).length > 0 }) {
            add(ReviewMark(level: .check, reasons: [.number], range: change.written.range, source: change.said.range,
                           original: rawText.substring(with: change.said.range), proposed: finalText.substring(with: change.written.range)), to: &marks)
        }
        // What the speaker settled on is negated, or what they took back is all that is left.
        for (range, reason) in corrections.reversed.map({ ($0, ReviewMark.Reason.negation) }) + corrections.kept.map({ ($0.range, .number) })
            + corrections.keptWords.map({ ($0, .name) })
        where !marks.contains(where: { $0.level == .check && $0.reasons.contains(reason) && NSIntersectionRange($0.range, sentenceRange(around: range.location, in: finalText)).length > 0 }) {
            let words = finalText.substring(with: range)
            add(ReviewMark(level: .check, reasons: [reason], range: range, source: nil, original: words, proposed: words), to: &marks)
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
        tokens(in: text, numbers: SpokenNumbers.amounts(in: text).filter { !$0.isSpelled || $0.isWord }.map { ($0.range, key($0)) })
    }

    /// Both texts at once, so amounts that mean the same get one key: 三點半 and 3:30.
    static func tokens(raw: String, final: String, numbers: SpokenNumbers.Match) -> ([Token], [Token]) {
        // A spelled number that explains no written one stays a word: 一起 holds no amount. Inside an
        // identifier (Kuan三 → Qwen3-ASR) the identifier is what there is to check.
        let names = identifierRanges(in: final)
        let explaining = Set(numbers.pairs.filter { index, _ in
            // "An hour" is one hour too.
            (!numbers.final[index].isSpelled || numbers.final[index].isWord) && !names.contains { NSIntersectionRange($0, numbers.final[index].range).length > 0 }
        }.values)
        let old = numbers.raw.indices.filter { !numbers.repeated.contains($0) }.filter { !numbers.raw[$0].isSpelled || numbers.raw[$0].isWord || explaining.contains($0) || numbers.isMissing($0) }
        let new = numbers.final.indices.filter { index in
            let amount = numbers.final[index]
            return !amount.isSpelled || amount.isWord || numbers.isAdded(index) || numbers.pairs[index].map { !numbers.raw[$0].isSpelled || numbers.raw[$0].isWord } == true
        }
        // 三四千 is one token for two amounts, and so is the 3,000–4,000 it became.
        let origins = Dictionary(uniqueKeysWithValues: numbers.pairs.map { ($0.value, $0.key) })
        func joined(_ amounts: [SpokenNumbers.Amount], _ others: [SpokenNumbers.Amount], _ pairs: [Int: Int], _ index: Int) -> Bool {
            guard index > 0 else { return false }
            if amounts[index - 1].range == amounts[index].range { return true }
            guard let first = pairs[index - 1], let second = pairs[index] else { return false }
            return second == first + 1 && others[first].range == others[second].range
        }
        func merged(_ indices: [Int], _ amounts: [SpokenNumbers.Amount], isJoined: (Int) -> Bool, key: (Int) -> String) -> [(range: NSRange, key: String)] {
            var result: [(range: NSRange, key: String)] = [], last = -1
            for index in indices {
                if last >= 0, last == index - 1, isJoined(index), let previous = result.popLast() {
                    result.append((NSUnionRange(previous.range, amounts[index].range), previous.key + key(index)))
                } else { result.append((amounts[index].range, key(index))) }
                last = index
            }
            return result
        }
        return (tokens(in: raw, numbers: merged(old, numbers.raw, isJoined: { joined(numbers.raw, numbers.final, origins, $0) }) { key(numbers.raw[$0]) }),
                tokens(in: final, numbers: merged(new, numbers.final, isJoined: { joined(numbers.final, numbers.raw, numbers.pairs, $0) }) {
                    key(numbers.pairs[$0].map { numbers.raw[$0] } ?? numbers.final[$0])
                }))
    }

    private static func key(_ amount: SpokenNumbers.Amount) -> String {
        "#" + amount.readings.sorted().joined(separator: "|") + (amount.magnitude.map { "×\($0)" } ?? "") + (amount.isAbout ? "~" : "")
            + (amount.quantity.map { "@" + $0.readings.sorted().joined(separator: "|") } ?? "")
    }

    private static func identifierRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        return HighRiskFlags.latinWord.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
            .filter { HighRiskFlags.isIdentifier(ns.substring(with: $0)) }
    }

    private static func tokens(in text: String, numbers: [(range: NSRange, key: String)]) -> [Token] {
        let ns = text as NSString
        var atoms: [Token] = []
        for range in identifierRanges(in: text) {
            // Case matters in code: getUserName and getUsername are different names.
            let word = ns.substring(with: range).folding(options: .widthInsensitive, locale: nil)
            atoms.append(Token(range: range, key: "`" + word, kind: .identifier, isFiller: false))
        }
        for number in numbers where !atoms.contains(where: { NSIntersectionRange($0.range, number.range).length > 0 }) {
            atoms.append(Token(range: number.range, key: number.key, kind: .number, isFiller: false))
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
        return markingPhraseFillers(result, in: ns)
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

    /// Case, width, curly apostrophes and Chinese script never count as a change.
    static func fold(_ word: String, convertsScript: Bool = true) -> String {
        let folded = word.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
        return convertsScript ? ChineseScriptConverter.convert(folded, to: .simplified) : folded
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

    // MARK: - Vocabulary

    /// Whether a word is one of Vocabulary's. Splitting a term into words takes over a millisecond, which made a long
    /// list hold up every paste, so only the terms that could hold the word are split.
    struct VocabularyWords {
        private let terms: [String]
        private lazy var letters = Self.letters(of: terms)
        private var answers: [String: Bool] = [:]

        init(_ entries: [DictionaryEntry]) { terms = DictionaryPostProcessor.vocabulary(entries) }

        mutating func contains(_ token: Token) -> Bool {
            if let answer = answers[token.key] { return answer }
            let isOneCharacter = token.key.count == 1
            let word = ReviewMarks.bytes(token.kind == .identifier ? token.key.dropFirst().lowercased() : token.key)
            let letters = self.letters
            let answer = terms.indices.contains { index in
                Self.mayHold(word, letters[index], isOneCharacter: isOneCharacter)
                    && (fold(terms[index]) == token.key || tokens(in: terms[index]).contains { $0.key == token.key })
            }
            answers[token.key] = answer
            return answer
        }

        /// Each term as its words are compared. Chinese is compared character by character, so it is converted that way.
        private static func letters(of terms: [String]) -> [[UInt8]] {
            var known: [Character: [UInt8]] = [:]
            return terms.map { term -> [UInt8] in
                if term.utf8.allSatisfy({ $0 < 0x80 }) { return Array(term.lowercased().utf8) }
                return term.flatMap { character in
                    if let bytes = known[character] { return bytes }
                    let bytes = ReviewMarks.bytes(fold(String(character)))
                    known[character] = bytes
                    return bytes
                }
            }
        }

        /// No word begins or ends between two Latin letters. One beside a number counts letter by letter: 3kg is 3, k and g.
        private static func mayHold(_ word: [UInt8], _ term: [UInt8], isOneCharacter: Bool) -> Bool {
            func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte) }
            guard let first = word.first, let last = word.last else { return true }
            var start = 0
            while let place = ReviewMarks.place(of: word, in: term, from: start) {
                let end = place + word.count
                if isOneCharacter || !(place > 0 && isLetter(first) && isLetter(term[place - 1])) && !(end < term.count && isLetter(last) && isLetter(term[end])) { return true }
                start = place + 1
            }
            return false
        }
    }

    /// The entries with a spelling that occurs in a text. No other one can replace a part of it.
    private static func entries(_ entries: [DictionaryEntry], in text: String) -> [DictionaryEntry] {
        // `DictionaryPostProcessor` compares lowercased characters and both forms of the Greek sigma as one.
        func letters(_ text: String) -> [UInt8] { bytes(text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "ς", with: "σ")) }
        guard !entries.isEmpty else { return [] }
        let text = letters(text)
        return entries.filter { entry in
            ([entry.term] + entry.aliases).contains { spelling in
                let spelling = letters(spelling)
                return !spelling.isEmpty && place(of: spelling, in: text, from: 0) != nil
            }
        }
    }

    /// Equal for two texts that Swift counts as equal.
    private static func bytes(_ text: some StringProtocol) -> [UInt8] { Array(text.decomposedStringWithCanonicalMapping.utf8) }

    private static func place(of part: [UInt8], in text: [UInt8], from start: Int) -> Int? {
        guard start + part.count <= text.count else { return nil }
        return text.withUnsafeBytes { text in
            part.withUnsafeBytes { part in
                guard let base = text.baseAddress, let found = memmem(base + start, text.count - start, part.baseAddress, part.count) else { return nil }
                return base.distance(to: found)
            }
        }
    }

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
}
