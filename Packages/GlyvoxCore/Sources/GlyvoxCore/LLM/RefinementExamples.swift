import Foundation

/// Words that come from the language notes and not from the speaker (AD-433). Small models copied the notes'
/// own examples: "half past three" came back as "at four", 兩百 as 兩百毫秒, and a name nobody said as Maya.
///
/// The examples and lines are read from the notes this request sent, so an edited note needs no second list.
/// They are ordinary words too, so an answer is rejected only where nothing said, nothing that sounds like it
/// and nothing else in the request explains them. A number or weekday that took the place of another one is judged
/// by that place alone, since a "for" elsewhere says nothing about "at four".
extension RefinementFidelity {
    /// A → B in a note: what was spoken and what to write.
    struct NoteExample {
        let spoken: String, answer: String
        fileprivate let said: [NoteWord], written: [NoteWord]

        fileprivate init?(spoken: String, answer: String) {
            (self.spoken, self.answer) = (spoken, answer)
            (said, written) = (NoteWord.list(spoken), NoteWord.list(answer))
            if said.isEmpty || written.isEmpty { return nil }
        }

        /// Where a spoken correction differs, the same in both lists: three and four in "at three, no, at four" → at four.
        /// What it replaced stands beside the same words, or after them; a filler that only goes does not.
        fileprivate var corrected: Int? {
            let a = said.map(\.text), b = written.map(\.text)
            let kept = zip(a, b).prefix { $0 == $1 }.count
            guard a.count >= b.count + 2, kept < b.count, Array(a.suffix(b.count - kept)) == Array(b[kept...]) else { return nil }
            let replaced = a[kept..<(a.count - b.count + kept)]
            return kept > 0 || !Set(replaced).isDisjoint(with: b) ? kept : nil
        }
    }

    static func copiesNotes(_ output: String, for request: RefineRequest) -> Bool {
        let notes = PromptBuilder.languageNotes(for: request.speechLanguages, overrides: request.languageNoteOverrides)
        guard !notes.isEmpty else { return false }
        let copy = NoteCopy(output, for: request)
        return notes.contains { note in examples(in: note).contains(where: copy.holds) || copy.holdsLine(of: note) }
    }

    // MARK: - Reading a note

    private static let arrow = try! NSRegularExpression(pattern: "\\s*(?:-+>|=+>|→|⇒)\\s*")
    private static let quotes: [Character: Character] = ["\"": "\"", "“": "”", "「": "」", "『": "』", "«": "»", "‘": "’", "„": "“"]

    /// Every "A" -> B of a note, quoted or not.
    static func examples(in note: String) -> [NoteExample] {
        note.components(separatedBy: .newlines).flatMap { line -> [NoteExample] in
            let ns = line as NSString
            let arrows = arrow.matches(in: line, range: NSRange(location: 0, length: ns.length)).map(\.range)
            return arrows.indices.compactMap { index in
                let start = index == 0 ? 0 : NSMaxRange(arrows[index - 1])
                let end = index + 1 < arrows.count ? arrows[index + 1].location : ns.length
                let before = ns.substring(with: NSRange(location: start, length: arrows[index].location - start))
                let after = ns.substring(with: NSRange(location: NSMaxRange(arrows[index]), length: end - NSMaxRange(arrows[index])))
                return NoteExample(spoken: lastPhrase(of: before), answer: firstPhrase(of: after))
            }
        }
    }

    private static func lastPhrase(of text: String) -> String {
        if let close = text.last, let open = quotes.first(where: { $0.value == close })?.key, let start = text.dropLast().lastIndex(of: open) {
            return String(text[text.index(after: start)...].dropLast())
        }
        let start = text.range(of: "[;；。,，、：]|[.:]\\s|^\\s*[-*•]\\s", options: [.regularExpression, .backwards])
        // Backwards finds the last separator, so a bullet counts only when nothing else separates.
        return String(text[(start?.upperBound ?? text.startIndex)...]).trimmingCharacters(in: .whitespaces)
    }

    private static func firstPhrase(of text: String) -> String {
        if let open = text.first, let close = quotes[open], let end = text.dropFirst().firstIndex(of: close) {
            return String(text[text.index(after: text.startIndex)..<end])
        }
        let end = text.range(of: "[;；。,，、]|[.?!](?:\\s|$)", options: .regularExpression)
        return String(text[..<(end?.lowerBound ?? text.endIndex)]).trimmingCharacters(in: .whitespaces)
    }
}

/// A word, a number, or one Chinese, Japanese or Korean character, without case, accents and script variant.
private struct NoteWord {
    var text: String
    let range: NSRange
    let isCJK: Bool
    let isCapitalized: Bool

    static func list(_ text: String) -> [NoteWord] {
        var result: [NoteWord] = [], current = "", start = 0, offset = 0
        func flush() {
            guard !current.isEmpty else { return }
            result.append(NoteWord(text: fold(current), range: NSRange(location: start, length: offset - start), isCJK: false,
                                   isCapitalized: current.first?.isUppercase == true))
            current = ""
        }
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            let isNumber = character.isNumber
            if character.unicodeScalars.contains(where: RefinementFidelity.isCJK) {
                flush()
                let length = character.utf16.count
                result.append(NoteWord(text: String(character), range: NSRange(location: offset, length: length), isCJK: true, isCapitalized: false))
            } else if character.isLetter || isNumber {
                if let first = current.first, first.isNumber != isNumber { flush() }
                if current.isEmpty { start = offset }
                current.append(character)
            } else if ".,:٫".contains(character), current.last?.isNumber == true, index + 1 < characters.count, characters[index + 1].isNumber {
                current.append(character)
            } else {
                flush()
            }
            offset += character.utf16.count
        }
        flush()
        // The speaker's script and the note's may differ: 三点八 and 三點八.
        let han = result.indices.filter { result[$0].isCJK }
        let simplified = Array(ChineseScriptConverter.convert(han.map { result[$0].text }.joined(), to: .simplified))
        if simplified.count == han.count { for (index, character) in zip(han, simplified) { result[index].text = String(character) } }
        return result
    }

    private static func fold(_ word: String) -> String {
        // The vowels of Indic scripts are marks that folding would remove.
        if word.unicodeScalars.contains(where: { (0x0900...0x0DFF).contains($0.value) }) { return word.precomposedStringWithCanonicalMapping }
        let folded = word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // Often written the same at the end of an Arabic word.
        return folded.last == "ه" ? folded.dropLast() + "ة" : folded
    }
}

/// How a word sounds, roughly, whatever script it is written in: 瑪雅, マヤ and Maya.
private struct NoteSound {
    let letters: [Character]
    /// The kinds of consonants in order. Voicing, l and r, and n and ng make no difference.
    let consonants: String
    let startsWithVowel: Bool
    let syllables: Int

    init(_ text: String) {
        let isChinese = text.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
        var latin = (text.applyingTransform(.toLatin, reverse: false) ?? text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        if text.unicodeScalars.contains(where: { (0x0400...0x052F).contains($0.value) }) { latin = latin.replacingOccurrences(of: "j", with: "y") }
        letters = latin.filter { $0.isASCII && $0.isLetter }
        var kinds = "", previous: Character?, groups = 0, inVowels = false
        for (index, letter) in letters.enumerated() {
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            let isVowel = "aeiouwy".contains(letter)
            // The y of Maya and the i of Maia begin a syllable.
            let glides = "yi".contains(letter) && inVowels && next.map("aeou".contains) == true
            if isVowel, !inVowels || glides { groups += 1 }
            inVowels = isVowel
            let kind: Character? = switch letter {
            case "b", "f", "p", "v": "F"
            case "c": next.map("eih".contains) == true ? "S" : "K"
            case "g": previous == "N" ? nil : "K"
            case "k", "q": "K"
            case "j": isChinese ? "S" : nil
            case "s", "z", "x": "S"
            case "d", "t": "T"
            case "l": "L"
            case "r": next == nil ? nil : "L"
            case "m": "M"
            case "n": "N"
            default: nil
            }
            if letter == "x", !isChinese { kinds.append("K") }
            if let kind, kind != previous { kinds.append(kind) }
            previous = isVowel ? nil : kind ?? previous
        }
        consonants = kinds
        startsWithVowel = letters.first.map("aeiouh".contains) ?? false
        syllables = groups
    }

    /// `isJoined`: several words or characters read as one, which happens to sound like something more often.
    func resembles(_ other: NoteSound, isJoined: Bool, isNumber: Bool = false) -> Bool {
        guard !letters.isEmpty, !other.letters.isEmpty else { return false }
        if letters == other.letters { return true }
        let sameConsonants = consonants == other.consonants
        if sameConsonants, consonants.count >= 3 { return true }
        guard startsWithVowel == other.startsWithVowel, other.letters.count >= 3 else { return false }
        let changes = Self.changes(letters, other.letters)
        if isJoined { return sameConsonants && (changes <= 1 || changes == 2 && syllables == other.syllables && syllables > 1) }
        if changes <= 1, sameConsonants || letters.count >= 6 { return true }
        return sameConsonants && !isNumber && (changes == 2 || syllables == other.syllables && syllables > 1)
    }

    /// Letters to add, leave out, replace or swap with the next.
    private static func changes(_ a: [Character], _ b: [Character]) -> Int {
        var rows = [Array(0...b.count)]
        for i in 1...a.count {
            var row = [i]
            for j in 1...b.count {
                var least = min(rows[i - 1][j] + 1, row[j - 1] + 1, rows[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { least = min(least, rows[i - 2][j - 2] + 1) }
                row.append(least)
            }
            rows.append(row)
        }
        return rows[a.count][b.count]
    }
}

/// One answer, compared with one note after another.
private final class NoteCopy {
    private let request: RefineRequest
    private let output: String
    private let written: [NoteWord], said: [NoteWord]
    /// What the request holds beside the speech, where a name may come from.
    private let known: [NoteWord]
    private let heard: Set<String>
    private lazy var numbers = SpokenNumbers.match(raw: request.transcript, final: output, speechLanguages: request.speechLanguages)
    private var soundCache: [String: NoteSound] = [:]
    private struct SoundQuery: Hashable {
        let words: [String], isCJK: Bool, isNumber: Bool, orKnown: Bool
    }
    private var soundsFound: [SoundQuery: Bool] = [:]

    init(_ output: String, for request: RefineRequest) {
        (self.request, self.output) = (request, output)
        written = NoteWord.list(output)
        said = NoteWord.list(request.transcript)
        let context = request.context
        known = NoteWord.list((request.dictionary.map(\.term) + context.recentDictations
            + [context.textBeforeCursor, context.textAfterCursor, context.windowTitle, context.appName].compactMap { $0 }).joined(separator: "\n"))
        heard = Set(said.map(\.text))
    }

    // MARK: - Examples

    func holds(_ example: RefinementFidelity.NoteExample) -> Bool {
        // What the note corrects was said, so its answer is right.
        if !places(of: example.said, in: said).isEmpty { return false }
        if holdsSwap(example) { return true }
        if let index = example.corrected { return [example.written, example.said].contains { holdsCorrection($0, at: index) } }
        return [example.said, example.written].contains { holdsNumber($0) } || holdsPhrase(example.written)
    }

    /// The word a correction changed, beside a word of the example: "at four". A name needs nothing beside it.
    private func holdsCorrection(_ answer: [NoteWord], at index: Int) -> Bool {
        let word = answer[index]
        return written.indices.contains { place in
            guard written[place].text == word.text else { return false }
            let follows = index > 0 && place > 0 && written[place - 1].text == answer[index - 1].text
            let precedes = index + 1 < answer.count && place + 1 < written.count && written[place + 1].text == answer[index + 1].text
            guard follows || precedes || word.isCapitalized else { return false }
            // 네 and 水 sound like many words; 네 시 and 水曜 do not.
            let phrase = word.isCJK && precedes ? [written[place], written[place + 1]] : [written[place]]
            // Only a name may come from elsewhere in the request. Most texts hold a "for", which sounds like four.
            let isName = word.isCapitalized || !isNumberOrDay(written[place])
            return !isHeard(written[place], orKnown: isName) && !isNumberHeard(written[place].range) && !isWeekdaySaid(word.text)
                && !sounds(phrase, isNumber: !word.isCapitalized, orKnown: isName)
        }
    }

    // MARK: - In the place of something else

    /// A number or weekday of a text.
    private struct Value {
        let range: NSRange
        var amount: SpokenNumbers.Amount?
        var day: Int?
    }

    /// A number or weekday of the answer where the speech has another one that is gone: three in "at three for lunch"
    /// became four. `beside` holds the other words the speech has there, in which a correction may have been misheard.
    private struct Swap {
        let value: Value
        let words: ArraySlice<NoteWord>
        /// Half past three is a time of its own, so "four" needs the words of the example beside it.
        let needsNeighbor: Bool
        let beside: [[NoteWord]]
    }

    private lazy var swaps: [Swap] = {
        let raw = values(numbers.raw, said, shortDays: true), final = values(numbers.final, written, shortDays: false)
        /// Each explains one of the other text: "four people at three" has no second four.
        func unexplained(_ said: [Int]) -> (new: [Int], open: [Int]) {
            var open = said, new: [Int] = []
            for (index, value) in final.enumerated() {
                let paired = numbers.final.firstIndex { $0.range == value.range }.flatMap { numbers.pairs[$0] }.map { numbers.raw[$0].range }
                if let match = open.firstIndex(where: { raw[$0].range == paired }) ?? open.firstIndex(where: { value.day != nil && raw[$0].day == value.day }) {
                    open.remove(at: match)
                } else {
                    new.append(index)
                }
            }
            new.removeAll { index in open.contains { Self.isSame(final[index], raw[$0]) } }
            return (new, open)
        }
        var (new, open) = unexplained(Array(raw.indices))
        guard !final.isEmpty, !open.isEmpty else { return [] }

        let difference = written.map(\.text).difference(from: said.map(\.text))
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        let kept = Array(zip(written.indices.filter { !inserted.contains($0) }, said.indices.filter { !removed.contains($0) }))
        // 네 알겠습니다 (yes, I see) also reads as four pills. Where its words are still there and are no number, they
        // explain none elsewhere.
        let places = Dictionary(uniqueKeysWithValues: kept.map { ($0.1, $0.0) })
        let others = raw.indices.filter { index in
            said.indices.filter { NSIntersectionRange(said[$0].range, raw[index].range).length > 0 }.contains { word in
                guard let place = places[word] else { return true }
                return final.contains { NSIntersectionRange($0.range, written[place].range).length > 0 }
            }
        }
        if others.count < raw.count { (new, open) = unexplained(others) }
        guard !new.isEmpty, !open.isEmpty else { return [] }

        // Of 延遲 200 毫秒，不是兩百個 either may be the new one. The place tells.
        return final.indices.filter { index in new.contains { index == $0 || Self.isSame(final[index], final[$0]) } }.compactMap { index in
            let value = final[index], places = written.indices.filter { NSIntersectionRange(written[$0].range, value.range).length > 0 }
            guard let first = places.first, let last = places.last, !isVocabulary(first...last) else { return nil }
            // 네 시 may line up with the 네 (yes) of 네, 세 시, so the words of the number itself do not count.
            let before = kept.last { $0.0 < first } ?? (-1, -1), after = kept.first { $0.0 > last } ?? (written.count, said.count)
            let start = before.1 + 1, end = after.1
            guard start < end else { return nil }
            // The pm of three pm may be in both.
            func isInside(_ range: NSRange) -> Bool { said[start..<end].contains { NSIntersectionRange($0.range, range).length > 0 } }
            let others = raw.filter { isInside($0.range) }
            // The 二 of 下週二 is read as a number, which says nothing about Tuesday.
            guard let old = open.map({ raw[$0] }).last(where: { isInside($0.range) && ($0.day != nil) == (value.day != nil) }) else { return nil }
            // Halb vier is drei Uhr dreißig, and its vier is read alone. So is the 3 of 3h45.
            let parts = final.filter { part in part.day == nil && written[(before.0 + 1)..<after.0].contains { NSIntersectionRange($0.range, part.range).length > 0 } }
            let times = value.amount?.readings.filter { $0.lowercased().hasPrefix("t:") } ?? [], isTime = value.day != nil || !times.isEmpty
            guard isTime || parts.count == 1 && (others.count == 1 || Self.isNoSum(value, of: others)), times.isEmpty || times.contains(where: { $0.hasSuffix(":00") }) else { return nil }
            // For three hours is no "four hours", but at three, no, at for is.
            let replaced = said[start..<end].filter { NSIntersectionRange($0.range, old.range).length > 0 }
            let earlier = said[start..<end].filter { NSMaxRange($0.range) <= old.range.location }.dropLast()
            let later = said[start..<end].filter { $0.range.location >= NSMaxRange(old.range) }
            // 三點吧 may be 三點八.
            let isLonger = written[first...last].map(\.text).starts(with: replaced.map(\.text))
            return Swap(value: value, words: written[first...last], needsNeighbor: old.amount.map { Self.values(of: $0).isEmpty } == true,
                        beside: [Array(earlier), isLonger ? replaced + later : later])
        }
    }()

    private func holdsSwap(_ example: RefinementFidelity.NoteExample) -> Bool {
        guard !swaps.isEmpty else { return false }
        let words = example.said
        let values = values(SpokenNumbers.match(raw: example.spoken, final: "", speechLanguages: request.speechLanguages).raw, words, shortDays: false)
        return swaps.contains { swap in
            let same = values.compactMap { value -> [NoteWord]? in
                let places = words.indices.filter { NSIntersectionRange(words[$0].range, value.range).length > 0 }
                guard Self.isSame(swap.value, value), let first = places.first, let last = places.last else { return nil }
                let isBeside = swap.words.startIndex > 0 && first > 0 && written[swap.words.startIndex - 1].text == words[first - 1].text
                    || swap.words.endIndex < written.count && last + 1 < words.count && written[swap.words.endIndex].text == words[last + 1].text
                return swap.needsNeighbor && !isBeside ? nil : Array(words[first...last])
            }
            return !same.isEmpty && !(same + [Array(swap.words)]).contains { sounds($0, isNumber: true, in: swap.beside) }
        }
    }

    private func values(_ amounts: [SpokenNumbers.Amount], _ words: [NoteWord], shortDays: Bool) -> [Value] {
        let read = amounts.map { amount in
            let day = amount.readings.first { $0.hasPrefix("w:") }.flatMap { Int($0.dropFirst(2)) }.map { $0 % 7 }
            return Value(range: amount.range, amount: day == nil ? amount : nil, day: day)
        }
        let named = words.filter { word in !word.isCJK && word.text.count > 1 && !read.contains { NSIntersectionRange($0.range, word.range).length > 0 } }
            .compactMap { word in weekday(word.text, orShort: shortDays, isStrict: true).map { Value(range: word.range, day: $0) } }
        return (read + named).sorted { $0.range.location < $1.range.location }
    }

    private static func isSame(_ a: Value, _ b: Value) -> Bool {
        guard let first = a.amount, let second = b.amount else { return a.day != nil && a.day == b.day }
        return isSame(first, second) || isSame(second, first)
    }

    /// To three, no, to two is a correction, and four is neither. Two and two people are four, and drei Uhr dreißig is halb vier.
    private static func isNoSum(_ value: Value, of others: [Value]) -> Bool {
        func small(_ value: Value) -> Int? { value.amount.flatMap { values(of: $0).compactMap(Int.init).first { (1...12).contains($0) } } }
        // No more than three, so the product never overflows.
        guard others.count < 4, let whole = small(value) else { return false }
        let parts = others.compactMap(small)
        guard parts.count == others.count else { return false }
        return parts.reduce(0, +) != whole && parts.reduce(1, *) != whole
    }

    private func isNumberOrDay(_ word: NoteWord) -> Bool {
        numbers.final.contains { NSIntersectionRange($0.range, word.range).length > 0 } || weekday(word.text, orShort: false) != nil
    }

    /// The Four of "Four Seasons", when Vocabulary has it.
    private func isVocabulary(_ range: ClosedRange<Int>) -> Bool {
        request.dictionary.map { NoteWord.list($0.term) }.contains { term in
            places(of: term, in: written).contains { $0 <= range.lowerBound && $0 + term.count > range.upperBound }
        }
    }

    // MARK: - With what stands beside it

    /// A number with what stands beside it, 3.8 Flash and 兩百毫秒, where half of that was not said.
    /// A number with a decimal point is rare enough to need nothing beside it.
    private func holdsNumber(_ phrase: [NoteWord]) -> Bool {
        places(of: phrase, in: written).contains { start in
            let words = Array(written[start..<(start + phrase.count)])
            let amounts = numbers.final.filter { amount in words.contains { NSIntersectionRange($0.range, amount.range).length > 0 } }
            guard let amount = amounts.first else { return false }
            var unsaid = [!isNumberHeard(amount.range) && !sounds(words.filter { NSIntersectionRange($0.range, amount.range).length > 0 }, isNumber: true)]
            let rest = words.filter { word in !amounts.contains { NSIntersectionRange($0.range, word.range).length > 0 } }
            let unit = amount.quantity == nil ? [] : rest.filter { NSIntersectionRange($0.range, amount.place).length > 0 }
            if !unit.isEmpty { unsaid.append(!isUnitSaid(amount.quantity?.unit ?? "", unit)) }
            let others = rest.filter { word in !unit.contains { $0.range == word.range } }
            if !others.isEmpty { unsaid.append(!sounds(others) && others.filter { !isHeard($0) && !sounds([$0]) }.count * 2 > others.count) }
            return unsaid.count > 1 && unsaid.filter { $0 }.count * 2 >= unsaid.count
        } || holdsDecimal(phrase)
    }

    private func holdsDecimal(_ phrase: [NoteWord]) -> Bool {
        phrase.indices.contains { index in
            // 三點八 is three characters, 3.8 one word.
            let digits = phrase[index].isCJK ? Array(phrase[index...].prefix(3)) : [phrase[index]]
            return places(of: digits, in: written).contains { start in
                let words = Array(written[start..<(start + digits.count)])
                let range = NSUnionRange(words[0].range, words[words.count - 1].range)
                guard let amount = numbers.final.first(where: { $0.range == range }), amount.readings.contains(where: { $0.hasPrefix("n:") && $0.contains(".") }) else { return false }
                return !isNumberHeard(range) && !sounds(words, isNumber: true)
            }
        }
    }

    /// An example without a number, whole, where most words were not said.
    private func holdsPhrase(_ phrase: [NoteWord]) -> Bool {
        guard phrase.count >= (phrase.contains { $0.isCJK } ? 5 : 3) else { return false }
        return places(of: phrase, in: written).contains { start in
            let words = Array(written[start..<(start + phrase.count)])
            let unsaid = words.filter { !isHeard($0) && !sounds([$0]) }.count
            return unsaid >= 2 && unsaid * 2 >= words.count && !sounds(words)
        }
    }

    // MARK: - Lines

    /// A whole line or sentence of a note, or a long part of one, of which most was not said.
    func holdsLine(of note: String) -> Bool {
        let lines = note.components(separatedBy: .newlines)
        let sentences = lines.flatMap { $0.replacingOccurrences(of: "(?<=[。；;!?！？])|(?<=\\.)(?=\\s)", with: "\n", options: .regularExpression).components(separatedBy: "\n") }
        return (lines + sentences).contains { line in
            let words = NoteWord.list(line)
            guard words.count >= 6, written.count >= 6 else { return false }
            let length = min(words.count, 12)
            return (0...(words.count - length)).contains { start in
                let run = Array(words[start..<(start + length)])
                return !places(of: run, in: written).isEmpty && run.filter { heard.contains($0.text) }.count * 2 < run.count
            }
        }
    }

    private func places(of phrase: [NoteWord], in words: [NoteWord]) -> [Int] {
        guard !phrase.isEmpty, phrase.count <= words.count else { return [] }
        return (0...(words.count - phrase.count)).filter { start in phrase.indices.allSatisfy { words[start + $0].text == phrase[$0].text } }
    }

    // MARK: - What was said

    private func isHeard(_ word: NoteWord, orKnown: Bool = true) -> Bool {
        if heard.contains(word.text) { return true }
        // Another form of the same word: позвони, позвонить.
        return !word.isCJK && (orKnown ? said + known : said).contains { other in
            let shared = zip(word.text, other.text).prefix { $0 == $1 }.count
            return shared >= 4 && shared + 3 >= max(word.text.count, other.text.count)
        }
    }

    /// The same amount, written in any way. 4 pm and 16 are "four" on a clock, and 三八 may be 3.8.
    private func isNumberHeard(_ range: NSRange) -> Bool {
        numbers.final.indices.contains { index in
            let amount = numbers.final[index]
            guard NSIntersectionRange(amount.range, range).length > 0 else { return false }
            return numbers.pairs[index] != nil || numbers.raw.contains { Self.isSame(amount, $0) }
        }
    }

    private static func isSame(_ amount: SpokenNumbers.Amount, _ spoken: SpokenNumbers.Amount) -> Bool {
        let values = values(of: amount), others = Self.values(of: spoken)
        if !values.isDisjoint(with: others) { return true }
        return values.contains { value in
            if let hour = Int(value), (1...12).contains(hour) { return others.contains { Int($0).map { (13...24).contains($0) && $0 % 12 == hour % 12 } == true } || hours(of: spoken).contains(hour % 12) }
            let digits = value.filter(\.isNumber)
            return others.contains { other in
                value.contains(".") ? other.filter(\.isNumber) == digits : sharesDigits(digits, other.filter(\.isNumber))
            }
        }
    }

    private static func values(of amount: SpokenNumbers.Amount) -> Set<String> {
        let numbers = Set(amount.readings.filter { $0.hasPrefix("n:") }.map { String($0.dropFirst(2)) })
        // Sixteen hundred is also 16 on a clock.
        return numbers.union(numbers.compactMap(Int.init).filter { (1_300...2_400).contains($0) && $0 % 100 == 0 }.map { String($0 / 100) })
    }
    private static func hours(of amount: SpokenNumbers.Amount) -> Set<Int> {
        Set(amount.readings.filter { $0.lowercased().hasPrefix("t:") }.compactMap { Int($0.dropFirst(2).prefix { $0 != ":" }).map { $0 % 12 } })
    }

    /// A long number recognition heard almost right: 321 and 三二么.
    private static func sharesDigits(_ a: String, _ b: String) -> Bool {
        guard Set(a).subtracting("0").count >= 3 else { return false }
        return zip(a, b).filter { $0 == $1 }.count * 3 >= a.count * 2
    }

    /// 毫秒 for ms, milliseconds or m s. Another unit beside the number is no reason for this one.
    private func isUnitSaid(_ unit: String, _ words: [NoteWord]) -> Bool {
        if numbers.raw.contains(where: { $0.quantity?.unit == unit }) { return true }
        let letters = unit.lowercased()
        if zip(said, said.dropFirst()).contains(where: { $0.text + $1.text == letters }) { return true }
        if sounds(words) { return true }
        return !numbers.raw.contains { $0.quantity != nil } && words.contains { heard.contains($0.text) }
    }

    private func isWeekdaySaid(_ word: String) -> Bool {
        guard let day = weekday(word, orShort: false) else { return false }
        return said.contains { weekday($0.text, orShort: true) == day }
    }

    /// Which day a word names, Sunday first: in full in every language with a note, and short in the spoken ones.
    /// Loosely, "lunch" may be lunes and "months" Montag, which is only good enough to explain a word.
    private func weekday(_ word: String, orShort: Bool, isStrict: Bool = false) -> Int? {
        Self.forms(of: word).prefix(isStrict ? 2 : 3).lazy.compactMap { Self.weekdays[$0] }.first ?? (orShort ? shortWeekdays.firstIndex { $0.contains(word) } : nil)
    }

    /// Every form of every name, with the day.
    private static let weekdays = Dictionary(weekdays(PromptBuilder.languageNoteIDs, isShort: false).enumerated().flatMap { day, names in
        names.flatMap { forms(of: $0).map { ($0, day) } }
    }, uniquingKeysWith: { first, _ in first })

    /// The word, and without the endings that change it in a sentence: пятница, в пятницу.
    private static func forms(of word: String) -> [String] { word.count < 5 ? [word] : [word, "\(word.dropLast())-", "\(word.dropLast(2))--"] }

    private lazy var shortWeekdays = Self.weekdays(request.speechLanguages, isShort: true)

    private static func weekdays(_ languages: [String], isShort: Bool) -> [Set<String>] {
        var result = Array(repeating: Set<String>(), count: 7)
        for language in languages {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: language)
            for symbols in (isShort ? [formatter.shortWeekdaySymbols, formatter.shortStandaloneWeekdaySymbols] : [formatter.weekdaySymbols, formatter.standaloneWeekdaySymbols]) {
                for (day, name) in (symbols ?? []).enumerated() where day < 7 { if let first = NoteWord.list(name).first, !first.isCJK { result[day].insert(first.text) } }
            }
        }
        return result
    }

    /// Anything said, or held by the request, that sounds like these words. A long answer has the same ones many times, and
    /// each is compared with the whole speech, so that happens once.
    private func sounds(_ words: [NoteWord], isNumber: Bool = false, orKnown: Bool = true) -> Bool {
        let query = SoundQuery(words: words.map(\.text), isCJK: words.contains { $0.isCJK }, isNumber: isNumber, orKnown: orKnown)
        if let found = soundsFound[query] { return found }
        let found = sounds(words, isNumber: isNumber, in: orKnown ? [said, known] : [said])
        soundsFound[query] = found
        return found
    }

    private func sounds(_ words: [NoteWord], isNumber: Bool, in lists: [[NoteWord]]) -> Bool {
        let text = words.map(\.text).joined(), target = sound(text)
        guard !target.letters.isEmpty else { return false }
        if lists.joined().contains(where: { !$0.isCJK && target.resembles(sound($0.text), isJoined: false, isNumber: isNumber) }) { return true }
        let isCJK = words.contains { $0.isCJK }, size = isCJK ? words.count : max(target.syllables, target.consonants.count)
        for list in lists {
            if !isCJK, zip(list, list.dropFirst()).contains(where: { !$0.isCJK && !$1.isCJK && target.resembles(sound($0.text + $1.text), isJoined: true) }) { return true }
            for length in (isCJK ? size...size : 1...max(1, size + 1)) where length <= list.count {
                for start in 0...(list.count - length) {
                    let window = list[start..<(start + length)]
                    if window.allSatisfy(\.isCJK), target.resembles(sound(window.map(\.text).joined()), isJoined: true) { return true }
                }
            }
        }
        return isCJK && request.speechLanguages.contains("ja") && RefinementFidelity.japaneseReading(request.transcript).contains(RefinementFidelity.japaneseReading(text))
    }

    private func sound(_ text: String) -> NoteSound {
        if let cached = soundCache[text] { return cached }
        let sound = NoteSound(text)
        soundCache[text] = sound
        return sound
    }
}
