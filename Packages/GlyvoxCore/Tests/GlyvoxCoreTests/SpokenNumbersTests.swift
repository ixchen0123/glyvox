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
}
