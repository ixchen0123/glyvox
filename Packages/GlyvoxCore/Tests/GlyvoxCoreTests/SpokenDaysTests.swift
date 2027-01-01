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

    /// AD-428: 来週 and 昼 are read as Japanese where the speech language says so.
    func testDaysWithoutKanaFollowTheSpeechLanguage() {
        func found(_ raw: String, _ final: String, _ languages: [String]) -> (Bool, Bool) {
            (!HighRiskFlags.holdingSend(HighRiskFlags.flags(raw: raw, final: final, speechLanguages: languages)).isEmpty,
             ReviewMarks.compare(raw: raw, final: final, speechLanguages: languages).marks.contains { $0.level == .check })
        }
        for (raw, final) in [("来週会議", "先週会議。"), ("先月売上報告", "今月売上報告。"), ("明日朝出発", "明日夜出発。"), ("前年比較", "来年比較。")] {
            XCTAssertTrue(found(raw, final, ["ja"]) == (true, true), final)
            XCTAssertTrue(found(raw, final, ["zh", "ja"]) == (false, false), final)
        }
        for (raw, final) in [("来週会議", "来週、会議。"), ("明日昼食会", "明日、昼食会。"), ("朝日新聞", "朝日新聞。"), ("三日間出張", "3日間出張。")] {
            XCTAssertTrue(found(raw, final, ["ja"]) == (false, false), final)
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
        // The part of the day changed with it.
        for (raw, final, written) in [("昨晚伺服器掛了", "今早伺服器掛了。", "今早"), ("the power went out last night", "The power went out this morning.", "this morning"), ("anoche se fue la luz", "Esta mañana se fue la luz.", "Esta mañana")] {
            XCTAssertEqual(holds(raw, final).map(\.text), [written])
            XCTAssertEqual(checks(raw, final).count, 1, final)
        }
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

    // MARK: - Parts of the day (AD-437)

    /// 明天下午開會 written as 明天上午開會 names no hour, so no time differs.
    func testAnotherPartOfTheDayHoldsTheSendAndIsListedWhole() {
        for (raw, final, said, written) in [
            ("明天下午開會", "明天上午開會。", "下午", "上午"), ("我早上再把檔案寄給你", "我晚上再把檔案寄給你。", "早上", "晚上"), ("下午記得去接小孩", "晚上記得去接小孩。", "下午", "晚上"),
            ("昨晚寄出去了", "昨早寄出去了。", "昨晚", "昨早"), ("星期五中午一起吃飯", "星期五晚上一起吃飯。", "中午", "晚上"), ("凌晨的飛機", "下午的飛機。", "凌晨", "下午"),
            ("周六上午去医院", "周六下午去医院。", "上午", "下午"), ("白天再打給他", "半夜再打給他。", "白天", "半夜"), ("週五晚聚餐", "週五早聚餐。", "晚", "早"),
            // One is right and the other is not.
            ("上午寄貨下午收款", "上午寄貨，晚上收款。", "下午", "晚上"), ("早上開會下午三點結束", "晚上開會，下午三點結束。", "早上", "晚上"),
            ("早上開會下午三點結束", "下午開會，下午三點結束。", "早上", "下午"),
            ("this morning i sent the contract", "This evening I sent the contract.", "morning", "evening"), ("let's talk tomorrow afternoon", "Let's talk tomorrow morning.", "afternoon", "morning"),
            ("the night shift is short two people", "The morning shift is short two people.", "night", "morning"),
            ("朝の薬を飲みました", "夜の薬を飲みました。", "朝", "夜"), ("明日の午前に伺います", "明日の午後に伺います。", "午前", "午後"), ("今夜電話します", "今朝電話します。", "今夜", "今朝"),
            ("토요일 아침에 만나요", "토요일 저녁에 만나요.", "아침", "저녁"), ("내일 오전에 보내 드릴게요", "내일 오후에 보내 드릴게요.", "오전", "오후"), ("낮에 전화해 주세요", "밤에 전화해 주세요.", "낮", "밤"),
            ("nos vemos el martes por la mañana", "Nos vemos el martes por la noche.", "mañana", "noche"), ("te llamo por la tarde", "Te llamo por la mañana.", "tarde", "mañana"),
            ("a las ocho de la mañana", "A las 8 de la noche.", "mañana", "noche"), ("a las tres de la tarde", "A las 3 de la noche.", "tarde", "noche"),
            ("la farmacia abre al mediodía", "La farmacia abre a medianoche.", "mediodía", "medianoche"),
            ("我 tomorrow morning 會去", "我 tomorrow evening 會去。", "morning", "evening"),
        ] {
            XCTAssertEqual(holds(raw, final).map { [$0.kind.rawValue, $0.text] }, [["number", written]], "\(raw) → \(final)")
            let found = checks(raw, final)
            XCTAssertEqual(found.count, 1, final)
            XCTAssertEqual(found.first?.reasons, [.number], final)
            XCTAssertTrue(found.first?.original.contains(said) == true && found.first?.proposed.contains(written) == true, "\(final) \(found)")
        }
        // A translation names the same part, or another one.
        XCTAssertEqual(SpokenDays.match(raw: "我明天早上去", final: "I'll go tomorrow evening.").changes.map(\.written.unit), [.part])
    }

    /// Some words share their hours with two others that share none: 傍晚 is late 下午 and early 晚上.
    func testOnePartOfTheDayInOtherWordsIsNoChange() {
        assertNothing([
            ("明天早上打給我", "明天上午打給我。"), ("傍晚再聯絡", "晚上再聯絡。"), ("傍晚再聯絡", "下午再聯絡。"), ("半夜被吵醒", "深夜被吵醒。"), ("清晨出門", "早上出門。"), ("夜裡下雨", "半夜下雨。"),
            ("中午過後再說", "下午再說。"), ("中午以前給你", "上午給你。"), ("週五晚聚餐", "週五晚上聚餐。"), ("早晚各量一次", "早上和晚上各量一次。"), ("我中午呃我早晚各量一次", "我早上和晚上各量一次。"), ("白天很熱晚上很冷", "日間很熱，夜間很冷。"), ("從黑夜到白天", "從夜晚到白天。"),
            ("see you this evening", "See you tonight."), ("i'll call at night", "I'll call in the evening."),
            ("夕方に電話します", "晩に電話します。"), ("今晩行きます", "今夜行きます。"), ("お昼過ぎに行きます", "午後に行きます。"), ("早朝に出ます", "朝に出ます。"),
            ("오늘 밤에 봐요", "오늘 저녁에 봐요."), ("아침에 보냈어요", "오전에 보냈어요."), ("te veo hoy en la noche", "Te veo esta noche."),
        ])
        for (raw, final) in [("我明天早上去", "I'll go tomorrow morning."), ("晚上再說", "Let's talk about it tonight."), ("te llamo por la tarde", "I'll call you in the afternoon."), ("午後に連絡します", "下午聯絡。")] {
            XCTAssertEqual(SpokenDays.match(raw: raw, final: final).changes, [], final)
        }
    }

    /// 晚上兩點 and 凌晨兩點 are one time. Beside an hour the hours decide, and the change is listed once.
    func testThePartBesideAnHourBelongsToTheHour() {
        assertNothing([
            ("晚上兩點才睡", "凌晨兩點才睡。"), ("中午一點開會", "下午一點開會。"), ("晚上大概兩點才睡", "凌晨兩點左右才睡。"), ("下午三點開會", "15:00 開會。"), ("早上九點到下午五點", "9:00 到 17:00。"),
            ("저녁 일곱 시에 봐요", "오후 7시에 봐요."), ("a las ocho de la tarde", "A las 8 de la noche."), ("a las dos de la mañana", "A las 2 de la madrugada."),
        ])
        XCTAssertEqual(holds("早上八點開會", "晚上八點開會。").count, 1)
        XCTAssertEqual(checks("早上八點開會", "晚上八點開會。").count, 1)
    }

    func testLeavingAPartOutOrMovingItIsNoChange() {
        assertNothing([
            ("早上早上我會先到", "早上我會先到。"), ("我早上已經寄了", "我已經寄了。"), ("今天晚上呃就是晚上要討論", "今天晚上要討論。"), ("晚上我再跟你說早上的事", "早上的事，我晚上再跟你說。"),
            ("in the morning i'll send it and review it at night", "I'll review it at night and send it in the morning."),
        ])
    }

    func testTheSameCharactersInOtherWordsAreNoParts() {
        assertNothing([
            ("你太晚上床了早上起不來", "你太晚睡了，早上起不來。"), ("他放下午餐就走了晚上才回來", "他放下午餐就走，晚上才回來。"), ("馬上午休了晚上再說", "馬上要午休了，晚上再說。"), ("提早上線晚上慶祝", "提前上線，晚上慶祝。"),
            ("llego tarde mañana", "Mañana llego tarde."), ("más tarde te llamo por la noche", "Te llamo luego por la noche."), ("朝日新聞を夜に読みました", "夜に朝日新聞を読みました。"),
            ("가격이 낮은 편이에요 밤에 봤어요", "밤에 봤는데 가격이 낮은 편이에요."), ("mañana salgo", "Salgo mañana."),
        ])
        for text in ["太晚上床", "放下午餐", "馬上午休", "提早上線", "其中午餐", "那晚點說", "那晚餐呢", "那早就好了", "最後晚了三天", "聰明早知", "白天鵝", "早晚", "週五晚餐", "週六早午餐", "三日間", "早上がり", "3日間の予定", "一晩中", "朝日新聞", "晩年", "낮은", "밤나무", "llego tarde", "mañana"] {
            XCTAssertEqual(SpokenDays.match(raw: text, final: "").parts.raw.filter(\.isSure), [], text)
        }
    }

    /// As for 明天不對後天.
    func testAPartTheSpeakerTookBack() {
        assertNothing([
            ("早上不對下午開會", "下午開會。"), ("明天早上不對明天下午去", "明天下午去。"), ("今晚不對今早寄的", "今早寄的。"),
            ("let's meet in the morning no wait in the afternoon", "Let's meet in the afternoon."), ("午前じゃなくて午後です", "午後です。"), ("오전 아니 오후에 가요", "오후에 가요."),
        ])
        assertHolds([
            ("早上不對下午開會", "早上開會。"), ("早上不對下午開會", "晚上開會。"), ("早上不對下午", "早上，不是下午。"),
            ("let's meet in the morning no wait in the afternoon", "Let's meet in the morning."), ("午前じゃなくて午後です", "午前です。"), ("오전 아니 오후에 가요", "오전에 가요."),
        ])
    }

    /// `RefinementFidelity` judges an answer by its numbers, and a part of the day must not discard one.
    func testPartsAreNoNumbers() {
        let match = SpokenNumbers.match(raw: "早上開會", final: "晚上開會。")
        XCTAssertTrue(match.added.isEmpty && match.missing.isEmpty)
    }

    func testManyPartsAreComparedQuickly() {
        let start = ContinuousClock.now
        let said = String(repeating: "早上開會，下午放假，晚上出差，", count: 200)
        XCTAssertEqual(SpokenDays.match(raw: said, final: said.replacingOccurrences(of: "下午", with: "半夜")).changes.count, 200)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(20))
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
            ("早上送貨晚上收款", "晚上送貨，早上收款。"), ("中午開會", "午餐時間開會。"), ("聽朝開會", "今晚開會。"),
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
