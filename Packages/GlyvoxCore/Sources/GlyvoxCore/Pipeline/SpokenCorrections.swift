import Foundation

/// Where a speaker takes something back, and whether refinement kept what was meant (AD-427):
/// 星期四不對是星期五 means Friday, so 星期四，不是星期五 says the opposite. Counting negations cannot tell,
/// since both texts have one.
///
/// Only words that take something back count, never an apology or an answer that merely stands between two
/// alike things. Where that is unclear nothing is found, and the other checks decide alone.
struct SpokenCorrections {
    /// Words in `final` that negate what the speaker settled on.
    private(set) var reversed: [NSRange] = []
    /// Amounts in `final` that the speaker took back, while the ones that replaced them are gone.
    private(set) var kept: [SpokenNumbers.Amount] = []
    /// The same for names and other words: 寄給小陳我說錯了寄給小林 became 寄給小陳.
    private(set) var keptWords: [NSRange] = []

    init(raw: String, final: String, numbers: SpokenNumbers.Match) {
        guard raw != final else { return }
        let text = raw as NSString, written = final as NSString
        for cue in Self.cues(in: text) {
            let pair = Self.pair(around: cue, in: text, numbers.raw)
            if !cue.isClear, pair == nil { continue }
            let settled = Self.settled(after: cue, pair: pair, in: text, numbers.raw)
            if Self.negators(of: settled, in: text, numbers.raw).isEmpty {
                reversed += Self.negators(of: settled, in: written, numbers.final).filter { !reversed.contains($0) }
            }
            guard Self.times(cue, in: written) < Self.times(cue, in: text) else { continue }
            if case .word(let new) = settled, Self.count(new, in: written) == 0, let old = Self.lastWord(before: cue, in: text),
               ReviewMarks.fold(old) != ReviewMarks.fold(new), Self.standsAlike(old, new, around: cue, in: text), Self.count(old, in: written) >= Self.count(old, in: text),
               let range = Self.place(of: old, in: written) {
                keptWords.append(range)
            }
            guard let pair else { continue }
            func change(_ amount: SpokenNumbers.Amount) -> Int {
                numbers.final.filter { SpokenNumbers.same(amount, $0) }.count - numbers.raw.filter { SpokenNumbers.same(amount, $0) }.count
            }
            if change(pair.old) >= 0, change(pair.new) < 0, let amount = numbers.final.first(where: { SpokenNumbers.same(pair.old, $0) }) {
                kept.append(amount)
            }
        }
    }

    // MARK: - What was taken back

    private struct Cue {
        let range: NSRange, words: String
        /// 不對 and "no wait" take something back wherever they stand. 抱歉, "actually" and a mere "no" do so only between two
        /// amounts of one kind.
        let isClear: Bool
    }

    private static func make(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }

    /// 對不對 asks, 不對稱, 不對外, 使いやすい, 安いやつ and 間違う are other words, and いやだ says that somebody dislikes it.
    private static let clear = make([
        "(?<![對对])(?:不[對对](?![外稱称勁劲等頭头起嗎吗])[,，、 ]*)+", "我(?:[剛刚][剛刚才]?)?[說说講讲][錯错]了?",
        "\\bno,? (?:i mean|wait|sorry|actually|no|make (?:it|that))\\b",
        "いや(?![だなでがにらんしあすつり])", "(?<!間)違[うっ]た?", "間違えた", "(?:じゃ|では)なくて", "(?<![가-힣])아니(?=[ ,，])",
    ].joined(separator: "|"))
    private static let unclear = make("不好意思|[對对]不起|抱歉|\\b(?:sorry|actually|i mean|no)\\b|す[みい]ません|죄송(?:합니다|해요)|미안(?:합니다|해요)")

    private static func cues(in text: NSString) -> [Cue] {
        let whole = NSRange(location: 0, length: text.length)
        func find(_ pattern: NSRegularExpression, isClear: Bool) -> [Cue] {
            pattern.matches(in: text as String, range: whole).map { Cue(range: $0.range, words: text.substring(with: $0.range).trimmingCharacters(in: gap), isClear: isClear) }
        }
        let found = find(clear, isClear: true)
        return found + find(unclear, isClear: false).filter { cue in !found.contains { NSIntersectionRange($0.range, cue.range).length > 0 } }
    }

    private static let gap = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，、。.…"))
    /// What people say before the cue, and what leads to the new words after it.
    private static let hesitation = make("(?:[喔哦啊欸呃唉嗯啦呀え\\s,，、。.…]|え[ーっ]+と?|\\b(?:um+|uh+)\\b)+$")
    private static let lead = make("^(?:[喔哦啊欸呃唉嗯啦呀\\s,，、。.…]|え[ーっ]+と?|(?:um+|uh+)\\b|[應应][該该]?是|我是[說说]|是|it'?s\\b|i mean\\b|that'?s\\b)+")

    private struct Pair {
        let old: SpokenNumbers.Amount, new: SpokenNumbers.Amount
        /// What leads to both: the 星期 of 星期四不對是星期五.
        let lead: String
    }

    /// The two amounts beside the cue: 五個人 and 六個人, "at three" and "at four".
    private static func pair(around cue: Cue, in text: NSString, _ amounts: [SpokenNumbers.Amount]) -> Pair? {
        guard let old = amounts.last(where: { NSMaxRange($0.place) <= cue.range.location }),
              let new = amounts.first(where: { $0.place.location >= NSMaxRange(cue.range) }),
              isAlone(old, amounts), isAlone(new, amounts), isSameKind(old, new), !SpokenNumbers.same(old, new) else { return nil }
        let ending = hesitation.stringByReplacingMatches(in: text.substring(between: NSMaxRange(old.place), and: cue.range.location), with: "")
        let start = lead.stringByReplacingMatches(in: text.substring(between: NSMaxRange(cue.range), and: new.place.location), with: "")
        // Whatever counts the old amount counts the new one, and whatever leads to the new one led to the old one.
        guard ending.utf16.count <= 12, start.utf16.count <= 24,
              ending.isEmpty || begins(text.substring(from: NSMaxRange(new.place)), with: ending),
              start.isEmpty || ends(text.substring(to: old.place.location), with: start) else { return nil }
        return Pair(old: old, new: new, lead: start)
    }

    /// 三四千 is two amounts in one place.
    private static func isAlone(_ amount: SpokenNumbers.Amount, _ amounts: [SpokenNumbers.Amount]) -> Bool {
        amounts.filter { NSIntersectionRange($0.place, amount.place).length > 0 }.count == 1
    }

    private static func isSameKind(_ a: SpokenNumbers.Amount, _ b: SpokenNumbers.Amount) -> Bool {
        func kinds(_ readings: Set<String>) -> Set<String> { Set(readings.map { $0.prefix { $0 != ":" }.lowercased() }) }
        if !a.measures.isEmpty, !b.measures.isEmpty { return !kinds(a.measures).isDisjoint(with: kinds(b.measures)) }
        return !kinds(a.readings).isDisjoint(with: kinds(b.readings))
    }

    // MARK: - What replaced it

    /// What the speaker settled on: the amount after the cue, or the first word or two characters there, and as much more
    /// as it takes to tell it from what was taken back.
    private enum Settled { case amount(SpokenNumbers.Amount, lead: String), word(String), nothing }

    private static let prepositions = "(?:[\\s,，]|[在是約约到訂订找跟去請请]|大[約约]|寄?[給给]|(?:at|on|to|for|in|by|the|an?|about)\\b)*"
    private static let leadingPrepositions = make("^" + prepositions)
    /// Words that name nothing.
    private static let empty: Set<String> = ["i", "it", "we", "you", "he", "she", "they", "that", "this", "there", "is", "are", "was", "no", "not", "if", "so", "and", "but"]

    private static func settled(after cue: Cue, pair: Pair?, in text: NSString, _ amounts: [SpokenNumbers.Amount]) -> Settled {
        if let pair { return .amount(pair.new, lead: pair.lead) }
        var rest = lead.stringByReplacingMatches(in: text.substring(from: NSMaxRange(cue.range)), with: "")
        rest = leadingPrepositions.stringByReplacingMatches(in: rest, with: "")
        let start = text.length - (rest as NSString).length
        if let amount = amounts.first(where: { $0.place.location == start || $0.range.location == start }) {
            let isSaidBefore = amounts.contains { (0...40).contains(cue.range.location - NSMaxRange($0.place)) && SpokenNumbers.same($0, amount) }
            return isSaidBefore ? .nothing : .amount(amount, lead: "")
        }
        let before = hesitation.stringByReplacingMatches(in: text.substring(to: cue.range.location), with: "")
        guard let first = rest.first, first.isLetter else { return .nothing }
        if ReviewMarks.containsHanOrKana(String(first)) {
            let said = plain(String(rest.prefix(40))), word = said.prefix(2)
            guard word.count == 2, word.allSatisfy(\.isLetter),
                  let new = apart(said.map(String.init), from: plain(String(before.suffix(12))).map(String.init), atLeast: 2),
                  let last = new.last?.first, last.isLetter || last.isNumber else { return .nothing }
            return .word(new.joined())
        }
        let word = rest.prefix { $0.isLetter || $0 == "'" || $0 == "’" }
        guard word.count >= 2, !empty.contains(word.lowercased()),
              let new = apart(words(in: String(rest.prefix(80))), from: Array(words(in: String(before.suffix(80))).suffix(4)), atLeast: 1) else { return .nothing }
        return .word(new.joined(separator: " "))
    }

    /// 陳小華 beside 陳小明, and "john miller" beside "john smith": 不是陳小明 does not negate the new one. Nothing where the
    /// new words end before they differ.
    private static func apart(_ new: [String], from old: [String], atLeast count: Int) -> [String]? {
        let first = Array(new.prefix(count))
        guard let start = old.indices.last(where: { old[$0...].starts(with: first) }) else { return first }
        let shared = zip(new, old[start...]).prefix { $0 == $1 }.count
        return shared < new.count ? Array(new.prefix(shared + 1)) : nil
    }

    /// 間違えた and 아니 are also said without taking anything back, so other than in English the words that lead to the
    /// new one must have led to the old one: 寄給小陳, 寄給小林.
    private static func standsAlike(_ old: String, _ new: String, around cue: Cue, in text: NSString) -> Bool {
        if (old + new).allSatisfy({ $0.isASCII || $0 == "’" }) { return true }
        let before = plain(hesitation.stringByReplacingMatches(in: text.substring(to: cue.range.location), with: ""))
        let rest = plain(lead.stringByReplacingMatches(in: text.substring(from: NSMaxRange(cue.range)), with: "")), taken = plain(old)
        guard before.hasSuffix(taken), let found = rest.range(of: new) else { return false }
        let shared = String(rest[..<found.lowerBound]).trimmingCharacters(in: gap), stem = String(before.dropLast(taken.count))
        // 寄給陳小明 and 寄給陳小華 share the beginning of the name too.
        return !shared.isEmpty && (0..<new.count).contains { ends(stem, with: shared + String(new.prefix($0))) }
    }

    /// The word just before the cue, or the last two characters there.
    private static func lastWord(before cue: Cue, in text: NSString) -> String? {
        let rest = hesitation.stringByReplacingMatches(in: text.substring(to: cue.range.location), with: "")
        guard let last = rest.last, last.isLetter else { return nil }
        if ReviewMarks.containsHanOrKana(String(last)) {
            let word = rest.suffix(2)
            return word.count == 2 && word.allSatisfy(\.isLetter) ? String(word) : nil
        }
        let word = String(rest.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "’" }.reversed())
        return word.count < 2 || empty.contains(word.lowercased()) ? nil : word
    }

    // MARK: - What the text negates

    /// 是不是 asks.
    private static let before = "(?:(?<!是)不是|而非|[並并]非|\\bnot\\b|\\bisn['’]t\\b|\\brather than\\b|\\binstead of\\b)"
    private static let negatorBefore = make("(" + before + ")" + prepositions + "$"), negator = make("(" + before + ")" + prepositions)
    private static let negatorAfter = make("^(?: |曜?日|に|で|を|が|は|の|에|에는|이|가|은|는)*(ではな[くい]|じゃな[くい]|でな[くい]|아니[라고]|아닌|말고)")

    /// The words in `text` that negate it: 不是星期五, 金曜日ではなく, "not Jane".
    private static func negators(of settled: Settled, in text: NSString, _ amounts: [SpokenNumbers.Amount]) -> [NSRange] {
        switch settled {
        case .nothing: return []
        case .amount(let amount, let lead):
            return amounts.filter { SpokenNumbers.same(amount, $0) }.compactMap { found in
                let start = max(0, found.place.location - 40), end = NSMaxRange(found.place)
                var left = NSRange(location: start, length: found.place.location - start)
                if let rest = dropping(lead, from: text.substring(with: left)) { left.length = rest.utf16.count }
                let right = NSRange(location: end, length: min(24, text.length - end))
                return negatorBefore.firstMatch(in: text as String, options: [.withTransparentBounds], range: left)?.range(at: 1)
                    ?? negatorAfter.firstMatch(in: text as String, range: right)?.range(at: 1)
            }
        case .word(let word):
            return negator.matches(in: text as String, range: NSRange(location: 0, length: text.length))
                .filter { begins(text.substring(from: NSMaxRange($0.range)), with: word) }.map { $0.range(at: 1) }
        }
    }

    // MARK: - Words

    /// Without case, width or Chinese script, and with one word for the week: 星期五, 禮拜五 and 週五 are one day.
    private static func plain(_ text: String) -> String {
        ReviewMarks.fold(text).replacingOccurrences(of: "星期|礼拜", with: "周", options: .regularExpression)
    }

    private static func words(in text: String) -> [String] {
        plain(text).split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    /// `text` without the words that lead to what follows it, or nil where it does not end with them.
    private static func dropping(_ lead: String, from text: String) -> String? {
        let lead = plain(lead.trimmingCharacters(in: gap))
        guard let first = lead.first else { return nil }
        let text = String(text.reversed().drop { $0.unicodeScalars.allSatisfy(gap.contains) }.reversed())
        // 星期 and 禮拜 are a character longer than 週.
        for length in lead.count...(lead.count + 2) where plain(String(text.suffix(length))) == lead {
            let rest = text.dropLast(length)
            return first.isASCII && rest.last.map { $0.isASCII && $0.isLetter } == true ? nil : String(rest)
        }
        return nil
    }

    /// Where the word stands in the text, in either Chinese script.
    private static func place(of word: String, in text: NSString) -> NSRange? {
        let range = text.range(of: word, options: [.caseInsensitive, .widthInsensitive])
        if range.location != NSNotFound { return range }
        let whole = text as String, folded = ReviewMarks.fold(whole)
        guard folded.count == whole.count, let found = folded.range(of: ReviewMarks.fold(word)) else { return nil }
        let start = whole.index(whole.startIndex, offsetBy: folded.distance(from: folded.startIndex, to: found.lowerBound))
        return NSRange(start..<whole.index(start, offsetBy: folded.distance(from: found.lowerBound, to: found.upperBound)), in: whole)
    }

    /// How often the words of the cue stand in the text. "No, sorry" is still the "no sorry" that was said.
    private static func times(_ cue: Cue, in text: NSString) -> Int {
        let marks = "[^\\p{L}\\p{N}]*", said = words(in: cue.words), isASCII = cue.words.allSatisfy(\.isASCII)
        let pattern = said.map { isASCII ? $0 : $0.map(String.init).joined(separator: marks) }.joined(separator: marks)
        let text = plain(text as String)
        return make(isASCII ? "\\b" + pattern + "\\b" : pattern).numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    /// Never inside a Latin word.
    private static func begins(_ text: String, with word: String) -> Bool {
        let word = plain(word.trimmingCharacters(in: gap)), text = plain(String(text.drop { $0.isWhitespace }.prefix(word.count + 8)))
        guard text.hasPrefix(word) else { return false }
        return word.last?.isASCII != true || text.dropFirst(word.count).first.map { !$0.isASCII || !$0.isLetter } ?? true
    }

    private static func ends(_ text: String, with word: String) -> Bool {
        let word = plain(word.trimmingCharacters(in: gap)), text = plain(text.trimmingCharacters(in: gap))
        guard text.hasSuffix(word) else { return false }
        return word.first?.isASCII != true || text.dropLast(word.count).last.map { !$0.isASCII || !$0.isLetter } ?? true
    }

    private static func count(_ words: String, in text: NSString) -> Int {
        plain(text as String).components(separatedBy: plain(words)).count - 1
    }
}

private extension NSString {
    func substring(between start: Int, and end: Int) -> String { substring(with: NSRange(location: start, length: max(0, end - start))) }
}

private extension NSRegularExpression {
    func stringByReplacingMatches(in text: String, with template: String) -> String {
        stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }
}
