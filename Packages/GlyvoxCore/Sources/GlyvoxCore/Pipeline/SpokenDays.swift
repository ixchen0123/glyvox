import Foundation

/// The days a text names by how far they are from today (AD-432): 明天, tomorrow and 내일 are one day ahead, 下週 and
/// "next week" one week. `HighRiskFlags`, `ReviewMarks` and `SpokenCorrections` all read them here.
///
/// A day is changed only where one is gone and another of the same unit came. Leaving one out is no change: what was
/// said twice goes once, and so does what was taken back. In doubt nothing is found.
enum SpokenDays {
    enum Unit: String { case day, week, month, year }

    struct Day: Equatable {
        let unit: Unit, offset: Int, range: NSRange
        /// False where the characters may belong to other words: 以後天天, 說明天氣. Such a day never proves a change,
        /// but it can explain one in the other text.
        let isSure: Bool
    }

    /// A day in the final text that stands for another one in the transcript.
    struct Change: Equatable { let said: Day, written: Day }

    struct Match {
        fileprivate(set) var raw: [Day] = [], final: [Day] = []
        fileprivate(set) var changes: [Change] = []
    }

    static func match(raw: String, final: String) -> Match {
        guard raw != final else { return Match() }
        let isJapanese = (raw: hasKana(raw), final: hasKana(final))
        let japanese = isJapanese.raw || isJapanese.final
        var result = Match(raw: days(in: raw, isJapanese: isJapanese.raw, beside: japanese), final: days(in: final, isJapanese: isJapanese.final, beside: japanese))
        result.changes = changes(from: result.raw, to: result.final)
        return result
    }

    private static func changes(from said: [Day], to written: [Day]) -> [Change] {
        guard said.contains(where: \.isSure), written.contains(where: \.isSure) else { return [] }
        func same(_ a: Day, _ b: Day) -> Bool { a.unit == b.unit && a.offset == b.offset }
        func count(_ day: Day, in days: [Day], onlySure: Bool) -> Int { days.filter { same($0, day) && ($0.isSure || !onlySure) }.count }
        // 明天開會後天放假 → 明天開會，明天放假: the second 明天 is the changed one.
        var length = Array(repeating: Array(repeating: 0, count: written.count + 1), count: said.count + 1)
        for i in said.indices.reversed() {
            for j in written.indices.reversed() {
                length[i][j] = same(said[i], written[j]) ? length[i + 1][j + 1] + 1 : max(length[i + 1][j], length[i][j + 1])
            }
        }
        var i = 0, j = 0, old: [(index: Int, day: Day)] = [], new: [(index: Int, day: Day)] = []
        while i < said.count || j < written.count {
            if i < said.count, j < written.count, same(said[i], written[j]) { (i, j) = (i + 1, j + 1); continue }
            // Both keep their place among the days the texts share.
            if j == written.count || (i < said.count && length[i + 1][j] >= length[i][j + 1]) { old.append((j, said[i])); i += 1 } else { new.append((j, written[j])); j += 1 }
        }
        return new.compactMap { place, day in
            guard day.isSure, count(day, in: written, onlySure: true) > count(day, in: said, onlySure: false) else { return nil }
            let isNew = count(day, in: said, onlySure: false) == 0
            let gone = old.filter { _, other in
                let left = count(other, in: written, onlySure: false)
                return other.unit == day.unit && other.offset != day.offset && other.isSure && (left == 0 || isNew && left < count(other, in: said, onlySure: true))
            }
            return gone.min { abs($0.index - place) < abs($1.index - place) }.map { Change(said: $0.day, written: day) }
        }
    }

    // MARK: - Reading

    private static func hasKana(_ text: String) -> Bool { text.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) && $0.value != 0x30FB } }

    /// `beside`: whether either text is Japanese, whose 来週 and 先月 are parts of other words in Chinese.
    private static func days(in text: String, isJapanese: Bool, beside japanese: Bool) -> [Day] {
        let ns = text as NSString, whole = NSRange(location: 0, length: ns.length)
        let found = [japanese ? hanAndKana : han, hangul, latinLetters].flatMap { reader in
            reader.pattern.matches(in: text, range: whole).compactMap { match in
                reader.words.indices.first { match.range(at: $0 + 1).location != NSNotFound }.map { (word: reader.words[$0], range: match.range) }
            }
        }
        guard !found.isEmpty else { return [] }
        let others = otherWords.matches(in: text, range: whole).map(\.range)
        return found.sorted { $0.range.location < $1.range.location }.flatMap { word, range -> [Day] in
            var offsets = word.offsets, isSure = !others.contains { NSIntersectionRange($0, range) == range }
            // The year before last in Chinese, and the year before in Japanese. Nobody can tell where only the other text has kana.
            if japanese, ns.substring(with: range) == "前年" { (offsets, isSure) = (isJapanese ? [-1] : [-1, -2], isSure && isJapanese) }
            return offsets.map { Day(unit: word.unit, offset: $0, range: range, isSure: isSure) }
        }
    }

    private struct Word { let unit: Unit, offsets: [Int], pattern: String }

    private static func make(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }

    /// One for each script: a pattern for all of them together takes twenty times as long.
    private static let han = reader(chinese), hanAndKana = reader(chinese + japaneseWords), hangul = reader(korean)
    private static let latinLetters = reader(latin, before: "(?<!\\p{Latin})", after: "(?!\\p{Latin})")

    /// One pattern with a group for each word, so that the longest one that begins first is read: 下下週 is no 下週.
    private static func reader(_ words: [Word], before: String = "", after: String = "") -> (pattern: NSRegularExpression, words: [Word]) {
        (make(before + "(?:" + words.map { "(\($0.pattern))" }.joined(separator: "|") + ")" + after), words)
    }

    /// 看一下週三的會議 is no 下週三, and in 看一下下週三的會議 the second 下 belongs to it.
    private static let chinese: [Word] = {
        let week = "(?:[週周]|星期|[禮礼]拜)", one = "一?[個个]?"
        func near(_ unit: Unit, _ name: String) -> [Word] {
            [Word(unit: unit, offsets: [2], pattern: "(?<![一等])下下[個个]?" + name), Word(unit: unit, offsets: [-2], pattern: "上上[個个]?" + name),
             Word(unit: unit, offsets: [1], pattern: "(?<!一|等下)下" + one + name), Word(unit: unit, offsets: [-1], pattern: "上" + one + name),
             Word(unit: unit, offsets: [0], pattern: "(?:[這这]" + one + "|本)" + name)]
        }
        return [
            Word(unit: .day, offsets: [0, 1, 2], pattern: "今明[後后]三?天"), Word(unit: .day, offsets: [0, 1], pattern: "今明[兩两二]?[天日]"),
            Word(unit: .day, offsets: [1, 2], pattern: "明[後后][兩两二]?天"),
            Word(unit: .day, offsets: [3], pattern: "大[後后]天"), Word(unit: .day, offsets: [-3], pattern: "大前天"),
            Word(unit: .day, offsets: [2], pattern: "[後后]天|明[後后]日"), Word(unit: .day, offsets: [-2], pattern: "前[天晚]|一昨[日晩]"),
            Word(unit: .day, offsets: [1], pattern: "明[天日早晚晨晩兒儿]"), Word(unit: .day, offsets: [-1], pattern: "昨[天日早晚晨晩夜兒儿]"),
            Word(unit: .day, offsets: [0], pattern: "今[天日早晚晨晩夜朝兒儿]|本日"),
            Word(unit: .year, offsets: [0, 1], pattern: "今明[兩两二]年"), Word(unit: .year, offsets: [1, 2], pattern: "明[後后][兩两二]?年"),
            Word(unit: .year, offsets: [3], pattern: "大[後后]年"), Word(unit: .year, offsets: [-3], pattern: "大前年"),
            Word(unit: .year, offsets: [2], pattern: "[後后]年"), Word(unit: .year, offsets: [-2], pattern: "前年|一昨年"),
            Word(unit: .year, offsets: [1], pattern: "明年"), Word(unit: .year, offsets: [-1], pattern: "[去昨]年"), Word(unit: .year, offsets: [0], pattern: "[今本]年"),
        ] + near(.week, week) + near(.month, "月")
    }()

    private static let japaneseWords: [Word] = [
        Word(unit: .day, offsets: [3], pattern: "しあさって|明[々明]後日"), Word(unit: .day, offsets: [2], pattern: "あさって"), Word(unit: .day, offsets: [-2], pattern: "おととい|おとつい"),
        Word(unit: .day, offsets: [1], pattern: "あした|あす|明朝"), Word(unit: .day, offsets: [-1], pattern: "きのう|ゆうべ"), Word(unit: .day, offsets: [0], pattern: "きょう"),
        Word(unit: .week, offsets: [2], pattern: "[再さ]来週"), Word(unit: .week, offsets: [-2], pattern: "先[々先]週"),
        Word(unit: .week, offsets: [1], pattern: "来週"), Word(unit: .week, offsets: [-1], pattern: "先週"), Word(unit: .week, offsets: [0], pattern: "今週"),
        Word(unit: .month, offsets: [2], pattern: "[再さ]来月"), Word(unit: .month, offsets: [-2], pattern: "先[々先]月"),
        Word(unit: .month, offsets: [1], pattern: "来月"), Word(unit: .month, offsets: [-1], pattern: "先月"), Word(unit: .month, offsets: [0], pattern: "今月"),
        Word(unit: .year, offsets: [2], pattern: "[再さ]来年"), Word(unit: .year, offsets: [-2], pattern: "おととし"), Word(unit: .year, offsets: [1], pattern: "来年"),
    ]

    private static let korean: [Word] = {
        func near(_ unit: Unit, _ name: String) -> [Word] {
            [Word(unit: unit, offsets: [2], pattern: "다다음 ?" + name), Word(unit: unit, offsets: [-2], pattern: "(?:지지난|저저번) ?" + name),
             Word(unit: unit, offsets: [1], pattern: "다음 ?" + name), Word(unit: unit, offsets: [-1], pattern: "(?:지난|저번) ?" + name),
             Word(unit: unit, offsets: [0], pattern: "이번 ?" + name)]
        }
        return [
            Word(unit: .day, offsets: [3], pattern: "글피"), Word(unit: .day, offsets: [2], pattern: "내일 ?모레|모레"), Word(unit: .day, offsets: [-2], pattern: "그저께|그제"),
            Word(unit: .day, offsets: [1], pattern: "내일"), Word(unit: .day, offsets: [-1], pattern: "어제|어젯밤|어저께|간밤|지난 ?밤"), Word(unit: .day, offsets: [0], pattern: "오늘"),
            Word(unit: .year, offsets: [2], pattern: "내후년"), Word(unit: .year, offsets: [-2], pattern: "재작년|지지난 ?해"),
            Word(unit: .year, offsets: [1], pattern: "내년"), Word(unit: .year, offsets: [-1], pattern: "작년|지난 ?해|전년"), Word(unit: .year, offsets: [0], pattern: "올해|금년"),
        ] + near(.week, "주") + near(.month, "달")
    }()

    /// "Last Friday" is in the past and "next Friday" is not. People disagree about which week "next Friday" is in, so
    /// "this Friday" is not read.
    private static let latin: [Word] = {
        let days = "(?:mon|tues|wednes|thurs|fri|satur|sun)day", dias = "(?:lunes|martes|mi[ée]rcoles|jueves|viernes|s[áa]bado|domingo)"
        func english(_ unit: Unit, _ name: String, or more: String = "") -> [(Unit, Int, String)] {
            [(unit, 2, "(?:the )?\(name) after next"), (unit, -2, "(?:the )?\(name) before last"), (unit, 1, "next (?:\(name)\(more))"), (unit, -1, "last (?:\(name)\(more))"), (unit, 0, "this \(name)")]
        }
        func spanish(_ unit: Unit, _ name: String, or more: String = "") -> [(Unit, Int, String)] {
            let any = "(?:\(name)\(more))"
            return [(unit, 1, "pr[óo]xim[oa] \(any)|\(any) (?:pr[óo]xim[oa]|que viene|que entra|entrante)"), (unit, -2, "\(name) antepasad[oa]"),
                    (unit, -1, "pasad[oa] \(any)|\(any) pasad[oa]"), (unit, 0, "est[ea] \(name)")]
        }
        let words: [(Unit, Int, String)] = [
            (.day, 2, "(?:the )?day after tomorrow|pasado mañana"), (.day, -2, "(?:the )?day before yesterday|(?:the )?night before last|anteayer|antier|antes de ayer|anteanoche"),
            (.day, 0, "today|tonight|this (?:morning|afternoon|evening)|hoy|esta (?:misma )?(?:mañana|tarde|noche)"),
            // In "por la mañana" it is the morning.
            (.day, 1, "tomorrow|(?<!\\b(?:las?|el|una|es[at]a|cada|aquella|otra|media|misma|toda|buena) )mañana"), (.day, -1, "yesterday|last (?:night|evening)|ayer|anoche"),
        ] + english(.week, "week(?:end)?", or: "|" + days) + english(.month, "month") + english(.year, "year")
            + spanish(.week, "(?:fin de )?semana", or: "|" + dias) + spanish(.month, "mes") + spanish(.year, "año")
        return words.map { Word(unit: $0.0, offsets: [$0.1], pattern: $0.2.replacingOccurrences(of: " ", with: "\\s")) }
    }()

    /// Where the same characters may belong to other words.
    private static let otherWords = make([
        // 以後天天, 然後天氣, 後天的努力, 從前天天, 說明天氣, 發明天才, 小明天天, 當今天下, 說明日期, 聽今日本
        "[以然最之先今往隨随午雨皇]後天", "[以然最之先今往随午雨皇]后天", "[後后]天(?:[氣气晴亮黑空津賦赋性]|天(?![氣气亮黑])|(?:的)?(?:努力|培[養养]|[養养]成|學習|学习|[環环]境|因素|失[調调]|免疫|[習习]得|教育|[訓训][練练]))",
        "[以從从之目先眼面]前天", "前天(?:[氣气晴亮黑空津]|天(?![氣气亮黑]))", "[目以之先睡飯饭餐天]前晚", "前晚[上餐飯饭]",
        "明天[氣气空賦赋]", "[發发聰聪透文光小]明[天日年早晚晨兒儿]", "明日[期記记程誌志報报香菜奈]", "明早[就已期]", "明[兒儿][子童女]", "今[兒儿][子童女]",
        "[當当]今天下", "今天氣", "[今明昨]日本", "[日基根原成版]本[日月年週周]",
        // 早上週會, 線上週會, 這週邊, 這個月餅, 以前年輕, 過去年代
        "[早晚線线網网以馬马]上" + "(?:[週周月]|星期|[禮礼]拜)", "[上下這这本]一?[個个]?[週周][邊边圍围遭刊歲岁年期轉转密到詳详]", "[上下這这本]一?[個个]?月[餅饼亮球]",
        "[以從从之目先多]前年", "[以然最之今往戰战]後年", "[以然最之今往战]后年", "[過过]去年", "[今明去前後后]年[輕轻紀纪齡龄級级代]",
        // とうきょう, きょうだい, 魚をあさって, きのうち, 明朝体
        "[ぁ-ゖ](?:きのう|きょう|あす|ゆうべ)", "きょう(?![はのもにがま、。,\\s]|$)", "あす(?![のはにもま、。,\\s]|$)", "きのう[ちえ]", "あしたば", "を(?:し)?あさって", "明朝体",
        // 안내일정, 단어제한, 엊그제, 그제야, 내 일정, 다음 주제
        "[가-힣](?:오늘|내일|모레|어제|글피|그제|간밤|내년|올해|금년|전년|내달)", "(?!재)[가-힣]작년", "그제(?:야|서야)", "내일정", "오늘날", "엊그(?:제|저께)",
        "(?:다음|지난|이번|저번) ?주(?:제|소|문|자|식|인|장|변|민|방|사|차|연|행|최|전|택|유|력|류|기|무|스|체)", "(?:다음|지난|이번|저번) ?달(?:라|리|력|걀|성)",
        "hoy\\sen\\sd[ií]a",
    ].joined(separator: "|"))
}

extension SpokenDays.Day {
    /// As `SpokenCorrections` reads what a speaker took back: 明天不對後天 is corrected like 三點不對四點.
    func amount(in text: NSString) -> SpokenNumbers.Amount {
        SpokenNumbers.Amount(range: range, display: text.substring(with: range), place: range, readings: ["\(unit.rawValue) from now:\(offset)"])
    }
}
