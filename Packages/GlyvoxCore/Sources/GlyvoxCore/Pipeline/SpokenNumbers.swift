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
        fileprivate(set) var range: NSRange
        fileprivate(set) var display: String
        /// The amount with its unit: all of 五百公克 and NT$500, and of 3–5 kg for the 3.
        /// It always holds `range`, so set it last.
        fileprivate(set) var place: NSRange
        /// What it can mean: "n:50" a number, "p:50" a percentage, "t:3:30" a time that does not say which half
        /// of the day, "T:15:30" one that does, "d:12-25" a date, "f:1/3" a fraction, "s:0912" digits that
        /// begin with zero, "l:5400" a length of time in seconds ("l:18months"), "v:3.12" as written, "u:三二千" what nobody can read.
        var readings: Set<String>
        /// Said in words that are often no number (이, 一, one). It can explain a digit in the other text,
        /// but nothing is missing when it goes.
        var isSpelled = false
        /// Said in a word of its own, as "fifteen" and "десять", not in characters other words share.
        var isWord = false
        /// Read only because a unit follows: a quarter teaspoon. Beside 1/4 of something nobody knows it says nothing.
        var needsUnit = false
        /// 四分之三 of a unit, as the number the other text may say with one: "n:0.75".
        fileprivate(set) var part: String?
        /// A small spelled number explains a digit only before the same word: 三小時 is no reason for 3 天.
        var neighbors: [String]?
        /// The hour of 24 where the text says which half of the day it means, beside the hour or anywhere else.
        var stated: String?
        fileprivate(set) var value: Int?
        /// K, M or B right after the number, and whether leaving it out is a change (money, "million").
        var magnitude: Character?
        var needsMagnitude = false
        /// 二十幾, 二十多: not exactly 20.
        var isAbout = false
        /// The unit it is in, and everything the amount can be in that unit, with a length of time as "l:5400".
        var quantity: SpokenUnits.Quantity?
        fileprivate(set) var measures: Set<String> = []
        /// The number with its K, M or B counted in. nil where the letter may be a name: 4K.
        fileprivate var total: Decimal? {
            guard let number = readings.first(where: { $0.hasPrefix("n:") }).flatMap({ Decimal(string: String($0.dropFirst(2)), locale: Locale(identifier: "en_US_POSIX")) }) else { return nil }
            guard let magnitude else { return number }
            let total = number * (magnitude == "K" ? 1_000 : magnitude == "M" ? 1_000_000 : 1_000_000_000)
            return needsMagnitude || total >= 10_000 ? total : nil
        }
    }

    /// How a text writes what others write differently.
    struct Style {
        var isJapanese = false
        /// The speech language is Japanese, and nothing in the texts is Korean. Without kana only it can tell
        /// (AD-428): 二百五 is 205 in Japanese and 250 in Chinese.
        let speaksJapanese: Bool
        /// 25.12 in Russian, 12/25 in Chinese, Japanese and Korean. nil: nobody can tell.
        var dayFirst: Bool?

        init(_ texts: String..., speechLanguages: [String] = []) {
            let profiles = texts.map { ScriptProfile($0) }
            func has(_ scripts: WritingScript...) -> Bool { profiles.contains { profile in scripts.contains { profile.count($0) > 0 } } }
            speaksJapanese = has(.han) && !has(.hangul) && RefinementFidelity.languageOfHan(among: speechLanguages) == "ja"
            isJapanese = has(.kana) || speaksJapanese
            dayFirst = has(.cyrillic) ? true : has(.kana, .han, .hangul) ? false : nil
        }
    }

    // MARK: - Comparing

    struct Match {
        var raw: [Amount], final: [Amount]
        /// Index in `raw` for each amount in `final` that means the same.
        var pairs: [Int: Int] = [:]
        /// Index in `raw` of the spelled numeral each spelled numeral in `final` took the place of.
        var replaced: [Int: Int] = [:]
        /// Said twice in a row and written once: 兩個兩個蘋果.
        var repeated: Set<Int> = []
        /// `Style.speaksJapanese`, which `SpokenDays` needs too.
        var speaksJapanese = false
        /// Amounts that are written as numbers and mean nothing in the other text.
        var missing: [Amount] { raw.indices.filter(isMissing).map { raw[$0] } }
        func isMissing(_ index: Int) -> Bool {
            if repeated.contains(index) { return false }
            // 삼사천 says two amounts, so finding one of them proves that it is a number.
            let isPair = [index - 1, index + 1].contains { raw.indices.contains($0) && raw[$0].range == raw[index].range && pairs.values.contains($0) }
            return !pairs.values.contains(index) && (!raw[index].isSpelled || isPair || replaced.values.contains(index))
        }
        var added: [Amount] { final.indices.filter(isAdded).map { final[$0] } }
        func isAdded(_ index: Int) -> Bool {
            let amount = final[index]
            // A weekday that was not said. Leaving one out is no change.
            if pairs[index] == nil, amount.readings.contains(where: { $0.hasPrefix("w:") }) { return !raw.contains { $0.readings == amount.readings } }
            return pairs[index] == nil && (!amount.isSpelled || (amount.value ?? 0) > 10 || replaced[index] != nil || amount.readings.contains { $0.hasPrefix("u:") })
        }
        /// GB in 35 GB and PM in 3:30 PM, where the speech named that very unit, or that half of the day, beside the
        /// same amount. Gb and GiB are other units, and a PM elsewhere may be a person.
        func isSaidUnit(_ word: String, at range: NSRange) -> Bool {
            pairs.contains { index, origin in
                let written = final[index], said = raw[origin]
                if let hour = written.stated, hour == said.stated, ["AM", "PM"].contains(word) {
                    // At the end of a sentence the PM of "3:30 PM." is read beside the time, not as part of it.
                    return NSIntersectionRange(written.range, range) == range || (0...1).contains(range.location - NSMaxRange(written.range))
                }
                guard NSIntersectionRange(written.place, range) == range, let unit = written.quantity, !unit.isLoose, let spoken = said.quantity, !spoken.isLoose else { return false }
                return unit.unit == spoken.unit && word == unit.unit
            }
        }
        /// Amounts that are all there, but in another order.
        var moved: [Amount] {
            let order = pairs.sorted { $0.key < $1.key }
            return zip(order, order.map(\.value).sorted()).filter { !SpokenNumbers.same(raw[$1], final[$0.key]) }.map { final[$0.0.key] }
        }
    }

    static func match(raw: String, final: String, speechLanguages: [String] = []) -> Match {
        let style = Style(raw, final, speechLanguages: speechLanguages)
        var result = Match(raw: amounts(in: raw, style: style, comparedWith: final),
                           final: amounts(in: final, style: style, comparedWith: raw), speaksJapanese: style.speaksJapanese)
        let a = result.raw, b = result.final
        guard !a.isEmpty, !b.isEmpty else { return result }
        // The longest run in the same order, with the same words beside the amounts where there is a choice, then whatever moved.
        var length = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() {
            for j in b.indices.reversed() {
                length[i][j] = max(length[i + 1][j], length[i][j + 1], same(a[i], b[j]) ? length[i + 1][j + 1] + 10_000 + closeness(a[i], b[j]) : 0)
            }
        }
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if same(a[i], b[j]), length[i][j] == length[i + 1][j + 1] + 10_000 + closeness(a[i], b[j]) {
                result.pairs[j] = i
                i += 1
                j += 1
            } else if length[i + 1][j] >= length[i][j + 1] { i += 1 } else { j += 1 }
        }
        var free = a.indices.filter { !result.pairs.values.contains($0) }
        for j in b.indices where result.pairs[j] == nil {
            guard let index = free.indices.filter({ same(a[free[$0]], b[j]) }).max(by: { (closeness(a[free[$0]], b[j]), $1) < (closeness(a[free[$1]], b[j]), $0) })
            else { continue }
            result.pairs[j] = free.remove(at: index)
        }
        // 每週檢查兩次 is no 每兩週檢查一次: the 兩 of one text stands where the other has 一, and shares nothing with the 兩 there.
        for (j, i) in result.pairs.sorted(by: { $0.key < $1.key }) where closeness(a[i], b[j]) == 0 {
            if let other = b.indices.first(where: { result.pairs[$0] == nil && result.replaced[$0] == nil && b[$0].isSpelled && isSamePlace(a[i], b[$0]) }) {
                (result.pairs[j], result.replaced[other]) = (nil, i)
            } else if let other = free.first(where: { a[$0].isSpelled && isSamePlace(a[$0], b[j]) }) {
                (result.pairs[j], result.replaced[j]) = (nil, other)
                free.removeAll { $0 == other }
            }
        }
        for j in b.indices where result.pairs[j] == nil && b[j].isSpelled {
            guard let index = free.firstIndex(where: { a[$0].isSpelled && takesPlace(a[$0], b[j]) }) else { continue }
            result.replaced[j] = free.remove(at: index)
        }
        let text = raw as NSString
        for i in free {
            for first in [i - 1, i] where a.indices.contains(first) && a.indices.contains(first + 1) && result.pairs.values.contains(first == i ? i + 1 : first) {
                let start = a[first].range.location, length = a[first + 1].range.location - start
                guard length > 0, start + 2 * length <= text.length else { continue }
                let once = NSRange(location: start, length: length), again = NSRange(location: start + length, length: length)
                if text.substring(with: once) == text.substring(with: again) { result.repeated.insert(i) }
            }
        }
        return result
    }

    /// How many of the words beside two amounts are the same.
    private static func closeness(_ a: Amount, _ b: Amount) -> Int {
        guard let x = a.neighbors, let y = b.neighbors else { return 0 }
        return (0...1).filter { !x[$0].isEmpty && x[$0] == y[$0] }.count
    }

    private static func isSamePlace(_ a: Amount, _ b: Amount) -> Bool { closeness(a, b) == 2 }

    /// 三樓 became 四樓. A small spelled numeral is often no amount (一起, one of us), so nothing is said when one goes
    /// or comes, but one that stands where another stood is a changed number, whatever word follows.
    private static func takesPlace(_ a: Amount, _ b: Amount) -> Bool {
        // Ninety minutes became an hour, and 三公斤 三公尺.
        if !a.measures.isEmpty, !b.measures.isEmpty { return true }
        guard let x = a.neighbors, let y = b.neighbors, (x[0] == "第") == (y[0] == "第") else { return false }
        func week(_ word: String) -> String { ["期", "拜", "週", "周"].contains(word) ? "周" : word }
        // 半價 became 七折.
        func price(_ word: String) -> String { ["價", "价", "折"].contains(word) ? "折" : word }
        return (!x[1].isEmpty && price(x[1]) == price(y[1])) || (!x[0].isEmpty && week(x[0]) == week(y[0]))
    }

    /// Whether two amounts can be the same by their units. nil where that says nothing: a text names no unit, or both the same one.
    private static func agreeInUnits(_ a: Amount, _ b: Amount) -> Bool? {
        if a.measures.isEmpty || b.measures.isEmpty || (a.quantity != nil && a.quantity?.unit == b.quantity?.unit) { return nil }
        if a.quantity?.isLoose == true || b.quantity?.isLoose == true {
            func kinds(_ measures: Set<String>) -> Set<Substring> { Set(measures.map { $0.prefix { $0 != ":" } }) }
            if kinds(a.measures).isDisjoint(with: kinds(b.measures)) { return nil }
        }
        // 每秒十公尺 is no 時速十公尺.
        let speeds = (a.measures.filter(SpokenUnits.isRate), b.measures.filter(SpokenUnits.isRate))
        if !speeds.0.isEmpty, !speeds.1.isEmpty { return !speeds.0.isDisjoint(with: speeds.1) }
        return !a.measures.isDisjoint(with: b.measures)
    }

    /// 700 MB and 700 GB: only the unit tells them apart.
    static func isSameNumber(_ a: Amount, _ b: Amount) -> Bool {
        a.quantity != nil && b.quantity != nil && a.magnitude == b.magnitude && a.readings.contains { $0.hasPrefix("n:") && b.readings.contains($0) }
    }

    static func same(_ a: Amount, _ b: Amount) -> Bool {
        if a.needsUnit || b.needsUnit, a.measures.isEmpty != b.measures.isEmpty, !(a.isSpelled && b.isSpelled) { return false }
        // 十五分鐘 is no 15 小時, 35 GB no 35 MB, and 1,000 公尺 are 1 公里.
        if let agree = agreeInUnits(a, b) {
            if !agree { return false }
            if a.quantity != nil || b.quantity != nil { return a.isAbout == b.isAbout }
        }
        // $350K is 350,000, 3.5 million 3,500,000 and a grand $1K.
        if a.magnitude != nil || b.magnitude != nil, let x = a.total, x == b.total, a.isAbout == b.isAbout { return true }
        let shared = a.readings.intersection(b.readings)
        // 四分之三公里 is 0.75 公里.
        guard !shared.isEmpty else {
            return a.quantity != nil && b.quantity != nil && a.isAbout == b.isAbout && (a.part.map(b.readings.contains) == true || b.part.map(a.readings.contains) == true)
        }
        // 下午的會議三點開始 and 上午的會議三點開始 are not the same time.
        if let one = a.stated, let other = b.stated, one != other { return false }
        // $3.5M is no $3.5B, and 二十幾個 no 20 個.
        if a.magnitude != b.magnitude, a.magnitude != nil && b.magnitude != nil || a.needsMagnitude || b.needsMagnitude { return false }
        if a.isAbout != b.isAbout { return false }
        // 十ギガ and 10 GB
        if a.quantity != nil, a.quantity?.unit == b.quantity?.unit { return true }
        guard a.isSpelled != b.isSpelled, !a.isWord, !b.isWord, shared.allSatisfy({ $0.hasPrefix("n:") }),
              let spelled = a.isSpelled ? a.neighbors : b.neighbors, let written = a.isSpelled ? b.neighbors : a.neighbors else { return true }
        // 二、三日 is 2〜3日.
        if written[1].hasPrefix("到") {
            let ranges = [spelled[1], written[1]].map { String($0.drop { $0 == "到" }) }
            // 三到五個 is no 3–5 天.
            if spelled[1].isEmpty || spelled[1].hasPrefix("到") && !spelled[1].hasPrefix("到到") { return ranges.contains("") || !(isPeriod(ranges[0]) != isPeriod(ranges[1]) && ranges.contains(where: isCounter)) }
            // 三人から五人 is 3〜5人.
            if spelled[1].hasPrefix("到到"), ranges[0] == ranges[1] || isSameCounter(ranges[0], ranges[1]) || !(isPeriod(ranges[0]) != isPeriod(ranges[1]) || ranges.allSatisfy(isCounter)) { return true }
        }
        if spelled[1] == written[1] || isSameCounter(spelled[1], written[1]) { return true }
        // 第二 is 第 2, "2、" and, of a quarter, Q2.
        if spelled[0] == "第", written[0] == "第" || written[1].isEmpty || (spelled[1] == "季" && written[0] == "q") { return true }
        // 三公斤 and 3 kg, 五美元 and $5: the unit is only written in another script.
        let isUnit = spelled[1].first.map { "公小分毫秒天周月年美欧元块度倍".contains($0) || ("가"..."힣").contains($0) } == true
        return isUnit && ("$€£¥₩₽".contains(written[0]) || written[1].first?.isASCII == true)
    }

    private static func isSameCounter(_ a: String, _ b: String) -> Bool { Patterns.sameCounters.contains { $0.matches(a) && $0.matches(b) } }
    private static func isCounter(_ word: String) -> Bool { word == "peo" || word == "tim" || Patterns.sameCounters.contains { $0.matches(word) } }
    private static func isPeriod(_ word: String) -> Bool { Patterns.period.matches(word) }

    // MARK: - Reading

    static func amounts(in text: String) -> [Amount] { amounts(in: text, style: Style(text)) }

    static func amounts(in text: String, style: Style, comparedWith other: String = "") -> [Amount] {
        let written = Written(text, japanese: style.isJapanese, comparedWith: other)
        let day = HalfOfDay.only(in: written.text as String)
        var result: [Amount] = []
        var taken = IndexSet()

        var named: [String]?
        func namedCurrencies() -> [String] {
            let found = named ?? SpokenUnits.currencies(in: text)
            named = found
            return found
        }

        /// `isSpelled`: false for words that can be nothing but an amount, however they are said. `unitAt`: where the
        /// unit begins when it stands inside, as in 三公斤半.
        func add(_ match: NSTextCheckingResult, at range: NSRange? = nil, _ readings: Set<String>, stated: String? = nil, isSpelled: Bool? = nil, unitAt: Int? = nil, needsUnit: Bool = false) {
            taken.insert(integersIn: Range(match.range)!)
            var amount = written.amount(range ?? match.range, readings: readings, in: text as NSString)
            amount.stated = stated
            if let isSpelled { (amount.isSpelled, amount.isWord) = (isSpelled, false) }
            if needsUnit { amount.needsUnit = true }
            let source = text as NSString, start = (range ?? match.range).location, end = NSMaxRange(range ?? match.range)
            // 사흘 and じゅうごふん hold their unit themselves, and in "an hour or two" it stands before.
            var unitAt = unitAt ?? (written.isInsideWord(end) ? end : nil), restAt = min(source.length, NSMaxRange(amount.range)), isSource = true, rest = source.near(from: restAt)
            if unitAt == nil, let said = Patterns.unitOr.firstMatch(in: written.text as String, range: NSRange(location: max(0, start - 20), length: min(20, start))), !hasUnit(2, at: end) {
                unitAt = said.range(withName: "unit").location
                (restAt, isSource) = (said.range(withName: "unit").location, false)
                rest = written.text.near(from: restAt)
                // The 1 of "a cup or two" is only read for the 2.
                amount.needsUnit = true
            } else if written.isInsideWord(end) { (restAt, isSource, rest) = (end, false, written.text.near(from: end)) }
            // The 3 of 3–5 kg has the unit of the 5.
            if unitAt == nil, let range = written.text.near(from: end).range(of: "^ ?(?:[–—~～〜-]|到|至|to|から|에서) ?[0-9]+(?:[.,][0-9]+)* ?(?=[^\\s0-9])", options: .regularExpression) {
                let index = end + NSRange(range, in: written.text.near(from: end)).length
                if hasUnit(2, at: index) { (unitAt, restAt, isSource, rest) = (index, index, false, written.text.near(from: index)) }
            }
            let isMoney = amount.range.location > 0 && "$€£¥₩₽".contains(source.substring(with: NSRange(location: amount.range.location - 1, length: 1)))
            if !readings.contains(where: { $0.hasPrefix("p:") }) {
                let found = Magnitude.read(rest, isMoney: isMoney)
                (amount.magnitude, amount.needsMagnitude) = (found.letter, found.isNeeded)
                amount.range.length += found.length
                amount.display = source.substring(with: amount.range)
            }
            /// Takes `length` characters from `index` into the place of the amount.
            func take(_ length: Int, from index: Int, isSource: Bool) {
                guard length > 0, let range = isSource ? NSRange(location: index, length: length) : written.origin(NSRange(location: index, length: length)) else { return }
                amount.place = NSIntersectionRange(NSUnionRange(amount.place, range), NSRange(location: 0, length: source.length))
            }
            amount.place = NSUnionRange(amount.range, written.origin(match.range) ?? amount.range)
            if let found = quantity(amount, from: start, unitAt: unitAt, before: source) {
                amount.quantity = found.quantity
                take(found.quantity.lengthAfter, from: found.end, isSource: found.isSource)
                take(found.quantity.lengthBefore, from: start - found.quantity.lengthBefore, isSource: false)
            }
            // 四分之三公里 is 0.75 公里.
            if amount.quantity != nil, !readings.contains(where: { $0.hasPrefix("n:") }) {
                for (top, bottom) in numbers(readings) where [2, 4, 5, 8, 10].contains(bottom) { amount.part = "n:\(top / bottom)" }
            }
            // 25 basis points are 0.25%.
            if amount.quantity?.unit == "bp" { for (value, _) in numbers(readings) { amount.readings.insert("p:\(value / 100)") } }
            // 三十分鐘 is 半小時, and 90 minutes an hour and a half. $5 an hour is no length.
            var days: Set<String> = []
            if !isMoney, !readings.contains(where: { $0.hasPrefix("l:") }) {
                let preceding = written.text.near(to: start)
                for (top, bottom) in numbers(readings) {
                    if let found = Length.find(top, over: bottom, before: rest, after: preceding, japanese: style.isJapanese) {
                        amount.readings.insert(found.reading)
                        take(found.length, from: restAt, isSource: isSource)
                    }
                    if let length = Length.day(rest, numeral: amount.display) {
                        days.insert("day:\(top / bottom)")
                        take(length, from: restAt, isSource: isSource)
                    }
                }
            }
            // 三個多肉植物 is three plants, so 多 alone counts from ten on.
            amount.isAbout = rest.range(of: Patterns.about, options: .regularExpression) != nil
                || rest.range(of: "^ ?[+＋] ?\\p{L}", options: .regularExpression) != nil && other.contains { "多餘余幾几여".contains($0) }
                || readings.contains { $0.hasPrefix("n:") && (Double($0.dropFirst(2)) ?? 0) >= 10 } && rest.range(of: "^ ?多(?![於于少樣样半])|^[來来](?=[塊块個个歲岁天年人分公斤本張张件位次])", options: .regularExpression) != nil
            amount.measures = (amount.quantity?.readings ?? []).union(amount.readings.filter { $0.hasPrefix("l:") }).union(days)
            result.append(amount)
        }
        /// What an amount counts: 3, or 3 over 4 for three quarters.
        func numbers(_ readings: Set<String>) -> [(top: Decimal, bottom: Decimal)] {
            let whole = readings.filter { $0.hasPrefix("n:") }.compactMap { Decimal(string: String($0.dropFirst(2)), locale: Locale(identifier: "en_US_POSIX")) }
            if !whole.isEmpty { return whole.map { ($0, 1) } }
            return readings.filter { $0.hasPrefix("f:") }.compactMap { reading in
                let parts = reading.dropFirst(2).split(separator: "/").compactMap { Int($0) }
                return parts.count == 2 && parts[0] > 0 && parts[0] < parts[1] ? (Decimal(parts[0]), Decimal(parts[1])) : nil
            }
        }
        /// Whether a unit of the list follows a part of one: a quarter of an hour, but a quarter of the team.
        func hasUnit(_ value: Decimal, at index: Int) -> Bool {
            let rest = written.text.near(from: index)
            return Length.reading(value, before: rest, after: "", japanese: false) != nil || SpokenUnits.quantity(of: [value], before: String(rest.prefix(24)), after: "", japanese: false, named: { [] }) != nil
        }
        /// The unit, and where the characters it was read from begin, in the text itself or in the one with digits.
        func quantity(_ amount: Amount, from start: Int, unitAt: Int?, before source: NSString) -> (quantity: SpokenUnits.Quantity, end: Int, isSource: Bool)? {
            let values = numbers(amount.readings).map { $0.top / $0.bottom }
            guard !values.isEmpty else { return nil }
            let scale: Decimal = switch amount.magnitude { case "K": 1_000; case "M": 1_000_000; case "B": 1_000_000_000; default: 1 }
            let before = written.text.substring(with: NSRange(location: max(0, start - 16), length: min(16, start)))
            func read(_ text: NSString, _ end: Int) -> SpokenUnits.Quantity? {
                let end = min(end, text.length)
                return SpokenUnits.quantity(of: values.map { $0 * scale }, before: text.substring(with: NSRange(location: end, length: min(24, text.length - end))), after: before, japanese: style.isJapanese, named: namedCurrencies)
            }
            if let unitAt, let found = read(written.text, unitAt) { return (found, unitAt, false) }
            if let found = read(source, NSMaxRange(amount.range)) { return (found, NSMaxRange(amount.range), true) }
            // 500M beside 500 GB
            return amount.needsMagnitude ? nil : amount.magnitude.flatMap { SpokenUnits.letter($0, after: values) }.map { ($0, NSMaxRange(amount.range), true) }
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

        /// The other text with its spoken numerals as digits, read once.
        var digits: NSString?
        func otherDigits() -> NSString {
            let found = digits ?? Written(other, japanese: style.isJapanese, comparedWith: text).text
            digits = found
            return found
        }

        /// The other text writes the decimal before the same words, or says it the same way. 3.5 塊五花肉 is no 三塊五花肉.
        func otherSays(_ value: String, _ words: String, before next: String) -> Bool {
            let next = next.first { !$0.isWhitespace }.map { "\\s*" + NSRegularExpression.escapedPattern(for: String($0)) } ?? "\\s*$"
            return other.range(of: "(?<![0-9.])" + NSRegularExpression.escapedPattern(for: value) + "0?\\s*(?:[塊块元度米]|公[尺斤]|m|kg|℃|°C?|미터|メートル)?" + next, options: .regularExpression) != nil
                || otherDigits().contains(words)
        }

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
        each(Patterns.weekday) { match in
            let name = written.text.substring(with: match.range).lowercased()
            guard let day = Patterns.weekdays.firstIndex(where: { $0.contains(where: name.hasPrefix) }) else { return }
            add(match, ["w:\(day)"])
            result[result.count - 1].isSpelled = true
        }
        each(Patterns.phone) { match in
            let digits = written.text.substring(with: match.range).filter(\.isNumber)
            guard digits.count >= 8 else { return }
            add(match, ["s:" + digits, "n:" + digits])
        }
        // 415-555-0199, where the other text says it digit by digit. 100-2000 is a range.
        each(Patterns.grouped) { match in
            let digits = written.text.substring(with: match.range).filter(\.isNumber)
            if digits.count >= 6, otherDigits().contains(digits) { add(match, ["s:" + digits, "n:" + digits]) }
        }
        each(Patterns.fraction) { match in
            guard let bottom = part(match, "b"), let top = part(match, "a").flatMap({ canonical($0) }) else { return }
            switch bottom {
            case "百", "100": add(match, ["p:" + top])
            case "千": add(match, ["f:\(top)/1000"])
            default: add(match, Set(["f:\(top)/\(bottom)"]).union(percent(top, of: bottom)))
            }
        }
        // A quarter to five and half past four. "Ten to five" may be five to ten.
        each(Patterns.spokenClock) { match in
            guard let hour = number(match, "h"), (1...12).contains(hour) else { return }
            let isBare = part(match, "bareTo") != nil, isTo = isBare || part(match, "to") != nil || part(match, "until") != nil, minute = number(match, "min") ?? (part(match, "half") != nil ? 30 : 15)
            guard (1..<60).contains(minute) else { return }
            // Ten to nine may be a range too, so it is 8:50 only where the other text says so.
            let earlier = (hour + 10) % 12 + 1
            if isBare, other.range(of: "(?<![0-9:])0?(?:\(earlier)|\(earlier + 12)):\(60 - minute)(?![0-9])", options: .regularExpression) == nil { return }
            let half = part(match, "after").flatMap { HalfOfDay($0) }
            let time = times(isTo ? (hour + 10) % 12 + 1 : hour, isTo ? 60 - minute : minute, half: half, elsewhere: day, isClock: false)
            add(match, time, stated: half == nil ? nil : time.first, isSpelled: false)
        }
        // 八割 and 八成 are 80%, 八割五分 85%.
        each(Patterns.tenths) { match in
            guard let tenths = part(match, "a"), let value = canonical(tenths).flatMap({ Decimal(string: $0) }) else { return }
            if let more = number(match, "b") { return add(match, ["p:\(value * 10 + Decimal(more))"]) }
            add(match, at: match.range(withName: "a"), ["n:\(value)", "p:\(value * 10)"])
        }
        // 兩小時三十分 is one length of time.
        each(Patterns.hoursAndMinutes) { match in
            guard let hours = number(match, "h"), let minutes = number(match, "m"), minutes < 60 else { return }
            add(match, ["l:\(hours * 3_600 + minutes * 60)"], isSpelled: false)
        }
        // 一歲八個月 is 20 個月 and 兩公里五百公尺 2.5 公里 where the other text says so.
        for (pattern, ratio) in Patterns.inTwoUnits {
            each(pattern) { match in
                guard let large = number(match, "a"), let small = number(match, "b"), small < ratio else { return }
                let total = large * ratio + small, said = "(?<![0-9.,])(?:\(total)|\(Decimal(total) / Decimal(ratio)))(?![0-9.,]?[0-9])"
                // 二歳半 is 2歳6か月.
                let half = "(?<![0-9.,])\(large)(?![0-9])[^0-9，。、,.]{0,12}(?:半|반|half)"
                guard otherDigits().range(of: said, options: .regularExpression).location != NSNotFound
                    || small * 2 == ratio && otherDigits().range(of: half, options: [.regularExpression, .caseInsensitive]).location != NSNotFound else { return }
                add(match, ["n:\(total)"], isSpelled: false, unitAt: NSMaxRange(match.range(withName: "b")), needsUnit: true)
            }
        }
        // 一小時四十 is 1 小時 40 分 or 1:40 where the other text has those. 兩小時二十公里 is no such time.
        each(Patterns.hoursAndForty) { match in
            guard let hours = number(match, "h"), let minutes = number(match, "m"), minutes < 60, !hasUnit(2, at: NSMaxRange(match.range)) else { return }
            let time = "(?<![0-9.,:：])0?\(hours)(?:\\s*" + Length.hours + "\\s*(?:又|零|and\\s)?\\s*\(minutes)\\s*(?:" + Patterns.minuteWord + "|m(?!\\p{L}))|[:：]\(minutes)(?![0-9:：]))"
            guard otherDigits().range(of: time, options: [.regularExpression, .caseInsensitive]).location != NSNotFound else { return }
            add(match, ["l:\(hours * 3_600 + minutes * 60)", "t:\(hours):\(minutes)"], isSpelled: false)
            result[result.count - 1].measures.insert("clock")
        }
        // 5'36" is 5 分 36 秒 where the other text has those. It may also be feet and inches.
        each(Patterns.primes) { match in
            guard let minutes = number(match, "m"), let seconds = number(match, "s"), seconds < 60 else { return }
            let said = "(?<![0-9.,:：])0?\(minutes)(?:\\s*" + Patterns.minuteWord + "\\s*(?:又|零|and\\s)?\\s*|[:：])0?\(seconds)(?![0-9.,:：])"
            guard otherDigits().range(of: said, options: [.regularExpression, .caseInsensitive]).location != NSNotFound else { return }
            add(match, ["l:\(minutes * 60 + seconds)", "t:\(minutes):" + (seconds < 10 ? "0" : "") + "\(seconds)"], isSpelled: false)
            result[result.count - 1].measures.insert("clock")
        }
        // 兩分半 is 2 分 30 秒.
        each(Patterns.minutesAndSeconds) { match in
            guard let minutes = number(match, "m"), let seconds = number(match, "s"), seconds < 60 else { return }
            add(match, ["l:\(minutes * 60 + seconds)"], isSpelled: false)
            // A song of 3:20
            let time = "\(minutes):" + (seconds < 10 ? "0" : "") + "\(seconds)"
            guard other.range(of: "(?<![0-9:：])0?" + time + "(?![0-9:：])", options: .regularExpression) != nil else { return }
            result[result.count - 1].readings.insert("t:" + time)
            result[result.count - 1].measures.insert("clock")
        }
        // 一刻鐘 is 15 minutes, and 一小時又一刻鐘 75.
        each(Patterns.quarterHours) { match in
            guard let quarters = number(match, "a") else { return }
            add(match, ["l:\((number(match, "h") ?? 0) * 3_600 + quarters * 900)"], isSpelled: false)
        }
        for (index, pattern) in (Patterns.andAHalf + Patterns.unitAndAHalf).enumerated() {
            each(pattern) { match in
                guard let whole = number(match, "a") else { return }
                let said = written.text.substring(with: match.range)
                let value = "\(whole)." + (part(match, "three") != nil || said.contains("¾") ? "75" : part(match, "quarter") != nil || said.contains("¼") ? "25" : "5")
                if part(match, "percent") != nil { return add(match, ["p:" + value], isSpelled: false) }
                // A grand and a half is 1,500.
                if said.range(of: "grand", options: .caseInsensitive) != nil {
                    return add(match, Set(Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")).map { ["n:\($0 * 1_000)"] } ?? []), isSpelled: false)
                }
                // The unit of 兩小時半 stands inside, that of 兩個半小時 after.
                let length = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")).flatMap {
                    Length.reading($0, before: written.text.near(from: NSMaxRange(match.range(withName: "a")))
                        .replacingOccurrences(of: "^([個个])半", with: "$1", options: .regularExpression), after: "", japanese: false)
                }
                // 兩分半 is 2:30, 2.5 points or 2.5 分 of land, and none of them 2.5 hours.
                let minutes = said.hasSuffix("分半") ? Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")).map { "l:\($0 * 60)" } : nil
                add(match, Set(["n:" + value] + [length, minutes].compactMap { $0 }), isSpelled: false, unitAt: NSMaxRange(match.range(withName: "a")),
                    needsUnit: index >= Patterns.andAHalf.count)
            }
        }
        // Three quarters of an hour, a quarter mile and half a percent.
        each(Patterns.quarters) { match in
            let top = part(match, "three") != nil ? 3 : 1, value = Decimal(top) / 4
            // Fourth quarter points are no quarter of a point.
            if part(match, "bare") != nil, other.range(of: "(?<![0-9])(?:1/4|0?\\.25(?![0-9]))|¼", options: .regularExpression) == nil { return }
            if part(match, "percent") != nil { return add(match, ["p:\(value)"], isSpelled: false) }
            if hasUnit(value, at: NSMaxRange(match.range)) { return add(match, ["n:\(value)", "f:\(top)/4"], isSpelled: false, needsUnit: true) }
            // Down to a quarter is 1/4 or 25% where the other text says so.
            if part(match, "share") != nil, other.range(of: top == 3 ? "(?<![0-9/.])(?:3/4|75 ?%)|¾" : "(?<![0-9/.])(?:1/4|25 ?%)|¼", options: .regularExpression) != nil {
                add(match, ["f:\(top)/4", "p:\(top * 25)"], isSpelled: false)
            }
        }
        each(Patterns.mixed) { match in
            guard let whole = number(match, "a"), let top = number(match, "top"), let bottom = number(match, "bottom"), top > 0, top < bottom else { return }
            add(match, ["n:\(Decimal(whole) + Decimal(top) / Decimal(bottom))"], isSpelled: false, needsUnit: true)
        }
        // One in four is 25% and 1/4 where the other text says so.
        each(Patterns.outOf) { match in
            guard let a = part(match, "a"), let b = part(match, "b"), let share = percent(a, of: b).first?.dropFirst(2),
                  other.range(of: "(?<![0-9/.])(?:\(a)/\(b)(?![0-9])|\(share) ?(?:%|per ?cent))", options: .regularExpression) != nil else { return }
            add(match, ["f:\(a)/\(b)", "p:\(share)"], isSpelled: false)
        }
        // 120 over 80 is 120/80 where the other text says so.
        each(Patterns.over) { match in
            guard let a = part(match, "a"), let b = part(match, "b"), other.range(of: "(?<![0-9/.])\(a) ?/ ?\(b)(?![0-9/])", options: .regularExpression) != nil else { return }
            add(match, ["f:\(a)/\(b)", "v:\(a)/\(b)"], isSpelled: false)
        }
        each(Patterns.halfPercent) { match in add(match, ["p:0.5"], isSpelled: false) }
        // 二十九塊九 is 29.9, 三十七度二 37.2 and 一米七五 1.75. 三塊五花肉 is no 3.5.
        each(Patterns.withDecimals) { match in
            guard let whole = part(match, "a"), let decimals = part(match, "b") else { return }
            let isCentimetres = part(match, "cm") != nil, rest = written.text.near(from: NSMaxRange(match.range)), said = written.text.substring(with: match.range)
            let isMoney = said.contains { "塊块".contains($0) }, isNamed = isMoney && SpokenUnits.startsWithMoney(rest)
            // 首重一公斤十二 is 12 元 for 1 kg where the other text says so.
            if !isMoney, other.range(of: "(?<![0-9.,])\(whole)\\s*\\p{L}{1,3}\\s*(?:[$¥]\\s*\(decimals)(?![0-9])|\(decimals)\\s*[元塊块])", options: .regularExpression) != nil { return }
            func value(_ decimals: String) -> String? {
                Decimal(string: whole + "." + (isCentimetres && decimals.count == 1 ? "0" : "") + decimals + (part(match, "cent") ?? ""), locale: Locale(identifier: "en_US_POSIX")).map { "\($0)" }
            }
            var values = [value(decimals)].compactMap { $0 }
            // 오십이에요 may be 50 and 이에요.
            let isCopula = decimals.count == 2 && decimals.hasSuffix("2") && rest.range(of: "^(?:에요|고|야|며|었|라|다|니|죠|지)", options: .regularExpression) != nil
            if isCopula, let value = value(String(decimals.dropLast()) + "0") { values.append(value) }
            let isSure = isCentimetres || isCopula || isNamed || part(match, "dime") != nil
                || rest.range(of: style.isJapanese ? Patterns.afterDecimals + "|^分(?![鐘钟間])" : Patterns.afterDecimals, options: .regularExpression) != nil
            // 175 公分
            let isMetres = said.range(of: "米|公尺|미터|メートル", options: .regularExpression) != nil
            let isInCentimetres = isMetres && values.first.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }.map { value in
                other.range(of: "(?<![0-9.,])\(value * 100)\\s*(?:公分|厘米|センチ|센티|cm)", options: .regularExpression) != nil
            } == true
            // 長一米六寬八十公分
            let isBeside = isMetres && rest.range(of: "^[寬宽高長长深厚]", options: .regularExpression) != nil
            guard isSure || isInCentimetres || isBeside || values.contains(where: { otherSays($0, said, before: rest) }) else { return }
            // 六塊七英鎊 are pounds, 六塊七 is 元.
            let isSeconds = said.contains("秒")
            add(match, Set(values.flatMap { ["n:" + $0] + (isSeconds ? ["l:" + $0] : []) }), isSpelled: false, unitAt: NSMaxRange(isNamed ? match.range : match.range(withName: "a")),
                needsUnit: isSeconds || (isBeside && !isSure && !isInCentimetres))
        }
        // Twenty-five dollars and fifty cents
        each(Patterns.dollarsAndCents) { match in
            guard let whole = part(match, "a"), let cents = number(match, "b"),
                  let value = Decimal(string: "\(whole)." + (cents < 10 ? "0" : "") + "\(cents)", locale: Locale(identifier: "en_US_POSIX")) else { return }
            add(match, ["n:\(value)"], isSpelled: false, unitAt: NSMaxRange(match.range(withName: "a")))
        }
        // A dollar fifty, where the other text has $1.50.
        each(Patterns.dollarFifty) { match in
            guard let whole = part(match, "a"), let cents = part(match, "b"), other.range(of: "[$€£] ?\(whole)\\.\(cents)(?![0-9])", options: .regularExpression) != nil,
                  let value = Decimal(string: whole + "." + cents, locale: Locale(identifier: "en_US_POSIX")) else { return }
            add(match, ["n:\(value)"], isSpelled: false, unitAt: NSMaxRange(match.range(withName: "a")))
        }
        each(Patterns.dozen) { match in
            guard let count = part(match, "a").flatMap({ Decimal(string: $0) }) else { return }
            add(match, ["n:\(count * 12)"], isSpelled: count == 1 ? nil : false)
        }
        // 三比二 is 3:2 where the other text writes it so.
        each(Patterns.ratio) { match in
            guard let a = part(match, "a"), let b = part(match, "b"),
                  other.range(of: "(?<![0-9:：])\(a)[:：]\(b)(?![0-9:：])", options: .regularExpression) != nil else { return }
            add(match, ["v:\(a):\(b)"])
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
                let time = readings.first
                // "Sold 5 in the morning" may be five of them.
                if !isClock, part(match, "only")?.contains(" ") == true || part(match, "only")?.lowercased() == "tonight" { readings.insert("n:\(hour)") }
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
                    stated: half != nil ? time : day.map { times(hour, minute, half: $0, elsewhere: nil, isClock: false).first! })
                // 三時 is no 3時間 and no 3日. 三點 may be points, 三點十二 a decimal and 快一點 a bit.
                if bare == nil, half != nil || isClock || !(hour == 1 && result[result.count - 1].isSpelled) {
                    result[result.count - 1].measures.formUnion(["clock"] + (unit.map { "點点".contains($0) } == true ? ["point:\(hour)"] : []))
                }
            }
        }
        each(Patterns.noon) { match in
            add(match, part(match, "midnight") == nil ? ["t:12:00", "T:12:00"] : ["T:0:00", "T:morning 12:00"], isSpelled: false)
        }
        each(Patterns.number) { match in
            let digits = part(match, "n") ?? ""
            // A list's "1." or "2)" is formatting, not an amount.
            guard !isListMarker(match.range, in: written.text) else { return }
            var readings = plain(digits, style: style)
            // 一半 is 50% and 1/2, and 半價 五折.
            let next = written.text.near(from: NSMaxRange(match.range)).first
            if digits == "0.5", written.isSpelled(match.range) { readings.formUnion(["f:1/2", "p:50"] + (next == "價" || next == "价" ? ["z:5"] : [])) }
            if next == "折", let first = digits.first { readings.insert("z:" + (digits.contains(".") ? digits : (digits.count == 2 ? "\(first)." : "") + digits.suffix(1))) }
            // $29.50 is 29.5, and 1.50 公斤 一公斤半. A version is not.
            if digits.range(of: "^[0-9]+\\.[0-9]0$", options: .regularExpression) != nil, let value = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")),
               next.map({ "元塊块円圓m度".contains($0) }) == true || SpokenUnits.follows(written.text.near(from: NSMaxRange(match.range)), japanese: style.isJapanese) || written.text.near(to: match.range.location).last.map({ "$€£¥₩".contains($0) }) == true { readings.insert("n:\(value)") }
            // 三點一二五 is no 3,125, though 3.125 may be.
            if written.hasSpokenPoint(in: match.range) { readings = readings.filter { !$0.hasPrefix("n:") || $0.contains(".") } }
            let isPercent = part(match, "percent") != nil
            // Twenty below is -20 where the other text says so. Two floors below is two floors.
            let isBelow = part(match, "below") != nil || part(match, "bareBelow") != nil && other.range(of: "[-−]" + NSRegularExpression.escapedPattern(for: digits) + "(?![0-9])", options: .regularExpression) != nil
            let below = match.range(withName: "below")
            if below.location != NSNotFound { taken.insert(integersIn: Range(below)!) }
            // 正負五秒 is ±5 秒, which may be said as 五秒上下 too.
            let sign = part(match, "sign"), isEither = sign.map { $0 == "±" || $0.range(of: "^(?:正|プラス|플러스|plus)", options: [.regularExpression, .caseInsensitive]) != nil } == true
            if isEither {
                add(match, readings)
                let either = Set(readings.filter { $0.hasPrefix("n:") }.map { "n:±" + $0.dropFirst(2) })
                result[result.count - 1].readings = sign == "±" ? result[result.count - 1].readings.union(either) : either
                return
            }
            if let sign = sign ?? (isBelow ? "-" : nil) {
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
        result.sort { $0.range.location < $1.range.location }
        let source = text as NSString, hasClock = other.contains(":") || other.contains("：")
        for index in result.indices {
            // A marathon of 3:42, and a timer for a minute and a half at 1:30. In an hour and a half is no 1:30.
            if hasClock, let length = result[index].readings.first(where: { $0.hasPrefix("l:") }).flatMap({ Int($0.dropFirst(2)) }), length > 60, length < 360_000 {
                let times = [(60, 1), (3_600, 60)].filter { length > $0.0 && length % $0.0 != 0 && length % $0.1 == 0 }.map { "\(length / $0.0):" + String(100 + length % $0.0 / $0.1).suffix(2) }
                let after = source.near(from: NSMaxRange(result[index].range)).prefix(16)
                for time in times where other.range(of: "(?<![0-9:：])0?" + time.replacingOccurrences(of: ":", with: "[:：]") + "(?![0-9:：])", options: .regularExpression) != nil
                    && after.range(of: "^[^0-9，。、,.]{0,8}(?:[後后]|以前|之前|later|ago|from now|before|after|뒤|후|전)", options: .regularExpression) == nil {
                    result[index].readings.insert("t:" + time)
                    result[index].measures.insert("clock")
                }
            }
            // From two percent to three and a half, and 3–5%: both are percentages where the other text says so.
            func isShare(_ index: Int) -> Bool { result[index].readings.contains { $0.hasPrefix("p:") } }
            func isWrittenAsShare(_ value: Substring) -> Bool {
                otherDigits().range(of: "(?<![0-9.,])" + value.replacingOccurrences(of: ".", with: "\\.") + " ?(?:[%％趴]|per ?cent|パーセント|퍼센트|프로)|分之 ?" + value + "(?![0-9.])", options: .regularExpression).location != NSNotFound
            }
            // 利率一點七二 is 1.72%.
            if !isShare(index), result[index].quantity == nil, let value = result[index].readings.first(where: { $0.hasPrefix("n:") })?.dropFirst(2),
               source.substring(with: NSRange(location: max(0, result[index].range.location - 24), length: min(24, result[index].range.location))).range(of: Patterns.rate, options: [.regularExpression, .caseInsensitive]) != nil,
               isWrittenAsShare(value) { result[index].readings.insert("p:" + value) }
            guard index > 0, isShare(index - 1) != isShare(index) else { continue }
            let start = NSMaxRange(result[index - 1].range), gap = source.substring(with: NSRange(location: start, length: max(0, result[index].range.location - start)))
            let bare = isShare(index) ? index - 1 : index
            guard result[bare].quantity == nil, let value = result[bare].readings.first(where: { $0.hasPrefix("n:") })?.dropFirst(2),
                  gap.range(of: bare < index ? "^ ?(?:[–—~～〜-]|到|至|to|から|에서) ?$" : "^[^0-9，。、,.]{0,8}(?:到|至|成|to|から|에서) ?(?:about |around |[約约] ?|약 ?)?$", options: .regularExpression) != nil,
                  isWrittenAsShare(value) else { continue }
            result[bare].readings.insert("p:" + value)
        }
        // 兩三天 and 兩到三天: the amounts of one numeral have no word of their own beside them.
        for index in result.indices.dropFirst() where result[index].range == result[index - 1].range {
            (result[index].neighbors, result[index - 1].neighbors) = (nil, nil)
        }
        return result
    }

    /// Digits, and what they can stand for.
    private static func plain(_ digits: String, style: Style) -> Set<String> {
        var readings: Set<String> = digits.allSatisfy(\.isNumber) ? [] : ["v:" + digits]
        if let value = canonical(digits, dotGroups: style.dayFirst != false) { readings.insert((digits.count >= 3 && digits.hasPrefix("0") && !digits.contains(".") ? "s:" : "n:") + value) }
        let parts = digits.split(whereSeparator: { "/.,".contains($0) }).map(String.init)
        guard parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) else { return readings }
        if digits.contains("/") {
            readings.insert("f:\(b == 0 ? digits : "\(a)/\(b)")")
            readings.formUnion(percent("\(a)", of: "\(b)"))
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

    /// 四分之三 is 75%. 三分之一 is no 33%.
    private static func percent(_ top: String, of bottom: String) -> Set<String> {
        guard let a = Int(top), let b = Int(bottom), b > 1, a < b else { return [] }
        // Two IDs in a link can be too long to multiply.
        let (hundredfold, isTooLarge) = a.multipliedReportingOverflow(by: 100)
        return isTooLarge || hundredfold % b != 0 ? [] : ["p:\(hundredfold / b)"]
    }

    private static func monthAndDay(_ a: Int, _ b: Int, dayFirst: Bool?) -> String? {
        guard let dayFirst else { return nil }
        let (month, day) = dayFirst ? (b, a) : (a, b)
        return (1...12).contains(month) && (1...31).contains(day) ? "\(month)-\(day)" : nil
    }

    /// One spelling for a number: 3,000 and 3.000 are 3000. nil when it is no single number.
    private static func canonical(_ text: String, dotGroups: Bool = true) -> String? {
        var digits = text
        if digits.count >= 3, digits.hasPrefix("0"), digits.allSatisfy(\.isNumber) { return digits }
        if digits.range(of: #"^\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil {
            digits = digits.replacingOccurrences(of: ",", with: "")
        } else if digits.range(of: #"^[1-9]\d{0,2}(\.\d{3})+$"#, options: .regularExpression) != nil, dotGroups {
            // 3.000 written with a thousands dot (Spanish, German). 0.125 is none, nor is 1.000 in Chinese, Japanese or Korean.
            digits = digits.replacingOccurrences(of: ".", with: "")
        }
        // A Decimal rounds what is longer.
        if digits.count > 38, digits.allSatisfy(\.isNumber) { return digits }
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

    private enum Magnitude {
        static let letter = try! NSRegularExpression(pattern: "^ ?(?:(K|M|B|[kb](?!\\p{L})|bn|mn)(?![\\p{L}\\p{N}]))")
        static let words = try! NSRegularExpression(pattern: "^[ -]?(?:(thousand|grand(?![ -](?:pianos?|slams?|prix|jury|juries|totals?|finals?|openings?|prizes?|children|kids|parents?|old|plans?))|mil|mille|tausend|ribu)|(millions?|mill[oó]n(?:es)?|milh(?:ão|ões)|milion[ei]|millionen|mio|млн|миллион\\p{L}*|juta)|(billions?|milliards?|milliarden?|miliard[oi]|bilh(?:ão|ões)|mrd|mds?|млрд|миллиард\\p{L}*|miliar))(?!\\p{L})", options: [.caseInsensitive])

        static let counted = "^ ?(?:(?:tokens?|words|users|people)(?!\\p{L})|用[戶户]|字(?![幕元])|トークン|토큰)"

        static func read(_ rest: String, isMoney: Bool) -> (letter: Character?, isNeeded: Bool, length: Int) {
            let ns = rest as NSString, whole = NSRange(location: 0, length: min(ns.length, 16))
            if let match = letter.firstMatch(in: rest, range: whole) {
                // 8K tokens are 8,000, but 4K may be a name.
                let isCount = ns.substring(from: NSMaxRange(match.range)).range(of: counted, options: [.regularExpression, .caseInsensitive]) != nil
                return (ns.substring(with: match.range(at: 1)).uppercased().first, isMoney || isCount, match.range.length)
            }
            if let match = words.firstMatch(in: rest, range: whole) {
                return (Array("KMB")[(1...3).first { match.range(at: $0).location != NSNotFound }! - 1], true, match.range.length)
            }
            return (nil, false, 0)
        }
    }

    /// A length of time: 90 minutes are an hour and a half, two weeks 14 days and 18 months a year and a half.
    /// A month is no number of days.
    private enum Length {
        static let hanHours = "(?:[個个]?(?:小時|小时|鐘頭|钟头)|時間)"
        static let hours = "(?:" + hanHours + "|시간|(?:hours?|hrs?|h)(?!\\p{L}))"
        static let minutes = "(?:分[鐘钟間间]|分(?=半[鐘钟])|분(?!의 ?[0-9일이삼사오육칠팔구십])|(?:minutes?|mins?)(?!\\p{L}))"
        private static let units: [(factor: Int, name: String, pattern: NSRegularExpression)] = [
            (3_600, "", hours), (60, "", minutes), // A 6-second mile, but five second graders and ten second-hand shops.
            (1, "", "(?:秒|초|(?<= )s(?![\\p{L}'’])|(?:seconds|secs?)(?!\\p{L})|second(?!\\p{L}|[ -]?(?:hand|grade|place|half|halves|home|round|floor|class|language|generation|tier|chance|opinion|edition|year|quarter)))"),
            (86_400, "", "(?:天(?![氣气生]|[兩两]夜)|日(?:[間间]|(?=" + afterDays + "))|일(?:간(?!지)|(?=" + afterKoreanDays + "))|days?(?!\\p{L}))"),
            (1_209_600, "", "fortnights?(?!\\p{L})"),
            (604_800, "", "(?:[個个]?(?:禮拜|礼拜|星期)|[週周](?![年末刊])|(?:주[일간]|주(?=" + koreanEnd + "))|(?:weeks?|wks?)(?!\\p{L}))"),
            (1, "months", "(?:[個个ヶケヵカか箇]月|개월|달(?=" + koreanEnd + ")|(?:months?|mos?)(?!\\p{L}))"),
            (12, "months", "(?:年(?![級级度代生次份號号])|년(?![도대생])|(?:years?|yrs?)(?!\\p{L}))"),
            // 十八個月大 is no 18 歲, and 一歲半 is 18 個月.
            (12, "months", "(?:[歲岁歳]|[살세](?=" + koreanEnd + "))"),
            (120, "months", "decades?(?!\\p{L})"), (1_200, "months", "(?:centur(?:y|ies)(?!\\p{L})|[個个]?世[紀纪]|세기)"),
        ].map { ($0, $1, try! NSRegularExpression(pattern: "^[ -]?" + $2, options: [.caseInsensitive])) }

        /// 두 달 and 두 달에, but no 두 달라.
        private static let koreanEnd = "$|[^가-힣]|[에은을의도이만면](?![가-힣])|이?면|이?에요|예요|입니다|동안|안에|까지|부터|만에|씩|정도|이내|이상|마다|뒤|후|전|째|쯤"
        /// What shows that 七日 are seven days, and not the seventh: 七日以内, 七日ほど, 七日之內, 五日遊.
        private static let afterDays = "[後后前內内份]|以[內内上下]|之[內内間间後后]|未[満滿满]|ほど|程度|[くぐ]らい(?!に)|分(?!の?[0-9一二三四五六七八九十])|おき|置き|ごと|あまり|余り|ぶり|振り|連続|続け"
            + "|も?かか|掛か|かけ|遊|游(?!泳)|[の的]?行程|[兩两二三四五六0-9 ]+夜"
        /// 칠 일에 and 칠 일까지 name the day.
        private static let afterKoreanDays = " ?(?:이내|이상|이하|미만|안|뒤|후|전|동안|만에|째|정도|쯤|씩|치|걸|가량|내내|남)|[은을이도]? (?!에)|[은을이도]?(?:[.,!?]|$)"
        private static let beforeDays = make("(?:[為为]期|[歷历][時时]|[連连][續续]|[長长][達达]|至少|最多|最[長长]|整整|[滿满]) ?$"), monthBefore = make("(?:월|달) ?$")
        private static let days = make("^[ -]?(?:[個个]? ?(?:工作|[營营営][業业])[天日]|영업일|(?:business|working) days?(?!\\p{L})|天(?![氣气生])|日(?![本常曜記记光])|일(?=$|[^가-힣]|[은을이도간째씩에의]|까지|부터|만에|마다|예요|입니다|동안|정도|이내|이상)|days?(?!\\p{L}))")
        private static func make(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }
        private static func whole(_ text: String) -> NSRange { NSRange(location: 0, length: (text as NSString).length) }

        /// 三日 is the third or three days, and never three weeks. 한 일 is something done.
        /// How many characters say so; nil where nothing does.
        static func day(_ rest: String, numeral: String) -> Int? {
            let start = String(rest.prefix(16))
            guard let match = days.firstMatch(in: start, range: whole(start)), numeral.range(of: "[한두세네섯곱덟홉열물른흔쉰순든]$", options: .regularExpression) == nil else { return nil }
            return NSMaxRange(match.range)
        }

        /// What `value` says before `rest`.
        static func reading(_ value: Decimal, over bottom: Decimal = 1, before rest: String, after preceding: String, japanese: Bool) -> String? {
            find(value, over: bottom, before: rest, after: preceding, japanese: japanese)?.reading
        }

        /// The same with how many characters of `rest` name the unit.
        static func find(_ value: Decimal, over bottom: Decimal = 1, before rest: String, after preceding: String, japanese: Bool) -> (reading: String, length: Int)? {
            let length = (rest as NSString).length
            guard !value.isNaN, value < SpokenUnits.limit, let rest = SpokenUnits.withoutArticle(rest, after: value / bottom) else { return nil }
            let article = length - (rest as NSString).length
            let range = NSRange(location: 0, length: min(16, (rest as NSString).length)), last = String(preceding.suffix(8))
            // 2026年 is no length, and 다음 달 칠 일 no seven days.
            for unit in units where unit.factor != 12 || value < 1_000 {
                guard let match = unit.pattern.firstMatch(in: rest, range: range) else { continue }
                if rest.drop(while: { $0 == " " }).hasPrefix("일"), monthBefore.firstMatch(in: last, range: whole(last)) != nil { break }
                return ("l:\(value * Decimal(unit.factor) / bottom)" + unit.name, article + NSMaxRange(match.range))
            }
            // 連續七日
            if rest.hasPrefix("日"), beforeDays.firstMatch(in: last, range: whole(last)) != nil { return ("l:\(value * 86_400 / bottom)", article + 1) }
            // 15s is 15 秒, and the 30s may be somebody's age.
            if let unit = rest.range(of: "^ ?s(?![\\p{L}'’])", options: .regularExpression), bottom == 1, value < 20 || !"\(value)".hasSuffix("0") {
                return ("l:\(value)", article + NSRange(unit, in: rest).length)
            }
            if japanese, rest.hasPrefix("才"), value < 100 { return ("l:\(value * 12 / bottom)months", article + 1) }
            // 90分 is a length in Japanese, and may be points in Chinese.
            return japanese && rest.range(of: "^分(?!の[0-9一二三四五六七八九十])", options: .regularExpression) != nil ? ("l:\(value * 60 / bottom)", article + 1) : nil
        }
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

        /// "Tomorrow morning at nine" is 9 a.m.
        private var englishWords: String {
            switch self {
            case .night, .noon: ""
            case .morning: "|morning"
            case .afternoon: "|afternoon"
            case .evening: "|evening|tonight|night"
            }
        }

        init?(_ word: String) {
            if let half = Self.english[word.lowercased().split(separator: " ").joined(separator: " ")] { self = half; return }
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
                let words = (half == .afternoon ? half.words.replacingOccurrences(of: "дня|", with: "") : half.words) + half.englishWords
                return text.range(of: #"(?<![\p{Latin}\p{Cyrillic}])(?:"# + words + ")", options: [.regularExpression, .caseInsensitive]) != nil
            }
            return found.count == 1 ? found[0] : nil
        }

        static let before = "(?<before>(?<![\\p{Latin}\\p{Cyrillic}])(?:" + allCases.map(\.words).joined(separator: "|") + "))"
        static let after = #"(?<after>a\.m\.|p\.m\.|[ap] ?m(?![A-Za-z.])|утра\b|дня\b|вечера\b|ночи\b|in\s+the\s+(?:morning|afternoon|evening)\b|at\s+night\b|tonight\b)"#
        private static let english: [String: HalfOfDay] = [
            "a m": .morning, "p m": .afternoon, "in the morning": .morning, "in the afternoon": .afternoon, "in the evening": .evening, "at night": .evening, "tonight": .evening,
        ]
    }

    // MARK: - Patterns

    private enum Patterns {
        static func make(_ pattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
        static let halves = make(HalfOfDay.before)
        private static let start = "(?<![0-9])(?<![0-9][.,:/])", end = "(?![0-9])(?![.,:/][0-9])"
        private static let decimal = #"[0-9]+(?:\.[0-9]+)?"#
        static let minuteWord = "(?:" + Length.minutes + "|分(?!之))"
        private static let hourUnit = "(?<unit>[點点]|[時时](?![間间候代段期])|시(?!간)|час(?:а|ов)?\\b|o['’]?clock\\b|बजे|बजकर)"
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
        static let phone = make("(?<![0-9-])(?:(?:\\+[0-9]{1,3}|0[0-9]{1,3})(?:[- ][0-9]{2,4}){2,4}|0[0-9]{1,4}[- ][0-9]{6,8}|0[0-9]{1,3}の[0-9]{2,4}の[0-9]{3,4}|[0-9]{1,3}(?:-[0-9]{2,4}){3})(?![0-9-])")
        static let grouped = make("(?<![0-9.,-])\\(?[0-9]{2,6}\\)?(?:[ -]{1,2}[0-9]{2,6}){1,5}(?![0-9-])")
        static let about = "^ ?(?:[幾几餘余]|여(?![가-힣])|(?<! )[+＋](?=$|[\\p{Han}，。、,.]| \\p{Han})|[數数](?=[個个人名日年回件本枚])|多(?=[個个人塊块元年天歲岁次萬万億亿種种家位名張张件條条分小公度頁页]))"
        static let weekdays = [["日曜", "일요일", "sunday"], ["月曜", "월요일", "monday"], ["火曜", "화요일", "tuesday"], ["水曜", "수요일", "wednesday"],
                               ["木曜", "목요일", "thursday"], ["金曜", "금요일", "friday"], ["土曜", "토요일", "saturday"]]
        static let weekday = make("[日月火水木金土]曜日?|[일월화수목금토]요일|\\b(?:sun|mon|tues|wednes|thurs|fri|satur)days?\\b")
        static let fraction = make("(?<b>百|千|(?<![0-9.])[0-9]+)\\s*(?:分之|分の|분의)\\s*(?<a>" + decimal + ")" + end)
        private static let percentWords = "(?:[%％趴]|パーセント|퍼센트|프로(?![가-힣])|(?:per|por|pour)[\\s-]?(?:cent|cents|ciento|cento|cien)\\b)"
        /// 三個半小時, 兩年半, 두 시간 반, two and a half, an hour and a half, 2½. 三天半夜 and 兩塊半價 are none.
        static let andAHalf = halves([
            "[個个]半(?=[小月鐘钟禮礼星])",
            "(?:" + Length.hanHours + "|分(?=半[鐘钟])|[年天塊块度倍歲岁米斤]|公[斤尺里分]|[個个ヶケかカ]月)" + halfAfterUnit,
            // 兩杯半糖 is two cups.
            "[匙杯碗包頁页圈坪畝亩集桶盒箱瓶站局層层顆颗片個个]半(?=$|\\p{P}|[的多左])",
            "(?:시간|년|달|개월|배)" + koreanHalf,
            "(?:(?:hour|minute|day|week|month|year|mile|pound|dollar|point|inch|foot|feet)(?:e?s)?\\s+)?and\\s+a\\s+half(?!\\p{L})(?<percent>\\s*" + percentWords + ")?",
            "½(?<percent>\\s*" + percentWords + ")?",
            "-?1/2(?=\\s+[a-z]" + inches + ")",
        ])
        /// 兩磅半, 이 킬로 반, a cup and a half and two and a quarter, which say nothing beside an amount without a unit.
        static let unitAndAHalf = halves([
            "(?:[磅噸吨升哩呎吋尺寸里克秒碼码]|[厘釐毫千]米|公[噸吨升克頃顷厘釐]|(?:平方|立方)(?:公尺|米)|毫升|[千毫微]克|海[里哩]|英[里哩尺呎寸吋畝亩]|加[侖仑]|[夸品][脫脱]|盎司|量杯|[大小茶湯汤]匙|[大小]勺|[千毫]瓦|克拉|[歲岁歳才])" + halfAfterUnit,
            "分半(?![熟數数價价額额])",
            "(?:キロ|メートル|センチ|ミリ|リットル|グラム|トン|インチ|フィート|マイル|ポンド|オンス|ガロン|カップ|ドル|杯|坪|畳|合|度|歳|才|年|時間|週間|日|[かヶケヵカ箇]月)半(?=$|[\\p{P}\\p{Hiragana}\\s入加足走歩前後])",
            "(?:[킬키]로(?:미터|그램)?|(?:센[티치]|밀리)?미터|센[티치]|리터|그램|근|톤|평|인치|피트|야드|마일|파운드|온스|갤런|쿼트|파인트|달러|도|살|잔|컵|주|스푼|숟갈|큰 ?술|작은 ?술)" + koreanHalf,
            "(?:(?:hour|minute|second|day|week|month|year|decade|century|grand|point|feet|" + SpokenUnits.english.joined(separator: "|") + ")(?:e?s)?\\s+)?and\\s+(?:a\\s+half|1/2|(?<quarter>a\\s+quarter|1/4)|(?<three>3\\s+quarters?|3/4))(?!\\p{L})(?<percent>\\s*" + percentWords + ")?",
            "[¼¾](?<percent>\\s*" + percentWords + ")?",
            "-?(?:(?<quarter>1/4)|(?<three>3/4))(?=\\s+[a-z]" + inches + ")",
        ])
        private static let inches = "|\\s?[\"”″'’′吋英]"
        private static let halfAfterUnit = "半(?![夜價价年天日月小個个公路途數数載载])", koreanHalf = "\\s*반(?=$|[^가-힣]|[이을은에도만])"
        private static func halves(_ patterns: [String]) -> [NSRegularExpression] { patterns.map { make("(?<![0-9.,])(?<a>[0-9]{1,3})\\s*" + $0) } }
        static let unitOr = make("(?<![0-9.,])1[ -](?<unit>[a-z]{2,}) or $")
        static let primes = make("(?<![0-9.,:：])(?<m>[0-9]{1,3}) ?['’′] ?(?<s>[0-9]{1,2}) ?(?:[\"”“″]|''|’’|′′)(?![0-9])")
        static let minutesAndSeconds = make("(?<![0-9.,])(?<m>[0-9]{1,3})\\s*" + minuteWord + "\\s*(?:又|零|and\\s)?\\s*(?<s>[0-9]{1,2})\\s*(?:秒|초|(?:seconds?|secs?)(?!\\p{L}))")
        /// Two and a third cups, 2 1/3 cups and 5 3/8".
        static let mixed = make("(?<![0-9.,/:-])(?<a>[0-9]{1,3})(?:\\s+(?:and\\s+)?|-)(?<top>[0-9]{1,2})/(?<bottom>3|5|6|8|16|32)(?![0-9/])")
        static let outOf = make("(?<![0-9.,/])(?<a>[0-9]{1,2}) (?:in|out of) (?:every )?(?<b>[0-9]{1,3})(?![0-9/]|[.,:][0-9])")
        /// A blood pressure of 120 over 80
        static let over = make("(?<![0-9.,/])(?<a>[0-9]{2,3})\\s*(?:over|[,，、]|の|에)\\s*(?<b>[0-9]{2,3})(?![0-9/]|[.,:][0-9])")
        /// Words for counting the same things: 三遍 is 3 次, 세 번 3회 and 三つ 3個.
        /// What is said without its percent. An exchange rate and a heart rate are none.
        static let rate = "(?:(?<![匯汇頻频心倍速功])率|[濃浓濕湿純纯]度|[體体]脂肪?率?|[電电][量池]|습도|농도|순도|humidity|金利|금리|[확이]률|이율|(?<!exchange |heart |frame |bit |hourly )\\brate)\\s*(?:目前|[現现]在|[從从由剩]|[還还]有|大概|[約约]|只有|才|是|[為为]|到了?|は|が|약|[가이은는]|is|was|at|of|about|around|\\s)*$"
        static let period = make("^(?:[天日年月週周秒分時时小]|day|wee|mon|yea|hou|min|sec|일|주|년|개월|시간|분|초)")
        static let sameCounters = ["次|回|遍|趟|번(?!째)|회(?![사의])", "人|位|名|명|인(?![분치])", "个|つ"].map { make("^(?:\($0))") }
        static let quarterHours = make("(?<![0-9.,])(?:(?<h>[0-9]{1,2})\\s*" + Length.hanHours + "\\s*[又零]?)?\\s*(?<![0-9.,])(?<a>[1-3])\\s*刻[鐘钟](?![頭头])")
        static let quarters = make("(?<![\\p{L}0-9.])(?:(?:(?<share>(?<three>3)|1|a)|another|every)[\\s-]+quarters?|(?<bare>quarter))(?:\\s+(?:of\\s+)?(?:an?\\s+)?(?<percent>per\\s?cent)(?!\\p{L})|(?=[\\s-]|$|\\p{P}))")
        static let halfPercent = make("(?<![0-9.])0\\.5\\s+(?:of\\s+)?an?\\s+per\\s?cent(?!\\p{L})")
        /// 二十九塊九, 三十七度二, 一米七五, 이 미터 오십.
        /// 一度五塊五 is a price for each, and no 1.5 of anything.
        static let withDecimals = make("(?<![0-9.,])(?<a>[0-9]{1,5})(?:(?:[塊块]|(?:[度米秒]|公[尺斤])(?![0-9]{1,2}\\s*[塊块元毛]))|\\s*(?:미터|メートル)\\s*)(?<b>[0-9]{1,2})(?![0-9.,:/]|\\s?[TGM]B?(?![A-Za-z]))"
            + "(?:(?<cm>\\s*(?:公分|厘米|センチ|센티|cm))|(?<dime>[毛角](?![形落度色])(?<cent>[0-9](?![0-9個个斤份杯瓶盒]))?))?")
        static let dollarsAndCents = make("(?<![0-9.,])(?<a>[0-9]{1,7})\\s+(?:dollars?|euros?|pounds?)\\s+(?:and\\s+)?(?<b>[0-9]{1,2})\\s+(?:cents?|pence)\\b")
        static let dollarFifty = make("(?<![0-9.,])(?<a>[0-9]{1,3})\\s+(?:dollars?|bucks?|euros?|pounds?)\\s+(?<b>[1-9][0-9])(?![0-9]|[.,:/][0-9])")
        /// What may follow such an amount. Anything else may begin with the digit: 三塊五花肉, 兩塊一樣的, 三塊三明治.
        static let afterDecimals = "^\\s*(?:$|[\\p{P}\\p{Latin}])|^(?:[的就而吧嗎吗啊呢啦喔哦起不很真太也都還还加]|左右|包[邮郵]|一[個个斤份杯瓶盒張张件碗包袋條条本])|^(?:이고|이에|이야|입니|이며|은 |는 |로 |의 )"
        static let tenths = make("(?<![0-9.,第])(?<a>[0-9](?:\\.[0-9])?)\\s*[成割](?:(?<b>[0-9])(?:分|(?=[的以，。、,.\\s]|$)))?(?![0-9])")
        static let hoursAndForty = make("(?<![0-9.,])(?<h>[0-9]{1,2})\\s*" + Length.hours + "\\s*(?<m>[1-5][0-9])(?![0-9.,:：])")
        static let hoursAndMinutes = make("(?<![0-9.,])(?<h>[0-9]{1,3})\\s*" + Length.hours + "\\s*(?:又|零|and\\s)?\\s*(?<m>[0-9]{1,2})\\s*(?:" + Length.minutes + "|分(?!之)|(?<=h ?[0-9]{1,2} ?)m(?![\\p{L}²³/]))")
        private static func inTwoUnits(_ large: String, _ small: String, _ ratio: Int) -> (NSRegularExpression, Int) {
            (make("(?<![0-9.,])(?<a>[0-9]{1,4})\\s*(?:\(large))\\s*(?:又|零|and\\s)?\\s*(?<b>[0-9]{1,3})(?=\\s*(?:\(small)))"), ratio)
        }
        static let inTwoUnits = [
            inTwoUnits("[年歲岁歳才]|[년살]|years?|yrs?", "[個个ヶケヵカか箇]月|개월|months?|mos?(?!\\p{L})", 12),
            inTwoUnits("天|日間?|일|days?", "[個个]?(?:小時|小时|鐘頭|钟头)|時間|시간|hours?|hrs?(?!\\p{L})", 24),
            inTwoUnits("英?[呎尺]|foot|feet|ft|フィート|피트", "英?[吋寸]|inch|in(?!\\p{L})|インチ|인치", 12),
            inTwoUnits("公里|km|kilomet(?:er|re)s?|キロ(?:メートル)?|킬로(?:미터)?", "公尺|米|m(?!\\p{L})|met(?:er|re)s?|メートル|미터", 1_000),
            inTwoUnits("公斤|kg|kilo(?:gram)?s?|キロ(?:グラム)?|킬로(?:그램)?", "公?克|g(?!\\p{L})|grams?|グラム|그램", 1_000),
            inTwoUnits("磅|pounds?|lbs?", "盎司|ounces?|oz(?!\\p{L})", 16),
        ]
        static let ratio = make("(?<![0-9.,])(?<a>[0-9]{1,3})\\s*(?:比|対|대|to)\\s*(?<b>[0-9]{1,3})(?![0-9.])")
        static let dozen = make("(?<![0-9.,])(?<a>0\\.5|[0-9]{1,3})(?:\\s+(?:a\\s+)?dozen\\b|\\s*(?:打(?!["
            + "0-9一二三四五六七八九十兩两點点開开電电字印球架破斷断倒掃扫算擾扰聽听包折席者擊击數数工卡針针了過过到完出起入造就才便])|ダース|다스))")
        static let noon = make("(?<!\\p{L})(?:noon(?!\\p{L})|정오(?!표)|正午|(?<midnight>midnight(?!\\p{L})|자정))")
        /// "Last quarter to 12" is no time, so a quarter needs a word that stands before one.
        static let spokenClock = make("(?:(?:^|[^\\p{L}\\s]\\s*|\\b(?:a|at|by|around|about|until|till|since|before|after|is|it's|now|from|for|almost|nearly)\\s+)quarter\\s+(?:past|after|(?<to>to|till|before))"
            + "|(?<![\\p{L}-])(?<half>half)\\s+past|(?<![0-9.,:])(?<min>[0-9]{1,2})\\s+(?:minutes\\s+(?:past|after|(?<until>to|before))|past|(?<bareTo>to)))"
            + "\\s+(?<h>[0-9]{1,2})(?![0-9%]|[:.,/][0-9]|\\s*(?:percent|people|million|billion|thousand)\\b)(?:\\s*" + HalfOfDay.after + ")?")
        static let clock = make("(?:" + HalfOfDay.before + "[の的]?\\s*)?" + start + "(?<h>[0-9]{1,2})[:：](?<min>[0-9]{2})(?![0-9:：])(?:\\s*" + HalfOfDay.after + ")?")
        static let hour = make("(?:" + HalfOfDay.before + "[の的]?\\s*)?" + start + "(?<h>[0-9]{1,2})\\s*(?:" + hourUnit
            + "(?:\\s*(?<half>[半반])|\\s*(?<min>[0-9]{1,2})(?<minUnit>\\s*(?:分(?![鐘钟間间]|[之の]\\s*[0-9])|분(?!의\\s*[0-9])|минут[аы]?|मिनट))|(?<=[點点])(?<bare>[0-9]{2})(?![0-9]|\\s*[" + counters + "]))?(?:\\s*"
            + HalfOfDay.after + ")?|" + HalfOfDay.after.replacingOccurrences(of: "<after>", with: "<only>") + ")")
        static let number = make("(?<sign>(?<![A-Za-z0-9])[-−+±]|(?:(?:正|プラス|플러스 ?|plus or |plus/)?(?:負|负|マイナス|마이너스|minus)|零下|氷点下|영하|минус|negative)\\s*)?(?<n>[0-9]+(?:[.,:/][0-9]+)*)"
            + "(?<percent>\\s*(?:[%％趴]|パーセント|퍼센트|프로(?![가-힣])|процент\\p{Cyrillic}*|prozent\\b|persen\\b"
            + "|(?:per|por|pour)[\\s-]?(?:cent|cents|ciento|cento|cien)\\b|٪|(?:بال|في ال)(?:مئة|مائة)|प्रतिशत|फ़?ीसदी|परसेंट|เปอร์เซ็?นต์))?"
            + "(?=(?<below>\\s*(?:°|degrees?)?\\s*(?:[CF]\\b|celsius|fahrenheit)?\\s*below\\s+(?:zero\\b|0(?![0-9]|[.,:][0-9])))|(?<bareBelow>\\s+below\\b)|)")
    }

    // MARK: - One way of writing

    /// The text with every spoken numeral as digits, and where each character came from.
    private struct Written {
        private(set) var text: NSMutableString
        private var origins: [NSRange] = []
        private var spelled = IndexSet(), words = IndexSet(), points = IndexSet(), needingUnit = IndexSet()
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
                if word.needsUnit { needingUnit.insert(integersIn: text.length..<(text.length + length)) }
                text.append(word.digits)
                origins += Array(repeating: word.range, count: length)
                position = NSMaxRange(word.range)
            }
            copy(to: ns.length)
        }

        func isSpelled(_ range: NSRange) -> Bool { spelled.contains(integersIn: Range(range)!) }
        /// Whether what follows an amount is part of the same word: the 日 of 사흘.
        func isInsideWord(_ index: Int) -> Bool { index > 0 && index < origins.count && origins[index].length > 1 && origins[index] == origins[index - 1] }
        func hasSpokenPoint(in range: NSRange) -> Bool { points.intersects(integersIn: Range(range)!) }

        /// Where these characters came from.
        func origin(_ range: NSRange) -> NSRange? {
            guard range.length > 0, range.location >= 0, NSMaxRange(range) <= origins.count else { return nil }
            return NSUnionRange(origins[range.location], origins[NSMaxRange(range) - 1])
        }

        func amount(_ range: NSRange, readings: Set<String>, in source: NSString) -> Amount {
            let first = origins[range.location], last = origins[NSMaxRange(range) - 1]
            let origin = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
            let units = Range(range)!
            // Spelled only where every numeral in it is.
            let digits = unread.contains { $0.range == range } ? Array(units) : units.filter { (0x30...0x39).contains(text.character(at: $0)) }
            let isSpelled = !digits.isEmpty && digits.allSatisfy(spelled.contains)
            var amount = Amount(range: origin, display: source.substring(with: origin), place: origin, readings: readings, isSpelled: isSpelled,
                                isWord: isSpelled && digits.allSatisfy(words.contains), needsUnit: needingUnit.intersects(integersIn: units))
            amount.value = Int(text.substring(with: range))
            if amount.isWord || amount.value.map({ $0 <= 10 }) ?? (text.substring(with: range) == "0.5") {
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
        /// 一個小時 is 1 小時, 三ヶ月 3か月, 다섯 개랑 5개와 and half a mile 0.5 miles.
        private func neighbor(after index: Int) -> String {
            let rest = text.near(from: index)
            // 三人から五人
            if rest.range(of: "^ ?(\\p{L}{1,3}?) ?(?:에서|부터|から|到|至|[–—~～〜-]) ?[0-9][0-9.,]* ?\\1", options: .regularExpression) != nil { return "到到" + counted(at: index) }
            // 三到五公斤 and 3–5 kg
            guard let range = rest.range(of: "^(?: ?(?:[–—~～〜-]|到|至) ?(?=[0-9])|から ?|에서 ?)(?:[0-9][0-9.,]*)?", options: .regularExpression) else { return counted(at: index) }
            return "到" + counted(at: index + NSRange(range, in: rest).length)
        }

        private func counted(at index: Int) -> String {
            var rest = text.near(from: index).drop { $0 == " " || $0 == "-" }
            if let skipped = rest.range(of: "^(?:[個个](?=小時|小时|鐘頭|钟头|月|人|禮拜|礼拜|星期)|[ヶケヵカか箇](?=[月国所年])|an? )", options: .regularExpression) {
                rest = rest[skipped.upperBound...]
            }
            // 세 번째 is the third.
            if rest.hasPrefix("번째") { return "번째" }
            if let counter = rest.range(of: "^" + SpokenNumerals.hangulCounter, options: .regularExpression) { return String(rest[counter]) }
            guard let first = rest.first, first.isLetter else { return "" }
            return ReviewMarks.fold(String(ReviewMarks.containsHanOrKana(String(first)) ? rest.prefix(1) : rest.prefix(while: \.isLetter).prefix(3)))
        }
    }
}

extension NSString {
    /// The text beside a number, which is all that decides what it is. A long dictation holds hundreds of them.
    func near(from index: Int) -> String { substring(with: NSRange(location: index, length: min(64, length - index))) }
    func near(to index: Int) -> String { substring(with: NSRange(location: max(0, index - 64), length: min(64, index))) }
}

private extension NSRegularExpression {
    func matches(_ text: String) -> Bool { firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil }
}
