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

    /// What cannot be read stays flagged: an approximate amount is not an exact one.
    func testAmountsThatCannotBeReadStayMarked() {
        assertDifferent([("幾十個人", "50 個人"), ("好幾百塊", "500 塊"), ("สามสิบ", "40"), ("ثلاثة آلاف", "3")])
    }
}
