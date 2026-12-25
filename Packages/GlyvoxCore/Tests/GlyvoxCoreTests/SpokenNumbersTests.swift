import XCTest
@testable import GlyvoxCore

/// AD-388: a number written another way is the same number, and a different number is always marked. Both the
/// flags that hold an automatic send and the marks in review before pasting have to agree on every line.
final class SpokenNumbersTests: XCTestCase {
    private func assertSame(_ cases: [(String, String)], line: UInt = #line) {
        for (raw, final) in cases {
            XCTAssertFalse(isFlagged(raw, final), "\(raw) → \(final)", line: line)
            XCTAssertFalse(isMarked(raw, final), "\(raw) → \(final)", line: line)
        }
    }

    private func assertDifferent(_ cases: [(String, String)], line: UInt = #line) {
        for (raw, final) in cases {
            XCTAssertTrue(isFlagged(raw, final), "\(raw) → \(final)", line: line)
            XCTAssertTrue(isMarked(raw, final), "\(raw) → \(final)", line: line)
        }
    }

    private func isFlagged(_ raw: String, _ final: String) -> Bool {
        HighRiskFlags.holdingSend(HighRiskFlags.flags(raw: raw, final: final)).contains { $0.kind == .number }
    }

    private func isMarked(_ raw: String, _ final: String) -> Bool {
        ReviewMarks.compare(raw: raw, final: final).marks.contains { $0.level == .check && $0.reasons.contains(.number) }
    }

    func testAmountsAndPercentages() {
        assertSame([
            ("折扣是百分之五十", "折扣是 50%。"), ("成長了百分之三點五", "成長了 3.5%。"), ("五十パーセント", "50%"), ("ごじゅっパーセント", "50%"),
            ("오십 퍼센트", "50%"), ("пятьдесят процентов", "50%"), ("fifty percent", "50%"),
            ("三分之二的人", "2/3 的人"), ("三分の一", "1/3"), ("삼분의 일", "1/3"), ("одна треть", "1/3"),
            ("一萬兩千三百元", "12,300 元"), ("兩萬五", "25,000"), ("一百零五塊", "105 塊"), ("三百萬", "300 萬"), ("三百萬", "3 百萬"), ("開了三個半小時", "開了 3.5 小時"), ("三萬五千", "3.5萬"), ("負五度", "-5 度"), ("零下五度", "-5 度"),
            ("さんじゅう", "30"), ("にじゅうごにち", "25日"), ("二万五千円", "25,000円"), ("삼십 분", "30분"), ("스물다섯 명", "25명"), ("삼만 오천 원", "35,000원"),
            ("тридцать пять", "35"), ("пять тысяч рублей", "5000 рублей"), ("три целых пять десятых", "3,5"),
            ("خمسة وعشرين يوما", "25 يوما"), ("पच्चीस लोग", "25 लोग"), ("vinte e um euros", "21 euros"), ("五百美元", "$500"), ("三公斤", "3 kg"), ("五美元", "$5"), ("版本三點一零", "版本 3.10"), ("零九一二三四五六七八", "0912-345-678"), ("공일공 일이삼사 오육칠팔", "010-1234-5678"),
        ])
        assertDifferent([
            ("百分之五十", "80%"), ("五十パーセント", "80%"), ("오십 퍼센트", "15%"), ("пятьдесят процентов", "15%"),
            ("三分之一", "1/4"), ("一萬兩千三百元", "1,230 元"), ("さんじゅう", "40"), ("삼십", "20"), ("тридцать пять", "30"), ("負五度", "5 度"),
            ("3.5 公斤", "35 公斤"), ("三公斤", "5 kg"), ("三小時", "3 天"), ("三百萬", "300"), ("三百萬", "30 萬"), ("開了三個半小時", "開了 3 小時"), ("我們一起買蘋果", "我們買 1 kg 蘋果"), ("版本三點一零", "版本 3.1"), ("版本 3.10", "版本 3.1"), ("خمسة وعشرين", "35"), ("ثلاثة عشر", "3"), ("दो सौ", "100"), ("dix-sept", "7"), ("あと百一人", "あと100人"), ("fifteen seconds", "fifty seconds"),
        ])
    }

    func testAPercentageIsNoPlainNumber() {
        assertDifferent([("百分之五十", "50"), ("50%", "50"), ("五十パーセント", "50"), ("오십 퍼센트", "50"),
                         ("пятьдесят процентов", "50"), ("fifty percent", "50")])
    }

    /// "Por ciento" holds a word that is 100 elsewhere. Spanish, French and German also put a space before
    /// the sign, often one that does not break.
    func testPercentagesInEveryLanguage() {
        assertSame([
            ("cincuenta por ciento", "50 %"), ("cincuenta por ciento", "50\u{A0}%"), ("cincuenta por ciento", "50\u{202F}%"), ("cincuenta por ciento", "50%"),
            ("50 por ciento", "50 %"), ("cien por ciento", "100 %"), ("dos coma cinco por ciento", "2,5 %"),
            ("cinquante pour cent", "50\u{A0}%"), ("50 pour cent", "50 %"), ("cent pour cent", "100 %"), ("cinquanta per cento", "50%"), ("sei per cento", "6%"),
            ("cinquenta por cento", "50%"), ("um por cento", "1%"), ("fifty per cent", "50%"), ("50 per cent", "50%"), ("fünfzig Prozent", "50 %"),
            ("elf Prozent", "11 %"), ("lima puluh persen", "50%"), ("пятьдесят процентов", "50 %"), ("خمسون بالمئة", "50%"), ("إثنان وعشرون في المئة", "22%"),
            ("पचास प्रतिशत", "50%"), ("ห้าสิบเปอร์เซ็นต์", "50%"),
        ])
        assertDifferent([
            ("cincuenta por ciento", "80 %"), ("cincuenta por ciento", "50"), ("50 por ciento", "50"), ("cinquante pour cent", "15 %"), ("cinquante pour cent", "50"),
            ("cinquanta per cento", "80%"), ("50 per cento", "50"), ("cinquenta por cento", "80%"), ("cinquenta por cento", "50"), ("fifty per cent", "15%"),
            ("fifty per cent", "50"), ("fünfzig Prozent", "15 %"), ("fünfzig Prozent", "50"), ("lima puluh persen", "80%"), ("lima puluh persen", "50"),
            ("пятьдесят процентов", "80 %"), ("خمسون بالمئة", "80%"), ("إثنان وعشرون بالمئة", "20%"), ("पचास प्रतिशत", "80%"), ("ห้าสิบเปอร์เซ็นต์", "80%"),
        ])
        // The same words are 100 where no percentage is meant.
        assertSame([("cien euros", "100 euros"), ("ciento veinte euros", "120 euros"), ("cent euros", "100 euros"), ("pour cent euros", "pour 100 euros"),
                    ("cento euro", "100 euro"), ("por ciento veinte euros", "por 120 euros"), ("cem euros", "100 euros")])
        assertDifferent([("cien euros", "10 euros"), ("cent euros", "1000 euros"), ("cento euro", "10 euro")])
    }

    func testAMissingDigitIsAlwaysFound() {
        assertDifferent([("零九一二三四五六七八", "091234567"), ("零九一二三四五六七八", "912345678"), ("三千五百", "350"), ("一萬兩千三百元", "123,000 元"),
                         ("さんじゅう", "3"), ("三千五百円", "3,050円"), ("삼십", "3"), ("삼만 오천 원", "3,500원"), ("пять тысяч рублей", "500 рублей")])
    }

    func testTimesKeepTheirMinutesAndHalfOfTheDay() {
        assertSame([
            ("三點半開會", "3:30 開會。"), ("下午三點半開會", "15:30 開會。"), ("下午三點半開會", "3:30 PM 開會。"), ("下午三點開會", "3 PM開會。"), ("三點十五分出發", "3:15 出發"), ("十點零五", "10:05"),
            ("早上八點到下午五點", "08:00–17:00"), ("下午三到五點", "下午 3–5 點"), ("凌晨十二點半", "00:30"),
            ("さんじはんに", "3:30に"), ("午後三時半", "15:30"), ("午後三時半", "午后三时半"), ("ごごさんじ", "15:00"),
            ("회의는 세 시 반에 시작해요", "회의는 3시 30분에 시작해요."), ("오후 세 시 반", "15:30"), ("さんじさんじゅっぷん", "3:30"), ("しちじ", "7:00"), ("तीन बजकर तीस मिनट", "3:30"),
            ("в три тридцать", "в 3:30"), ("в три часа дня", "в 15:00"), ("three thirty", "3:30"),
        ])
        // Half an hour, an hour, and morning for afternoon.
        assertDifferent([
            ("三點半開會", "3:00 開會"), ("三點半開會", "三點開會"), ("三點開會", "3:30 開會"), ("さんじはん", "3:00"), ("회의는 세 시 반에", "회의는 3시에"),
            ("в три тридцать", "в 3:00"), ("three thirty", "3:00"), ("三點半開會", "4:30 開會"), ("下午三點", "13:00"),
            ("下午三點半", "上午 3:30"), ("下午三點半", "3:30 AM"), ("下午三點半", "03:30"), ("下午的會議三點開始", "上午的會議三點開始"),
            ("ごごさんじ", "午前3時"), ("오후 세 시", "오전 3시"), ("в три часа дня", "в 3 часа ночи"), ("3:30 PM", "3:30 AM"),
        ])
    }

    func testDatesKeepMonthAndDayApart() {
        assertSame([
            ("會議改到十二月二十五號", "會議改到 12/25。"), ("二零二六年十二月二十五號", "2026/12/25"), ("二零二六年十二月二十五日", "2026-12-25"),
            ("十二月二十五日に", "12/25に"), ("십이월 이십오일", "12/25"), ("이월 이십일에", "2월 20일에"), ("이천이십육년 십이월 이십오일", "2026년 12월 25일"),
            ("にせんにじゅうろくねんじゅうにがつにじゅうごにち", "2026/12/25"),
            ("الخامس والعشرون من ديسمبر ألفين وستة وعشرين", "2026/12/25"), ("पच्चीस दिसंबर दो हज़ार छब्बीस", "25/12/2026"),
            ("двадцать пятое декабря", "25 декабря"), ("двадцать пятое декабря", "25.12"),
        ])
        assertDifferent([
            ("十二月五號", "5/12"), ("三月五號", "5/3"), ("三月五號", "5月3日"), ("12/5", "5/12"), ("삼월 오일", "5/3"), ("이월 이십일에", "2월 21일에"), ("пятое марта", "3 мая"),
            ("十二月二十五號", "12/26"), ("二零二六年十二月二十五號", "2025/12/25"), ("십이월 이십오일", "12월 15일"), ("двадцать пятое декабря", "26 декабря"),
        ])
    }

    /// Numerals inside other words are no amounts, and nothing here may call for a check.
    func testWordsThatOnlyLookLikeNumbers() {
        assertSame([
            ("萬一下雨我們一起去", "萬一下雨，我們一起去。"), ("我十分喜歡這個", "我十分喜歡這個。"), ("我看了一下，一直被拒絕", "我看了，一直被拒絕。"),
            ("いちど見てください", "一度見てください。"), ("さんせいです", "賛成です。"), ("이 사람이 이 일을 했어요", "이 사람이 이 일을 했어요."),
            ("семья приехала в пятницу", "Семья приехала в пятницу."), ("четверть часа", "четверть часа"), ("i am at three", "I am at 3."),
        ])
    }

    /// Kana that only begins like a number is given up at once, however long it is.
    func testALongRunOfKanaIsReadQuickly() {
        let start = ContinuousClock.now
        for syllables in ["さん", "にじゅう", "さんじ", "せん", "にん", "にまん"] {
            XCTAssertTrue(SpokenNumbers.amounts(in: String(repeating: syllables, count: 300) + "ねこ").isEmpty, syllables)
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(20))
    }

    /// 三四千 is two amounts, however they are written, and stays flagged when either changes.
    /// 一到五百 starts at 1, so 一到兩百塊 → 100 到 200 塊 is flagged too, though it may be what was meant.
    func testTwoAmountsInOneNumeral() {
        assertSame([
            ("三四千塊", "三、四千塊"), ("三四千塊", "3、4千塊"), ("三四千塊", "3-4 千塊"), ("三四千塊", "3,000 到 4,000 塊"), ("大概三四千塊", "大概 3000到4000 塊"), ("大概三四千塊", "大概 3,000–4,000 塊"),
            ("大概三千到四千塊", "大概三四千塊"), ("兩三百元", "200~300 元"), ("四五十個人", "40 到 50 個人"), ("一百三四十個人", "130 到 140 個人"), ("二十五六歲", "25、26 歲"),
            ("三四千塊跟五六千塊", "三、四千塊和 5000~6000 塊"), ("下午三點四五十分到", "下午3點40、50分到"), ("從一到二十", "從 1 到 20"),
            ("一、二十個人要來 二、三十個便當", "一、20 個人要來 二、30 個便當"),
            ("三四千円です", "三、四千円です。"), ("삼사천 원 정도", "3000~4000원 정도"), ("이삼십 명", "20~30명"), ("ราคาสามสี่พันบาท", "ราคา 3000-4000 บาท"),
        ])
        assertDifferent([
            ("大概三四千塊", "大概五六千塊"), ("預算三四萬", "預算四五萬"), ("二三十人", "三四十人"), ("十五六個人", "十六七個人"), ("兩三百塊", "三四百塊"), ("兩三百元", "三四百元"), ("一百三四十個人", "一百五六十個人"), ("三四千塊", "三、五千塊"),
            ("一到二十", "10 到 20"), ("編號一到五百", "編號 100 到 500"), ("二到三十歲", "20 到 30 歲"), ("一から二十まで", "10から20まで"),
            ("大概三四千塊", "大概四千塊"), ("三四千塊", "三千塊"), ("大概三四千塊", "大概 3400 塊"), ("下午三點四五十分到", "下午四點四五十分到"),
            ("三四千円です", "五六千円です"), ("삼사천 원 정도", "오육천 원 정도"), ("삼사천 원 정도", "3000원 정도"), ("이삼십 명", "사오십 명"),
            ("ราคาสามสี่พันบาท", "ราคาห้าหกพันบาท"), ("ราคาสามสี่พันบาท", "ราคา 4000 บาท"),
        ])
    }

    /// The unit after a decimal counts: 一點五萬 is 15,000.
    func testDecimalsWithAUnit() {
        assertSame([
            ("一點五萬塊", "1.5 萬塊"), ("一點五萬塊", "15,000 塊"), ("一點二億元", "1.2 億元"), ("三點二億元", "3.2億元"), ("兩點五百萬", "2.5百萬"), ("預算一萬億", "預算 1 萬億"),
            ("預算一千萬", "預算 1,000萬"), ("三千五百萬", "3,500萬"), ("圓周率三點一四一", "圓周率 3.141"), ("下午三點五十分開會", "下午 3:50 開會"),
        ])
        assertDifferent([
            ("一點五萬塊", "1.5 塊"), ("一點五萬塊", "一點五億塊"), ("兩點五百萬", "2.5 萬"), ("三點五十萬人", "三點六十萬人"), ("三點二億元", "三點二萬元"), ("預算 1,000萬", "預算 1,000億"), ("預算一萬億", "預算一萬"),
            ("長度三點一八二公分", "長度 3182 公分"), ("長度三點一八二公分", "長度三一八二公分"),
        ])
    }

    /// What cannot be read is only equal to itself: an approximate amount is not an exact one, and another one is a change.
    func testAmountsThatCannotBeReadStayMarked() {
        assertDifferent([
            ("幾十個人", "50 個人"), ("好幾百塊", "500 塊"), ("สามสิบ", "40"), ("ثلاثة آلاف", "3"),
            ("張三兩千李四三千", "張三三千李四兩千"), ("三兩千塊", "三三千塊"), ("三千四千五千", "三千五千四千"), ("幾千塊", "幾萬塊"), ("有數千人", "有數萬人"), ("1,000 個人", "數千個人"),
            ("さんよんせんえん", "ごろくせんえん"), ("さんよんせんえん", "5000円"), ("数千円です", "数万円です"), ("삼백이천 원", "삼백오천 원"),
            ("ราคาสามสี่ห้าพันบาท", "ราคาหกเจ็ดแปดพันบาท"), ("ألفين وكذا وعشرين ريال", "ألفين وكذا وثلاثين ريال"),
            ("trenta o quaranta euro", "cinquanta o sessanta euro"), ("thirty or forty dollars", "fifty or sixty dollars"), ("treinta o cuarenta euros", "cincuenta o sesenta euros"),
            ("trente ou quarante euros", "cinquante ou soixante euros"), ("dreißig oder vierzig Euro", "fünfzig oder sechzig Euro"), ("trinta ou quarenta euros", "cinquenta ou sessenta euros"),
            ("tiga empat ribu orang", "lima enam ribu orang"), ("три-четыре тысячи рублей", "пять-шесть тысяч рублей"), ("तीन चार हज़ार रुपये", "पाँच छह हज़ार रुपये"),
        ])
        assertSame([
            ("張三兩千李四三千", "張三兩千，李四三千。"), ("三兩千塊", "三两千塊。"), ("幾千塊", "幾千塊。"), ("好幾百塊", "好幾百塊。"), ("數千個人", "幾千個人"), ("有数百塊", "有數百塊。"),
            ("人數百分之五十", "人數 50%"), ("人數十個", "人數 10 個"), ("次數千萬不要太多", "次數千萬不要太多。"), ("千萬不要去", "千萬不要去。"), ("一五一十地說", "一五一十地說。"),
            ("さんよんせんえんです", "さんよんせんえんです。"), ("천천히 천천히 가세요", "천천히 가세요."), ("사과를 사오십시요", "사과를 사오십시오."),
        ])
    }

    /// AD-398: a small spelled numeral that goes or comes is often no amount. One that stands where another stood is a change.
    func testANumeralThatTookThePlaceOfAnother() {
        assertDifferent([
            ("打八折", "打九折"), ("五成的人", "六成的人"), ("二樓", "三樓"), ("第三章", "第四章"), ("第一名", "第二名"), ("兩公尺", "三公尺"),
            ("星期三", "星期四"), ("禮拜二", "週三"), ("半夜一點", "下午一點"), ("three units", "four units"), ("三階", "四階"), ("세 시", "네 시"),
        ])
        assertSame([
            ("八成是他", "很可能是他"), ("打八折不是打九折", "打九折"), ("二樓不對三樓", "三樓"), ("三樓三樓的廁所", "三樓的廁所"), ("第一次來", "第 1 次來"),
            ("星期一到星期五", "週一到週五"), ("下星期一", "下週一"), ("我們一起去試一下", "我們去試試。"), ("萬一下雨就算了", "如果下雨就算了。"), ("他三心二意", "他猶豫不決"),
            ("three people said yes two said no", "Three said yes and two said no."), ("一つ目", "1つ目"), ("三階じゃなくて四階", "四階"), ("세 시 아니 네 시", "네 시"),
        ])
    }

    /// 三五天 is three to five days, not 35, and 三五折 is 35 折.
    func testTwoDigitsSideBySideAreTwoAmounts() {
        assertDifferent([("三五天", "35 天"), ("一兩天", "12 天"), ("兩三個", "23 個"), ("二三日", "23日")])
        assertSame([("兩三天", "2 到 3 天"), ("七八月", "7、8 月"), ("三五好友", "三五好友。"), ("八九年次", "89 年次"), ("打三五折", "打 35 折"), ("二、三日", "2〜3日")])
    }

    func testThousandsMillionsAndBillions() {
        assertDifferent([("$3.5M", "$3.5B"), ("three point five billion", "$3.5M"), ("3 million users", "3 billion users"), ("$3.5M", "$3.5")])
        assertSame([("three point five million dollars", "$3.5 million"), ("五 MB 的檔案", "5 MB 的檔案"), ("4K 螢幕", "4K 螢幕。"), ("跑了 10k", "跑了 10 公里")])
    }

    /// 二十幾 and 二十多 are the same, but not 20.
    func testAboutIsNotExactly() {
        assertDifferent([("二十幾個", "20 個"), ("一百多塊", "100 塊"), ("二十数人", "20人"), ("이십여 명", "20명")])
        assertSame([("二十幾歲", "20 多歲"), ("一千多字", "1,000 多字"), ("三個多肉植物", "3 個多肉植物"), ("이십여 명", "20여 명")])
    }

    func testHalfAnAmount() {
        assertDifferent([("半年", "一年"), ("半天", "三天")])
        assertSame([("等了半天", "等了很久"), ("上半年", "上半年。"), ("三點半", "3:30"), ("半個小時", "半小時")])
    }

    /// Leaving a weekday out is no change of it, another one is.
    func testWeekdays() {
        assertDifferent([("星期日", "星期一"), ("星期天三點", "週日四點"), ("水曜日", "木曜日"), ("수요일", "목요일"), ("see you wednesday", "See you Thursday.")])
        assertSame([
            ("星期天三點", "週日三點"), ("這個星期天氣很好", "這週天氣很好"), ("tuesday no wednesday", "Wednesday"), ("月曜", "月曜日"), ("日曜大工", "DIY"),
            ("월요일하고 화요일", "월요일과 화요일"),
        ])
    }

    /// 1.000 is a thousand in Spanish and German, not in Chinese, Japanese or Korean, and 0.125 is nowhere 125.
    func testADecimalPointIsNoThousandsMark() {
        assertDifferent([("0.125", "125"), ("零點一二五", "125"), ("一共 1,000 個", "一共 1.000 個")])
        assertSame([("mil euros", "1.000 euros"), ("圓周率三點一四一", "圓周率 3.141"), ("零點一二五", "0.125")])
    }

    /// The same number twice: the one with the same words beside it is the one that was said, in Chinese and in English.
    func testANumberSaidTwiceIsComparedByTheWordsBesideIt() {
        assertDifferent([
            ("每週檢查兩次", "每兩週檢查一次"), ("三個人各兩份", "兩個人各三份"), ("A 組三票 B 組五票", "A 組 5 票，B 組 3 票"),
            ("eleven boys and twelve girls", "twelve boys and eleven girls"), ("two cats and three dogs", "three cats and two dogs"), ("fifteen minutes on day thirty", "thirty minutes on day fifteen"),
        ])
        assertSame([("我要兩個兩個蘋果", "我要兩個蘋果。"), ("訂五個五個便當", "訂 5 個便當。"), ("three three chairs", "Three chairs.")])
        assertDifferent([("三個蘋果三個梨", "三個蘋果。"), ("訂五個六個便當", "訂 5 個便當。")])
    }

    /// 90 minutes are an hour and a half. Days, weeks and months are not worked out from each other.
    func testLengthsOfTime() {
        assertSame([
            ("一個小時", "1 小時"), ("半小時", "30 分鐘"), ("三十分鐘", "半小時"), ("兩個半小時", "2.5 小時"), ("兩小時半", "2.5 小時"), ("一年半", "18 個月"), ("半年內", "六個月內"), ("一個半月後", "1.5 個月後"),
            ("an hour and a half", "90 minutes"), ("two and a half hours", "2.5 hours"), ("half an hour", "30 minutes"), ("sixty seconds", "1 minute"),
            ("一時間半かかります", "90分かかります。"), ("半年かかりました", "6か月かかりました。"), ("한 시간 반 걸려요", "90분 걸려요."), ("삼십 분 걸려요", "반 시간 걸려요."),
        ])
        assertDifferent([
            ("一個小時", "2 小時"), ("半小時", "1 小時"), ("九十分鐘", "1 小時"), ("兩個半小時", "2 小時"), ("兩個半小時", "2.5 天"), ("一年半", "15 個月"), ("一個半月後", "1.5 週後"), ("三天後", "3 週後"),
            ("an hour and a half", "1 hour"), ("two and a half hours", "2 hours"), ("half an hour", "15 minutes"), ("sixty seconds", "60 minutes"), ("ninety minutes", "an hour"),
            ("一時間半かかります", "1時間かかります。"), ("半年かかりました", "3か月かかりました。"), ("한 시간 반 걸려요", "80분 걸려요."),
        ])
        // A year is no length of time.
        XCTAssertEqual(SpokenNumbers.amounts(in: "2026年").first?.readings, ["n:2026"])
    }

    /// 二十九塊九 is 29.9 where the other text says so, but 三塊五花肉 is three pieces.
    func testDecimalsSaidAfterTheUnit() {
        assertSame([
            ("二十九塊九", "29.9 元"), ("三塊兩毛五", "3.25 元"), ("三十七度二", "37.2 度"), ("一米七五", "1.75 米"), ("一米七五", "175 公分"), ("이 미터 오십", "2.5m"), ("이 미터 오십이에요", "2.5m예요."),
            ("twenty nine fifty with tax", "$29.50 with tax"), ("twenty five dollars and fifty cents", "$25.50"), ("two and a half", "2.5"), ("兩匙半的糖", "2.5 匙糖"),
            ("一斤半的排骨", "1.5 斤排骨"), ("两块五一个", "2.5 元一个"),
        ])
        assertDifferent([
            ("二十九塊九", "29 元"), ("二十九塊九", "299 元"), ("三塊兩毛五", "3.2 元"), ("三塊五花肉", "3.5 塊五花肉"), ("三十七度二", "37 度"), ("三十七度二", "37.5 度"), ("一米七五", "1.57 米"), ("이 미터 오십", "2m"),
            ("twenty nine fifty with tax", "$25.90 with tax"), ("twenty five dollars and fifty cents", "$25.15"), ("two and a half", "2"), ("兩匙半的糖", "2 匙糖"), ("一米七五", "157 公分"),
            ("一斤半的排骨", "1 斤排骨"), ("两块五一个", "2.51 元一个"), ("十五塊一斤", "15.1 塊一斤"),
        ])
    }

    func testDigitsSaidWithOhAndPoint() {
        assertSame([
            ("room two oh four", "Room 204"), ("version two point oh", "Version 2.0"), ("the code is one oh one", "The code is 101."), ("at nine oh five", "At 9:05"),
            ("call five five five oh one two three", "Call 555-0123."), ("電話是二三四五六七八九", "電話是 2345-6789。"),
            ("call me at four one five five five five oh one nine nine", "Call me at 415-555-0199."), ("卡號四三二一八七六五", "卡號 4321 8765"),
        ])
        assertDifferent([
            ("room two oh four", "Room 240"), ("room two oh four", "Room 24"), ("version two point oh", "Version 20"), ("version two point oh", "Version 2.1"), ("at nine oh five", "At 9:50"), ("at ten oh five", "At 10:00"),
            ("call five five five oh one two three", "Call 555-0132."), ("電話是二三四五六七八九", "電話是 2345-6798。"),
            ("call me at four one five five five five oh one nine nine", "Call me at 451-555-0199."),
        ])
        // The Spanish "or".
        assertSame([("uno o dos", "Uno o dos.")])
    }

    /// Half is 50% and 1/2, 八割 80%, and a dozen twelve.
    func testPartsOfAWhole() {
        assertSame([
            ("一半的人", "50% 的人"), ("一半的人", "1/2 的人"), ("half of the team", "50% of the team"), ("절반이 찬성", "50%가 찬성"), ("八割の人", "80%の人"), ("三成訂金", "30% 訂金"), ("四分之三", "75%"),
            ("半價", "五折"), ("two thirds of the team", "2/3 of the team"), ("a dozen eggs", "12 eggs"), ("half a dozen eggs", "6 eggs"), ("half a million people", "500,000 people"), ("three and a half million dollars", "$3.5 million"),
        ])
        assertDifferent([
            ("一半的人", "15% 的人"), ("一半的人", "1/3 的人"), ("half of the team", "15% of the team"), ("절반이 찬성", "40%가 찬성"), ("八割の人", "8%の人"), ("三成訂金", "13% 訂金"), ("四分之三", "25%"),
            ("半價", "七折"), ("two thirds of the team", "1/3 of the team"), ("a dozen eggs", "10 eggs"), ("two dozen eggs", "12 eggs"), ("half a million people", "5 million people"), ("three and a half million dollars", "$3 million"),
        ])
    }

    func testTimesSaidInWords() {
        assertSame([
            ("at quarter to five", "At 4:45."), ("at half past nine", "At 9:30"), ("at ten to nine", "At 8:50"), ("lunch at noon", "Lunch at 12 p.m."), ("at midnight", "At 12 a.m."), ("at seven in the evening", "At 7 p.m."),
            ("at eight o'clock tonight", "At 8 p.m. tonight"), ("下午四點一刻", "下午 4:15"), ("정오에 만나요", "12시에 만나요."), ("시월에 만나요", "10월에 만나요."), ("三比二贏了", "3:2 贏了"),
        ])
        assertDifferent([
            ("at quarter to five", "At 5:15."), ("at half past nine", "At 9:00"), ("at ten to nine", "At 9:10"), ("lunch at noon", "Lunch at 12 a.m."), ("lunch at noon", "Lunch at midnight."), ("at seven in the evening", "At 7 a.m."),
            ("at eight o'clock tonight", "At 8 a.m."), ("下午四點一刻", "下午 4:45"), ("정오에 만나요", "1시에 만나요."), ("시월에 만나요", "11월에 만나요."), ("三比二贏了", "2:3 贏了"),
        ])
    }

    /// Words that hold a numeral and count nothing, and small counts with a word of their own.
    func testCountsWithAWordOfTheirOwn() {
        assertSame([
            ("今天十分熱鬧", "今天非常熱鬧"), ("他三天兩頭請假", "他經常請假"), ("他三不五時就來", "他時常來。"), ("第三季營收", "Q3 營收"), ("我們倆去", "我們兩個去"), ("ふたつください", "2つください。"), ("두세 명 왔어요", "2~3명 왔어요."),
            ("케이크 하나 주세요", "케이크 1개 주세요."),
        ])
        assertDifferent([
            ("得了十分", "得了 9 分"), ("三天兩夜的行程", "三天的行程"), ("我們倆去", "我們三個去"), ("ふたつください", "3つください。"), ("두세 명 왔어요", "23명 왔어요."), ("케이크 하나 주세요", "케이크 2개 주세요."),
        ])
        XCTAssertTrue(isFlagged("第三季營收", "Q2 營收"))
    }

    func testSeveralAmountsInOneWord() {
        assertSame([
            ("週一三五上課", "週一、三、五上課"), ("星期三四有空", "星期三、四有空"), ("禮拜六日都上班", "週六、日都上班"), ("大概五六萬", "大約五、六萬"), ("大概五六萬", "大約 5～6 萬"), ("花了三十来块", "花了 30 多块"),
            ("一万二千円でした", "1万2,000円でした。"), ("in her twenties", "In her 20s."), ("ゼロから始めます", "0から始めます。"), ("첫 번째 질문", "1번째 질문"), ("다섯 박스 주세요", "5박스 주세요."), ("저녁 일곱 시 반", "오후 7시 30분"),
        ])
        assertDifferent([
            ("週一三五上課", "週二、四、六上課"), ("週一三五上課", "週一、五上課"), ("禮拜六日都上班", "週五、六都上班"), ("大概五六萬", "大約 56 萬"), ("大概五六萬", "大約 5～6 千"), ("花了三十来块", "花了 30 块"),
            ("一万二千円でした", "1万200円でした。"), ("in her twenties", "In her 30s."), ("ゼロから始めます", "1から始めます。"), ("첫 번째 질문", "2번째 질문"), ("다섯 박스 주세요", "6박스 주세요."), ("저녁 일곱 시 반", "오전 7시 30분"),
        ])
    }

    /// The two IDs of a link look like a fraction, and these amounts are just past what an Int holds.
    func testNumbersTooLongToCalculateWith() {
        for text in ["https://example.com/123456789012345678/234567890123456789", "234567890123456789分之123456789012345678",
                     "922337203685477만 구천 원", "92233720368억 구천만 원"] {
            let numbers = SpokenNumbers.match(raw: text, final: text)
            XCTAssertFalse(numbers.final.isEmpty, text)
            XCTAssertTrue(numbers.missing.isEmpty && numbers.added.isEmpty, text)
        }
    }

    /// Reading the other text once for every decimal took six seconds here.
    func testALongRunOfUnitsIsReadQuickly() {
        let start = ContinuousClock.now
        for unit in ["三塊", "三比", "half a million ", "five to ", "三天兩"] {
            let text = String(repeating: unit, count: 400)
            _ = SpokenNumbers.match(raw: text, final: text + "1")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(20))
    }
}
