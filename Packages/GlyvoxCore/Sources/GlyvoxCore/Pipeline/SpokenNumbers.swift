import Foundation

/// The amounts in a text, read the same way however they are written (AD-388): 百分之五十, 五十パーセント,
/// 오십 퍼센트 and 50% are one amount; 三點半 and 3:30 one time; 十二月二十五號 and 12/25 one date.
/// `HighRiskFlags` and `ReviewMarks` both compare through `match`.
///
/// This is the last check on a number refinement wrote. A reading is added only where the words can mean
/// nothing else; what is not understood is only equal to itself, and is flagged when it changes.
enum SpokenNumbers {
    struct Amount: Equatable {
        /// The numerals, with what the amount cannot be read without (百分之, 半, PM).
        let range: NSRange
        let display: String
        /// What it can mean: "n:50" a number, "p:50" a percentage, "t:3:30" a time that does not say which half
        /// of the day, "T:15:30" one that does, "d:12-25" a date, "f:1/3" a fraction, "s:0912" digits that
        /// begin with zero, "v:3.12" as written, "u:三二千" what nobody can read.
        var readings: Set<String>
        /// Said in words that are often no number (이, 一, one). It can explain a digit in the other text,
        /// but nothing is missing when it goes.
        var isSpelled = false
        /// Said in a word of its own, as "fifteen" and "десять", not in characters other words share.
        var isWord = false
        /// A small spelled number explains a digit only before the same word: 三小時 is no reason for 3 天.
        var neighbors: [String]?
        /// The hour of 24 where the text says which half of the day it means, beside the hour or anywhere else.
        var stated: String?
        fileprivate(set) var value: Int?
    }

    /// How a text writes what others write differently.
    struct Style {
        var isJapanese = false
        /// 25.12 in Russian, 12/25 in Chinese, Japanese and Korean. nil: nobody can tell.
        var dayFirst: Bool?

        init(_ texts: String...) {
            let profiles = texts.map { ScriptProfile($0) }
            func has(_ scripts: WritingScript...) -> Bool { profiles.contains { profile in scripts.contains { profile.count($0) > 0 } } }
            isJapanese = has(.kana)
            dayFirst = has(.cyrillic) ? true : has(.kana, .han, .hangul) ? false : nil
        }
    }

    // MARK: - Comparing

    struct Match {
        var raw: [Amount], final: [Amount]
        /// Index in `raw` for each amount in `final` that means the same.
        var pairs: [Int: Int] = [:]
        /// Amounts that are written as numbers and mean nothing in the other text.
        var missing: [Amount] { raw.indices.filter(isMissing).map { raw[$0] } }
        func isMissing(_ index: Int) -> Bool {
            // 삼사천 says two amounts, so finding one of them proves that it is a number.
            let isPair = [index - 1, index + 1].contains { raw.indices.contains($0) && raw[$0].range == raw[index].range && pairs.values.contains($0) }
            return !pairs.values.contains(index) && (!raw[index].isSpelled || isPair)
        }
        var added: [Amount] { final.indices.filter(isAdded).map { final[$0] } }
        func isAdded(_ index: Int) -> Bool {
            let amount = final[index]
            return pairs[index] == nil && (!amount.isSpelled || (amount.value ?? 0) > 10 || amount.readings.contains { $0.hasPrefix("u:") })
        }
        /// Amounts that are all there, but in another order.
        var moved: [Amount] {
            let order = pairs.sorted { $0.key < $1.key }
            return zip(order, order.map(\.value).sorted()).filter { !SpokenNumbers.same(raw[$1], final[$0.key]) }.map { final[$0.0.key] }
        }
    }

    static func match(raw: String, final: String) -> Match {
        let style = Style(raw, final)
        var result = Match(raw: amounts(in: raw, style: style, comparedWith: final),
                           final: amounts(in: final, style: style, comparedWith: raw))
        let a = result.raw, b = result.final
        guard !a.isEmpty, !b.isEmpty else { return result }
        // The longest run in the same order, then whatever moved.
        var length = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() {
            for j in b.indices.reversed() {
                length[i][j] = max(length[i + 1][j], length[i][j + 1], same(a[i], b[j]) ? length[i + 1][j + 1] + 1 : 0)
            }
        }
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if same(a[i], b[j]), length[i][j] == length[i + 1][j + 1] + 1 {
                result.pairs[j] = i
                i += 1
                j += 1
            } else if length[i + 1][j] >= length[i][j + 1] { i += 1 } else { j += 1 }
        }
        var free = a.indices.filter { !result.pairs.values.contains($0) }
        for j in b.indices where result.pairs[j] == nil {
            guard let index = free.firstIndex(where: { same(a[$0], b[j]) }) else { continue }
            result.pairs[j] = free.remove(at: index)
        }
        return result
    }

    static func same(_ a: Amount, _ b: Amount) -> Bool {
        let shared = a.readings.intersection(b.readings)
        guard !shared.isEmpty else { return false }
        // 下午的會議三點開始 and 上午的會議三點開始 are not the same time.
        if let one = a.stated, let other = b.stated, one != other { return false }
        guard a.isSpelled != b.isSpelled, !a.isWord, !b.isWord, shared.allSatisfy({ $0.hasPrefix("n:") }),
              let spelled = a.isSpelled ? a.neighbors : b.neighbors, let written = a.isSpelled ? b.neighbors : a.neighbors else { return true }
        if spelled[1] == written[1] || (spelled[0] == "第" && written[0] == "第") { return true }
        // 三公斤 and 3 kg, 五美元 and $5: the unit is only written in another script.
        let isUnit = spelled[1].first.map { "公小分毫秒天周月年美欧元块度倍".contains($0) || ("가"..."힣").contains($0) } == true
        return isUnit && ("$€£¥₩₽".contains(written[0]) || written[1].first?.isASCII == true)
    }

    // MARK: - Reading

    static func amounts(in text: String) -> [Amount] { amounts(in: text, style: Style(text)) }

    static func amounts(in text: String, style: Style, comparedWith other: String = "") -> [Amount] {
        let written = Written(text, japanese: style.isJapanese, comparedWith: other)
        let day = HalfOfDay.only(in: written.text as String)
        var result: [Amount] = []
        var taken = IndexSet()

        func add(_ match: NSTextCheckingResult, at range: NSRange? = nil, _ readings: Set<String>, stated: String? = nil) {
            taken.insert(integersIn: Range(match.range)!)
            var amount = written.amount(range ?? match.range, readings: readings, in: text as NSString)
            amount.stated = stated
            result.append(amount)
        }
        func each(_ pattern: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            for match in pattern.matches(in: written.text as String, range: NSRange(location: 0, length: written.text.length))
            where match.range.length > 0 && !taken.intersects(integersIn: Range(match.range)!) { body(match) }
        }
        func part(_ match: NSTextCheckingResult, _ name: String) -> String? {
            let range = match.range(withName: name)
            return range.location == NSNotFound ? nil : written.text.substring(with: range)
        }
        func number(_ match: NSTextCheckingResult, _ name: String) -> Int? { part(match, name).flatMap { Int($0) } }

        for (range, run) in written.unread {
            taken.insert(integersIn: Range(range)!)
            result.append(written.amount(range, readings: ["u:" + run], in: text as NSString))
        }
        each(Patterns.date) { match in
            guard let year = number(match, "y"), let month = number(match, "m"), let day = number(match, "d"),
                  (1...12).contains(month), (1...31).contains(day) else { return }
            add(match, ["d:\(year)-\(month)-\(day)"])
        }
        each(Patterns.dateYearLast) { match in
            guard let a = number(match, "a"), let b = number(match, "b"), let year = number(match, "y") else { return }
            var readings: Set = ["v:" + written.text.substring(with: match.range)]
            // 25/12/2026 can only be read one way.
            let dayFirst = style.dayFirst ?? (a > 12 ? true : b > 12 ? false : nil)
            if let date = monthAndDay(a, b, dayFirst: dayFirst) { readings.insert("d:\(year)-" + date) }
            add(match, readings)
        }
        for pattern in [Patterns.spokenDate, Patterns.namedDate] {
            each(pattern) { match in
                let month = number(match, "m") ?? part(match, "name").flatMap { name in Patterns.months.firstIndex { $0.contains(where: name.hasPrefix) } }.map { $0 + 1 }
                guard let month, let day = number(match, "d"), (1...12).contains(month), (1...31).contains(day) else { return }
                add(match, ["d:" + (number(match, "y").map { "\($0)-" } ?? "") + "\(month)-\(day)"])
            }
        }
        each(Patterns.yearAndMonth) { match in
            guard let year = number(match, "y"), let month = number(match, "m"), (1...12).contains(month) else { return }
            add(match, ["d:\(year)-\(month)"])
        }
        each(Patterns.phone) { match in
            let digits = written.text.substring(with: match.range).filter(\.isNumber)
            guard digits.count >= 8 else { return }
            add(match, ["s:" + digits, "n:" + digits])
        }
        each(Patterns.fraction) { match in
            guard let bottom = part(match, "b"), let top = part(match, "a").flatMap(canonical) else { return }
            switch bottom {
            case "百", "100": add(match, ["p:" + top])
            case "千": add(match, ["f:\(top)/1000"])
            default: add(match, ["f:\(top)/\(bottom)"])
            }
        }
        each(Patterns.andAHalf) { match in
            if let whole = number(match, "a") { add(match, ["n:\(whole).5"]) }
        }
        for pattern in [Patterns.clock, Patterns.hour] {
            each(pattern) { match in
                guard let hour = number(match, "h"), hour <= 24 else { return }
                let isClock = pattern === Patterns.clock
                let unit = isClock ? nil : part(match, "unit"), bare = isClock ? nil : part(match, "bare")
                let minutes = part(match, "min") ?? bare
                let isHalf = !isClock && part(match, "half") != nil
                let minute = isHalf ? 30 : minutes.flatMap { Int($0) } ?? 0
                guard minute < 60 else { return }
                let before = part(match, "before"), after = part(match, "after") ?? (isClock ? nil : part(match, "only"))
                let half = (before ?? after).flatMap { HalfOfDay($0) }
                var readings = times(hour, minute, half: half, elsewhere: day, isClock: isClock)
                if half == nil, !isHalf, minutes == nil || (isClock && minute == 0) { readings.insert("n:\(hour)") }
                // 三點十二 is a time, and how people say 3.12.
                if half == nil, unit != nil, let bare {
                    readings.insert("v:\(hour).\(bare)")
                }
                let start = match.range(withName: "h").location
                var end = NSMaxRange(match.range(withName: "h"))
                for name in isClock ? ["min", "after"] : ["half", "min", "minUnit", "bare", "after", "only"] {
                    let range = match.range(withName: name)
                    if range.location != NSNotFound { end = max(end, NSMaxRange(range)) }
                }
                add(match, at: NSRange(location: start, length: end - start), readings,
                    stated: half != nil ? readings.first : day.map { times(hour, minute, half: $0, elsewhere: nil, isClock: false).first! })
            }
        }
        each(Patterns.number) { match in
            let digits = part(match, "n") ?? ""
            // A list's "1." or "2)" is formatting, not an amount.
            guard !isListMarker(match.range, in: written.text) else { return }
            var readings = plain(digits, style: style)
            // 三點一二五 is no 3,125, though 3.125 may be.
            if written.hasSpokenPoint(in: match.range) { readings = readings.filter { !$0.hasPrefix("n:") || $0.contains(".") } }
            let isPercent = part(match, "percent") != nil
            if let sign = part(match, "sign") {
                // An explicit plus is said on purpose: +5 is a change, not 5.
                readings = Set(readings.map { $0.prefix(2) + (sign.hasPrefix("+") ? "+" : "-") + $0.dropFirst(2) })
            }
            if isPercent { readings = Set(readings.filter { !$0.hasPrefix("d:") }.map { "p:" + $0.dropFirst(2) }) }
            else if let hour = Int(digits), (1...12).contains(hour), let day, part(match, "sign") == nil {
                // 下午 3–5 點: the first number is an hour too.
                readings.formUnion(times(hour, 0, half: day, elsewhere: nil, isClock: false))
            }
            add(match, readings)
        }
        return result.sorted { $0.range.location < $1.range.location }
    }

    /// Digits, and what they can stand for.
    private static func plain(_ digits: String, style: Style) -> Set<String> {
        var readings: Set<String> = digits.allSatisfy(\.isNumber) ? [] : ["v:" + digits]
        if let value = canonical(digits) { readings.insert((digits.count >= 3 && digits.hasPrefix("0") && !digits.contains(".") ? "s:" : "n:") + value) }
        let parts = digits.split(whereSeparator: { "/.,".contains($0) }).map(String.init)
        guard parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) else { return readings }
        if digits.contains("/") {
            readings.insert("f:\(b == 0 ? digits : "\(a)/\(b)")")
            if parts[0].count == 4, (1...12).contains(b) { readings.insert("d:\(a)-\(b)") }
        }
        if digits.contains("/") || (digits.contains(".") && style.dayFirst == true),
           let date = monthAndDay(a, b, dayFirst: style.dayFirst) { readings.insert("d:" + date) }
        // 3,5 is three and a half in Russian, Spanish and German, and a list in Chinese.
        if digits.contains(","), style.dayFirst != false, parts[1].count != 3, let value = canonical(parts.joined(separator: ".")) {
            readings.insert("n:" + value)
        }
        return readings
    }

    private static func monthAndDay(_ a: Int, _ b: Int, dayFirst: Bool?) -> String? {
        guard let dayFirst else { return nil }
        let (month, day) = dayFirst ? (b, a) : (a, b)
        return (1...12).contains(month) && (1...31).contains(day) ? "\(month)-\(day)" : nil
    }

    /// One spelling for a number: 3,000 and 3.000 are 3000. nil when it is no single number.
    private static func canonical(_ text: String) -> String? {
        var digits = text
        if digits.count >= 3, digits.hasPrefix("0"), digits.allSatisfy(\.isNumber) { return digits }
        if digits.range(of: #"^\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil {
            digits = digits.replacingOccurrences(of: ",", with: "")
        } else if digits.range(of: #"^\d{1,3}(\.\d{3})+$"#, options: .regularExpression) != nil {
            // 3.000 written with a thousands dot (Spanish, German).
            digits = digits.replacingOccurrences(of: ".", with: "")
        }
        // 3.10 is no 3.1: versions count every digit.
        guard digits.range(of: #"^\d+(\.\d*[1-9])?$"#, options: .regularExpression) != nil,
              let number = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return "\(number)"
    }

    /// `isClock`: written 9:30, which is also half past nine in the morning.
    private static func times(_ hour: Int, _ minute: Int, half: HalfOfDay?, elsewhere: HalfOfDay?, isClock: Bool) -> Set<String> {
        func named(_ hour: Int) -> String { "\(hour):" + (minute < 10 ? "0" : "") + "\(minute)" }
        if let half { return ["T:" + (half.hour(hour).map(named) ?? "\(half) " + named(hour))] }
        guard (1...12).contains(hour) else { return ["T:" + named(hour % 24)] }
        var readings: Set = ["t:" + named(hour)]
        if isClock || hour == 12 { readings.insert("T:" + named(hour)) }
        // 下午的會議三點開始 says it, only not beside the hour.
        if let hour = elsewhere?.hour(hour) { readings.insert("T:" + named(hour)) }
        return readings
    }

    private static func isListMarker(_ range: NSRange, in text: NSString) -> Bool {
        let after = NSMaxRange(range)
        guard after < text.length, [0x2E, 0x29].contains(text.character(at: after)) else { return false }
        if after + 1 < text.length, !(Unicode.Scalar(text.character(at: after + 1)).map(CharacterSet.whitespaces.contains) ?? false) {
            return false
        }
        var index = range.location - 1
        while index >= 0, text.character(at: index) == 0x20 || text.character(at: index) == 0x09 { index -= 1 }
        return index < 0 || text.character(at: index) == 0x0A
    }

    // MARK: - Half of the day

    /// The words that say which half of the day it is, with the hour three o'clock would be.
    static func halvesOfDay(in text: String) -> [(range: NSRange, hour: Int)] {
        let ns = text as NSString
        return Patterns.halves.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            HalfOfDay(ns.substring(with: match.range))?.hour(3).map { (match.range, $0) }
        }
    }

    private enum HalfOfDay: CaseIterable {
        case night, morning, noon, afternoon, evening

        var words: String {
            switch self {
            case .night: "凌晨|清晨|半夜|午夜|深夜|새벽|ночи|ночью"
            case .morning: "上午|早上|早晨|今早|明早|午前|今朝|朝|오전|아침|утра|утром|a\\.m\\.|(?-i:AM)(?![A-Za-z])"
            case .noon: "中午|正午|낮"
            case .afternoon: "下午|午後|午后|오후|дня|днём|p\\.m\\.|(?-i:PM)(?![A-Za-z])"
            case .evening: "傍晚|晚上|晚間|晚间|今晚|明晚|昨晚|夕方|今夜|夜|저녁|밤|вечера|вечером"
            }
        }

        init?(_ word: String) {
            let word = ["am", "pm"].contains(word.lowercased()) ? word.uppercased() : word
            guard let half = Self.allCases.first(where: { word.range(of: "^(?:\($0.words))", options: [.regularExpression, .caseInsensitive]) != nil })
            else { return nil }
            self = half
        }

        /// The hour of 24; nil where people disagree (上午十二點).
        func hour(_ hour: Int) -> Int? {
            guard (1...12).contains(hour) else { return hour % 24 }
            switch self {
            case .night: return hour == 12 ? 0 : hour
            case .morning: return hour == 12 ? nil : hour
            case .noon: return hour < 4 ? hour + 12 : hour
            case .afternoon: return hour == 12 ? 12 : hour + 12
            case .evening: return hour == 12 ? 0 : hour < 5 ? hour : hour + 12
            }
        }

        /// The one a text names, when it names no other. "дня" is also "days".
        static func only(in text: String) -> HalfOfDay? {
            let found = allCases.filter { half in
                let words = half == .afternoon ? half.words.replacingOccurrences(of: "дня|", with: "") : half.words
                return text.range(of: #"(?<![\p{Latin}\p{Cyrillic}])(?:"# + words + ")", options: [.regularExpression, .caseInsensitive]) != nil
            }
            return found.count == 1 ? found[0] : nil
        }

        static let before = "(?<before>(?<![\\p{Latin}\\p{Cyrillic}])(?:" + allCases.map(\.words).joined(separator: "|") + "))"
        static let after = #"(?<after>a\.m\.|p\.m\.|[ap]m(?![A-Za-z])|утра\b|дня\b|вечера\b|ночи\b)"#
    }

    // MARK: - Patterns

    private enum Patterns {
        static func make(_ pattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
        static let halves = make(HalfOfDay.before)
        private static let start = "(?<![0-9])(?<![0-9][.,:/])", end = "(?![0-9])(?![.,:/][0-9])"
        private static let decimal = #"[0-9]+(?:\.[0-9]+)?"#
        private static let hourUnit = "(?<unit>[點点]|[時时](?![間间候代段期])|시(?!간)|час(?:а|ов)?\\b|बजे|बजकर)"
        private static let counters = "個个次天年月日號号秒元塊块円圓位人本張张件條条歲岁歳倍名題题頁页台臺部週周回枚冊匹%％"

        static let date = make(start + "(?<y>[0-9]{4})(?<s>[-/.])(?<m>[0-9]{1,2})\\k<s>(?<d>[0-9]{1,2})" + end)
        static let dateYearLast = make(start + "(?<a>[0-9]{1,2})(?<s>[-/.])(?<b>[0-9]{1,2})\\k<s>(?<y>[0-9]{4})" + end)
        static let spokenDate = make("(?:(?<![0-9])(?<y>[0-9]{4})\\s*[年년]\\s*)?(?<![0-9.])(?<m>[0-9]{1,2})\\s*[月월]\\s*(?<d>[0-9]{1,2})(?![0-9])(?:\\s*[日號号일])?")
        static let yearAndMonth = make("(?<![0-9])(?<y>[0-9]{4})\\s*[年년]\\s*(?<m>[0-9]{1,2})\\s*[月월]")
        /// Russian, Arabic and Hindi say the day first and name the month.
        static let months = [["января", "يناير", "जनवरी"], ["февраля", "فبراير", "फरवरी", "फ़रवरी"], ["марта", "مارس", "मार्च"], ["апреля", "أبريل", "إبريل", "अप्रैल"],
                             ["мая", "مايو", "मई"], ["июня", "يونيو", "जून"], ["июля", "يوليو", "जुलाई"], ["августа", "أغسطس", "अगस्त"], ["сентября", "سبتمبر", "सितंबर", "सितम्बर"],
                             ["октября", "أكتوبر", "अक्टूबर", "अक्तूबर"], ["ноября", "نوفمبر", "नवंबर", "नवम्बर"], ["декабря", "ديسمبر", "दिसंबर", "दिसम्बर"]]
        static let namedDate = make("(?<![0-9])(?<d>[0-9]{1,2})\\s+(?:من\\s+)?(?<name>" + months.joined().joined(separator: "|") + ")(?![\\p{L}\\p{M}])(?:\\s+(?:عام\\s+|سنة\\s+)?(?<y>[0-9]{4})(?:\\s*(?:года|г\\.))?)?")
        /// Groups that belong together: a leading 0 or +, or at least four groups with hyphens.
        static let phone = make("(?<![0-9-])(?:(?:\\+[0-9]{1,3}|0[0-9]{1,3})(?:[- ][0-9]{2,4}){2,4}|0[0-9]{1,4}[- ][0-9]{6,8}|[0-9]{1,3}(?:-[0-9]{2,4}){3})(?![0-9-])")
        static let fraction = make("(?<b>百|千|(?<![0-9.])[0-9]+)\\s*(?:分之|分の|분의)\\s*(?<a>" + decimal + ")" + end)
        /// 三個半小時 is 3.5 hours.
        static let andAHalf = make("(?<![0-9.])(?<a>[0-9]{1,2})\\s*[個个]半(?=[小月鐘钟])")
        static let clock = make("(?:" + HalfOfDay.before + "\\s*)?" + start + "(?<h>[0-9]{1,2})[:：](?<min>[0-9]{2})(?![0-9:：])(?:\\s*" + HalfOfDay.after + ")?")
        static let hour = make("(?:" + HalfOfDay.before + "\\s*)?" + start + "(?<h>[0-9]{1,2})\\s*(?:" + hourUnit
            + "(?:\\s*(?<half>[半반])|\\s*(?<min>[0-9]{1,2})(?<minUnit>\\s*(?:分(?![之鐘钟の])|분(?!의)|минут[аы]?|मिनट))|(?<=[點点])(?<bare>[0-9]{2})(?![0-9]|\\s*[" + counters + "]))?(?:\\s*"
            + HalfOfDay.after + ")?|" + HalfOfDay.after.replacingOccurrences(of: "<after>", with: "<only>") + ")")
        static let number = make("(?<sign>(?<![A-Za-z0-9])[-−+]|(?:負|负|零下|マイナス|마이너스|영하|минус|minus|negative)\\s*)?(?<n>[0-9]+(?:[.,:/][0-9]+)*)"
            + "(?<percent>\\s*(?:[%％趴]|パーセント|퍼센트|프로(?![가-힣])|процент\\p{Cyrillic}*|prozent\\b|persen\\b"
            + "|(?:per|por|pour)[\\s-]?(?:cent|cents|ciento|cento|cien)\\b|٪|(?:بال|في ال)(?:مئة|مائة)|प्रतिशत|फ़?ीसदी|परसेंट|เปอร์เซ็?นต์))?")
    }

    // MARK: - One way of writing

    /// The text with every spoken numeral as digits, and where each character came from.
    private struct Written {
        private(set) var text: NSMutableString
        private var origins: [NSRange] = []
        private var spelled = IndexSet(), words = IndexSet(), points = IndexSet()
        /// Numerals that stay as they were said.
        private(set) var unread: [(range: NSRange, run: String)] = []

        init(_ source: String, japanese: Bool, comparedWith other: String) {
            text = NSMutableString()
            let ns = source as NSString
            var position = 0
            func copy(to end: Int) {
                while position < end {
                    let unit = ns.character(at: position)
                    // Full-width, Arabic, Persian, Hindi and Thai digits.
                    let zero = [0xFF10, 0x660, 0x6F0, 0x966, 0xE50].first { ($0...($0 + 9)).contains(unit) }
                    let digit = zero.map { unit - $0 + 0x30 } ?? unit
                    text.append(NSString(characters: [digit], length: 1) as String)
                    origins.append(NSRange(location: position, length: 1))
                    position += 1
                }
            }
            for word in SpokenNumerals.find(in: source, japanese: japanese, comparedWith: other) where word.range.location >= position {
                copy(to: word.range.location)
                if word.isUnread {
                    let start = text.length
                    copy(to: NSMaxRange(word.range))
                    unread.append((NSRange(location: start, length: text.length - start), word.digits))
                    if word.isSpelled { spelled.insert(integersIn: start..<text.length) }
                    continue
                }
                let length = (word.digits as NSString).length
                if word.isSpelled { spelled.insert(integersIn: text.length..<(text.length + length)) }
                if word.digits.contains(".") { points.insert(integersIn: text.length..<(text.length + length)) }
                if word.isWord { words.insert(integersIn: text.length..<(text.length + length)) }
                text.append(word.digits)
                origins += Array(repeating: word.range, count: length)
                position = NSMaxRange(word.range)
            }
            copy(to: ns.length)
        }

        func hasSpokenPoint(in range: NSRange) -> Bool { points.intersects(integersIn: Range(range)!) }

        func amount(_ range: NSRange, readings: Set<String>, in source: NSString) -> Amount {
            let first = origins[range.location], last = origins[NSMaxRange(range) - 1]
            let origin = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
            let units = Range(range)!
            // Spelled only where every numeral in it is.
            let digits = unread.contains { $0.range == range } ? Array(units) : units.filter { (0x30...0x39).contains(text.character(at: $0)) }
            let isSpelled = !digits.isEmpty && digits.allSatisfy(spelled.contains)
            var amount = Amount(range: origin, display: source.substring(with: origin), readings: readings, isSpelled: isSpelled,
                                isWord: isSpelled && digits.allSatisfy(words.contains))
            amount.value = Int(text.substring(with: range))
            if let value = amount.value, value <= 10 {
                amount.neighbors = [neighbor(before: range.location), neighbor(after: NSMaxRange(range))]
            }
            return amount
        }

        private func neighbor(before index: Int) -> String {
            var index = index - 1
            while index >= 0, text.character(at: index) == 0x20 { index -= 1 }
            return index < 0 ? "" : ReviewMarks.fold(text.substring(with: NSRange(location: index, length: 1)))
        }

        /// The next Chinese character, or the start of the next word: hour and hours are one word here.
        private func neighbor(after index: Int) -> String {
            let rest = text.substring(from: index).drop { $0 == " " || $0 == "-" }
            guard let first = rest.first, first.isLetter else { return "" }
            return ReviewMarks.fold(String(ReviewMarks.containsHanOrKana(String(first)) ? rest.prefix(1) : rest.prefix(while: \.isLetter).prefix(3)))
        }
    }
}
