import Foundation

/// Words that cleanup writes in another form (AD-387): numbers become digits, "dot" and "at" become
/// signs and fillers go. They take their script with them, so 百分之五十 → 50% looked like a translation.
///
/// Only the transcript is looked at without them, and only while the answer adds no words: 五十元 → "50
/// dollars" is a translation, and in "how many are coming" → 42 the question itself is what went missing.
/// An answer that passes only this way also has to hold the same numbers.
extension RefinementFidelity {
    /// The transcript without what `output` may rightly write in another form.
    static func withoutSpokenForms(_ transcript: String, for output: String) -> String {
        let hasDigit = output.unicodeScalars.contains { $0.properties.generalCategory == .decimalNumber }
        let hasSign = output.contains { "@./\\_-:#+".contains($0) }
        guard addsNoWords(output, to: transcript) else { return transcript }
        var text = replacing(chineseAndJapaneseFillers, in: ChineseScriptConverter.convert(transcript, to: .simplified))
        // 15:30 says the afternoon itself; 3:30 does not.
        if output.range(of: #"(?<![0-9:.])(?:0[0-9]|1[3-9]|2[0-3]):[0-5][0-9](?![0-9:])"#, options: .regularExpression) != nil {
            text = withoutHalvesOfDay(text)
        }
        // Numbers first: the 点 in 三点半 is theirs.
        if hasDigit { text = withoutNumbers(text) }
        if hasSign { text = replacing(spokenSigns, in: text) }
        let words = otherFillers.union(hasSign ? spokenSignWords : [])
        return replacingWords(in: text) { words.contains($0) }
    }

    /// Every number in one text is in the other, in the same order. One that cannot be read counts as different.
    static func hasSameNumbers(_ transcript: String, _ output: String, speechLanguages: [String] = []) -> Bool {
        // えーとさんじゅう: a filler written against a number hides it.
        let numbers = SpokenNumbers.match(raw: replacing(chineseAndJapaneseFillers, in: transcript), final: output, speechLanguages: speechLanguages)
        return numbers.pairs.count == numbers.final.count && numbers.pairs.count == numbers.raw.count && numbers.moved.isEmpty
    }

    /// 今晚 and 明晚 also say the day, which a time of day does not.
    private static func withoutHalvesOfDay(_ text: String) -> String {
        let result = NSMutableString(string: text)
        for (range, _) in SpokenNumbers.halvesOfDay(in: text).reversed() where !"今明昨".contains((text as NSString).substring(with: range).prefix(1)) {
            result.replaceCharacters(in: range, with: " ")
        }
        return result as String
    }

    /// A corrected name replaces a word; a translated unit or month is one more. Characters and words
    /// in other scripts must have been spoken. Web and email addresses are no language's words.
    private static func addsNoWords(_ output: String, to transcript: String) -> Bool {
        func words(_ text: String) -> [String] {
            let text = replacing(numeral, in: ChineseScriptConverter.convert(text, to: .simplified))
            return pieces(text).map { $0.filter { !$0.isNumber } }.filter { !$0.isEmpty }
        }
        func isLatin(_ word: String) -> Bool { ScriptProfile(word).isLatinOnly }
        let heard = words(transcript), produced = words(replacing(japaneseUnit, in: replacing(address, in: output)))
        let spoken = Set(heard)
        return produced.allSatisfy { isLatin($0) || spoken.contains($0) }
            && produced.filter(isLatin).count <= heard.filter(isLatin).count
    }

    /// Without the numbers Chinese, Japanese and Korean write in their own characters.
    static func withoutNumerals(_ text: String) -> String { replacing(numeral, in: text) }

    private static func withoutNumbers(_ text: String) -> String {
        var text = replacing(numeral, in: text)
        for script in ScriptProfile(text).counts.keys {
            guard ![.latin, .han, .kana, .hangul, .other].contains(script), let languages = script.languages else { continue }
            let names = languages.reduce(into: Set<String>()) { $0.formUnion(numberWords($1)) }
            if text.unicodeScalars.contains(where: WritingScript.isUnspacedSoutheastAsian) {
                text = text.replacingOccurrences(of: "\u{200B}", with: "")
                for name in names.sorted(by: { ($0.count, $0) > ($1.count, $1) }) { text = text.replacingOccurrences(of: name, with: " ") }
            } else {
                let known = NumberNames(names)
                // Words come back many times in a long dictation, and the answer is always the same.
                var answers: [String: Bool] = [:]
                text = replacingWords(in: text) { word in
                    if let answer = answers[word] { return answer }
                    let answer = known.includes(word)
                    answers[word] = answer
                    return answer
                }
            }
        }
        return text
    }

    /// The names of numbers, looked up by how they begin (AD-420): comparing each word of a long
    /// dictation with every name took seconds.
    struct NumberNames {
        private let names: Set<String>
        private var longer: [(text: String, count: Int)] = []
        private var byStart: [Unicode.Scalar: [(text: String, count: Int)]] = [:]

        init(_ names: Set<String>) {
            self.names = names
            longer = names.map { ($0, $0.count) }.filter { $0.1 > 3 }
            for name in longer { if let start = Self.start(name.text) { byStart[start, default: []].append(name) } }
        }

        func includes(_ spoken: String) -> Bool {
            // Arabic joins "and the" to the word.
            let word = spoken.replacingOccurrences(of: "^و?ال", with: "", options: .regularExpression)
            if names.contains(word) { return true }
            let length = word.count
            return candidates(for: word).contains { Self.isForm(word, length: length, of: $0.text, count: $0.count) }
        }

        /// Every name `word` may be a form of: those with the same first scalar once decomposed, or all
        /// of them when no name begins with it. That fallback is needed: `commonPrefix` takes a few
        /// different letters for the same one, so ॲक्टोबर is a form of अक्टोबर.
        func candidates(for word: String) -> [(text: String, count: Int)] {
            Self.start(word).flatMap { byStart[$0] } ?? longer
        }

        static func start(_ text: String) -> Unicode.Scalar? {
            text.decomposedStringWithCanonicalMapping.unicodeScalars.first
        }

        /// Case endings differ: тридцать and тридцати. Anything else after a shared start is another
        /// word: стоит is not сто. `length` and `count` are the characters of `word` and `name`.
        private static func isForm(_ word: String, length: Int, of name: String, count: Int) -> Bool {
            let needed = max(3, count - 2)
            // What they share is the start of `word`, so a word shorter than that is no form. Most are.
            guard count > 3, length >= needed else { return false }
            let shared = word.commonPrefix(with: name).count
            return shared >= needed && endings.contains(String(word.dropFirst(shared)))
        }
    }

    private static let endings: Set<String> = [
        "", "а", "у", "е", "и", "ь", "ы", "й", "ю", "ов", "ей", "ью", "ам", "ами", "ах",
        "ый", "ий", "ой", "ая", "ое", "ого", "его", "ому", "ему", "ым", "ом", "ую", "ых",
        "ون", "ين", "ة", "ان",
    ]

    /// The system's own words for numbers and months, and the few it has none for.
    static func numberWords(_ language: String) -> Set<String> {
        let numbers = NumberFormatter(), dates = DateFormatter()
        numbers.numberStyle = .spellOut
        numbers.locale = Locale(identifier: language)
        dates.locale = numbers.locale
        let spelled = (Array(0...100) + [200, 300, 400, 500, 1_000, 2_000, 10_000, 100_000, 1_000_000, 1_000_000_000])
            .compactMap { numbers.string(from: $0 as NSNumber) }
        let names = spelled + (dates.monthSymbols ?? []) + [
            "процент", "відсоток", "точка", "запятая", "целых", "десятых", "час", "часов", "минут", "год", "года", "году",
            "двух", "двум", "двадцатых", "трёх", "трех", "трём", "третьего", "ста", "второго", "первого",
            "بالمئة", "بالمائة", "المئة", "المائة", "فاصلة", "نقطة", "الساعة", "دقيقة", "سنة", "عام",
            "اثنان", "اثنين", "أول", "ثاني", "ثالث", "رابع", "خامس", "سادس", "سابع", "ثامن", "تاسع", "عاشر",
            "प्रतिशत", "फीसदी", "फ़ीसदी", "दशमलव", "बजे", "बजकर", "मिनट", "साल",
            "เปอร์เซ็นต์", "จุด", "นาฬิกา", "นาที", "โมง",
        ]
        return Set(names.flatMap(wordsOf))
    }

    private static func wordsOf(_ text: String) -> [String] {
        text.replacingOccurrences(of: "[\u{AD}\u{200B}]", with: "", options: .regularExpression).lowercased()
            .split { $0.isWhitespace || $0.isPunctuation }.map(String.init)
    }

    /// Replaces whole words, compared without case.
    private static func replacingWords(in text: String, where isRemoved: (String) -> Bool) -> String {
        text.split { $0.isWhitespace || $0.isPunctuation }.map(String.init)
            .filter { !isRemoved($0.lowercased()) }.joined(separator: " ")
    }

    private static func replacing(_ pattern: String, in text: String) -> String {
        text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
    }

    // MARK: - Words

    /// Chinese and Japanese run on without spaces, so their fillers are found inside the text.
    private static let chineseAndJapaneseFillers = alternatives(ReviewMarks.fillers.filter(ReviewMarks.containsHanOrKana))
    private static let otherFillers = ReviewMarks.fillers.filter { !ReviewMarks.containsHanOrKana($0) && !ScriptProfile($0).isLatinOnly }

    private static let spokenSigns = alternatives([
        "小老鼠", "艾特", "点", "反斜线", "斜线", "反斜杠", "斜杠", "底线", "下划线", "横线", "连字号", "减号", "冒号", "井字号", "井号", "加号",
        "アットマーク", "アット", "ドット", "スラッシュ", "ハイフン", "ダッシュ", "アンダーバー", "アンダースコア", "コロン", "シャープ", "プラス", "コム",
    ])
    private static let spokenSignWords: Set<String> = [
        "골뱅이", "앳", "점", "닷", "닷컴", "컴", "슬래시", "하이픈", "대시", "언더바", "콜론", "샵", "플러스",
        "собака", "точка", "слэш", "слеш", "дефис", "тире", "подчёркивание", "подчеркивание", "двоеточие", "плюс", "ком",
        "آت", "نقطة", "شرطة", "سلاش", "كوم",
        "ऐट", "एट", "डॉट", "स्लैश", "डैश", "हाइफ़न", "कॉम",
    ]

    private static func alternatives(_ words: some Sequence<String>) -> String {
        "(?:" + words.sorted { ($0.count, $0) > ($1.count, $1) }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")"
    }

    private static let address = #"(?:https?://)?(?:[a-z0-9._%+-]+@)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:[/:?#][^\s\p{Han}]*)?"#

    /// さんじゅうえん is 30円: the kana and the character are one word.
    private static let japaneseUnit = "(?<=[0-9０-９])[円年月日時分秒度間人個回本歳番枚台]+"

    /// A number with the units written as signs: 百分之五十, 三點半, 十二月二十五號. In kana and Hangul only
    /// a run made of nothing else counts, since their syllables are part of every other word.
    private static let numeral: String = {
        let han = "(?:百分之|[负負])?[〇零一二两兩三四五六七八九十廿卅百千万萬亿億][〇零一二两兩三四五六七八九十廿卅百千万萬亿億点點年月日号號时時分秒半元块塊円度之]*"
        let kana = [
            "ゼロ", "れい", "まる", "いち", "いっ", "に", "さん", "し", "よん", "よ", "ご", "ろく", "ろっ", "なな", "しち", "はち", "はっ",
            "きゅう", "く", "じゅう", "じゅっ", "じっ", "ひゃく", "びゃく", "ぴゃく", "せん", "ぜん", "まん", "おく", "てん", "ぶんの",
            "ついたち", "ふつか", "みっか", "よっか", "いつか", "むいか", "なのか", "ようか", "ここのか", "とおか", "はつか",
            "えん", "ねん", "がつ", "にち", "じ", "ふん", "ぷん", "びょう", "ど", "はん", "パーセント",
            "かん", "にん", "こ", "かい", "ほん", "ぼん", "ぽん", "さい", "ばん", "まい", "だい",
        ]
        let hangul = [
            "영", "공", "제로", "일", "이", "삼", "사", "오", "육", "륙", "유", "칠", "팔", "구", "십", "백", "천", "만", "억", "점", "쩜",
            "하나", "둘", "셋", "넷", "다섯", "여섯", "일곱", "여덟", "아홉", "열", "한", "두", "세", "네",
            "스물", "스무", "서른", "마흔", "쉰", "예순", "일흔", "여든", "아흔", "분의", "반",
            "원", "년", "월", "시", "분", "초", "도", "퍼센트", "프로",
        ]
        return han + #"|(?<![\p{Hiragana}\p{Katakana}ー])"# + alternatives(kana) + #"+(?![\p{Hiragana}\p{Katakana}ー])"#
            + #"|(?<!\p{Hangul})"# + alternatives(hangul) + #"+(?!\p{Hangul})"#
    }()
}
