import XCTest
@testable import GlyvoxCore

/// AD-432: 明天的會議 written as 昨天的會議 holds no number, so nothing else notices it.
final class SpokenDaysTests: XCTestCase {
    private func holds(_ raw: String, _ final: String) -> [DictationFlag] {
        HighRiskFlags.holdingSend(HighRiskFlags.flags(raw: raw, final: final))
    }

    private func checks(_ raw: String, _ final: String) -> [ReviewMark] {
        ReviewMarks.compare(raw: raw, final: final).marks.filter { $0.level == .check }
    }

    private func assertHolds(_ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (raw, final) in cases {
            XCTAssertFalse(holds(raw, final).isEmpty, "\(raw) → \(final)", file: file, line: line)
            XCTAssertFalse(checks(raw, final).isEmpty, "\(raw) → \(final)", file: file, line: line)
        }
    }

    private func assertNothing(_ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (raw, final) in cases {
            XCTAssertEqual(holds(raw, final), [], "\(raw) → \(final)", file: file, line: line)
            XCTAssertEqual(checks(raw, final), [], "\(raw) → \(final)", file: file, line: line)
        }
    }

    func testAnotherDayHoldsTheSendAndIsListedWhole() {
        for (raw, final, said, written) in [
            ("請跟李經理說明天的會議改到下午兩點", "請跟李經理說明昨天的會議改到下午兩點。", "明天", "昨天"),
            ("後天交報告", "明天交報告。", "後天", "明天"), ("大後天出發", "後天出發。", "大後天", "後天"), ("前天寄的", "昨天寄的。", "前天", "昨天"),
            ("今天晚上八點直播", "明天晚上八點直播。", "今天", "明天"), ("我昨晚寄出去了", "我今晚寄出去了。", "昨晚", "今晚"),
            ("下週三要交", "這週三要交。", "下週", "這週"), ("下下週開會", "下週開會。", "下下週", "下週"), ("上禮拜的報告", "這禮拜的報告。", "上禮拜", "這禮拜"),
            ("確認一下下週四的會議", "確認一下這週四的會議。", "下週", "這週"),
            ("上個月的帳單", "下個月的帳單。", "上個月", "下個月"), ("明年再說", "今年再說。", "明年", "今年"), ("前年的營收", "去年的營收。", "前年", "去年"),
            ("下个月交房租", "这个月交房租。", "下个月", "这个月"), ("后天去北京", "明天去北京。", "后天", "明天"),
            ("let's meet tomorrow at noon", "Let's meet today at noon.", "tomorrow", "today"), ("last night i sent it", "Tonight I sent it.", "last night", "Tonight"),
            ("it shipped last week", "It shipped next week.", "last week", "next week"), ("see you next friday", "See you last Friday.", "next friday", "last Friday"),
            ("the day after tomorrow works for me", "Tomorrow works for me.", "the day after tomorrow", "Tomorrow"),
            ("we met the day before yesterday", "We met yesterday.", "the day before yesterday", "yesterday"), ("the launch is next year", "The launch is this year.", "next year", "this year"),
            ("明日の会議に出ます", "昨日の会議に出ます。", "明日", "昨日"), ("あした行きます", "昨日行きます。", "あした", "昨日"), ("来週の火曜に送ります", "今週の火曜に送ります。", "来週", "今週"),
            ("再来週の会議", "来週の会議。", "再来週", "来週"), ("さ来週の会議です", "来週の会議です。", "さ来週", "来週"), ("先月の売上", "今月の売上。", "先月", "今月"),
            ("내일 회의가 있어요", "어제 회의가 있어요.", "내일", "어제"), ("모레 만나요", "내일 만나요.", "모레", "내일"), ("다음 주에 갈게요", "이번 주에 갈게요.", "다음 주", "이번 주"),
            ("올해 끝나요", "내년에 끝나요.", "올해", "내년"),
            ("la reunión es pasado mañana", "La reunión es mañana.", "pasado mañana", "mañana"), ("lo mandé la semana pasada", "Lo mandé la próxima semana.", "semana pasada", "próxima semana"),
            ("nos vemos hoy por la mañana", "Nos vemos mañana por la mañana.", "hoy", "mañana"), ("el año pasado vendimos más", "Este año vendimos más.", "año pasado", "Este año"),
            // One day is right and the other is not.
            ("明天開會後天放假", "明天開會，明天放假。", "後天", "明天"), ("昨天說好明天去", "昨天說好昨天去。", "明天", "昨天"), ("今天早上寄了明天會到", "昨天早上寄了，明天會到。", "今天", "昨天"),
            ("我 tomorrow 會去", "我 today 會去。", "tomorrow", "today"),
        ] {
            XCTAssertEqual(holds(raw, final).map { [$0.kind.rawValue, $0.text] }, [["number", written]], final)
            let found = checks(raw, final)
            XCTAssertEqual(found.count, 1, final)
            XCTAssertEqual(found.first?.reasons, [.number], final)
            // The dictated words go back whole: 明天 and 昨天 share a character.
            XCTAssertTrue(found.first?.original.contains(said) == true && found.first?.proposed.contains(written) == true, "\(final) \(found)")
        }
    }

    func testOneDayInOtherWordsIsNoChange() {
        assertNothing([
            ("明天開會", "明日開會。"), ("下禮拜三交", "下週三交。"), ("下個星期交", "下週交。"), ("上個禮拜五寄的", "上週五寄的。"), ("這個禮拜很忙", "本週很忙。"),
            ("今天晚上見", "今晚見。"), ("昨天晚上沒睡好", "昨晚沒睡好。"), ("明天早上打給我", "明早打給我。"), ("前天晚上", "前晚。"), ("昨天晚上和今天早上", "昨晚和今早。"),
            ("明後天都可以", "明天或後天都可以。"), ("確認一下下週四的會議", "確認一下，下週四的會議。"), ("確認一下週四的會議", "確認一下週四的會議。"),
            ("see you this evening", "See you tonight."), ("i saw him yesterday night", "I saw him last night."), ("friday next week works", "Next Friday works."),
            ("あしたの会議", "明日の会議。"), ("あさって行きます", "明後日行きます。"), ("おととい届きました", "一昨日届きました。"), ("ゆうべ寝ました", "昨夜寝ました。"),
            ("さ来週の会議です", "再来週の会議です。"), ("今日本に来ています", "今、日本に来ています。"),
            ("그저께 왔어요", "그제 왔어요."), ("어젯밤에 갔어요", "어제 밤에 갔어요."), ("저번 주에 갔어요", "지난주에 갔어요."), ("지난해 샀어요", "작년에 샀어요."), ("내일 모레 둘 다 돼요", "내일, 모레 둘 다 돼요."),
            ("nos vemos la semana que viene", "Nos vemos la próxima semana."), ("lo vi ayer en la noche", "Lo vi anoche."), ("el viernes que viene salgo", "Salgo el próximo viernes."),
            ("nos vemos en la mañana de mañana", "Nos vemos mañana por la mañana."),
        ])
        // A translation names new words, never another day.
        for (raw, final) in [("我明天去台北", "I'm going to Taipei tomorrow."), ("上週五寄的", "I sent it last Friday."), ("来週の金曜に送ります", "I'll send it next Friday.")] {
            XCTAssertEqual(SpokenDays.match(raw: raw, final: final).changes, [], final)
        }
        XCTAssertEqual(SpokenDays.match(raw: "我明天去台北", final: "I'll go to Taipei today.").changes.count, 1)
    }

    /// 前年 is two years ago in Chinese and the year before in Japanese.
    func testTheYearBeforeDependsOnTheLanguage() {
        assertNothing([("前年の売上", "昨年の売上。"), ("前年比で見ます", "前年比で見ます。")])
        assertHolds([("前年の売上", "一昨年の売上。"), ("一昨年の売上", "前年の売上。"), ("前年的營收", "去年的營收。")])
        // Only one of the texts has kana, so either may be meant.
        for (raw, final) in [("前年買的", "一昨年買いました。"), ("前年の売上", "去年的營收。")] {
            XCTAssertEqual(SpokenDays.match(raw: raw, final: final).changes, [], final)
        }
    }

    func testLeavingADayOutIsNoChange() {
        assertNothing([
            ("我今天今天有點忙", "我今天有點忙。"), ("明天我們明天再說", "我們明天再說。"), ("那今天的進度是這樣", "進度是這樣。"), ("今天今天我們明天再說", "我們明天再說。"),
            ("今天或明天都行", "明天可以。"), ("週三開會", "下週三開會。"), ("today i mean today we ship and tomorrow we rest", "Today we ship, and tomorrow we rest."),
            // Another unit says something else.
            ("下週開會今天先準備", "下個月開會。"), ("a week from today", "Next week."),
        ])
    }

    func testTheSameCharactersInOtherWordsAreNoDays() {
        assertNothing([
            ("請說明天氣的變化", "請說明天氣的變化。"), ("這說明天氣今天不好", "這說明今天天氣不好。"), ("他以前天天運動", "他以前每天運動。"), ("他以前天天運動今天不動", "他以前每天運動，今天不動。"),
            ("然後天氣變冷了", "然後天氣變冷了。"), ("這是後天的努力不是天生的", "這是後天的努力，不是天生的。"), ("發明天才愛迪生", "發明天才愛迪生。"),
            ("等一下週三再說今天先這樣", "等一下，週三再說。"), ("這個月餅是昨天買的", "這個月餅是昨天買的。"), ("早上週會線上週報", "早上週會，線上週報。"),
            ("日本週刊報導了這件事", "日本週刊報導了這件事。"),
            ("quedamos por la mañana", "Quedamos por la mañana."), ("mañana por la mañana salgo", "Salgo mañana por la mañana."), ("por la mañana trabajo y hoy descanso", "Trabajo por la mañana."),
            ("다음 주제로 넘어가요 이번 주는 여기까지", "다음 주제로 넘어가요."), ("그제야 알았어요 어제는 몰랐어요", "그제야 알았어요."), ("오늘날 사람들은 바빠요 내일은 쉬어요", "요즘 사람들은 바빠요. 내일은 쉬어요."),
        ])
        for text in ["說明天氣", "以前天天", "然後天氣", "發明天才", "這個月餅", "早上週會", "오늘날", "그제야"] {
            XCTAssertEqual(SpokenDays.match(raw: text, final: "").raw.filter(\.isSure), [], text)
        }
        // 說明 may be followed by a day.
        XCTAssertEqual(SpokenDays.match(raw: "說明天的事", final: "").raw.map(\.offset), [1])
    }

    /// The same judgement as for 三點不對四點 (AD-427).
    func testADayTheSpeakerTookBack() {
        assertNothing([
            ("明天不對後天開會", "後天開會。"), ("明天啊不對是後天開會", "後天開會。"), ("這週三不對下週三交", "下週三交。"), ("約明天不對約後天", "約後天。"), ("今天不對明天早上八點", "明天早上八點。"),
            ("let's meet today no wait tomorrow", "Let's meet tomorrow."), ("let's meet today sorry tomorrow", "Let's meet tomorrow."),
            ("it's next week actually next month", "It's next month."), ("今日いや明日行きます", "明日行きます。"), ("明日じゃなくて明後日です", "明後日です。"), ("오늘 아니 내일 가요", "내일 가요."),
            // The time said twice goes once.
            ("明天三點不對後天三點", "後天三點。"), ("明天三點開會不對後天三點開會", "後天三點開會。"),
        ])
        assertHolds([
            ("明天不對後天開會", "明天開會。"), ("明天不對後天開會", "今天開會。"), ("明天不對後天", "明天，不是後天。"), ("昨天不對前天寄的", "昨天寄的。"), ("明天不對後天不要遲到", "後天，要遲到。"),
            ("let's meet today no wait tomorrow", "Let's meet today."), ("let's meet today no wait tomorrow", "Let's meet today, not tomorrow."),
            ("今日いや明日行きます", "今日行きます。"), ("明日じゃなくて明後日です", "明日です。"), ("오늘 아니 내일 가요", "오늘 가요."),
            ("明天三點不對後天三點", "後天四點。"), ("明天三點不對後天三點", "明天三點。"),
        ])
        // Review may still show what the text says it is not.
        XCTAssertEqual(holds("明天不對後天", "後天，不是明天。"), [])
        // Something else changed too, or the speaker says something about both.
        XCTAssertFalse(holds("明天不對後天開會寄給小陳", "後天開會，寄給小林。").isEmpty)
        XCTAssertFalse(holds("明天不對後天才對", "後天才對。").isEmpty)
    }

    /// 今晚八點 is an hour of the day already, so the day before it is no second change.
    func testADayWithItsHourIsListedOnce() {
        XCTAssertEqual(holds("今晚八點開會", "明早八點開會。").count, 1)
        XCTAssertEqual(holds("後天下午三點開會", "明天下午三點開會。").map(\.text), ["明天"])
        XCTAssertEqual(checks("今晚八點開會", "明早八點開會。").map(\.original), ["今晚八點"])
    }

    /// In a text written anew no single change of words holds the day.
    func testADayInARewrittenTextIsListed() {
        let raw = "그 상자는 내일 보내요. 메일로는 못 보내요.", final = "해당 박스는 어제 발송했습니다. 이메일 발송은 불가합니다."
        XCTAssertTrue(checks(raw, final).contains { $0.original.contains("내일") && $0.proposed.contains("어제") }, "\(checks(raw, final))")
    }

    /// `RefinementFidelity` judges an answer by its numbers, and a day must not discard one.
    func testDaysAreNoNumbers() {
        let match = SpokenNumbers.match(raw: "明天的會議", final: "昨天的會議。")
        XCTAssertTrue(match.added.isEmpty && match.missing.isEmpty)
    }

    func testManyDaysAreComparedQuickly() {
        let start = ContinuousClock.now
        let said = String(repeating: "明天開會，後天放假，下週三出差，", count: 200)
        XCTAssertEqual(SpokenDays.match(raw: said, final: said.replacingOccurrences(of: "後天", with: "昨天")).changes.count, 200)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(20))
    }

    /// Not noticed, so that a right answer is never held: update these when a rule reads them.
    func testKnownMisses() {
        for (raw, final) in [
            ("今天送貨明天收款", "明天送貨，今天收款。"), ("明天開會", "1 月 5 日開會。"), ("see you this friday", "See you next Friday."), ("聽日開會", "昨天開會。"),
            ("明天下午開會", "明天上午開會。"),
        ] {
            XCTAssertEqual(SpokenDays.match(raw: raw, final: final).changes, [], final)
        }
    }

    /// Held although it is right, as it is for amounts: what the speaker settled on was said twice, and 才 may say
    /// something about both, as in 三樓不對四樓才對.
    func testKnownNeedlessHolds() {
        XCTAssertEqual(holds("今天不對明天明天早上八點", "明天早上八點。").map(\.kind), [.negation])
        XCTAssertEqual(holds("今天不對明天才有空", "明天才有空。").map(\.kind), [.negation])
    }
}
