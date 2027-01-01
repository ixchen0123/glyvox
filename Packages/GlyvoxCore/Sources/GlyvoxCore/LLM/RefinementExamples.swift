import Foundation

/// Words that come from the language notes and not from the speaker (AD-433). Small models copied the notes'
/// own examples: "half past three" came back as "at four", 兩百 as 兩百毫秒, and a name nobody said as Maya.
///
/// The examples and lines are read from the notes this request sent, so an edited note needs no second list.
/// They are ordinary words too, so an answer is rejected only where nothing said, nothing that sounds like it
/// and nothing else in the request explains them.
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
    private lazy var saidSounds = said.filter { !$0.isCJK }.map { NoteSound($0.text) }
    private lazy var knownSounds = known.filter { !$0.isCJK }.map { NoteSound($0.text) }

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
            return !isHeard(written[place]) && !isNumberHeard(written[place].range) && !isWeekdaySaid(word.text) && !sounds(phrase, isNumber: !word.isCapitalized)
        }
    }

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

    private func isHeard(_ word: NoteWord) -> Bool {
        if heard.contains(word.text) { return true }
        // Another form of the same word: позвони, позвонить.
        return !word.isCJK && (said + known).contains { other in
            let shared = zip(word.text, other.text).prefix { $0 == $1 }.count
            return shared >= 4 && shared + 3 >= max(word.text.count, other.text.count)
        }
    }

    /// The same amount, written in any way. 4 pm and 16 are "four" on a clock, and 三八 may be 3.8.
    private func isNumberHeard(_ range: NSRange) -> Bool {
        numbers.final.indices.contains { index in
            let amount = numbers.final[index]
            guard NSIntersectionRange(amount.range, range).length > 0 else { return false }
            if numbers.pairs[index] != nil { return true }
            let values = Self.values(of: amount)
            return numbers.raw.contains { spoken in
                let others = Self.values(of: spoken)
                if !values.isDisjoint(with: others) { return true }
                return values.contains { value in
                    if let hour = Int(value), (1...12).contains(hour) { return others.contains { Int($0).map { (13...24).contains($0) && $0 % 12 == hour % 12 } == true } || Self.hours(of: spoken).contains(hour % 12) }
                    let digits = value.filter(\.isNumber)
                    return others.contains { other in
                        value.contains(".") ? other.filter(\.isNumber) == digits : Self.sharesDigits(digits, other.filter(\.isNumber))
                    }
                }
            }
        }
    }

    private static func values(of amount: SpokenNumbers.Amount) -> Set<String> { Set(amount.readings.filter { $0.hasPrefix("n:") }.map { String($0.dropFirst(2)) }) }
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

    /// Names of each day, Sunday first: in full in every language with a note, and short in the spoken ones.
    private func isWeekdaySaid(_ word: String) -> Bool {
        func isForm(_ a: String, _ b: String) -> Bool { a == b || a.count >= 5 && b.count >= 5 && a.dropLast(2) == b.dropLast(2) || a.count >= 5 && a.dropLast() == b.dropLast() }
        let days = Self.weekdays(PromptBuilder.languageNoteIDs, isShort: false)
        guard let day = days.firstIndex(where: { $0.contains { isForm($0, word) } }) else { return false }
        let names = days[day].union(Self.weekdays(request.speechLanguages, isShort: true)[day])
        return said.contains { spoken in names.contains { isForm($0, spoken.text) } }
    }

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

    /// Anything said, or held by the request, that sounds like these words.
    private func sounds(_ words: [NoteWord], isNumber: Bool = false) -> Bool {
        let text = words.map(\.text).joined(), target = NoteSound(text)
        guard !target.letters.isEmpty else { return false }
        if (saidSounds + knownSounds).contains(where: { target.resembles($0, isJoined: false, isNumber: isNumber) }) { return true }
        let isCJK = words.contains { $0.isCJK }, size = isCJK ? words.count : max(target.syllables, target.consonants.count)
        for list in [said, known] {
            if !isCJK, zip(list, list.dropFirst()).contains(where: { !$0.isCJK && !$1.isCJK && target.resembles(NoteSound($0.text + $1.text), isJoined: true) }) { return true }
            for length in (isCJK ? size...size : 1...max(1, size + 1)) where length <= list.count {
                for start in 0...(list.count - length) {
                    let window = list[start..<(start + length)]
                    if window.allSatisfy(\.isCJK), target.resembles(NoteSound(window.map(\.text).joined()), isJoined: true) { return true }
                }
            }
        }
        return isCJK && request.speechLanguages.contains("ja") && Self.reading(request.transcript).contains(Self.reading(text))
    }

    /// 水曜, すいよう and 水溶 are all "suiyou".
    private static func reading(_ text: String) -> String {
        let length = CFStringGetLength(text as CFString)
        guard length > 0, let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRange(location: 0, length: length), kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale) else { return text }
        var result = ""
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            result += CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String ?? " "
        }
        return result
    }
}
