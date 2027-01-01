import Foundation

/// One word or number in a dictation's final text that deserves a look before
/// it is sent (AD-104). Flags never use engine confidence: they come from what
/// refinement changed, from the shape of the word and from the speech guards.
public struct DictationFlag: Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A number refinement added, removed or changed, or a day it replaced with another.
        case number
        /// A negation refinement added or removed.
        case negation
        /// A name or term refinement introduced that the speech did not contain.
        case newTerm
        /// A word shaped like code (camelCase, snake_case, a path or a flag).
        case identifier
        /// A local speech guard cut a loop or decoded the audio again.
        case recognition
    }

    public var kind: Kind
    /// The flagged token as it appears in the final text (or the raw transcript
    /// when refinement removed it).
    public var text: String
    /// The token with a few characters of context.
    public var snippet: String
    /// Whether this flag keeps a requested send from pressing Return.
    public var holdsSend: Bool

    public init(kind: Kind, text: String, snippet: String, holdsSend: Bool = true) {
        self.kind = kind
        self.text = text
        self.snippet = snippet
        self.holdsSend = holdsSend
    }
}

/// Finds high-risk words in a dictation (AD-104, flag version 0). LLMs tolerate
/// spoken filler and small typos; they do not tolerate a wrong identifier,
/// number or negation, so only those are flagged. Ordinary cleanup (casing,
/// punctuation, filler removal) is never flagged.
public enum HighRiskFlags {
    /// At most this many flags are kept for one dictation.
    public static let maximumStored = 20
    /// At most this many are listed in the recording window.
    public static let maximumShown = 3

    /// `raw` is the speech transcript, `final` the text that will be delivered.
    /// `vocabulary` holds the user's preferred spellings, which never flag.
    /// `identifiersHoldSend` false keeps identifier flags visible but lets a
    /// requested send continue.
    public static func flags(raw: String, final: String, vocabulary: [String] = [],
                             adjustments: [TranscriptAdjustment] = [],
                             identifiersHoldSend: Bool = true, speechLanguages: [String] = []) -> [DictationFlag] {
        assess(raw: raw, final: final, vocabulary: vocabulary, adjustments: adjustments,
               identifiersHoldSend: identifiersHoldSend, speechLanguages: speechLanguages).flags
    }

    /// A full list is not necessarily truncated. Only a further distinct risk
    /// requires full-text review. Never let advisory identifiers crowd out a hold.
    static func assess(raw: String, final: String, vocabulary: [String] = [],
                       adjustments: [TranscriptAdjustment] = [], identifiersHoldSend: Bool = true, speechLanguages: [String] = [])
        -> (flags: [DictationFlag], overflow: Bool) {
        var overflow = false
        var result: [DictationFlag] = []
        var seen = Set<String>()
        func add(_ kind: DictationFlag.Kind, _ token: String, in text: String, holdsSend: Bool = true, at range: Range<String.Index>? = nil, including place: Range<String.Index>? = nil) {
            let key = "\(kind.rawValue)|\(token.lowercased())"
            guard !seen.contains(key) else { return }
            if result.count == maximumStored {
                overflow = true
                guard holdsSend, let advisory = result.lastIndex(where: { !$0.holdsSend }) else { return }
                result.remove(at: advisory)
            }
            seen.insert(key)
            result.append(DictationFlag(kind: kind, text: token, snippet: snippet(for: token, in: text, context: kind == .negation ? 16 : 8, at: range, including: place), holdsSend: holdsSend))
        }
        let known = Set(vocabulary.flatMap { term in words(in: term).map { $0.lowercased() } } + vocabulary.map { $0.lowercased() })

        if adjustments.contains(where: { [.repetitionTrimmed, .languageRetried, .emptyRetried].contains($0) }) {
            let token = String(final.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
            if !token.isEmpty { add(.recognition, token, in: final) }
        }

        // Amounts compare by what they mean: 三百, 300 and 3百 are one amount, 三點半 and 3:30 one time.
        // Membership alone misses swapped values and dropped repeats.
        let numbers = SpokenNumbers.match(raw: raw, final: final, speechLanguages: speechLanguages)
        let days = SpokenDays.match(raw: raw, final: final, numbers: numbers)
        let corrections = SpokenCorrections(raw: raw, final: final, numbers: numbers, days: days)
        // 三萬不對五萬 → 五萬 lost an amount that was taken back.
        func isTakenBack(_ range: NSRange) -> Bool { corrections.resolved.contains { NSIntersectionRange($0.taken, range) == range } }
        // 明天三點不對後天三點 → 後天三點: the time went with the day, and the match may miss the one that stayed.
        let added = numbers.added, missing = numbers.missing.filter { amount in
            !isTakenBack(amount.range) && !numbers.raw.contains { SpokenNumbers.same($0, amount) && isTakenBack($0.range) }
        }
        func add(_ amount: SpokenNumbers.Amount, in text: String) {
            add(.number, amount.display, in: text, at: Range(amount.range, in: text), including: Range(amount.place, in: text))
        }
        for amount in added { add(amount, in: final) }
        for amount in missing { add(amount, in: raw) }
        if added.isEmpty, missing.isEmpty {
            let moved = numbers.moved
            for amount in moved where !corrections.resolved.contains(where: { $0.negator != nil && $0.explains(amount) }) { add(amount, in: final) }
            // The amounts can stay in order while their owners swap places.
            // Require the same unique labels on each side and changed bindings.
            let displays = digitDisplays(final)
            if moved.isEmpty, raw != final, Set(displays.map(\.text)).count >= 2, displays.count == digitDisplays(raw).count {
                for index in reassignedAmounts(raw: raw, final: final, amounts: displays.map(\.text)) {
                    add(.number, displays[index].text, in: final, at: Range(displays[index].range, in: final))
                }
            }
        }

        // 明天的會議 → 昨天的會議. 今晚八點 → 明早八點 is listed once, with its time.
        for day in days.changes.map(\.written) where !added.contains(where: { NSIntersectionRange($0.place, day.range).length > 0 }) {
            if let range = Range(day.range, in: final) { add(.number, String(final[range]), in: final, at: range) }
        }

        // The 不 of 不對 went with what it took back, and the 不是 before that amount came for it.
        let before = negations(in: raw).filter { !isTakenBack(NSRange($0.range, in: raw)) }
        let after = negations(in: final).filter { negation in
            !corrections.resolved.contains { $0.negator.map { NSIntersectionRange($0, NSRange(negation.range, in: final)).length > 0 } ?? false }
        }
        if before.count != after.count {
            let extra = after.count > before.count
            let source = extra ? after : before
            let other = extra ? before : after
            let old = Dictionary(grouping: other, by: \.marker)
            let new = Dictionary(grouping: source, by: \.marker)
            for negation in source where (new[negation.marker]?.count ?? 0) > (old[negation.marker]?.count ?? 0) {
                add(.negation, negation.marker, in: extra ? final : raw, at: negation.range)
            }
        } else if !before.isEmpty, raw != final {
            // Comparing in order would flag harmless reordering of entire clauses.
            // Look for an action that lost its negation and another that gained it.
            let lost = Set(before.compactMap(\.action)).subtracting(after.compactMap(\.action))
            let gained = Set(after.compactMap(\.action)).subtracting(before.compactMap(\.action))
            if !lost.isEmpty, !gained.isEmpty,
               lost.contains(where: { final.localizedCaseInsensitiveContains($0) }) {
                for match in after {
                    guard let action = match.action, gained.contains(action),
                          raw.localizedCaseInsensitiveContains(action) else { continue }
                    add(.negation, match.marker, in: final, at: match.range)
                }
            }
        }

        // 星期四不對是星期五 became 星期四，不是星期五: as many negations, and the opposite.
        for range in corrections.reversed.compactMap({ Range($0, in: final) }) { add(.negation, String(final[range]), in: final, at: range) }
        for amount in corrections.kept { add(amount, in: final) }
        for range in corrections.keptWords.compactMap({ Range($0, in: final) }) { add(.newTerm, String(final[range]), in: final, at: range) }

        let rawWords = Set(words(in: raw).map { $0.lowercased() })
        for occurrence in wordOccurrences(in: final) {
            let word = occurrence.word
            let lower = word.lowercased()
            guard !known.contains(lower), !numbers.isSaidUnit(word, at: occurrence.range) else { continue }
            if isIdentifier(word) {
                add(.identifier, word, in: final, holdsSend: identifiersHoldSend)
            } else if !rawWords.contains(lower), isNameLike(word, sentenceStart: occurrence.sentenceStart) {
                add(.newTerm, word, in: final)
            }
        }
        return (result, overflow)
    }

    /// Flags that keep a requested send from pressing Return.
    public static func holdingSend(_ flags: [DictationFlag]) -> [DictationFlag] {
        flags.filter(\.holdsSend)
    }

    // MARK: - Tokens

    static let latinWord = try! NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9]*(?:[._/:#+-][A-Za-z0-9]+)*|--?[A-Za-z][A-Za-z0-9-]*")
    static let digitRun = try! NSRegularExpression(pattern: "(?<![0-9])[-−+]?[0-9０-９]+(?:[.,:/][0-9０-９]+)*[%％]?")

    static func words(in text: String) -> [String] {
        wordOccurrences(in: text).map(\.word)
    }

    struct Occurrence { let word: String; let sentenceStart: Bool; let range: NSRange }

    static func wordOccurrences(in text: String) -> [Occurrence] {
        let ns = text as NSString
        return latinWord.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            let word = ns.substring(with: match.range)
            var index = match.range.location - 1
            var start = true
            while index >= 0 {
                let character = ns.character(at: index)
                if let scalar = Unicode.Scalar(character), CharacterSet.whitespaces.contains(scalar) || scalar == "\"" || scalar == "(" || scalar == "“" || scalar == "「" {
                    index -= 1
                    continue
                }
                let previous = Character(Unicode.Scalar(character) ?? " ")
                start = ".!?。！？\n:：".contains(previous)
                break
            }
            return Occurrence(word: word, sentenceStart: start, range: match.range)
        }
    }

    private static func digitDisplays(_ text: String) -> [(text: String, range: NSRange)] {
        let ns = text as NSString
        return digitRun.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { (ns.substring(with: $0.range), $0.range) }
    }

    /// Negating words in the interface's and speech's main languages.
    static let latinNegations: Set<String> = [
        "not", "no", "never", "none", "nothing", "nobody", "neither", "nor", "cannot",
        "don't", "doesn't", "didn't", "won't", "wouldn't", "can't", "couldn't", "shouldn't",
        "isn't", "aren't", "wasn't", "weren't", "haven't", "hasn't", "hadn't", "mustn't",
        "dont", "doesnt", "didnt", "wont", "cant", "isnt", "arent",
        "nunca", "jamás", "jamas", "ni", "nada", "nadie", "ningún", "ninguno", "ninguna",
    ]
    static let cjkNegations = ["沒有", "没有", "不要", "別", "别", "不", "沒", "没", "未", "無", "无", "勿", "ない", "ません", "なかった", "ず", "안", "않", "못"]

    private struct Negation {
        var marker: String
        var range: Range<String.Index>
        var action: String?
    }

    // Prefer longer markers ("不要" before "不"). Preserve source offsets for
    // repeated markers, instead of always showing the first "not" in a paragraph.
    static let negativeToken: NSRegularExpression = {
        let words = latinNegations.sorted().map { $0.replacingOccurrences(of: "'", with: "['’]") }
        let latin = #"(?<![\p{L}'’])(?:"# + words.joined(separator: "|") + #")(?![\p{L}'’])"#
        return try! NSRegularExpression(pattern: ([latin] + cjkNegations).joined(separator: "|"), options: [.caseInsensitive])
    }()

    private static func negations(in text: String) -> [Negation] {
        negativeToken.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let marker = text[range].lowercased().replacingOccurrences(of: "’", with: "'")
            let tail = text[range.upperBound...]
            let word = tail.drop(while: { $0 == " " || $0 == "\t" }).prefix(while: { $0.isLetter })
            var action: String?
            if word.count >= 2 {
                if latinNegations.contains(marker), tail.first?.isWhitespace == true {
                    action = word.lowercased()
                } else if ["不要", "別", "别", "不", "未", "勿"].contains(marker) {
                    action = word.prefix(4).lowercased()
                }
            }
            return Negation(marker: marker, range: range, action: action)
        }
    }

    private static func reassignedAmounts(raw: String, final: String, amounts: [String]) -> [Int] {
        func labels(_ text: String) -> (left: [String], right: [String]) {
            var left: [String] = [], right: [String] = []
            for match in digitRun.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text) else { continue }
                let prefix = text[..<range.lowerBound].reversed().drop(while: \.isWhitespace).prefix(while: \.isLetter)
                let suffix = text[range.upperBound...].drop(while: \.isWhitespace).prefix(while: \.isLetter)
                left.append(String(prefix.reversed()).lowercased())
                right.append(suffix.lowercased())
            }
            return (left, right)
        }
        let before = labels(raw), after = labels(final)
        for (old, new) in [(before.left, after.left), (before.right, after.right)] {
            guard old.count == amounts.count, new.count == old.count, old != new,
                  !old.contains(""), Set(old).count == old.count, Set(old) == Set(new) else { continue }
            let original = Dictionary(uniqueKeysWithValues: zip(old, amounts))
            let changed = new.indices.filter { original[new[$0]] != amounts[$0] }
            if !changed.isEmpty { return changed }
        }
        return []
    }

    /// camelCase, snake_case, dotted names, paths, URLs and command flags.
    static func isIdentifier(_ word: String) -> Bool {
        if word.hasPrefix("-") { return true }
        // 7 p.m. is a time.
        if ["a.m", "p.m"].contains(word.lowercased()) { return false }
        if word.contains("_") || word.contains("/") || word.contains("#") { return true }
        if word.contains("."), word.split(separator: ".").count >= 2, !word.hasSuffix(".") { return true }
        let scalars = Array(word.unicodeScalars)
        for index in scalars.indices.dropFirst() where CharacterSet.uppercaseLetters.contains(scalars[index])
            && CharacterSet.lowercaseLetters.contains(scalars[index - 1]) {
            return true // camelCase or PascalCase with an inner capital
        }
        if word.rangeOfCharacter(from: .decimalDigits) != nil, word.rangeOfCharacter(from: .letters) != nil { return true }
        return false
    }

    /// A capitalized word outside a sentence start, or an all-capitals acronym.
    static func isNameLike(_ word: String, sentenceStart: Bool) -> Bool {
        guard word.count >= 2, let first = word.unicodeScalars.first else { return false }
        let upper = CharacterSet.uppercaseLetters
        if word.unicodeScalars.allSatisfy({ upper.contains($0) }) { return true }
        return upper.contains(first) && !sentenceStart
    }

    /// The token with a few characters on each side, and all of `place`: a number is never cut from its unit.
    static func snippet(for token: String, in text: String, context: Int = 8, at occurrence: Range<String.Index>? = nil, including place: Range<String.Index>? = nil) -> String {
        guard let range = occurrence ?? text.range(of: token) else { return token }
        var start = text.index(range.lowerBound, offsetBy: -context, limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(range.upperBound, offsetBy: context, limitedBy: text.endIndex) ?? text.endIndex
        if let place { (start, end) = (min(start, place.lowerBound), max(end, place.upperBound)) }
        var result = String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if start != text.startIndex { result = "…" + result }
        if end != text.endIndex { result += "…" }
        return result
    }
}
