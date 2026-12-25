import Foundation

/// Finds the numerals people say in words and gives each its digits (AD-388): 二十五 and にじゅうご are 25,
/// 零九一二 is 0912. Units stay in the text, except where kana and Hangul would hide them.
enum SpokenNumerals {
    struct Word: Equatable {
        let range: NSRange
        let digits: String
        var isSpelled = true
        /// A word of its own, not characters other words share.
        var isWord = false
        /// `digits` holds what was said, since nobody can tell the amount: 三兩千. It is only equal to itself.
        var isUnread = false
        /// Read only because a unit follows: a quarter mile. It equals no amount whose unit nobody can tell.
        var needsUnit = false
    }

    /// `other` is the text it is compared with: "three thirty" is 3:30 where that has a time at three.
    static func find(in text: String, japanese: Bool, comparedWith other: String) -> [Word] {
        let other = signs.reduce(other) { $0.replacingOccurrences(of: String($1.key), with: " " + $1.value) }
        return (signFractions(text) + chinese(text, japanese: japanese, other: other) + kana(text) + hangul(text, other: other) + thai(text) + bareDecimals(text) + words(text, other: other)).sorted { $0.range.location < $1.range.location }
    }

    private static func make(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// Digits for a run of parts, each below the last: 200 + 5 is one number, 5 + 200 is not.
    private static func sum(_ digit: Int, _ unit: Int) -> Int? {
        let (product, overflow) = digit.multipliedReportingOverflow(by: unit)
        return overflow ? nil : product
    }

    /// 三四千 is "three or four thousand" and 一百三四十 "130 or 140": the two amounts, read without one digit each.
    private static func between<Part>(_ parts: [Part], digit: (Part) -> Int?, read: ([Part]) -> String?) -> String? {
        guard let index = parts.indices.dropLast().last(where: { digit(parts[$0]) != nil && digit(parts[$0 + 1]) != nil }),
              let low = digit(parts[index]), let high = digit(parts[index + 1]), low > 0, high == low + 1 || (low, high) == (3, 5),
              parts[(index + 2)...].allSatisfy({ digit($0) == nil }) else { return nil }
        func without(_ skipped: Int) -> String? { read(parts.indices.filter { $0 != skipped }.map { parts[$0] }) }
        guard let first = without(index + 1), let second = without(index) else { return nil }
        return first + "、" + second
    }

    private static func unread(_ range: NSRange, _ run: String, isSpelled: Bool = true) -> Word {
        Word(range: range, digits: run.filter { !$0.isWhitespace && $0 != "\u{200B}" }, isSpelled: isSpelled, isUnread: true)
    }

    /// .05% is 0.05%, and $.99 no 99 dollars. A .22 alone may be a name.
    private static let bareDecimal = make("(?<![\\p{L}\\p{N}.,:/)])\\.([0-9]{1,6})(?![0-9]|[.,:/][0-9])")
    private static func bareDecimals(_ text: String) -> [Word] {
        guard text.contains(".") else { return [] }
        let ns = text as NSString
        return bareDecimal.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let end = NSMaxRange(match.range), rest = ns.substring(with: NSRange(location: end, length: min(24, ns.length - end)))
            let isMoney = match.range.location > 0 && "$€£".contains(ns.substring(with: NSRange(location: match.range.location - 1, length: 1)))
            guard isMoney || SpokenUnits.follows(rest, japanese: false)
                || rest.range(of: "^ ?(?:%|(?:per ?cent|seconds?|secs?|s|minutes?|mins?|hours?|hrs?|days?|weeks?|months?|years?)(?!\\p{L}))", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
            return Word(range: match.range, digits: "0." + ns.substring(with: match.range(at: 1)), isSpelled: false)
        }
    }

    /// ⅓ cup, ¼ 杯 and 2⅓ cups. 2½ is read elsewhere.
    private static let signs: [Character: String] = ["½": "1/2", "⅓": "1/3", "⅔": "2/3", "¼": "1/4", "¾": "3/4", "⅕": "1/5", "⅖": "2/5", "⅗": "3/5", "⅘": "4/5",
                                                     "⅙": "1/6", "⅚": "5/6", "⅛": "1/8", "⅜": "3/8", "⅝": "5/8", "⅞": "7/8"]
    private static let sign = make("(?<whole>[0-9０-９] ?)?(?<sign>[" + String(signs.keys) + "])")
    private static func signFractions(_ text: String) -> [Word] {
        guard text.contains(where: { signs[$0] != nil }) else { return [] }
        let ns = text as NSString
        return sign.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let range = match.range(withName: "sign"), sign = ns.substring(with: range), isMixed = match.range(withName: "whole").location != NSNotFound
            guard let digits = signs[Character(sign)], !(isMixed && "½¼¾".contains(sign)) else { return nil }
            return Word(range: range, digits: (isMixed ? " " : "") + digits, isSpelled: false)
        }
    }

    // MARK: - Chinese characters

    private static let hanDigits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "兩": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let hanUnits: [Character: Int] = [
        "十": 10, "百": 100, "千": 1_000, "萬": 10_000, "万": 10_000, "億": 100_000_000, "亿": 100_000_000,
    ]
    /// Measure words that make a single numeral an amount (三個, 五天), not part of a word (三明治).
    private static let classifiers = Set("個个次天年月日號号點点時时分秒元塊块円圓位人本張张件條条歲岁歳倍名題题頁页台臺部週周回枚冊匹夜泊%％")

    /// What follows 三五 where it means three to five. 折 is not here: 三五折 is 35 折.
    private static let pairUnits = Set("種种家間间隻只套組组層层樓楼句篇場场輪轮步里公斤克米尺成章節节份箱包瓶回趟遍輩辈代階阶行字頓顿餐晚夜杯")

    /// 幾千 and 數千 say no amount. 數 also ends other words (人數百分之五), so what stands before it has to fit.
    private static let several = "[幾几][十百千萬万億亿]+|(?:(?<!\\p{Han})|(?<=[有好近達达約约概過过超破逾上成花了的要這这那是在]))[數数][十百千萬万億亿]+(?!分)"
    private static let hanSeveral = make(several)
    /// In 週二兩點 the day ends before the hour.
    private static let hanRun = make("(?<=[週周]|星期|禮拜|礼拜)[一二三四五六]{1,5}(?=[兩两])|" +
        several + "|(?<![0-9０-９.])[0-9０-９]+(?:,[0-9０-９]{3})*(?:\\.[0-9０-９]+)?(?:[十百千萬万億亿]| [百千]?[萬万億亿])(?:[0-9０-９]*[十百千萬万億亿])*(?:(?<=[萬万億亿]) ?[0-9０-９]{1,3}(?:,?[0-9０-９]{3})? ?[百千]?[千萬万]|(?<=[萬万]) ?(?:[0-9０-９],?)?[0-9０-９]{3}(?![0-9０-９,.]))?"
        + "|(?!零下)[〇零一二兩两三四五六七八九十百千][〇零一二兩两三四五六七八九十百千萬万億亿]*(?:[點点][〇零一二兩两三四五六七八九]+[百千]?[萬万億亿](?![〇零一二兩两三四五六七八九十百千萬万億亿點点])|(?:[點点][〇零一二兩两三四五六七八九十]+)*)")

    /// 三、四千 and 3–4千 leave the first unit out. They mean 三四千 only where the other text says both amounts:
    /// 一到二十 is no 10 to 20, and 三、 may number a list.
    private static let hanPair = make("(?<![〇零一二兩两三四五六七八九十百千萬万億亿0-9０-９.,/第-])([一二兩两三四五六七八九1-9１-９])\\s*(?:[、,，~～〜–—-]|到|至|或|から)\\s*"
        + "([一二兩两三四五六七八九1-9１-９])\\s*([十百千萬万億亿]+)(?![〇零一二兩两三四五六七八九十百千萬万億亿0-9０-９])")

    private static func chinese(_ text: String, japanese: Bool, other: String) -> [Word] {
        let ns = text as NSString
        var found = hanWords(text, japanese: japanese, other: other), said: Set<String>?
        for match in idioms.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            found.removeAll { NSIntersectionRange($0.range, match.range).length > 0 }
        }
        for match in (japanese ? halfInJapanese : half).matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            found.removeAll { NSIntersectionRange($0.range, match.range).length > 0 }
            // 飯後半小時 is read only for its hour.
            let isAfter = match.range.location > 0 && "前後后".contains(ns.substring(with: NSRange(location: match.range.location - 1, length: 1)))
            found.append(Word(range: match.range, digits: "0.5", needsUnit: isAfter || match.range(withName: "unit").location != NSNotFound))
        }
        if japanese {
            for word in middleDots(text, other: other) {
                found.removeAll { NSIntersectionRange($0.range, word.range).length > 0 }
                found.append(word)
            }
        }
        // 倆 is 兩個.
        for match in contracted.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            found.append(Word(range: match.range, digits: ns.substring(with: match.range) == "仨" ? "3個" : "2個"))
        }
        for match in sunday.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            // 星期天三點 is no 73.
            let next = NSMaxRange(match.range)
            let isNumber = next < ns.length && ns.substring(with: NSRange(location: next, length: 1)).range(of: "[0-9０-９一二兩两三四五六七八九十]", options: .regularExpression) != nil
            let isWeekend = match.range.location > 0 && ns.substring(with: NSRange(location: match.range.location - 1, length: 1)) == "六"
            found.append(Word(range: match.range, digits: (isWeekend ? "、7" : "7") + (isNumber ? "、" : "")))
        }
        for match in hanPair.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            func digit(_ group: Int) -> Int? {
                let character = Character(ns.substring(with: match.range(at: group)))
                return hanDigits[character] ?? character.wholeNumberValue
            }
            guard let low = digit(1), let high = digit(2), low < high,
                  let unit = value("一" + ns.substring(with: match.range(at: 3)), japanese: japanese).flatMap({ Int($0) }),
                  let first = sum(low, unit), let second = sum(high, unit) else { continue }
            // 一到二十 is 1 to 20, and after 一、二十個人 the 二、 of 二、三十個便當 numbers a list.
            let link = ns.substring(with: NSRange(location: NSMaxRange(match.range(at: 1)), length: match.range(at: 2).location - NSMaxRange(match.range(at: 1))))
            guard link.contains(where: { "、,，".contains($0) }) || (low > 1 && unit > 10),
                  !found.contains(where: { $0.digits == String(first) && NSIntersectionRange($0.range, match.range).length == 0 }) else { continue }
            let amounts = said ?? amounts(in: other, japanese: japanese)
            said = amounts
            guard amounts.contains(String(first)), amounts.contains(String(second)) else { continue }
            let end = NSRange(location: match.range(at: 2).location, length: NSMaxRange(match.range) - match.range(at: 2).location)
            found.removeAll { NSIntersectionRange($0.range, match.range).length > 0 }
            found.append(Word(range: match.range(at: 1), digits: String(first), isSpelled: false))
            found.append(Word(range: end, digits: String(second), isSpelled: false))
        }
        return found
    }

    /// 二・五キロ is 2.5 km. 二・三日 are two or three days.
    private static let middleDot = make("(?<![〇零一二三四五六七八九十百千万億0-9０-９.．・･第])([〇零一二三四五六七八九十百]+|[0-9０-９]{1,4})[・･]([〇零一二三四五六七八九]{1,4}|[0-9０-９]{1,4})(?![〇零一二三四五六七八九十百千0-9０-９.．・･])([万億]?)")
    /// Counts and lengths of time, where two numbers side by side are mostly two amounts.
    private static let spokenTogether = "^(?:時間|分(?!の)|秒|日間|週間|[かヶケヵカ箇]月|年(?![生代次度号前後目]))"

    private static func middleDots(_ text: String, other: String) -> [Word] {
        let ns = text as NSString
        return middleDot.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            func digits(_ group: Int) -> String? {
                let run = ns.substring(with: match.range(at: group))
                if group == 2, run.allSatisfy({ hanDigits[$0] != nil }) { return run.map { String(hanDigits[$0]!) }.joined() }
                if run.first?.isNumber == true, hanDigits[run.first!] == nil, hanUnits[run.first!] == nil { return run.applyingTransform(.fullwidthToHalfwidth, reverse: false) }
                return run.count == 1 ? (hanDigits[run.first!] ?? hanUnits[run.first!]).map(String.init) : value(run, japanese: true)
            }
            guard let whole = digits(1), let decimals = digits(2) else { return nil }
            let rest = ns.near(from: NSMaxRange(match.range)), large = ns.substring(with: match.range(at: 3))
            let isTime = rest.range(of: spokenTogether, options: .regularExpression) != nil
            // 三・一一 is a date the other text writes as 3.11.
            if large.isEmpty, decimals.count > 1, !isTime, other.range(of: "(?<![0-9.])\(whole)\\.\(decimals)(?![0-9]|\\.[0-9])", options: .regularExpression) != nil {
                return Word(range: match.range, digits: whole + "." + decimals, isSpelled: false, needsUnit: SpokenUnits.follows(rest, japanese: true))
            }
            guard !large.isEmpty || isTime || rest.range(of: "^ ?(?:[%％倍割]|パーセント)", options: .regularExpression) != nil || SpokenUnits.follows(rest, japanese: true) else { return nil }
            if decimals.count == 1, let low = Int(whole), let high = Int(decimals), high == low + 1 {
                func otherHas(_ pattern: String) -> Bool { other.range(of: "(?<![0-9.])" + pattern + "(?![0-9])", options: .regularExpression) != nil }
                if isTime ? !otherHas("\(low)\\.\(high)") : otherHas("\(low)[万億]? ?(?:[〜～~–—、,，-]|から|か) ?\(high)") { return nil }
            }
            return (large.isEmpty ? whole + "." + decimals : mixed(whole + "." + decimals + large)).map { Word(range: match.range, digits: $0, isSpelled: false, needsUnit: true) }
        }
    }

    /// 半年, 半天, 半個小時, 一半, 半數. 三點半, 一個半 and 上半年 are read elsewhere or are no amounts.
    private static let halves = "(?<![點点時时個个年月天日歲岁小一二兩两三四五六七八九十百千萬万多大上下前後后夜0-9])半(?=[年天日月個个小價价斤公秒]|分[鐘钟]|(?<unit>[度噸吨磅坪升米克畝亩里世]|英[里哩寸吋尺呎]|[尺寸碼码頁页顆颗片節节匙勺盒袋箱罐桶壺壶盤盘份]|杯(?!葛)|碗|瓶(?!醋)|包(?![圍围])|[條条](?!命)|[張张](?![開开著着大嘴口])|[茶湯汤大小量][匙勺杯]|加[侖仑]|盎司|台?[兩两](?![個个])| ?(?:[MGT]B|k[gm])(?!\\p{L})|打(?![0-9一二三四五六七八九十兩两點点開开電电字印球架破斷断倒掃扫算擾扰聽听包折席者擊击數数工卡針针了過过到完出起入造])|キロ|リットル|トン(?!ネル)|ポンド|マイル|ガロン|カップ|インチ|ダース))|(?<=[前後后])半(?=[個个]?(?:小[時时]|[鐘钟][頭头])|分[鐘钟])|(?<![過过])半[數数]|(?<![十百千萬万第])一半(?!夜)"
    private static let half = make(halves)
    /// 半分 is half in Japanese and part of 半分鐘 in Chinese.
    private static let halfInJapanese = make(halves + "|(?<![時分0-9一二三四五六七八九十])半分(?![間鐘])")
    /// Numerals that are no amount in any sentence.
    private static let idioms = make("三天[兩两][頭头]|三不五[時时]|三番[兩两五]次|[兩两]回事|一五一十|五花八[門门]|[兩两]回事|十[有之]八九|八九不[離离]十|七七八八|[亂乱]七八糟")
    private static let contracted = make("(?<!伎)[倆俩]|仨")
    /// 星期日 is the seventh day beside 星期一.
    private static let sunday = make("(?:(?<=星期|禮拜|礼拜)[日天](?![本氣气數数])|(?<=週|周)日(?![本常])|(?<=(?:週|周|期|拜)六、?)日(?![本常]))")

    private static let writtenNumber = make("[0-9０-９]+(?:,[0-9０-９]{3})*")

    private static func amounts(in text: String, japanese: Bool) -> Set<String> {
        let ns = text as NSString
        let written = writtenNumber.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range).applyingTransform(.fullwidthToHalfwidth, reverse: false)?.replacingOccurrences(of: ",", with: "") ?? ""
        }
        return Set(written + hanWords(text, japanese: japanese, other: "").flatMap { $0.digits.split(separator: "、").map(String.init) })
    }

    private static func hanWords(_ text: String, japanese: Bool, other: String) -> [Word] {
        let ns = text as NSString
        /// One spelling for a numeral that cannot be read.
        func unread(_ range: NSRange) -> Word {
            Self.unread(range, ReviewMarks.fold(ns.substring(with: range)).replacingOccurrences(of: "两", with: "二")
                .replacingOccurrences(of: "[幾數数]", with: "几", options: .regularExpression), isSpelled: false)
        }
        /// 三五天, 兩三個: two amounts side by side, not 35 and 23. nil: read it as before. "": nobody can tell.
        func pair(_ run: String, _ preceding: String, _ following: String) -> String? {
            let digits = Array(run)
            guard digits.count == 2, let low = hanDigits[digits[0]], let high = hanDigits[digits[1]], low > 0,
                  !preceding.hasSuffix("分之"), !preceding.hasSuffix("分の"), let next = following.first else { return nil }
            // Nobody says 兩 digit by digit.
            let isSure = run.contains("兩") || run.contains("两")
            guard isSure || pairUnits.contains(next) || classifiers.contains(next), !"%％".contains(next) else { return nil }
            if following.hasPrefix("年次") || following.hasPrefix("年生") { return nil }
            let isPair = high == low + 1 || (!japanese && (low, high) == (3, 5))
            if (low, high) == (3, 2) { return "" }
            guard isPair else { return nil }
            // 五六年 is 1956 too, and 三四號 a house.
            return !isSure && ("年號号".contains(next) || preceding.hasSuffix("第")) ? "" : "\(low)、\(high)"
        }
        /// 零點零五毫米, 百分之三點零五 and 七十八點零五 are no times. 三點零五分 is one, and so is what the other text writes as 3:05.
        func isMeasured(_ numbers: [String], _ preceding: String, _ following: String) -> Bool {
            if (Int(numbers[0]) ?? 0) > 24 || preceding.hasSuffix("分之") || preceding.hasSuffix("分の") { return true }
            guard following.range(of: "^ ?分(?![鐘钟間貝贝])", options: .regularExpression) == nil,
                  other.range(of: "(?<![0-9:：])0?\(numbers[0])[:：]\(numbers[1])(?![0-9])", options: .regularExpression) == nil else { return false }
            return following.range(of: "^ ?(?:[%％倍折成趴]|パーセント|[個个]?(?:小時|小时|鐘頭|钟头)|時間|分[鐘钟間]|秒(?![殺杀]))", options: .regularExpression) != nil
                || SpokenUnits.follows(following, japanese: japanese)
        }
        func number(_ run: String) -> String? {
            value(run, japanese: japanese) ?? between(Array(run), digit: { hanDigits[$0] }) { value(String($0), japanese: japanese) }
        }
        return hanRun.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let run = ns.substring(with: match.range)
            let following = NSMaxRange(match.range) < ns.length ? ns.near(from: NSMaxRange(match.range)) : ""
            let preceding = ns.near(to: match.range.location)
            if "幾几數数".contains(run.first!) {
                let units = String(run.dropFirst())
                // 幾千 where the other text has a 數千 that may be something else.
                guard hanSeveral.firstMatch(in: other, range: NSRange(location: 0, length: (other as NSString).length)) == nil,
                      ReviewMarks.fold(other).contains("数" + ReviewMarks.fold(units)) else { return unread(match.range) }
                return (units.count == 1 ? hanUnits[units.first!].map(String.init) : value(units, japanese: japanese)).map {
                    Word(range: NSRange(location: match.range.location + 1, length: match.range.length - 1), digits: $0)
                }
            }
            if run.first?.isNumber == true, hanDigits[run.first!] == nil, hanUnits[run.first!] == nil {
                return mixed(run).map { Word(range: match.range, digits: $0, isSpelled: false) }
            }
            let parts = run.split(whereSeparator: { "點点".contains($0) }).map(String.init)
            if parts.count == 1 {
                if following.hasPrefix("兩") || following.hasPrefix("两"), preceding.range(of: "(?:[週周]|星期|[禮礼]拜)$", options: .regularExpression) != nil {
                    return Word(range: match.range, digits: run.compactMap { hanDigits[$0] }.map { "\($0)、" }.joined(), isSpelled: run.count == 1)
                }
                // 三個億
                if following.range(of: "^[個个][億亿]", options: .regularExpression) != nil,
                   let digits = run.count == 1 ? (hanDigits[run.first!] ?? hanUnits[run.first!]).map(String.init) : number(run), let whole = Int(digits), whole < 1_000_000 {
                    return Word(range: NSRange(location: match.range.location, length: match.range.length + 2), digits: String(whole * 100_000_000), isSpelled: false)
                }
                if run.count == 1, let first = run.first {
                    // The 千 of 一點二千瓦 is part of the unit.
                    if "兩两".contains(first), !japanese, preceding.range(of: "[0-9０-９] ?$", options: .regularExpression) != nil,
                       SpokenUnits.follows(run + following, japanese: false) { return nil }
                    if "百千".contains(first), following.range(of: "^[瓦帕卡赫伏焦米克歐欧]", options: .regularExpression) != nil,
                       preceding.range(of: "[點点][〇零一二兩两三四五六七八九]+$", options: .regularExpression) != nil { return nil }
                    guard let value = hanDigits[first] ?? hanUnits[first] else { return nil }
                    let isPart = following.hasPrefix("分之") || preceding.hasSuffix("分之") || preceding.hasSuffix("分の")
                    let counts = first != "一" && following.first.map(classifiers.contains) == true
                    let isClock = following.range(of: "^[點点時时]半", options: .regularExpression) != nil
                    // 十分好吃 is "very good", but 十分鐘 and 得了十分 are ten.
                    if run == "十", following.range(of: japanese ? adverbInJapanese : adverb, options: .regularExpression) != nil,
                       preceding.range(of: "[點点時时得打考給给了滿满過过近差約约每共〇零一二兩两三四五六七八九十百千萬万0-9]\\s*$", options: .regularExpression) == nil {
                        return Word(range: match.range, digits: "10")
                    }
                    return Word(range: match.range, digits: String(value), isSpelled: !(isPart || (counts && !"百千".contains(first)) || isClock))
                }
                // 六兩茶葉 is a weight, and 十兩個 no 10 兩. 一兩 and 三兩 may be a few.
                if !japanese, let last = run.last, "兩两".contains(last), SpokenUnits.follows(String(last) + following, japanese: false),
                   !preceding.hasSuffix("第"),
                   run.count > 2 || !"一三".contains(run.first!) || preceding.range(of: "斤 ?$", options: .regularExpression) != nil,
                   let digits = run.count == 2 ? (hanDigits[run.first!] ?? hanUnits[run.first!]).map(String.init) : number(String(run.dropLast())) {
                    return Word(range: NSRange(location: match.range.location, length: match.range.length - 1), digits: digits, isSpelled: false, needsUnit: true)
                }
                // 週一三五 is Monday, Wednesday and Friday.
                let days = run.compactMap { hanDigits[$0] }
                if days.count == run.count, days.allSatisfy((1...6).contains), zip(days, days.dropFirst()).allSatisfy(<),
                   preceding.range(of: "(?:[週周]|星期|禮拜|礼拜)$", options: .regularExpression) != nil {
                    return Word(range: match.range, digits: days.map(String.init).joined(separator: "、"), isSpelled: false)
                }
                // 兩塊五一個 is 2.5 for one.
                if run.count == 2, run.hasSuffix("一"), let first = run.first.flatMap({ hanDigits[$0] }), preceding.hasSuffix("塊") || preceding.hasSuffix("块"),
                   following.range(of: "^[個个斤份杯瓶盒張张件碗包袋條条本]", options: .regularExpression) != nil {
                    return Word(range: NSRange(location: match.range.location, length: 1), digits: String(first), isSpelled: false)
                }
                // 三千一個月 is 3,000 a month.
                if !japanese, run.count > 2, run.hasSuffix("一"), "百千萬万".contains(run.dropLast().last!), following.range(of: eachOne, options: .regularExpression) != nil,
                   let digits = number(String(run.dropLast())) {
                    return Word(range: NSRange(location: match.range.location, length: match.range.length - 1), digits: digits, isSpelled: false)
                }
                // 五十千瓦 is 50 kW.
                if let last = run.last, "百千".contains(last), number(run) == nil, following.range(of: "^[瓦帕卡赫伏焦米克歐欧]", options: .regularExpression) != nil,
                   let digits = run.count == 2 ? hanUnits[run.first!].map(String.init) : number(String(run.dropLast())) {
                    return Word(range: NSRange(location: match.range.location, length: match.range.length - 1), digits: digits, isSpelled: false, needsUnit: true)
                }
                if let pair = pair(run, preceding, following) {
                    return pair.isEmpty ? unread(match.range) : Word(range: match.range, digits: pair, isSpelled: false)
                }
                // 千萬不要
                return number(run).map { Word(range: match.range, digits: $0, isSpelled: ["千萬", "千万"].contains(run)) } ?? unread(match.range)
            }
            // 一點五萬 is 15,000.
            if let unit = parts[1].firstIndex(where: { hanDigits[$0] == nil }), unit > parts[1].startIndex, "萬万億亿".contains(run.last!),
               let whole = parts[0].count == 1 ? (hanDigits[parts[0].first!] ?? hanUnits[parts[0].first!]).map(String.init) : value(parts[0], japanese: japanese),
               let digits = mixed(whole + "." + parts[1][..<unit].map { String(hanDigits[$0]!) }.joined() + parts[1][unit...]) {
                return Word(range: match.range, digits: digits, isSpelled: false)
            }
            // 三點一刻 is 3:15.
            if parts.count == 2, following.hasPrefix("刻"), let minute = ["一": 15, "三": 45][parts[1]],
               let hour = parts[0].count == 1 ? (hanDigits[parts[0].first!] ?? hanUnits[parts[0].first!]).map(String.init) : number(parts[0]) {
                return Word(range: NSRange(location: match.range.location, length: match.range.length + 1), digits: "\(hour)點\(minute)分", isSpelled: false)
            }
            let numbers = parts.compactMap { $0.count == 1 ? (hanDigits[$0.first!] ?? hanUnits[$0.first!]).map(String.init) : number($0) }
            // 三點四五十分 is 3:40 or 3:50.
            guard numbers.count == parts.count, !numbers.dropLast().contains(where: { $0.contains("、") }),
                  parts.count == 2 || !numbers.contains(where: { $0.contains("、") }) else { return unread(match.range) }
            func word(_ digits: String) -> Word { Word(range: match.range, digits: digits, isSpelled: false) }
            // 三點五點二 is a version.
            guard numbers.count == 2 else { return word(numbers.joined(separator: ".")) }
            let isRead = parts[1].allSatisfy { hanDigits[$0] != nil }
            // 七十八點六分 is a score, and 八點六分 one where the other text has 8.6.
            if following.range(of: "^分(?![之鐘钟の])", options: .regularExpression) != nil, (Int(numbers[0]) ?? 25) <= 24,
               other.range(of: "(?<![0-9.])\(numbers[0])\\.\(numbers[1])(?![0-9])", options: .regularExpression) == nil { return word(numbers[0] + "點" + (Int(numbers[1]).map(String.init) ?? numbers[1])) }
            // 三點五 is 3.5; 三點零五 and 三點二十 are times too, but 三點零五公斤 is none.
            if isRead, !(parts[1].count == 2 && "零〇".contains(parts[1].first!)) || isMeasured(numbers, preceding, following) {
                var decimal = word(numbers[0] + "." + numbers[1])
                // 零點零八元 and 三點五千瓦 are read for their units.
                decimal.needsUnit = following.range(of: "^分(?![之鐘钟の])|^[百千][瓦帕卡赫伏焦米克歐欧]", options: .regularExpression) != nil
                    || (parts[1].count == 2 && "零〇".contains(parts[1].first!) && following.range(of: "^ ?[元塊块円圓秒天週周歲岁歳臺台]", options: .regularExpression) != nil)
                return decimal
            }
            return word(numbers[0] + "點" + numbers[1])
        }
    }

    /// What a price is for: 兩百一次, 五百一個人 and 十萬一年.
    private static let eachOne = "^(?:[個个]?(?:月|[禮礼]拜|星期|小[時时]|[鐘钟][頭头]|人)|[個个天年日次晚夜週周位張张本瓶杯份堂場场趟盒包箱件條条隻只支台臺間间](?!月))"
    /// 十分 before what it stresses. 十分後 and 十分內 are ten minutes, 十分的 ten points.
    private static let adverb = "^分(?=\\p{Han})(?![鐘钟之的內内左間间就是以〇零一二兩两三四五六七八九十]|[後后](?![悔怕])|前(?!衛)|[到和或跟](?=[〇零一二兩两三四五六七八九十0-9])|滿分|满分)"
    private static let adverbInJapanese = "^分[にな](?![〇一二三四五六七八九十0-9]|ると|って)"

    /// 二〇二六 reads digit by digit; 兩萬五 is 25,000, except in Japanese.
    private static func value(_ run: String, japanese: Bool) -> String? {
        let characters = Array(run)
        if characters.allSatisfy({ hanDigits[$0] != nil }) { return characters.map { String(hanDigits[$0]!) }.joined() }
        var total = 0, section = 0, number: Int?, lastUnit = 0, largest = 0, skipped = false
        for character in characters {
            if let digit = hanDigits[character] {
                // 三四十 is no single amount.
                guard number == nil || number == 0 else { return nil }
                number = digit
                if digit == 0 { skipped = true }
                continue
            }
            guard let unit = hanUnits[character] else { return nil }
            if unit < 10_000 {
                // 三千四千 are two amounts.
                guard section == 0 || unit < lastUnit, let value = sum(number ?? 1, unit) else { return nil }
                section += value
            } else {
                // 一萬億: the larger unit counts everything before it.
                let counted = unit > largest ? total + section + (number ?? 0) : section + (number ?? 0)
                guard let value = sum(counted, unit) else { return nil }
                total = unit > largest ? value : total + value
                (section, largest) = (0, unit)
            }
            (number, lastUnit, skipped) = (nil, unit, false)
        }
        if let number { section += !japanese && !skipped && lastUnit >= 100 ? number * lastUnit / 10 : number }
        return String(total + section)
    }

    /// 3千, 1.5萬, 3萬5千.
    private static func mixed(_ run: String) -> String? {
        var total = Decimal(0), section = Decimal(0), largest = 0, digits = ""
        for character in run.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? run {
            if " ,".contains(character) { continue }
            guard let unit = hanUnits[character] else { digits.append(character); continue }
            let number = digits.isEmpty ? nil : Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX"))
            if unit < 10_000 { section += (number ?? 1) * Decimal(unit) }
            else {
                let counted = section + (number ?? 0)
                total = unit > largest ? (total + counted) * Decimal(unit) : total + counted * Decimal(unit)
                (section, largest) = (0, unit)
            }
            digits = ""
        }
        // 1万2,000
        return "\(total + section + (Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) ?? 0))"
    }

    // MARK: - Kana

    private static let kanaDigits: [(String, Int)] = [
        ("ゼロ", 0), ("れい", 0), ("まる", 0), ("いち", 1), ("いっ", 1), ("に", 2), ("さん", 3), ("よん", 4), ("よ", 4),
        ("ご", 5), ("ろく", 6), ("ろっ", 6), ("なな", 7), ("しち", 7), ("し", 4), ("はち", 8), ("はっ", 8), ("きゅう", 9), ("く", 9),
    ]
    private static let kanaTens: [(String, Int)] = [
        ("じゅう", 10), ("じゅっ", 10), ("じっ", 10), ("ひゃく", 100), ("びゃく", 100), ("ぴゃく", 100), ("せん", 1_000), ("ぜん", 1_000),
    ]
    private static let kanaUnits: [(String, String)] = [
        ("じかん", "時間"), ("じはん", "時半"), ("じ", "時"), ("ふん", "分"), ("ぷん", "分"), ("びょう", "秒"), ("ねん", "年"), ("がつ", "月"),
        ("にち", "日"), ("パーセント", "%"), ("えん", "円"), ("にん", "人"), ("さい", "歳"), ("ど", "度"),
    ]
    private static let kanaDays = [
        "ついたち": 1, "ふつか": 2, "みっか": 3, "よっか": 4, "いつか": 5, "むいか": 6, "なのか": 7, "ようか": 8, "ここのか": 9, "とおか": 10, "はつか": 20,
    ]
    private static func any(_ words: some Sequence<String>) -> String {
        "(?:" + words.sorted { ($0.count, $0) > ($1.count, $1) }.joined(separator: "|") + ")"
    }
    private static let kanaRun = make(#"[\p{Hiragana}\p{Katakana}ー]+"#)
    /// に is no 2 where にん or にち begins.
    private static let kanaDigit = "(?!に[んち])" + any(kanaDigits.map(\.0)), kanaTen = any(kanaTens.map(\.0)), kanaUnit = any(kanaUnits.map(\.0))
    private static let kanaSmall = "(?:(?:(?:\(kanaDigit))?\(kanaTen))+(?:\(kanaDigit))?)"
    private static let kanaNumber = "(?:(?:\(kanaSmall)|\(kanaDigit))まん(?:\(kanaSmall)|\(kanaDigit))?|\(kanaSmall))"
    private static let kanaGroup = "(?:ごぜん|ごご)?(?:(?:\(kanaDigit)){3,}+|(?:\(kanaNumber)|\(kanaDigit))てん(?:\(kanaNumber)|(?:\(kanaDigit))+)|\(kanaNumber)\(kanaUnit)?|\(kanaDigit)\(kanaUnit))"
        + "(?:(?<=がつ)\(any(kanaDays.keys)))?"
    /// Kana syllables are part of every other word, so a run counts only when all of it is an amount.
    /// It never tries another way to divide one: a long run would take forever.
    private static let kanaAmount = make("^(?:\(kanaGroup))++(?=(?:です|に|は|が|を|で|と|の|も|から|まで|くらい|ぐらい|ごろ|だけ)?$)")

    /// Numerals up to a unit that make no amount: さんよんせんえん.
    private static let kanaUnread = make("^(?=(?:\(kanaDigit))*(?:\(kanaTen)|まん))(?:\(kanaDigit)|\(kanaTen)|まん){3,}+\(kanaUnit)(?=(?:です|に|は|が|を|で|と|の|も|から|まで|くらい|ぐらい|ごろ|だけ)?$)")

    private static let zero = make("(?<![\\p{Katakana}ー])ゼロ(?![\\p{Katakana}ー]|てん|点)")
    private static let kanaCounters = ["ひとつ": "1つ", "ふたつ": "2つ", "みっつ": "3つ", "よっつ": "4つ", "ひとり": "1人", "ふたり": "2人"]
    private static let kanaCounter = make("(?:(?<!\\p{Hiragana})|(?<=[をはがのにもとで]))" + any(kanaCounters.keys) + "(?!ひと|ごと|[づぼ])")

    private static func kana(_ text: String) -> [Word] {
        let ns = text as NSString
        return kanaCounter.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { Word(range: $0.range, digits: kanaCounters[ns.substring(with: $0.range)]!) }
            + zero.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { Word(range: $0.range, digits: "0") }
            + kanaRun.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let run = ns.substring(with: match.range)
            let whole = NSRange(location: 0, length: match.range.length)
            if let found = kanaAmount.firstMatch(in: run, range: whole), let digits = readKana((run as NSString).substring(with: found.range)) {
                return Word(range: NSRange(location: match.range.location, length: found.range.length), digits: digits)
            }
            return kanaUnread.firstMatch(in: run, range: whole).map {
                unread(NSRange(location: match.range.location, length: $0.range.length), (run as NSString).substring(with: $0.range))
            }
        }
    }

    private static func readKana(_ run: String) -> String? {
        var rest = Substring(run), result = "", spoken: [Int] = [], units: [Int] = []
        var total = 0, section = 0, number: Int?
        func flush() {
            // Digits said one by one keep their zeros.
            if units.isEmpty { result += spoken.map(String.init).joined() } else { result += String(total + section + (number ?? 0)) }
            (total, section, number, spoken, units) = (0, 0, nil, [], [])
        }
        while !rest.isEmpty {
            let pending = !spoken.isEmpty || !units.isEmpty
            if result.hasSuffix("月"), !pending, let day = kanaDays.first(where: { rest.hasPrefix($0.key) }) {
                result += "\(day.value)日"
                rest = rest.dropFirst(day.key.count)
            } else if !pending, rest.hasPrefix("ごぜん") || rest.hasPrefix("ごご") {
                result += rest.hasPrefix("ごご") ? "午後" : "午前"
                rest = rest.dropFirst(rest.hasPrefix("ごご") ? 2 : 3)
            } else if pending, rest.hasPrefix("てん") {
                flush()
                result += "."
                rest = rest.dropFirst(2)
            } else if pending, let unit = kanaUnits.first(where: { rest.hasPrefix($0.0) }), !(unit.0 == "じ" && (rest.hasPrefix("じゅ") || rest.hasPrefix("じっ"))) {
                flush()
                result += unit.1
                rest = rest.dropFirst(unit.0.count)
            } else if pending, rest.hasPrefix("まん") {
                total += (section + (number ?? 0)) * 10_000
                (section, number) = (0, nil)
                units.append(10_000)
                rest = rest.dropFirst(2)
            } else if let ten = kanaTens.first(where: { rest.hasPrefix($0.0) }) {
                guard units.last.map({ $0 > ten.1 }) ?? true else { return nil }
                section += (number ?? 1) * ten.1
                number = nil
                units.append(ten.1)
                rest = rest.dropFirst(ten.0.count)
            } else if let digit = kanaDigits.first(where: { rest.hasPrefix($0.0) }) {
                if !units.isEmpty, number != nil { return nil }
                number = digit.1
                spoken.append(digit.1)
                rest = rest.dropFirst(digit.0.count)
            } else { return nil }
        }
        if !spoken.isEmpty || !units.isEmpty { flush() }
        return result
    }

    // MARK: - Hangul

    private static let hangulDigits: [Character: Int] = [
        "영": 0, "공": 0, "일": 1, "이": 2, "삼": 3, "사": 4, "오": 5, "육": 6, "륙": 6, "칠": 7, "팔": 8, "구": 9,
    ]
    private static let hangulUnits: [Character: Int] = ["십": 10, "백": 100, "천": 1_000, "만": 10_000, "억": 100_000_000]
    private static let hangulTens = ["열": 10, "스물": 20, "스무": 20, "서른": 30, "마흔": 40, "쉰": 50, "예순": 60, "일흔": 70, "여든": 80, "아흔": 90]
    private static let hangulOnes = [
        "하나": 1, "한": 1, "둘": 2, "두": 2, "셋": 3, "세": 3, "넷": 4, "네": 4, "다섯": 5, "여섯": 6, "일곱": 7, "여덟": 8, "아홉": 9,
    ]
    /// What only stands after an amount, and what counts things and time.
    private static let hangulMeasure = "\\s*(?:키로|기가|메가|테라|그램|리터|센[티치]|밀리|마이크로|나노|톤|달러|유로|위안|엔(?![진드터지딩])|페소|루피(?!아)|프랑|바트|인치|파운드|온스|파인트|쿼트|배럴|캐럿|와트|볼트|암페어|칼로리|헤르츠|데시(?:벨|리터)|기압|픽셀|화소|바이트|비트(?!코인)|켈빈|광년|포인트|세제곱|입방|세(?=$|[^가-힣\\s]|[에의은는가이])|근(?![거무본처대로육])|큰 ?술|작은 ?술|티 ?스푼|테이블 ?스푼|박(?=\\s?[이삼사오육칠팔구십]+\\s?일)|영업일|마일(?!리)|피트|야드|갤런|제곱|평방|헥타르|에이커|평(?=이[에야었]|인|입|형|짜리)|컵(?![가-힣])|컵(?=[을은이의에])|해리|노트(?=$|[^가-힣]|[의로])|마력(?=$|[^가-힣]|[의이])|루멘|럭스|헥토파스칼|파스칼|뉴턴(?!의)|옴(?=$|[^가-힣]|[이의])|페타바이트|프레임|베이시스 ?포인트|센트(?!럴)|루블|링깃|헤알|즈워티|디르함|이더(?![리])|비트코인|(?:미국|홍콩|뉴질랜드|호주|캐나다|싱가포르|대만) ?달러|국제 ?단위)"
    static let hangulCounter = "(?:\(hangulMeasure)|\\s*(?:년|월|일|시간|시|분|초|퍼센트|프로|도|층|번|원|개월|개|주(?![세시셔문])|호|쪽|명|학년|인분|킬로|미터|살|달|마리|잔|장|권|대|가지|곳|병|줄|통|사람|배|건))"
    private static let hangulNumber: NSRegularExpression = {
        let digit = "[영공일이삼사오육륙칠팔구]", unit = "[십백천만억]"
        let large = "(?:\(digit)?\(unit))+\(digit)?", point = "(?:\\s*[점쩜]\\s*(?:\(large)|\(digit)+))"
        let native = "(?:\(any(hangulTens.keys))\(any(hangulOnes.keys))?|\(any(hangulOnes.keys)))"
        // 삼사천 원 is 3,000 or 4,000 won, but 사오십시오 asks to buy.
        let pair = "(?<pair>(?:\(digit)?\(unit))*\(digit){2}\(unit)+)(?!시[오요])(?=\(hangulCounter)|(?!\\p{Hangul}))"
        return make("\(pair)|(?<read>\(digit){3,})|(?<whole>\(large)|\(digit))(?<point>\(point)+)|(?<large>\(large))"
            + "|(?<single>\(digit))(?=\(hangulCounter)|분의)|(?<native>\(native))(?=\(hangulCounter)|(?!\\p{Hangul}))")
    }()
    /// What only 하나, 두 and 세 count: 이 상자 is this box.
    private static let nativeCounter = "^\\s?(?:박스|상자|봉지|그릇|켤레|벌|송이|접시|조각|포기|팀|군데|바퀴|컵|알|판|캔|스푼|테이블|자리|페이지|단어|문장|끼|쌍|자루|그루|묶음)"
    private static let hangulPairs = ["한두": "1、2", "두세": "2、3", "서너": "3、4", "너댓": "4、5", "네댓": "4、5", "대여섯": "5、6", "예닐곱": "6、7", "하루이틀": "1、2일", "하루 이틀": "1、2일", "사나흘": "3、4일"]
    /// Three days in one word. 보름달 is the full moon.
    private static let hangulDays = ["하루": 1, "이틀": 2, "사흘": 3, "나흘": 4, "닷새": 5, "엿새": 6, "여드레": 8, "아흐레": 9, "열흘": 10, "보름": 15]
    private static let hangulDay = make("(?<!\\p{Hangul})(?:하루(?!빨리| ?하루|키|살이|아침| ?이틀)|보름(?!달)|" + any(hangulDays.keys.filter { !["하루", "보름"].contains($0) }) + ")")
    /// 이 등 is second place or this lamp, so it counts only where the other text ranks something too.
    private static let hangulRank = make("(?<!\\p{Hangul})[일이삼사오육칠팔구](?=\\s?(?:등|위)(?:(?!\\p{Hangul})|[을를이가은는에로도의]|으로|예요|였|입니|까지|권))")
    private static let halfUnits = "[킬키]로|미터|리터|그램|근(?![거무본처대로육])|톤|평(?![가-힣])|평(?=[이을은])|마일(?!리)|파운드|온스|갤런|인치|피트|야드|컵|스푼|큰 ?술|작은 ?술|달러|다스|잔(?![가-힣])|알(?![가-힣])|병(?![가-힣])|판(?![가-힣])|그릇|공기|봉지|숟[갈가]|티스푼"
    private static let hangulWhole = make("(?<!\\p{Hangul})(?:하루 ?이틀|사나흘|" + any(hangulPairs.keys) + "(?=" + hangulCounter + "))|(?<!\\p{Hangul})(?:첫(?=\\s?번째)|절반|반(?=\\s?(?:시간|년|값|" + halfUnits + "))|[석넉](?=\\s?(?:달(?!\\p{Hangul}*러)|장(?![\\p{Hangul}&&[^을이은만에씩의도]])|잔))|시(?=월(?!드))|유(?=월(?!절)))|(?<![0-9.,])[0-9][0-9,]*(?:\\.[0-9]+)?[십백천]?[만억](?:\\s?[0-9][0-9,]*[십백천]?만)?(?:\\s?[0-9]천)?|(?<![0-9.,])[0-9]천(?=\\s*(?:원|명|개))")
    private static let hangulDigitPair = make("(?<!\\p{Hangul})[일이삼사오육칠팔][이삼사오육륙칠팔구](?=" + hangulCounter + ")")
    /// What may stand directly before the next numeral: 이천이십육년십이월.
    private static let hangulLink = make("(?:년|월|시|분의|오전|오후|제|약|(?<=[일이삼사오육칠팔구십])박)\\s*")

    private static func hangul(_ text: String, other: String) -> [Word] {
        guard ScriptProfile(text).count(.hangul) > 0 else { return [] }
        let ns = text as NSString
        var result: [Word] = [], position = 0
        // 절반 is a half, 시월 and 유월 the tenth and sixth month, and 2억 4천만 240,000,000.
        var whole = hangulWhole.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match -> Word? in
            let run = ns.substring(with: match.range)
            if let digits = hangulPairs[run] { return Word(range: match.range, digits: digits, isSpelled: false, needsUnit: digits.hasSuffix("일")) }
            if let digits = ["절반": "0.5", "반": "0.5", "첫": "1", "석": "3", "넉": "4", "시": "10", "유": "6"][run] { return Word(range: match.range, digits: digits, isSpelled: digits != "10" && digits != "6", needsUnit: run == "반" && ns.near(from: NSMaxRange(match.range)).range(of: "^\\s?(?:시간|년|값)", options: .regularExpression) == nil) }
            return mixed(String(run.map { ["십": "十", "백": "百", "천": "千", "만": "萬", "억": "億"][$0] ?? $0 })).map { Word(range: match.range, digits: $0, isSpelled: false) }
        }
        whole += hangulDay.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            hangulDays[ns.substring(with: match.range)].map { Word(range: match.range, digits: "\($0)일", needsUnit: $0 == 15) }
        }
        if other.range(of: "[0-9]\\s?(?:등|위)", options: .regularExpression) != nil {
            whole += hangulRank.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
                hangulDigits[Character(ns.substring(with: match.range))].map { Word(range: match.range, digits: String($0)) }
            }
        }
        // 이삼일 is 2~3일 where the other text says so. It is 231 too.
        if other.range(of: "[1-8] ?[~～〜–—-] ?[2-9]", options: .regularExpression) != nil {
            whole += hangulDigitPair.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
                let digits = ns.substring(with: match.range).compactMap { hangulDigits[$0] }
                guard digits.count == 2, digits[1] == digits[0] + 1, other.range(of: "(?<![0-9.,])\(digits[0]) ?[~～〜–—-] ?\(digits[1])(?![0-9])", options: .regularExpression) != nil else { return nil }
                return Word(range: match.range, digits: "\(digits[0])、\(digits[1])", isSpelled: false)
            }
        }
        whole.sort { $0.range.location < $1.range.location }
        func isHangul(_ index: Int) -> Bool { index >= 0 && (0xAC00...0xD7A3).contains(ns.character(at: index)) }
        while position < ns.length {
            if let next = whole.first, next.range.location <= position {
                if next.range.location == position { (result, position) = (result + [next], NSMaxRange(next.range)) }
                whole.removeFirst()
                continue
            }
            let rest = NSRange(location: position, length: ns.length - position)
            let isStart = !isHangul(position - 1) || result.last.map { NSMaxRange($0.range) } == position
                || hangulLink.matches(in: text, range: NSRange(location: max(0, position - 3), length: position - max(0, position - 3)))
                    .contains { NSMaxRange($0.range) == position }
            guard isHangul(position), isStart, let match = hangulNumber.firstMatch(in: text, options: .anchored, range: rest),
                  match.range.length > 0 else { position += 1; continue }
            guard var digits = readHangul(match, in: ns) else {
                let run = ns.substring(with: match.range)
                // 천천히 is no amount.
                if run.contains(where: { hangulDigits[$0] != nil }),
                   ns.near(from: NSMaxRange(match.range)).range(of: "^(?:\(hangulCounter)|(?!\\p{Hangul}))", options: .regularExpression) != nil {
                    result.append(unread(match.range, run))
                    position = NSMaxRange(match.range)
                } else { position += 1 }
                continue
            }
            var after = ns.near(from: NSMaxRange(match.range)), range = match.range
            // 오십이에요 is 50 or 52: the last 이 may begin the verb.
            if range.length > 1, ns.substring(with: range).hasSuffix("이"), after.range(of: "^(?:에요|고|야|며|었|라|다|니|죠|지)", options: .regularExpression) != nil,
               let shorter = hangulNumber.firstMatch(in: text, options: .anchored, range: NSRange(location: position, length: range.length - 1)).flatMap({ readHangul($0, in: ns) }),
               other.range(of: "(?<![0-9])\(shorter)(?![0-9])", options: .regularExpression) != nil {
                digits = shorter
                range.length -= 1
                after = "이" + after
            }
            // 케이크 하나 is 케이크 1개.
            let isNative = match.range(withName: "native").location != NSNotFound
            let isAlone = isNative && ["하나", "둘", "셋", "넷"].contains { ns.substring(with: range).hasSuffix($0) }
            // 이십일 is 21, and the 20th: 21일 would be 이십일일.
            if let value = Int(digits), value % 10 == 1, (11...31).contains(value), !after.hasPrefix("일"),
               ns.near(to: position).range(of: "월\\s*$", options: .regularExpression) != nil
                || other.range(of: "(?<![0-9])(?:\(value)|\(value - 1))\\s*일", options: .regularExpression) != nil {
                digits = "\(value - 1)일"
            }
            // 천 and 만 alone are words, and 이 before a counter may be "this".
            if range.length > 1 || after.range(of: "^" + hangulCounter + "|^분의|^ [이삼사오육칠팔구]?[십백천]", options: .regularExpression) != nil
                || (isNative && after.range(of: nativeCounter, options: .regularExpression) != nil)
                || result.last.map({ ns.substring(with: NSRange(location: NSMaxRange($0.range), length: position - NSMaxRange($0.range))).hasPrefix("분의") }) == true {
                // 삼만 오천 is one amount.
                if let last = result.last, let large = Int(last.digits), let small = Int(digits), small > 0,
                   let limit = ["만": 10_000, "억": 100_000_000][ns.substring(with: last.range).suffix(1)], small < limit,
                   ns.substring(with: NSRange(location: NSMaxRange(last.range), length: position - NSMaxRange(last.range))) == " ",
                   case let (whole, isTooLarge) = large.addingReportingOverflow(small), !isTooLarge {
                    result[result.count - 1] = Word(range: NSUnionRange(last.range, range), digits: String(whole))
                } else {
                    result.append(Word(range: range, digits: digits + (isAlone ? "개" : ""), needsUnit: range.length == 1 && after.range(of: "^" + hangulMeasure, options: .regularExpression) != nil))
                }
                position = NSMaxRange(range)
            } else { position += 1 }
        }
        // 삼분의 일: the last one has nothing after it.
        for match in make("분의\\s*([일이삼사오육칠팔구])(?=$|[^가-힣]|(?:이?에요|예요|입니다|이었|으?로|[을를은는이가도의]|에서|까지|정도|쯤|씩)(?:$|[^가-힣]|$)|이?에요|예요|입니다|이었)").matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let range = match.range(at: 1)
            if !result.contains(where: { $0.range == range }), let digit = hangulDigits[Character(ns.substring(with: range))] {
                result.append(Word(range: range, digits: String(digit)))
            }
        }
        return result
    }

    private static func readHangul(_ match: NSTextCheckingResult, in text: NSString) -> String? {
        func part(_ name: String) -> String? {
            let range = match.range(withName: name)
            return range.location == NSNotFound ? nil : text.substring(with: range)
        }
        func sino(_ run: String) -> String? {
            if run.allSatisfy({ hangulDigits[$0] != nil }) { return run.map { String(hangulDigits[$0]!) }.joined() }
            var total = 0, section = 0, number: Int?, last = Int.max, lastLarge = Int.max
            for character in run {
                if let digit = hangulDigits[character] { number = digit; continue }
                guard let unit = hangulUnits[character] else { return nil }
                if unit < 10_000 {
                    guard unit < last else { return nil }
                    section += (number ?? 1) * unit
                    last = unit
                } else {
                    guard unit < lastLarge else { return nil }
                    total += max(1, section + (number ?? 0)) * unit
                    (section, last, lastLarge) = (0, .max, unit)
                }
                number = nil
            }
            return String(total + section + (number ?? 0))
        }
        if let run = part("pair") { return between(Array(run), digit: { hangulDigits[$0] }) { sino(String($0)) } }
        if let run = part("read") ?? part("large") ?? part("single") { return sino(run) }
        if let whole = part("whole"), let point = part("point") {
            let values = ([whole] + point.split(whereSeparator: { "점쩜".contains($0) || $0.isWhitespace }).map(String.init)).map(sino)
            return values.contains { $0 == nil } ? nil : values.compactMap { $0 }.joined(separator: ".")
        }
        guard let native = part("native") else { return nil }
        let ten = hangulTens.first { native.hasPrefix($0.key) }
        let rest = ten.map { String(native.dropFirst($0.key.count)) } ?? native
        return String((ten?.value ?? 0) + (hangulOnes[rest] ?? 0))
    }

    // MARK: - Arabic

    private static let arabicTens = Dictionary(uniqueKeysWithValues: ["عشر", "ثلاث", "أربع", "خمس", "ست", "سبع", "ثمان", "تسع"].enumerated()
        .flatMap { index, stem in ["ون", "ين"].map { (stem + $0, (index + 2) * 10) } })
    /// Only before عشر: "one" and "two" have a form of their own there.
    private static let arabicTeens = ["أحد": 11, "احد": 11, "إحدى": 11, "احدى": 11, "حادي": 11, "حادية": 11, "اثنا": 12, "إثنا": 12, "اثني": 12, "إثني": 12,
                                      "اثنتا": 12, "إثنتا": 12, "اثنتي": 12, "إثنتي": 12]
    private static let arabicOrdinals = ["أول": 1, "ثاني": 2, "ثالث": 3, "رابع": 4, "خامس": 5, "سادس": 6, "سابع": 7, "ثامن": 8, "تاسع": 9, "عاشر": 10]
    private static let arabicHundreds: [String: Int] = {
        var words = ["مئتان": 200, "مئتين": 200, "مائتان": 200, "مائتين": 200, "مئتا": 200, "مائتا": 200, "مئتي": 200, "مائتي": 200]
        for (index, stem) in ["", "", "ثلاث", "أربع", "خمس", "ست", "سبع", "ثمان", "تسع"].enumerated() where index != 1 {
            for hundred in ["مئة", "مائة"] { words[stem + hundred] = (index + 1) * 100 }
        }
        return words
    }()
    private static let arabicScales = ["ألف": 1_000, "الف": 1_000, "ألفا": 1_000, "ألفًا": 1_000, "آلاف": 1_000, "الاف": 1_000,
                                       "مليون": 1_000_000, "مليونا": 1_000_000, "ملايين": 1_000_000, "مليار": 1_000_000_000]
    private static let arabicPairs = ["ألفان": 2_000, "ألفين": 2_000, "الفان": 2_000, "الفين": 2_000, "مليونان": 2_000_000, "مليونين": 2_000_000]

    /// One Arabic amount from `start`. The ones come before the tens and "and" joins every part:
    /// ألفين وستة وعشرين is 2026. What does not fit under the part before it is another amount.
    private static func arabic(_ words: [String], from start: Int, touches: (Int) -> Bool) -> (Int, Int)? {
        guard let first = words[start].unicodeScalars.first, (0x620...0x64A).contains(first.value) else { return nil }
        var total = 0, section = 0, index = start, end = start, lastScale = Int.max, lone = 0
        reading: while index < words.count, index == start || touches(index) {
            var word = words[index], isJoined = index == start
            if word == "و", index + 1 < words.count, touches(index + 1) {
                index += 1
                (word, isJoined) = (words[index], true)
            } else if word.hasPrefix("و"), names[word] == nil {
                word.removeFirst()
                isJoined = true
            }
            // "The twenty-fifth", but الاثنين is Monday.
            let hasArticle = word.hasPrefix("ال") && arabicScales[word] == nil && arabicPairs[word] == nil
            if hasArticle { word.removeFirst(2) }
            let isTeen = index + 1 < words.count && touches(index + 1) && ["عشر", "عشرة"].contains(words[index + 1])
            if let teen = arabicTeens[word], isTeen {
                guard isJoined, section % 100 == 0 else { break reading }
                section += teen
                index += 1
            } else if let ones = hasArticle ? arabicOrdinals[word] : arabicTens[word] == nil ? names[word] : nil, (1...10).contains(ones) {
                guard isJoined, section % 100 == 0 else { break reading }
                section += isTeen && ones < 10 ? ones + 10 : ones
                if isTeen, ones < 10 { index += 1 } else if hasArticle, index == start { lone = ones }
            } else if let tens = arabicTens[word] {
                guard isJoined, section % 100 < 10 else { break reading }
                section += tens
            } else if let hundreds = arabicHundreds[word] {
                if !isJoined, hundreds == 100, (3...9).contains(section) { section *= 100 } else {
                    guard isJoined, section == 0 else { break reading }
                    section = hundreds
                }
            } else if let scale = arabicScales[word] ?? arabicPairs[word] {
                guard scale < lastScale, isJoined ? section == 0 : (section > 0 && arabicPairs[word] == nil),
                      let product = sum(max(section, 1), scale) else { break reading }
                total += product
                (section, lastScale) = (0, scale)
            } else { break reading }
            index += 1
            end = index
        }
        // "The first" and "the second" are rarely amounts on their own.
        return end > start && !(end == start + 1 && (1...2).contains(lone)) ? (total + section, end) : nil
    }

    // MARK: - Thai

    private static let thaiDigits: [(String, Int)] = [
        ("ศูนย์", 0), ("หนึ่ง", 1), ("เอ็ด", 1), ("สอง", 2), ("ยี่", 2), ("สาม", 3), ("สี่", 4), ("ห้า", 5), ("หก", 6), ("เจ็ด", 7), ("แปด", 8), ("เก้า", 9),
    ]
    private static let thaiUnits: [(String, Int)] = [("สิบ", 10), ("ร้อย", 100), ("พัน", 1_000), ("หมื่น", 10_000), ("แสน", 100_000), ("ล้าน", 1_000_000)]
    /// Thai has no spaces and its numerals begin other words, so one alone counts only before a unit.
    private static let thaiRun: NSRegularExpression = {
        let digit = any(thaiDigits.map(\.0)), part = any((thaiDigits + thaiUnits).map(\.0)), gap = "[ \u{200B}]?"
        return make("(?<whole>\(part)(?:\(gap)\(part))*)(?:\(gap)จุด\(gap)(?<point>\(digit)(?:\(gap)\(digit))*))?(?!\\p{M})(?<unit>\(gap)(?:เปอร์เซ็นต์|เปอร์เซนต์|บาท|คน|นาที|นาฬิกา))?")
    }()

    private static func thai(_ text: String) -> [Word] {
        let ns = text as NSString
        return thaiRun.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            func parts(_ name: String) -> [(value: Int, isUnit: Bool)] {
                let range = match.range(withName: name)
                var rest = range.location == NSNotFound ? "" : ns.substring(with: range).filter { $0 != " " }.replacingOccurrences(of: "\u{200B}", with: "")
                var found: [(Int, Bool)] = []
                while !rest.isEmpty, let next = (thaiDigits.map { ($0.0, $0.1, false) } + thaiUnits.map { ($0.0, $0.1, true) }).first(where: { rest.hasPrefix($0.0) }) {
                    found.append((next.1, next.2))
                    rest.removeFirst(next.0.count)
                }
                return found
            }
            let whole = parts("whole"), point = parts("point"), unit = match.range(withName: "unit")
            guard whole.count > 1 || !point.isEmpty || (unit.location != NSNotFound && !whole[0].isUnit) else { return nil }
            let end = unit.location == NSNotFound ? NSMaxRange(match.range) : unit.location
            let range = NSRange(location: match.range.location, length: end - match.range.location)
            let pair = point.isEmpty ? between(whole, digit: { $0.isUnit ? nil : $0.value }, read: readThai) : nil
            guard let value = readThai(whole) ?? pair else { return unread(range, ns.substring(with: range)) }
            return Word(range: range, digits: value + (point.isEmpty ? "" : "." + point.map { String($0.value) }.joined()))
        }
    }

    private static func readThai(_ parts: [(value: Int, isUnit: Bool)]) -> String? {
        if !parts.contains(where: \.isUnit) { return parts.map { String($0.value) }.joined() }
        var total = 0, section = 0, number: Int?, last = Int.max
        for part in parts {
            guard part.isUnit else {
                guard number == nil else { return nil }
                number = part.value
                continue
            }
            if part.value == 1_000_000 {
                guard total == 0, let product = sum(max(1, section + (number ?? 0)), part.value) else { return nil }
                (total, section, last) = (product, 0, .max)
            } else {
                guard part.value < last else { return nil }
                section += (number ?? 1) * part.value
                last = part.value
            }
            number = nil
        }
        return String(total + section + (number ?? 0))
    }

    // MARK: - Words

    private static let word = make(#"\p{L}[\p{L}\p{M}]*"#)

    /// Languages that write numbers as words of their own.
    private static func words(_ text: String, other: String) -> [Word] {
        let ns = text as NSString
        let all = word.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match -> (range: NSRange, key: String) in
            let word = ns.substring(with: match.range).lowercased()
            // й and ё keep their marks: they are letters of their own.
            return (match.range, ScriptProfile(word).count(.latin) > 0 ? word.folding(options: .diacriticInsensitive, locale: nil) : word)
        }
        func touches(_ index: Int) -> Bool {
            let gap = NSRange(location: NSMaxRange(all[index - 1].range), length: all[index].range.location - NSMaxRange(all[index - 1].range))
            return ns.substring(with: gap).allSatisfy { $0 == " " || $0 == "-" || $0 == "\u{A0}" }
        }
        /// The second word of por ciento, pour cent, per cento, por cento and per cent. It is a number of its own
        /// where no number stands before it (pour cent euros) or it goes on (dos por ciento veinte).
        func isPercent(_ index: Int) -> Bool {
            guard index > 0, index < all.count, touches(index) else { return false }
            if all[index - 1].key == "في", ["المئة", "المائة"].contains(all[index].key) { return true }
            guard ["por", "pour", "per"].contains(all[index - 1].key) else { return false }
            let isHundred = all[index].key == "cien" && index > 1 && all[index - 2].key == "cien"
            guard isHundred || ["ciento", "cent", "cents", "cento"].contains(all[index].key) else { return false }
            if index + 1 < all.count, touches(index + 1), isNumeral(all[index + 1].key) { return false }
            let before = ns.substring(to: all[index - 1].range.location).trimmingCharacters(in: .whitespaces)
            return before.last?.isNumber == true || (index > 1 && touches(index - 1) && (isNumeral(all[index - 2].key) || beforePercent[all[index - 2].key] != nil))
        }
        func isNumeral(_ word: String) -> Bool { small(word) != nil || scales[word] != nil }
        func germanPercent(_ index: Int) -> Bool { index < all.count && touches(index) && all[index].key == "prozent" }
        var result: [Word] = [], index = 0
        while index < all.count {
            func add(_ end: Int, _ digits: String) {
                let last = all[end - 1].range
                result.append(Word(range: NSRange(location: all[index].range.location, length: NSMaxRange(last) - all[index].range.location),
                                   digits: digits, isWord: true))
                index = end
            }
            /// "Two oh four": an "oh" between digits is a zero, and so is one after a point.
            func digit(_ index: Int, isLast: Bool = false) -> Int? {
                guard index < all.count else { return nil }
                if let value = small(all[index].key) { return value < 10 ? value : nil }
                // Uno o dos is no 102.
                guard ["oh", "o"].contains(all[index].key), index > 0, englishDigits.contains(all[index - 1].key) || !isLast || all[index - 1].key == "point" else { return nil }
                return isLast || (index + 1 < all.count && touches(index + 1) && englishDigits.contains(all[index + 1].key)) ? 0 : nil
            }
            func values(from start: Int, isDecimal: Bool = false) -> [Int] {
                var found: [Int] = []
                while start + found.count < all.count, found.isEmpty || touches(start + found.count),
                      let value = digit(start + found.count, isLast: isDecimal), !found.isEmpty || isDecimal || small(all[start].key) != nil { found.append(value) }
                return found
            }
            func has(_ pattern: String) -> Bool { other.range(of: "(?<![0-9])" + pattern, options: .regularExpression) != nil }
            func key(_ offset: Int) -> String? { index + offset < all.count && touches(index + offset) ? all[index + offset].key : nil }
            let lengths = ["minute", "hour", "day", "week", "month", "year", "dozen"]
            /// A mile is 1 mile, but five dollars a pound is a price and half a mile no whole one.
            func isOne(_ index: Int, _ next: String) -> Bool {
                let before = (1...2).map { index >= $0 ? all[index - $0].key : "" }
                if partWords.contains(before[0]) || (before[0] == "of" && partWords.contains(before[1])) { return false }
                if lengths.contains(next) || ["fortnight", "decade", "century", "grand"].contains(next) { return true }
                // A cup or two is 1–2 cups. A thing or two is a few of them.
                if key(2) == "or", key(3) == "two", other.range(of: "(?:1|one) ?(?:[–—~〜-]|or|to) ?(?:2|two)", options: [.regularExpression, .caseInsensitive]) != nil { return true }
                if next == "second" { return key(2) == "and" && key(3) == "a" && ["half", "quarter"].contains(key(4) ?? "") }
                guard unitWords.contains(next) else { return false }
                return index == 0 || !touches(index) || !(isNumeral(before[0]) || perWords.contains(before[0]) || unitWords.contains(before[0]) || pluralUnits.contains(before[0]))
                    && ns.near(to: all[index].range.location).range(of: "[0-9%] ?$", options: .regularExpression) == nil
            }
            func isOrdinal(_ index: Int) -> Bool {
                func isMonth(_ index: Int) -> Bool {
                    guard index >= 0, index < all.count, months.contains(all[index].key) else { return false }
                    // We march first, and you may second that.
                    return !["march", "may"].contains(all[index].key) || ns.substring(with: all[index].range).first?.isUppercase == true
                }
                if index > 0, touches(index) {
                    if rankVerbs.contains(all[index - 1].key) || isMonth(index - 1) { return true }
                    if index > 1, touches(index - 1), (all[index - 1].key == "in" && rankVerbs.contains(all[index - 2].key)) || (all[index - 1].key == "the" && isMonth(index - 2)) { return true }
                }
                return rankedWords.contains(key(1) ?? "") || (key(1) == "of" && key(2) != nil && isMonth(index + 2))
            }
            // The million in 3.5 million is part of that amount.
            if ["thousand", "million", "billion", "millon", "millones", "mil", "mille", "tausend", "ribu", "juta"].contains(all[index].key), index > 0 && touches(index) && (all[index - 1].key == "half" || result.last.map { NSMaxRange($0.range) } == NSMaxRange(all[index - 1].range))
                || ns.near(to: all[index].range.location).range(of: "[0-9½][ -]?$", options: .regularExpression) != nil {
                index += 1
                continue
            }
            // One by one, one another and no one count nothing.
            if ["one": ["by", "another"], "no": ["one"]][all[index].key]?.contains(key(1) ?? "") == true, all[index].key == "no" || key(1) == "another" || key(2) == "one" {
                index += key(1) == "by" ? 3 : 2
                continue
            }
            // An hour is 1 hour, and a dozen 12.
            if ["a", "an"].contains(all[index].key), let next = key(1), isOne(index, next) {
                // A day or two is 1–2 days.
                result.append(Word(range: all[index].range, digits: "1", isWord: key(2) == "or" && key(3) == "two", needsUnit: !lengths.contains(next) && next != "grand" && !(key(2) == "or" && key(3) == "two")))
                index += 1
                continue
            }
            // A quarter of a million is 250,000.
            if let top = ["a": 1, "one": 1, "three": 3][all[index].key], ["quarter", "quarters"].contains(key(1) ?? ""),
               case let skipped = key(2) == "of" && key(3) == "a" ? 4 : 2, let scale = scales[key(skipped) ?? ""], scale >= 1_000 {
                add(index + skipped + 1, String(scale / 4 * top))
                continue
            }
            // Came in second, second place and June second. Give me a second and what came up first are no numbers.
            if let value = ["first": 1, "second": 2][all[index].key], isOrdinal(index) {
                add(index + 1, String(value))
                result[result.count - 1].needsUnit = true
                continue
            }
            // Half of the team is 50%, half a million 500,000. Half past four and two and a half are read with their numbers.
            if all[index].key == "half", !["past", "time"].contains(key(1) ?? ""), index < 2 || all[index - 1].key != "a" || all[index - 2].key != "and",
               index == 0 || !["first", "second", "other", "better", "latter", "top", "bottom", "last", "the"].contains(all[index - 1].key) {
                if let scale = scales[key(1) ?? ""] ?? (key(1) == "a" ? scales[key(2) ?? ""] : nil), scale >= 1_000 {
                    add(index + (key(1) == "a" ? 3 : 2), String(scale / 2))
                } else {
                    result.append(Word(range: all[index].range, digits: "0.5"))
                    index += 1
                }
                continue
            }
            // A third of them is 1/3, and so is down to a third where the other text says it.
            if ["a", "an", "one"].contains(all[index].key), let bottom = parts[(key(1) ?? "") + "s"], key(2) == "of" || (bottom != 4 && has("(?<![0-9])1/\(bottom)(?![0-9])")), bottom != 4 || ((has("1/4") || has("25%")) && !["percent", "per"].contains(key(4) ?? "")) {
                add(index + 2, "1/\(bottom)")
                result[result.count - 1].isSpelled = false
                continue
            }
            // Point zero five percent is 0.05%. At this point five percent is 5%.
            if all[index].key == "point", index == 0 || !touches(index) || !isNumeral(all[index - 1].key), key(1) != nil,
               case let read = values(from: index + 1, isDecimal: true), !read.isEmpty {
                let last = index + 1 + read.count, decimals = read.map(String.init).joined(), rest = ns.near(from: NSMaxRange(all[last - 1].range))
                if has("(?:(?<![.,])0)?\\.\(decimals)(?![0-9])") || (read[0] == 0 || beforeDecimals.contains(index > 0 && touches(index) ? all[index - 1].key : ""))
                    && (rest.range(of: "^ ?(?:%|per ?cent)", options: [.regularExpression, .caseInsensitive]) != nil || SpokenUnits.follows(rest, japanese: false)) {
                    add(last, "0." + decimals)
                    result[result.count - 1].isSpelled = false
                    result[result.count - 1].needsUnit = SpokenUnits.follows(rest, japanese: false)
                    continue
                }
            }
            // 50 por ciento is 50%, not 50 and 100.
            if isPercent(index) { index += 1; continue }
            if let value = beforePercent[all[index].key], isPercent(index + 2) || germanPercent(index + 1) { add(index + 1, String(value)); continue }
            let read = values(from: index)
            if read.count >= 3 {
                // Nine oh five is 9:05 too.
                let isTime = read.count == 3 && read[1] == 0 && has("0?(?:\(read[0])|\(read[0] + 12)):0\(read[2])")
                let hasOh = all[index..<(index + read.count)].contains { $0.key == "oh" }
                add(index + read.count, isTime ? "\(read[0]):0\(read[2])" : read.map(String.init).joined())
                if hasOh { result[result.count - 1].isSpelled = false }
                continue
            }
            if let (value, end) = arabic(all.map(\.key), from: index, touches: touches) {
                // "And twenty" ends an amount whose first part was not read: 20 would be another number.
                if all[index].key.hasPrefix("و"), names[all[index].key] == nil {
                    if value > 10 {
                        let range = NSRange(location: all[index].range.location, length: NSMaxRange(all[end - 1].range) - all[index].range.location)
                        result.append(unread(range, ns.substring(with: range)))
                    }
                    index = end
                } else { add(end, String(value)) }
                continue
            }
            // Twice a week is 2 times a week where the other text says so.
            if let times = ["once": "1", "twice": "2", "thrice": "3"][all[index].key], has("(?<![0-9.,])\(times) ?(?:times?|[x×])(?!\\p{L})") {
                add(index + 1, times)
                result[result.count - 1].isSpelled = false
                continue
            }
            // The first of the month is the 1st where the other text has one.
            if let rank = ["first": "1", "second": "2"][all[index].key], has("(?<![0-9])\(rank)(?:st|nd)(?!\\p{L})") {
                add(index + 1, rank)
                result[result.count - 1].isSpelled = false
                continue
            }
            guard var (value, end) = number(all.map(\.key), from: index, touches: touches) else { index += 1; continue }
            // A thirty second clip is one of 30 seconds unless the other text says 32.
            if end - index > 1, all[end - 1].key == "second", value % 10 == 2, !has("\(value)(?![0-9])") { (value, end) = (value - 2, end - 1) }
            // Two thirds is 2/3. Three quarters may be nine months.
            if end < all.count, touches(end), let bottom = parts[all[end].key], value < bottom, bottom != 4 || has("\(value)/4") || has("\(value * 25)%") {
                add(end + 1, "\(value)/\(bottom)")
                result[result.count - 1].isSpelled = false
                continue
            }
            // Ten oh five
            if value >= 10, value < 100, end + 1 < all.count, touches(end), digit(end) == 0, let last = digit(end + 1), touches(end + 1) {
                let isTime = value <= 24 && !has("\(value)0\(last)(?![0-9])")
                add(end + 2, "\(value)" + (isTime ? ":" : "") + "0\(last)")
                result[result.count - 1].isSpelled = false
                continue
            }
            // три целых пять десятых
            if end < all.count, all[end].key.hasPrefix("цел"), let (tenths, after) = number(all.map(\.key), from: end + 1, touches: { _ in true }),
               after < all.count, let places = ["десят": 1, "сот": 2, "тысячн": 3].first(where: { all[after].key.hasPrefix($0.key) })?.value {
                let digits = String(tenths)
                add(after + 1, "\(value)." + String(repeating: "0", count: max(0, places - digits.count)) + digits)
                continue
            }
            // две трети, три четверти
            if end < all.count, touches(end), let bottom = ["трет": 3, "четверт": 4].first(where: { stem, _ in
                ["ь", "и", "ей"].contains { all[end].key == stem + $0 }
            })?.value {
                add(end + 1, "\(value)/\(bottom)")
                continue
            }
            // three point five, tres coma cinco
            if end < all.count, touches(end), points.contains(all[end].key) {
                let read = values(from: end + 1, isDecimal: true)
                if touches(end + 1 < all.count ? end + 1 : end), !read.isEmpty {
                    var last = end + 1 + read.count, digits = "\(value)." + read.map(String.init).joined()
                    // Five point oh point three
                    while last + 1 < all.count, touches(last), touches(last + 1), all[last].key == "point", case let more = values(from: last + 1, isDecimal: true), !more.isEmpty {
                        digits += "." + more.map(String.init).joined()
                        last += 1 + more.count
                    }
                    add(last, digits)
                    continue
                }
                if let (decimals, after) = number(all.map(\.key), from: end + 1, touches: touches) {
                    add(after, "\(value).\(decimals)")
                    continue
                }
            }
            // three thirty, twenty twenty six
            if end < all.count, touches(end), value < 100, let (minute, after) = number(all.map(\.key), from: end, touches: touches),
               (10...99).contains(minute) {
                if value <= 24, minute < 60, has("0?(?:\(value)|\(value + 12)):[0-9]{2}") { add(after, "\(value):\(minute)"); continue }
                // Twenty-nine fifty is $29.50.
                if other.range(of: "[$€£] ?\(value)\\.[0-9]{2}", options: .regularExpression) != nil { add(after, "\(value).\(minute)"); continue }
                if has("\(value)\(minute)(?![0-9])") { add(after, "\(value)\(minute)"); continue }
            }
            add(end, String(value))
        }
        return result
    }

    /// One amount from `start`. Each part has to fit under the last: "three thirty" is two numbers.
    private static func number(_ words: [String], from start: Int, touches: (Int) -> Bool) -> (Int, Int)? {
        var total = 0, current = 0, end = start, index = start, any = false, last = "", lastScale = Int.max
        while index < words.count, index == start || touches(index) {
            let word = words[index]
            if joiners.contains(word), any, index + 1 < words.count, touches(index + 1),
               let next = small(words[index + 1]) ?? (["um", "uma"].contains(words[index + 1]) ? 1 : nil), next < 100 || (current == 0 && next < 1_000), current == 0 || current % 100 == 0 || (current % 100 >= 20 && current % 10 == 0 && (next < 10 || words[index + 1] == "onze")) {
                index += 1
                continue
            }
            if word == "a", !any, index + 1 < words.count, touches(index + 1), let scale = scales[words[index + 1]], scale >= 100 {
                index += 1
                continue
            }
            if (word == "vingt" || word == "vingts"), current % 100 == 4 {
                current += 76
            } else if let value = small(word) ?? (current % 100 >= 20 || (current > 0 && current % 100 == 0) ? ["first": 1, "second": 2, "um": 1, "uma": 1][word] : nil) {
                let tens = current % 100
                let fits = switch value {
                case ..<10: (current % 10 == 0 && tens != 10) || (last == "dix" && value > 6)
                case ..<20: tens == 0 || (["dix", "onze", "douze", "treize", "quatorze", "quinze", "seize"].contains(word) && (tens == 60 || tens == 80))
                case ..<100: tens == 0
                default: current % 1_000 == 0
                }
                guard fits else { break }
                current += value
            } else if word == "belas", (1...9).contains(current % 100) {
                current += 10
            } else if let scale = scales[word] ?? russianScale(word) {
                if multipliers.contains(word) {
                    // 50 cents are no 5,000.
                    if word == "cents", !(2...9).contains(current) || englishDigits.contains(last) && last != "six" { break }
                    if scale == 10 { guard (1...9).contains(current % 100) else { break }; current += current % 10 * 9 }
                    else { guard current < 100 else { break }; current = max(current, 1) * scale }
                } else {
                    guard scale < lastScale else { break }
                    guard let product = sum(max(current, 1), scale) else { break }
                    total += product
                    (current, lastScale) = (0, scale)
                }
            } else { break }
            last = word
            any = true
            index += 1
            end = index
        }
        return any ? (total + current, end) : nil
    }

    private static func russianScale(_ word: String) -> Int? {
        if word.range(of: "^тысяч(?:а|и|у|ей|ам|ах|н[а-я]+)?$", options: .regularExpression) != nil { return 1_000 }
        return word.range(of: "^миллион(?:а|ов|у|ам|ах)?$", options: .regularExpression) != nil ? 1_000_000 : nil
    }

    private static func small(_ word: String) -> Int? { names[word] ?? russian(word) }

    /// Cardinals and ordinals in every case: пять, пяти, пятого. The stem and the ending both have to fit, so семья is not семь.
    private static func russian(_ word: String) -> Int? {
        guard let first = word.unicodeScalars.first, (0x430...0x451).contains(first.value) else { return nil }
        if let value = russianForms[word] { return value }
        // A quarter, and one's family.
        guard !word.hasPrefix("четверть"), !["четверти", "семью"].contains(word) else { return nil }
        guard let match = russianStem.firstMatch(in: word, range: NSRange(location: 0, length: (word as NSString).length)) else { return nil }
        return russianStems[(word as NSString).substring(with: match.range(at: 1))]
    }

    private static let russianForms: [String: Int] = [
        "ноль": 0, "нуль": 0, "ноля": 0, "один": 1, "одна": 1, "одно": 1, "одного": 1, "одной": 1, "одну": 1,
        "два": 2, "две": 2, "двух": 2, "двум": 2, "три": 3, "трёх": 3, "трех": 3, "трём": 3, "трем": 3,
        "третий": 3, "третье": 3, "третья": 3, "третьего": 3, "третьей": 3, "третьем": 3, "третью": 3,
        "четыре": 4, "четырёх": 4, "четырех": 4, "четырём": 4, "четырем": 4,
        "сорок": 40, "сорока": 40, "девяносто": 90, "девяноста": 90, "сто": 100, "ста": 100,
        "двести": 200, "двухсот": 200, "триста": 300, "трёхсот": 300, "трехсот": 300, "четыреста": 400,
        "пятьдесят": 50, "шестьдесят": 60, "семьдесят": 70, "восемьдесят": 80,
        "пятьсот": 500, "пятисот": 500, "шестьсот": 600, "семьсот": 700, "восемьсот": 800, "девятьсот": 900,
    ]
    private static let russianStems: [String: Int] = [
        "перв": 1, "втор": 2, "четверт": 4, "четвёрт": 4, "пят": 5, "шест": 6, "сем": 7, "седьм": 7, "восем": 8, "восьм": 8, "девят": 9,
        "десят": 10, "одиннадцат": 11, "двенадцат": 12, "тринадцат": 13, "четырнадцат": 14, "пятнадцат": 15, "шестнадцат": 16,
        "семнадцат": 17, "восемнадцат": 18, "девятнадцат": 19, "двадцат": 20, "тридцат": 30, "сороков": 40,
        "пятидесят": 50, "шестидесят": 60, "семидесят": 70, "восьмидесят": 80, "девяност": 90, "сот": 100,
    ]
    private static let russianStem = make("^(" + russianStems.keys.sorted { ($0.count, $0) > ($1.count, $1) }.joined(separator: "|")
        + ")(?:ь|и|ью|ый|ой|ого|ое|ая|ом|ому|ым|ую|ых)$")

    /// Scale words that multiply the amount before them (three hundred, dua puluh).
    private static let multipliers: Set<String> = ["hundred", "cent", "cents", "hundert", "cento", "puluh", "ratus", "सौ"]
    /// "um", "due", "sei" and "elf" are other words too, but nothing else stands before a percentage.
    private static let beforePercent = ["um": 1, "uma": 1, "due": 2, "sei": 6, "ein": 1, "eins": 1, "elf": 11, "einhundert": 100]

    private static let unitWords = Set(SpokenUnits.english), pluralUnits = Set(SpokenUnits.english.map { $0 == "inch" ? "inches" : $0 + "s" } + ["feet"])
    /// What stands before "a" where it means for each: twice a gallon, five each a pound.
    private static let perWords: Set<String> = ["cents", "pence", "quid", "yen", "won", "baht", "times", "once", "twice", "percent", "cent", "each", "hundred", "thousand"]
    private static let beforeDecimals: Set<String> = ["", "by", "to", "of", "than", "from", "only", "just", "about", "around", "nearly", "almost", "is", "was", "are", "were"]
    private static let partWords: Set<String> = ["half", "third", "thirds", "quarter", "quarters", "fourth", "fourths", "fifth", "fifths", "eighth", "eighths", "tenth", "tenths"]
    private static let rankVerbs: Set<String> = ["came", "come", "comes", "coming", "finish", "finished", "finishes", "finishing", "place", "placed", "places", "rank", "ranked", "ranks", "ranking"]
    /// What "second" stands before as an ordinal only.
    private static let rankedWords: Set<String> = ["place", "prize", "floor", "grade", "quarter", "round", "edition", "avenue", "street", "century", "inning", "semester"]
    private static let months: Set<String> = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    /// Third is the ordinal too, so only "thirds" and "a third of" are parts.
    private static let parts = ["thirds": 3, "quarters": 4, "fourths": 4, "fifths": 5, "sixths": 6, "eighths": 8, "tenths": 10]
    private static let englishDigits: Set<String> = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "oh"]
    private static let points: Set<String> = ["point", "virgule", "komma", "virgola", "virgula", "coma", "punto", "ponto", "koma"]
    /// Words that join parts of one amount: one hundred and five, treinta y dos.
    private static let joiners: Set<String> = ["and", "y", "et", "e"]
    private static let scales: [String: Int] = [
        "hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000,
        "mil": 1_000, "millon": 1_000_000, "millones": 1_000_000,
        "cent": 100, "cents": 100, "mille": 1_000, "hundert": 100, "tausend": 1_000, "cento": 100,
        "seribu": 1_000, "ribu": 1_000, "juta": 1_000_000,
        "puluh": 10, "ratus": 100, "belas": 10,
        "सौ": 100, "हज़ार": 1_000, "हजार": 1_000, "लाख": 100_000, "करोड़": 10_000_000,
    ]
    private static let names: [String: Int] = {
        var words: [String: Int] = [:]
        let english = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                       "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        for (value, word) in english.enumerated() { words[word] = value }
        for (index, word) in ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"].enumerated() {
            words[word] = (index + 2) * 10
            words[word.dropLast() + "ies"] = (index + 2) * 10
        }
        // "First" and "second" are rarely amounts on their own.
        for (value, word) in [3: "third", 4: "fourth", 5: "fifth", 6: "sixth", 7: "seventh", 8: "eighth", 9: "ninth", 10: "tenth",
                              11: "eleventh", 12: "twelfth", 13: "thirteenth", 14: "fourteenth", 15: "fifteenth", 16: "sixteenth",
                              17: "seventeenth", 18: "eighteenth", 19: "nineteenth", 20: "twentieth", 30: "thirtieth"] { words[word] = value }
        // Hindi, German and Italian write every number below 100 as one word.
        for language in ["hi", "de", "it"] {
            let speller = NumberFormatter()
            speller.locale = Locale(identifier: language)
            speller.numberStyle = .spellOut
            for value in 13...99 {
                guard let word = speller.string(from: NSNumber(value: value))?.replacingOccurrences(of: "\u{AD}", with: ""),
                      word.allSatisfy(\.isLetter) else { continue }
                words[language == "hi" ? word : word.folding(options: .diacriticInsensitive, locale: nil)] = value
            }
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
            "dois": 2, "duas": 2, "tres": 3, "cem": 100, "duzentos": 200, "trezentos": 300, "quatrocentos": 400, "quinhentos": 500,
            "seiscentos": 600, "setecentos": 700, "oitocentos": 800, "novecentos": 900, "sete": 7, "oito": 8, "nove": 9, "dez": 10,
            "quatro": 4, "doze": 12, "treze": 13, "quinze": 15, "catorze": 14, "dezesseis": 16, "dezessete": 17, "dezoito": 18, "dezenove": 19, "vinte": 20,
            "trinta": 30, "quarenta": 40, "cinquenta": 50, "sessenta": 60, "oitenta": 80, "noventa": 90,
            "satu": 1, "dua": 2, "tiga": 3, "empat": 4, "lima": 5, "enam": 6, "tujuh": 7, "delapan": 8,
            "sembilan": 9, "sepuluh": 10, "sebelas": 11, "seratus": 100,
            "صفر": 0, "واحد": 1, "اثنان": 2, "اثنين": 2, "إثنان": 2, "إثنين": 2, "ثلاثة": 3, "ثلاث": 3, "أربعة": 4, "أربع": 4, "خمسة": 5,
            "خمس": 5, "ستة": 6, "ست": 6, "سبعة": 7, "سبع": 7, "ثمانية": 8, "ثماني": 8, "تسعة": 9, "تسع": 9,
            "عشرة": 10, "عشر": 10, "مئة": 100, "مائة": 100,
            "शून्य": 0, "एक": 1, "दो": 2, "तीन": 3, "चार": 4, "पांच": 5, "पाँच": 5, "छह": 6, "सात": 7, "आठ": 8,
            "नौ": 9, "दस": 10, "ग्यारह": 11, "बारह": 12, "बीस": 20,
        ]
        words.merge(more) { first, _ in first }
        words.merge(arabicTens) { first, _ in first }
        for (index, word) in ["doscientos", "trescientos", "cuatrocientos", "quinientos", "seiscientos",
                              "setecientos", "ochocientos", "novecientos"].enumerated() {
            let value = [200, 300, 400, 500, 600, 700, 800, 900][index]
            words[word] = value
            words[String(word.dropLast(2)) + "as"] = value
        }
        return words
    }()
}
