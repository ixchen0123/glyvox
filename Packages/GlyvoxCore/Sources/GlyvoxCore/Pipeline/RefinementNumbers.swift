import Foundation

/// What refinement answered, checked, with every number it changed put back as it was said (AD-473).
///
/// Models sometimes write another number: "the meeting at three" came back as "at four". Only that place is put back,
/// and the rest of the answer stays. It has to be the very place: a number that was said is gone, and one that nobody
/// said stands there instead. In doubt nothing changes here, and `HighRiskFlags` and `ReviewMarks` find it as before.
public struct CheckedRefinement: Equatable, Sendable {
    public let text: String
    public let violation: RefinementFidelity.Violation?
    /// How many places were put back. Only this may be logged.
    public let restored: Int

    /// Call this before the Chinese script and Vocabulary are applied: what it puts back are words as recognized.
    public init(_ output: String, for request: RefineRequest) {
        let checked = RefinementFidelity.check(output: output, for: request)
        let terms = DictionaryPostProcessor.vocabulary(request.dictionary) + PromptBuilder.recentTerms(request.context.recentDictations)
        // A TASK, selected text or the person's own rules may ask for other numbers. The number nobody said may be the
        // very one of an example in a note ("at four"), which alone refuses the answer: it is checked again below.
        let changed = (checked.violation == nil || checked.violation == .addsUnspoken) && request.keepsLength
            ? ChangedNumbers(raw: request.transcript, final: checked.text, terms: terms, speechLanguages: request.speechLanguages) : nil
        guard let changed, !changed.places.isEmpty else {
            (text, violation, restored) = (checked.text, checked.violation, 0)
            return
        }
        let again = RefinementFidelity.check(output: changed.putBack(), for: request)
        (text, restored) = (again.text, changed.places.count)
        // 兩次，一次一顆 → 一次，一次兩顆: putting one back is not enough, and the words as recognized lose nothing.
        func isChanged(_ final: String) -> Bool {
            HighRiskFlags.flags(raw: request.transcript, final: final, vocabulary: terms, speechLanguages: request.speechLanguages).contains { $0.kind == .number }
        }
        // The 17 of an iPhone 17 in Vocabulary may be written where only "iPhone" was heard.
        let isStillChanged = isChanged(again.text)
            && (terms.isEmpty || isChanged(ChangedNumbers.withoutUnsaid(of: terms, in: again.text, raw: request.transcript, speechLanguages: request.speechLanguages)))
        // "At four." for "the bank closes at three" is nothing but the example, whatever number it holds.
        // The 75 refused answers that were right once the number was back all kept 82 percent or more.
        let isCopy = checked.violation != nil && RefinementFidelity.shareKept(of: request.transcript, in: again.text) < 0.8
        violation = again.violation ?? (isStillChanged || isCopy ? .addsUnspoken : nil)
    }

    /// The same on a thread of its own, since a long text full of numbers takes a while. Ask whether the work was
    /// cancelled before using it.
    public static func of(_ output: String, for request: RefineRequest) async -> Self {
        await withTaskExecutorPreference(BlockingWorkQueue(label: "com.ixchen.glyvox.refinement-check")) { await made(output, for: request) }
    }

    private nonisolated static func made(_ output: String, for request: RefineRequest) async -> Self { Self(output, for: request) }
}

/// The places where `final` holds another number, or another day, than `raw` has there.
struct ChangedNumbers {
    struct Place: Equatable {
        /// In `final`, with the unit.
        var range: NSRange
        /// What was said there.
        var words: String
    }
    private(set) var places: [Place] = []
    private let final: NSString

    /// `terms`: Vocabulary and the names of recent dictations, whose numbers refinement may write: GPT-5.5.
    init(raw: String, final: String, terms: [String] = [], speechLanguages: [String] = []) {
        self.final = final as NSString
        let numbers = SpokenNumbers.match(raw: raw, final: final, speechLanguages: speechLanguages)
        let days = SpokenDays.match(raw: raw, final: final, numbers: numbers)
        guard !numbers.added.isEmpty || !days.changes.isEmpty else { return }
        let said = raw as NSString, corrections = SpokenCorrections(raw: raw, final: final, numbers: numbers, days: days)
        func isTakenBack(_ range: NSRange) -> Bool { corrections.resolved.contains { NSIntersectionRange($0.taken, range) == range } }
        // As in `HighRiskFlags`: 三萬不對五萬 → 五萬 lost only what was taken back.
        let missing = numbers.missing.filter { amount in
            !isTakenBack(amount.range) && !numbers.raw.contains { SpokenNumbers.same($0, amount) && isTakenBack($0.range) }
        }
        // "four people" → 3 people: a small number in words proves nothing when it goes, unless another stands in its very
        // place. "One" and 一 are often no number at all: 一個是老闆的一個是同事的 → 兩個分別是…
        let paired = Set(numbers.pairs.values)
        let words = numbers.raw.indices.filter { !numbers.isMissing($0) && !paired.contains($0) && !numbers.repeated.contains($0) }.map { numbers.raw[$0] }.filter {
            $0.isSpelled && ($0.value != 1 || $0.quantity != nil) && !isTakenBack($0.range)
        }
        let added = numbers.added.filter { !Self.isPart(of: terms, $0.range, in: self.final) }
        if !(missing.isEmpty && words.isEmpty), !added.isEmpty {
            let marks = ReviewMarks.compare(raw: raw, final: final, speechLanguages: speechLanguages).marks.filter { $0.reasons.contains(.number) }
            let placed = marks.filter { mark in added.contains { NSIntersectionRange($0.range, mark.range).length > 0 } }.compactMap(\.source)
            let hasMore = missing.contains { amount in !placed.contains { NSIntersectionRange($0, amount.range).length > 0 } }
            for mark in marks {
                guard let source = mark.source else { continue }
                let new = added.filter { NSIntersectionRange($0.range, mark.range).length > 0 }
                var old = missing.filter { NSIntersectionRange($0.range, source).length > 0 }
                if old.isEmpty, new.count == 1, NSUnionRange(new[0].place, mark.range) == new[0].place {
                    old = words.filter { word in
                        let spoken = Stretch(source, around: [word], in: said)
                        return NSIntersectionRange(word.range, source).length > 0 && spoken.before.isEmpty && spoken.after.isEmpty
                    }
                }
                // 一日二回 → 2日に1回: two numbers stand for one here, and another one went with no place of its own.
                guard !old.isEmpty, !new.isEmpty, !(new.count > old.count && hasMore), !Self.maySayTheSame(old, new) else { continue }
                let (range, words, spoken) = Self.aligned(mark.range, new, in: self.final, with: source, old, in: said)
                // Only whole amounts go back: 五六萬 → 六、七萬 would keep a 六.
                let leavesAmount = numbers.raw.indices.contains { index in
                    let amount = numbers.raw[index]
                    return NSIntersectionRange(amount.range, spoken.range) == amount.range && NSIntersectionRange(amount.range, words).length == 0
                        && !paired.contains(index) && !isTakenBack(amount.range)
                }
                if leavesAmount || joinsNumber(range) || cutsWord(words, beside: spoken.amounts, of: said, at: range) { continue }
                place(range, words, in: said)
            }
        }
        for change in days.changes where !isTakenBack(change.said.range) && !places.contains(where: { NSIntersectionRange($0.range, change.written.range).length > 0 }) {
            place(change.written.range, change.said.range, in: said)
        }
        places.sort { $0.range.location < $1.range.location }
    }

    /// Another number stands right beside it, as in 3–5, 5'46" or 六、七萬.
    private func joinsNumber(_ range: NSRange) -> Bool {
        func isDigit(_ character: Character?) -> Bool { character.map { $0.isNumber || "零〇一二兩两三四五六七八九十百千".contains($0) } ?? false }
        func joins(_ edge: Character?, _ text: some Sequence<Character>) -> Bool {
            var rest = text.lazy.filter { $0 != " " }.makeIterator()
            return isDigit(edge) && rest.next().map { "、'′’:/-–—~〜～・.".contains($0) } == true && isDigit(rest.next())
        }
        let written = final.substring(with: range)
        return joins(written.first, final.substring(to: range.location).reversed()) || joins(written.last, final.substring(from: NSMaxRange(range)))
    }

    /// Without spaces, the words beside a number may end in half of one, where the sentence goes on in another way:
    /// 三點地 of 時間是三點地點在五樓, for 五樓開會，時間是 4 點.
    private func cutsWord(_ source: NSRange, beside amounts: NSRange, of said: NSString, at range: NSRange) -> Bool {
        func cuts(_ edge: Character?, _ said: some Sequence<Character>, _ final: some Sequence<Character>) -> Bool {
            func isUnspaced(_ character: Character?) -> Bool { character?.unicodeScalars.first.map(RefinementFidelity.isCJK) ?? false }
            guard isUnspaced(edge), let next = said.first(where: { _ in true }), isUnspaced(next) else { return false }
            return final.first { $0.isLetter || $0.isNumber } != next
        }
        let words = said.substring(with: source)
        return NSMaxRange(source) > NSMaxRange(amounts)
            && cuts(words.last, said.substring(from: NSMaxRange(source)), final.substring(from: NSMaxRange(range)))
            || source.location < amounts.location
            && cuts(words.first, said.substring(to: source.location).reversed(), final.substring(to: range.location).reversed())
    }

    func putBack() -> String {
        let text = NSMutableString(string: final)
        for place in places.reversed() { text.replaceCharacters(in: place.range, with: place.words) }
        return text as String
    }

    // MARK: - In doubt

    /// Other ways to write what was said, or what nobody can read well enough to tell. They are left to the flags.
    private static func maySayTheSame(_ old: [SpokenNumbers.Amount], _ new: [SpokenNumbers.Amount]) -> Bool {
        func has(_ kind: String, _ amount: SpokenNumbers.Amount) -> Bool { amount.readings.contains { $0.hasPrefix(kind) } }
        // 一百二八十 → 120/80, 三兩天 → 兩三天
        if old.contains(where: { has("u:", $0) }) { return true }
        // "five five" → 5.5, "two six four" → 2.6.4: the same digits, grouped in another way.
        if old.count != new.count || new.contains(where: { has("v:", $0) && !has("n:", $0) }), let digits = digits(of: old), digits == self.digits(of: new) { return true }
        // "forty five minutes to an hour" → 45–60 minutes: read as a time of day, and written as something else.
        if old.contains(where: { has("t:", $0) && !has("n:", $0) }), !new.contains(where: { has("t:", $0) || has("T:", $0) }) { return true }
        // 差五分三點 → 2:55
        if old.count == 2, new.count == 1 {
            let written = clocks(of: new[0], "t:")
            for (clock, other) in [(old[0], old[1]), (old[1], old[0])] {
                guard let apart = other.value, (0..<60).contains(apart) else { continue }
                if clocks(of: clock, "t:").contains(where: { written.contains(($0 + apart) % 720) || written.contains(($0 - apart + 720) % 720) }) { return true }
            }
        }
        guard old.count == new.count else { return false }
        return zip(old, new).allSatisfy { old, new in
            // 四點 → 16:00 and "nine to five" → 9:00 to 17:00 add only the half of the day.
            let hour = Set(old.value.map { [$0 % 12 * 60] } ?? []), said = clocks(of: old, "t:")
            if old.stated == nil, clocks(of: new, "T:").contains(where: (said.isEmpty ? hour : said).contains) { return true }
            // "ninety six" → 1996
            if let year = new.value, (1900...2099).contains(year), year % 100 == old.value { return true }
            // 八五折 → 8.5 折
            if old.readings.contains(where: { $0.hasPrefix("z:") && new.readings.contains("n:" + $0.dropFirst(2)) }) { return true }
            // 三分之二 → 66.7%, 兩倍 → 200%
            let parts = shares(of: old), shares = parts.isEmpty ? old.value.map { [Double($0)] } ?? [] : parts
            if self.shares(of: new).isEmpty, values("p:", new).compactMap(Double.init).contains(where: { percent in shares.contains { abs($0 * 100 - percent) < 1 } }) { return true }
            // 今年十二月 → 2026 年 12 月
            if let value = old.value, values("d:", new).contains(where: { $0.hasSuffix("-\(value)") }) { return true }
            // 半天 → 四小時: half of a working day.
            if old.readings.contains("l:43200"), has("f:", old), values("l:", new).compactMap({ Int($0) }).contains(where: (10_800...21_600).contains) { return true }
            // 하루 이틀 → 1~2일: the same length of time, and only its unit was added.
            if old.value != nil, old.value == new.value, old.measures.isEmpty, has("l:", new) { return true }
            // 六十天 → 2 個月: with another number in another unit it was worked out, rightly or not.
            if isInMonths(old) != isInMonths(new), !(old.measures.isEmpty && new.measures.isEmpty) { return true }
            guard let unit = old.quantity?.unit, let other = new.quantity?.unit, unit != other else { return false }
            return !SpokenNumbers.isSameNumber(old, new)
        }
    }

    private static func digits(of amounts: [SpokenNumbers.Amount]) -> String? {
        let readings = amounts.compactMap { amount in
            ["n:", "v:", "t:", "s:"].lazy.compactMap { values($0, amount).min() }.first
        }
        return readings.count == amounts.count ? readings.joined().filter(\.isNumber) : nil
    }

    /// What the readings of one kind hold. They come in no order: compare with all of them, never with the first.
    private static func values(_ kind: String, _ amount: SpokenNumbers.Amount) -> [Substring] {
        amount.readings.filter { $0.hasPrefix(kind) }.map { $0.dropFirst(kind.count) }
    }

    /// Minutes on a clock of twelve hours.
    private static func clocks(of amount: SpokenNumbers.Amount, _ kind: String) -> Set<Int> {
        Set(values(kind, amount).compactMap { time in
            let parts = time.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] % 12 * 60 + parts[1] : nil
        })
    }

    private static func shares(of amount: SpokenNumbers.Amount) -> [Double] {
        values("f:", amount).compactMap { fraction in
            let parts = fraction.split(separator: "/").compactMap { Double($0) }
            return parts.count == 2 && parts[1] != 0 ? parts[0] / parts[1] : nil
        }
    }

    private static func isInMonths(_ amount: SpokenNumbers.Amount) -> Bool { amount.readings.contains { $0.hasPrefix("l:") && $0.hasSuffix("months") } }

    /// `final` without the numbers that nobody said and that are part of one of `terms`.
    static func withoutUnsaid(of terms: [String], in final: String, raw: String, speechLanguages: [String]) -> String {
        let text = NSMutableString(string: final)
        let unsaid = SpokenNumbers.match(raw: raw, final: final, speechLanguages: speechLanguages).added.map(\.range).filter { isPart(of: terms, $0, in: final as NSString) }
        for range in unsaid.sorted(by: { $0.location > $1.location }) { text.deleteCharacters(in: range) }
        return text as String
    }

    private static func isPart(of terms: [String], _ range: NSRange, in text: NSString) -> Bool {
        terms.contains { term in
            var from = 0
            while from < text.length {
                let found = text.range(of: term, options: [.caseInsensitive, .widthInsensitive], range: NSRange(location: from, length: text.length - from))
                guard found.length > 0 else { return false }
                if NSIntersectionRange(found, range) == range { return true }
                from = NSMaxRange(found)
            }
            return false
        }
    }

    // MARK: - Putting back

    /// The same stretch of both texts around the number. Words that only one text has go with it: "three this afternoon" →
    /// "four" comes back whole, and the 車 of 兩噸半 → 2.5 車 goes. What was only reworded before the number stays, and
    /// so does what came from another place after it: 六點半 → 7:30 靠窗座位.
    private static func aligned(_ range: NSRange, _ new: [SpokenNumbers.Amount], in final: NSString,
                                with source: NSRange, _ old: [SpokenNumbers.Amount], in said: NSString) -> (range: NSRange, source: NSRange, spoken: Stretch) {
        let written = Stretch(range, around: new, in: final), spoken = Stretch(source, around: old, in: said)
        let rest = Set(ReviewMarks.tokens(in: said.replacingCharacters(in: source, with: " ")).map(\.key))
        let keepsBefore = !written.before.isEmpty && !written.before.contains { $0.kind == .number }
        let keepsAfter = written.after.contains { $0.kind == .number || ($0.key.count > 1 && rest.contains($0.key)) }
        func cut(_ stretch: Stretch) -> NSRange {
            let start = keepsBefore ? stretch.amounts.location : stretch.range.location
            return NSRange(location: start, length: (keepsAfter ? NSMaxRange(stretch.amounts) : NSMaxRange(stretch.range)) - start)
        }
        return (cut(written), cut(spoken), spoken)
    }

    /// A number with the words beside it, up to the next mark of punctuation, without fillers at its ends.
    private struct Stretch {
        let amounts: NSRange, range: NSRange
        let before: [ReviewMarks.Token], after: [ReviewMarks.Token]

        init(_ whole: NSRange, around numbers: [SpokenNumbers.Amount], in text: NSString) {
            let amounts = numbers.dropFirst().reduce(numbers[0].place) { NSUnionRange($0, $1.place) }
            func words(_ start: Int, _ end: Int) -> (at: Int, text: String) { (start, start < end ? text.substring(with: NSRange(location: start, length: end - start)) : "") }
            func isMark(_ character: Character) -> Bool { character.isNewline || ".,;:!?…，。、；：！？".contains(character) }
            var left = words(whole.location, amounts.location), right = words(NSMaxRange(amounts), NSMaxRange(whole))
            if let mark = left.text.lastIndex(where: isMark) {
                let tail = String(left.text[left.text.index(after: mark)...])
                left = (amounts.location - tail.utf16.count, tail)
            }
            if let mark = right.text.firstIndex(where: isMark) { right.text = String(right.text[..<mark]) }
            before = ReviewMarks.tokens(in: left.text).filter { !$0.isFiller }
            after = ReviewMarks.tokens(in: right.text).filter { !$0.isFiller }
            let start = before.first.map { left.at + $0.range.location } ?? amounts.location
            let end = after.last.map { right.at + NSMaxRange($0.range) } ?? NSMaxRange(amounts)
            (self.amounts, range) = (amounts, NSRange(location: start, length: end - start))
        }
    }

    private mutating func place(_ range: NSRange, _ source: NSRange, in said: NSString) {
        var range = range, words = said.substring(with: source)
        let written = final.substring(with: range)
        func character(_ text: NSString, _ index: Int) -> Character? {
            index >= 0 && index < text.length ? text.substring(with: text.rangeOfComposedCharacterSequence(at: index)).first : nil
        }
        func isUnspaced(_ character: Character?) -> Bool { character?.unicodeScalars.first.map(RefinementFidelity.isCJK) ?? false }
        // 有 300 個 → 有三百個: the spaces belonged to the digits.
        if character(final, range.location - 1) == " ", isUnspaced(words.first), isUnspaced(character(final, range.location - 2)), isUnspaced(character(said, source.location - 1)) {
            range = NSRange(location: range.location - 1, length: range.length + 1)
        }
        if character(final, NSMaxRange(range)) == " ", isUnspaced(words.last), isUnspaced(character(final, NSMaxRange(range) + 1)), isUnspaced(character(said, NSMaxRange(source))) {
            range.length += 1
        }
        // 2つ → みっつ holds its つ.
        if isUnspaced(words.last), character(final, NSMaxRange(range)) == words.last, character(said, NSMaxRange(source)) != words.last { range.length += String(words.last!).utf16.count }
        // 물 5병 → 물 두 병: and here they belonged to the words.
        func isSpace(_ character: Character?) -> Bool { character?.isWhitespace ?? false }
        if isSpace(character(said, NSMaxRange(source))), words.last?.isLetter == true, character(final, NSMaxRange(range))?.isLetter == true { words += " " }
        if isSpace(character(said, source.location - 1)), words.first?.isLetter == true, character(final, range.location - 1)?.isLetter == true { words = " " + words }
        // "at 4 p.m." ends a sentence with the mark of its unit.
        let rest = final.substring(from: NSMaxRange(range))
        if written.hasSuffix("."), !words.hasSuffix("."), rest.first.map(\.isNewline) ?? true { words += "." }
        if let first = words.first, first.isLowercase, let old = written.first,
           old.isUppercase || (!old.isLetter && startsSentence(range.location) && (final as String).contains { $0.isUppercase || ".?!".contains($0) }) {
            words = first.uppercased() + words.dropFirst()
        }
        places.append(Place(range: range, words: words))
    }

    private func startsSentence(_ location: Int) -> Bool {
        final.substring(to: location).last { !$0.isWhitespace && !"\"“‘(-•".contains($0) }.map { ".!?…:。！？：".contains($0) } ?? true
    }
}
