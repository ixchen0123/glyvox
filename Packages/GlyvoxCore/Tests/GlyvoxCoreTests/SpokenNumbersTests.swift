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

    /// AD-428: 二百五 is 205 in Japanese and 250 in Chinese, and only kana told them apart.
    func testNumbersWithoutKanaFollowTheSpeechLanguage() {
        func isFlagged(_ raw: String, _ final: String, _ languages: [String]) -> (Bool, Bool) {
            (!HighRiskFlags.holdingSend(HighRiskFlags.flags(raw: raw, final: final, speechLanguages: languages)).isEmpty,
             ReviewMarks.compare(raw: raw, final: final, speechLanguages: languages).marks.contains { $0.level == .check })
        }
        let cases = [("二百五", "205", "250"), ("会費三千五円", "会費3,005円", "会費3,500円"), ("一万三円", "10,003円", "13,000円"), ("百五号室集合", "105号室集合", "150号室集合")]
        // Chinese first, as for the language refinement writes (AD-425).
        for (languages, isJapanese) in [(["ja"], true), (["ja", "en"], true), (["en", "ja-JP"], true), (["zh"], false), (["yue"], false), (["ko"], false),
                                        (["ja", "zh", "en"], false), (["yue", "ja"], false), (["en"], false), ([], false)] {
            for (raw, inJapanese, inChinese) in cases {
                XCTAssertTrue(isFlagged(raw, isJapanese ? inJapanese : inChinese, languages) == (false, false), "\(raw) \(languages)")
                XCTAssertTrue(isFlagged(raw, isJapanese ? inChinese : inJapanese, languages) == (true, true), "\(raw) \(languages)")
            }
        }
        // Kana still tells, whatever language was chosen, and so does Hangul.
        XCTAssertTrue(isFlagged("二百五の予算", "205の予算", ["zh"]) == (false, false))
        XCTAssertTrue(isFlagged("예산 二百五", "예산 250", ["ja"]) == (false, false))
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

    /// The period after "5 PM." ends the sentence, and the hour is still in the afternoon.
    func testAMAndPMBeforeAPeriod() {
        assertSame([
            ("the game starts at three pm", "The game starts at three pm."), ("the game starts at three pm", "The game starts at 3 pm."), ("call me at three thirty pm", "Call me at 3:30 pm."),
            ("we are open from nine am to five pm", "We are open from 9 AM to 5 PM."), ("we are open from nine am to five pm", "We are open from 9:00 am to 5:00 pm."),
            ("the call is at nine am the dinner is at seven pm", "The call is at 9 AM. The dinner is at 7 PM."), ("let's meet at 3 PM", "Let's meet at 3 pm."), ("let's meet at 3 pm.", "Let's meet at 3 p.m."),
            // The half said with one time also holds for the next, and "am" alone is a verb.
            ("meet at three pm no wait four", "Meet at 4 PM."), ("nine to five pm", "9–5 pm."), ("the game is at three pm and dinner is at seven", "The game is at 3 PM, and dinner is at 7 PM."), ("i am at three", "I am at 3."), ("de 3 a más, y la cita es a las cuatro", "De 3 a más, y la cita es a las 4."),
        ])
        assertDifferent([
            ("the game starts at three pm", "The game starts at 4 pm."), ("the game starts at three am", "The game starts at 3 pm."), ("we are open from nine am to five pm", "We are open from 9 AM to 5 AM."),
            ("the call is at nine am the dinner is at seven pm", "The call is at 9 AM. The dinner is at 8 PM."),
            ("meet at three pm no wait four", "Meet at 4 AM."), ("the game is at three pm and dinner is at seven", "The game is at 3 PM, and dinner is at 7 AM."), ("i am at three", "I'm there at 3 AM."), ("meet at three thirty", "Meet at 3:30 PM."),
            ("de 3 a más, y la cita es a las cuatro", "De 3 a más, y la cita es a las 4 AM."),
        ])
    }

    /// The same in every way to write a time, and where another language ends the sentence.
    func testTheLastTimeOfASentenceKeepsItsHalfOfTheDay() {
        assertSame([
            ("it runs from nine thirty am to five thirty pm", "It runs from 9:30 AM to 5:30 PM."), ("from a quarter past nine am to a quarter past five pm", "From a quarter past 9 AM to a quarter past 5 PM."),
            ("open nine am to five pm", "Open (9 AM to 5 PM.)"), ("open nine am to five pm", "Open 9am–5pm."), ("it draws five amps", "It draws 5 amps."),
            ("營業時間是早上九點到下午五點", "營業時間是 9 AM 到 5 PM."), ("早上九點到下午五點", "9 AM 到 5 PM。"), ("営業は午前九時から午後五時", "営業は9 AM〜5 PM."), ("午前九時から午後五時です", "午前9時から午後5時."),
            ("오전 아홉 시부터 오후 다섯 시까지", "9 AM부터 5 PM."), ("오전 아홉 시부터 오후 다섯 시", "오전 9시부터 오후 5시."), ("работаем с девяти утра до пяти вечера", "Работаем с 9 утра до 5 вечера."),
        ])
        assertDifferent([
            ("we are open from nine am to five pm", "We are open from 9 PM to 5 PM."), ("we are open from nine am to five pm", "We are open from 9 AM to 6 PM."),
            ("it runs from nine thirty am to five thirty pm", "It runs from 9:30 AM to 5:30 AM."), ("it runs from nine thirty am to five thirty pm", "It runs from 9:30 AM to 5:20 PM."),
            ("from a quarter past nine am to a quarter past five pm", "From a quarter past 9 AM to a quarter past 5 AM."), ("open nine am to five pm", "Open 9am–5am."),
            ("營業時間是早上九點到下午五點", "營業時間是 9 AM 到 5 AM."), ("早上九點到下午五點", "9 AM 到 5 AM。"), ("営業は午前九時から午後五時", "営業は9 AM〜5 AM."), ("午前九時から午後五時です", "午前9時から午前5時."),
            ("오전 아홉 시부터 오후 다섯 시까지", "9 AM부터 5 AM."), ("오전 아홉 시부터 오후 다섯 시", "오전 9시부터 오전 5시."), ("работаем с девяти утра до пяти вечера", "Работаем с 9 утра до 5 утра."),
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

    /// 90 minutes are an hour and a half, and two weeks 14 days. A month is no number of days.
    func testLengthsOfTime() {
        assertSame([
            ("一個小時", "1 小時"), ("半小時", "30 分鐘"), ("三十分鐘", "半小時"), ("兩個半小時", "2.5 小時"), ("兩小時半", "2.5 小時"), ("一年半", "18 個月"), ("半年內", "六個月內"), ("一個半月後", "1.5 個月後"),
            ("an hour and a half", "90 minutes"), ("two and a half hours", "2.5 hours"), ("half an hour", "30 minutes"), ("sixty seconds", "1 minute"),
            ("一時間半かかります", "90分かかります。"), ("半年かかりました", "6か月かかりました。"), ("한 시간 반 걸려요", "90분 걸려요."), ("삼십 분 걸려요", "반 시간 걸려요."),
            ("兩個禮拜後", "14 天後"), ("四十八小時內", "兩天內"), ("two weeks", "14 days"), ("五百毫秒", "0.5 秒"), ("two hundred milliseconds", "200 ms"),
        ])
        assertDifferent([
            ("一個小時", "2 小時"), ("半小時", "1 小時"), ("九十分鐘", "1 小時"), ("兩個半小時", "2 小時"), ("兩個半小時", "2.5 天"), ("一年半", "15 個月"), ("一個半月後", "1.5 週後"), ("三天後", "3 週後"),
            ("an hour and a half", "1 hour"), ("two and a half hours", "2 hours"), ("half an hour", "15 minutes"), ("sixty seconds", "60 minutes"), ("ninety minutes", "an hour"),
            ("一時間半かかります", "1時間かかります。"), ("半年かかりました", "3か月かかりました。"), ("한 시간 반 걸려요", "80분 걸려요."),
            ("兩個禮拜後", "2 個月後"), ("一個月後", "30 天後"), ("等三十秒", "等 30 分"), ("延遲兩百毫秒", "延遲 200 秒"),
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

    /// AD-403: the same number in another unit is another amount.
    func testTheSameNumberInAnotherUnit() {
        assertDifferent([
            ("用了35GB", "用了 35 MB"), ("一百二十個 G", "120 MB"), ("五百 M 的影片", "500 GB 的影片"), ("five hundred gigabytes", "500 MB"), ("一テラ", "1GB"), ("700메가예요", "700GB입니다"),
            ("寬九十公分", "寬 90 公尺"), ("三奈米製程", "3 微米製程"), ("eight millimeters long", "8 centimeters long"), ("five miles", "5 km"), ("九十センチです", "90メートルです"), ("삼백 미터예요", "300km예요"),
            ("三公斤的米", "3 公克的米"), ("三斤排骨", "3 公斤排骨"), ("two hundred milligrams", "200 grams"), ("fifty pounds", "50 kg"), ("二百グラム", "200kg"), ("오 톤", "5kg"),
            ("兩公升", "2 毫升"), ("two gallons", "2 liters"), ("五百ミリリットル", "500リットル"), ("이 리터", "2ml"),
            ("攝氏二十六度", "26°F"), ("seventy degrees fahrenheit", "70°C"), ("섭씨 삼십 도", "30°F"),
            ("五百塊台幣", "500 美元"), ("這個五百塊", "這個 500 美元"), ("三千日幣", "3,000 元台幣"), ("五毛錢", "5 塊錢"), ("twenty euros", "$20"), ("fifty cents", "50 dollars"), ("五千円です", "5,000ドルです"), ("오천 원", "5,000달러"),
            ("三公斤", "三公尺"), ("三十坪", "30 平方公尺"), ("十公頃", "10 平方公里"), ("fifty square meters", "50 square feet"), ("三十坪です", "30㎡です"), ("삼십 평이에요", "30㎡예요"),
            ("時速一百公里", "100 mph"), ("時速六十公里", "秒速 60 公里"), ("每秒十公尺", "時速 10 公尺"), ("sixty miles an hour", "60 km/h"), ("時速百キロ", "秒速100キロ"), ("시속 백 킬로미터", "100 mph"), ("一百 MB/s", "100 Mbps"), ("one hundred megabits per second", "100 Gbps"),
            ("500 公克的麵粉", "500 公斤的麵粉"), ("半公斤", "半公克"), ("降了半度", "降了 5 度"), ("三到五公斤", "3–5 公克"), ("締め切りは三日後です", "締め切りは3週間後です"),
            ("三公斤蘋果和五公尺繩子", "3 公尺蘋果和 5 公斤繩子"), ("一米七五", "175 公尺"), ("二十多公斤", "20 多公尺"),
        ])
    }

    /// Worked out into another unit, or written in another way.
    func testTheSameAmountInAnotherUnit() {
        assertSame([
            ("一千公尺", "1 公里"), ("五百 g", "半公斤"), ("兩斤", "1 公斤"), ("一米七五", "175 公分"), ("一千 MB", "1 GB"), ("一千零二十四 MB", "1 GB"), ("兩千 cc", "2 公升"), ("攝氏三十七度", "98.6°F"), ("五毛錢", "0.5 元"),
            ("半公斤", "500 公克"), ("半 GB", "512 MB"), ("降了半度", "降了 0.5 度"), ("三日後", "3 天後"), ("half a gig", "500 MB"),
            ("half a kilo", "500 g"), ("fifty cents", "$0.50"), ("one thousand meters", "1 km"), ("half a liter", "500 ml"), ("千メートル", "1km"), ("천 그램", "1kg"),
            ("一公頃", "10,000 平方公尺"), ("三十平方公尺", "30 m²"), ("兩甲地", "2 甲地"), ("one square kilometer", "100 hectares"), ("五十平米", "50㎡"), ("삼십 평이에요", "30평이에요"),
            ("時速一百公里", "100 km/h"), ("時速三十六公里", "每秒 10 公尺"), ("sixty miles an hour", "60 mph"), ("時速百キロ", "時速100km"), ("시속 백 킬로미터", "시속 100km"), ("航速二十節", "航速 20 節"), ("一 Gbps", "1,000 Mbps"), ("五十 MB/s", "400 Mbps"),
            ("九十公分", "90 cm"), ("九十センチ", "90cm"), ("구십 센티", "90cm"), ("十ギガ", "10GB"), ("십 기가", "10GB"), ("sixteen gigs", "16 GB"), ("fifty pounds of rice", "50 lbs of rice"), ("fifty pounds a month", "£50 a month"),
            ("美金五百塊", "500 美元"), ("五百塊", "NT$500"), ("五百塊", "$500"), ("三千日幣", "¥3,000"), ("零下五度", "-5°C"), ("五千円です", "¥5,000です"), ("오십 달러", "$50"), ("I won five dollars", "I won $5."),
        ])
    }

    /// Every way to say part of a unit stands beside one that sounds like it and is another amount.
    func testPartsOfAUnit() {
        assertSame([
            ("等一刻鐘", "等 15 分鐘"), ("等了三刻鐘", "等了 45 分鐘"), ("一小時又一刻鐘", "75 分鐘"), ("九點一刻", "9:15"),
            ("a quarter of an hour", "15 minutes"), ("three quarters of an hour", "45 minutes"), ("a quarter mile", "0.25 miles"), ("a quarter of a percent", "0.25%"),
            ("a quarter of a million", "250,000"), ("half a percent", "0.5%"), ("a quarter point", "0.25 points"), ("a quarter of the team", "25% of the team"),
            ("a pound and a half", "1.5 lb"), ("an hour and a quarter", "75 minutes"), ("two and three quarters inches", "2 3/4 inches"), ("a mile away", "1 mile away"),
            ("四分之一公升", "250 毫升"), ("三分之一小時", "20 分鐘"), ("四分の三リットル", "0.75L"), ("사분의 삼 킬로미터", "0.75km"), ("오 분의 일로", "1/5로"),
            ("二キロ半走りました", "2.5km走りました"), ("이 킬로 반 걸었어요", "2.5km 걸었어요"), ("三公斤半", "3.5 公斤"), ("兩分半的影片", "2 分 30 秒的影片"),
        ])
        assertDifferent([
            ("等一刻鐘", "等 50 分鐘"), ("等了三刻鐘", "等了 30 分鐘"), ("一小時又一刻鐘", "65 分鐘"), ("九點一刻", "9:45"),
            ("a quarter of an hour", "4 hours"), ("three quarters of an hour", "3 hours"), ("a quarter mile", "0.25 km"), ("a quarter of a percent", "25%"),
            ("a quarter of a million", "25,000"), ("half a percent", "5%"), ("a quarter point", "25 points"), ("a quarter of the team", "4% of the team"),
            ("a pound and a half", "1.5 kg"), ("an hour and a quarter", "65 minutes"), ("two and three quarters inches", "2.75 feet"), ("a mile away", "1 km away"),
            ("四分之一公升", "25 毫升"), ("三分之一小時", "30 分鐘"), ("四分の三リットル", "0.75ml"), ("사분의 삼 킬로미터", "0.75m"), ("오 분의 일로", "1/6로"),
            ("二キロ半走りました", "2.5m走りました"), ("이 킬로 반 걸었어요", "2.5m 걸었어요"), ("三公斤半", "3.5 公克"), ("兩分半的影片", "2 分 50 秒的影片"),
        ])
        // The dollars are the amount here, and "a pound" says for how much.
        assertSame([("five dollars a pound", "$5 a pound"), ("thirty miles a gallon", "30 miles per gallon"), ("two dollars a kilo", "$2 per kilo")])
    }

    /// 三點零五 may be a time, but 三點零五公斤 is none.
    func testDecimalsThatBeginWithZero() {
        assertSame([
            ("零點零五毫米", "0.05 毫米"), ("零點零零三公尺", "3 毫米"), ("百分之零點零五", "0.05%"), ("三點零五公斤", "3.05 公斤"), ("三點零五分開始", "3:05 開始"), ("三點零五集合", "3:05 集合"),
            ("零点零五ミリです", "0.05mmです"), ("영점 영오 밀리미터", "0.05mm"), ("zero point zero five millimeters", "0.05 mm"), ("three point oh five pounds", "3.05 lb"),
        ])
        assertDifferent([
            ("零點零五毫米", "0.05 公分"), ("零點零零三公尺", "0.003 公分"), ("百分之零點零五", "0.5%"), ("三點零五公斤", "3.05 公克"), ("三點零五分開始", "3:50 開始"), ("三點零五集合", "3:15 集合"),
            ("零点零五ミリです", "0.05cmです"), ("영점 영오 밀리미터", "0.05cm"), ("zero point zero five millimeters", "0.05 cm"), ("three point oh five pounds", "3.05 kg"),
        ])
    }

    func testCupsKelvinsAndVolts() {
        assertSame([
            ("one quart", "1 qt"), ("forty eight quarts", "12 gallons"), ("two cups of milk", "1 pint of milk"), ("a quarter cup", "4 tablespoons"), ("a third of a cup", "1/3 cup"), ("two hundred seventy three point one five Kelvin", "0°C"),
            ("ninety five Fahrenheit", "95°F"), ("twenty Celsius", "68°F"), ("twenty seven hundred Kelvin", "2700K"), ("四千 K 的燈泡", "4000K 的燈泡"), ("四 K 的螢幕", "4K 螢幕"),
            ("五十千瓦", "50 kW"), ("fifteen hundred watts", "1.5 kW"), ("三百度電", "300 kWh"), ("五千毫安時", "5,000 mAh"), ("八百大卡", "800 kcal"), ("twenty five basis points", "0.25%"), ("六十五ワット", "65W"), ("육십오 와트", "65W"),
        ])
        assertDifferent([
            ("one quart", "1 gallon"), ("forty eight quarts", "48 cups"), ("two cups of milk", "2 pints of milk"), ("a quarter cup", "4 teaspoons"), ("a third of a cup", "1/3 tablespoon"), ("two hundred seventy three point one five Kelvin", "273.15°F"),
            ("ninety five Fahrenheit", "95°C"), ("twenty Celsius", "68°C"), ("twenty seven hundred Kelvin", "2700°F"), ("四千 K 的燈泡", "4000°C 的燈泡"), ("四 K 的螢幕", "8K 螢幕"),
            ("五十千瓦", "50 W"), ("fifteen hundred watts", "15 kW"), ("三百度電", "300 Wh"), ("五千毫安時", "5,000 Ah"), ("八百大卡", "800 kJ"), ("twenty five basis points", "25%"), ("六十五ワット", "65V"), ("육십오 와트", "65V"),
        ])
    }

    func testAgesAndDecades() {
        assertSame([
            ("十八個月大", "18 個月大"), ("一歲半", "18 個月"), ("一歲八個月", "20 個月"), ("一個世紀", "100 年"), ("eighteen months old", "18 months old"), ("a decade", "10 years"), ("half a century", "50 years"),
            ("十八か月です", "1歳半です"), ("십팔 개월이에요", "18개월이에요"), ("five feet six inches", "66 inches"),
        ])
        assertDifferent([
            ("十八個月大", "18 歲"), ("一歲半", "1.5 個月"), ("一歲八個月", "28 個月"), ("一個世紀", "10 年"), ("eighteen months old", "18 years old"), ("a decade", "10 months"), ("half a century", "5 years"),
            ("十八か月です", "18歳です"), ("십팔 개월이에요", "18살이에요"), ("five feet six inches", "56 inches"),
        ])
    }

    /// 二・五キロ is 2.5 km, and 二・三人 two or three people.
    func testTheMiddleDotAsADecimalPoint() {
        assertSame([
            ("一・五リットルです", "1,500mlです"), ("六十八・五センチです", "68.5cmです"), ("〇・〇五パーセントです", "0.05%です"), ("１・５リットルです", "1.5Lです"), ("一・五万円です", "15,000円です"), ("二・五時間です", "2時間30分です"),
            ("二・三キロです", "2.3kgです"), ("二・三キロ太りました", "2、3kg太りました"), ("二・三日休みます", "2〜3日休みます"), ("二・三人で行きます", "2、3人で行きます"), ("三・一一の地震です", "3.11の地震です"),
        ])
        assertDifferent([
            ("一・五リットルです", "1.5mlです"), ("六十八・五センチです", "68.5mmです"), ("〇・〇五パーセントです", "0.5%です"), ("１・５リットルです", "15Lです"), ("一・五万円です", "150,000円です"), ("二・五時間です", "25時間です"),
            ("二・三キロです", "2.8kgです"), ("二・三キロ太りました", "2、3g太りました"), ("二・三日休みます", "2〜3週間休みます"), ("二・三人で行きます", "2、5人で行きます"), ("三・一一の地震です", "3.12の地震です"),
        ])
    }

    /// 5'36" is 5 分 36 秒, and 5'6" five feet six.
    func testMinutesAndSecondsWithPrimes() {
        assertSame([("五分三十六秒", "5'36\""), ("五分零六秒", "5′06″"), ("eight minutes and twenty seconds", "8'20\""), ("五分三十六秒です", "5'36\"です"), ("오 분 삼십육 초", "5'36\""), ("五呎六吋", "5'6\""), ("five foot six", "5'6\"")])
        assertDifferent([("五分三十六秒", "5'46\""), ("五分零六秒", "5′16″"), ("eight minutes and twenty seconds", "8'50\""), ("五分三十六秒です", "5'46\"です"), ("오 분 삼십육 초", "5'46\""), ("五呎六吋", "5'8\""), ("five foot six", "5'9\"")])
    }

    func testMoneyNamedAfterItsDecimals() {
        assertSame([("六塊七英鎊", "£6.70"), ("三塊五美金", "US$3.50"), ("十二塊半美金", "US$12.50"), ("two grand", "$2,000"), ("it cost me a grand", "it cost me $1,000"), ("ten grand", "$10K"), ("two and a half grand", "$2,500"), ("a grand piano for five thousand dollars", "a grand piano for $5,000")])
        assertDifferent([("六塊七英鎊", "$6.70"), ("三塊五美金", "€3.50"), ("十二塊半美金", "£12.50"), ("two grand", "$200"), ("it cost me a grand", "it cost me $100"), ("ten grand", "$100K"), ("two and a half grand", "$2,050"), ("a grand piano for five thousand dollars", "a grand piano for $50,000")])
    }

    /// A quarter is only read because a unit follows, so it is no quarter of something else.
    func testDecimalsWithoutTheZeroAndThousandWatts() {
        assertSame([
            ("point zero five percent", "0.05%"), ("point oh five percent", ".05%"), ("it is point five miles away", "it is .5 miles away"), ("ninety nine cents", "$.99"),
            ("at this point five percent of them left", "at this point, 5% of them left"), ("I made that point five times", "I made that point 5 times"),
            ("耗電一點二千瓦", "耗電 1,200W"), ("行李三點五千克", "行李 3.5kg"), ("오 데시리터예요", "500ml예요"),
        ])
        assertDifferent([
            ("point zero five percent", "0.5%"), ("point oh five percent", ".5%"), ("it is point five miles away", "it is 5 miles away"), ("ninety nine cents", "$99"),
            ("at this point five percent of them left", "at this point, 50% of them left"), ("I made that point five times", "I made that point 6 times"),
            ("耗電一點二千瓦", "耗電 1.2W"), ("行李三點五千克", "行李 3.5g"), ("오 데시리터예요", "5ml예요"),
        ])
    }

    func testTaelsAndRareUnits() {
        assertSame([
            ("重三斤六兩", "重 3 斤 6 兩"), ("黃金二十兩", "黃金 20 兩"), ("买六两茶叶", "买 6 两茶叶"), ("來了十二個人和兩隻狗", "來了 12 個人和 2 隻狗"), ("過三兩天再說", "過三兩天再說"), ("週二兩點開會", "週二 2:00 開會"), ("週三兩點三十分開會", "週三 2:30 開會"), ("週五六兩天", "週五、六 2 天"),
            ("千十三ヘクトパスカル", "101,300Pa"), ("삼천 파스칼", "3kPa"), ("二十奈克", "20 ng"), ("three megawatt hours", "3,000 kWh"), ("五毫西弗", "5 mSv"), ("四百 ppm", "400 ppm"),
        ])
        assertDifferent([
            ("重三斤六兩", "重 3 斤 6 公斤"), ("黃金二十兩", "黃金 20 公斤"), ("买六两茶叶", "买 62 两茶叶"), ("來了十二個人和兩隻狗", "來了 12 個人和 3 隻狗"), ("週二兩點開會", "週二 3:00 開會"),
            ("千十三ヘクトパスカル", "1,013Pa"), ("삼천 파스칼", "3,000kPa"), ("二十奈克", "20 mg"), ("three megawatt hours", "3 kWh"), ("五毫西弗", "5 µSv"), ("四百 ppm", "400 ppb"),
        ])
    }

    func testDozensAndHalvesOfAUnit() {
        assertSame([
            ("我要半打啤酒", "我要 6 瓶啤酒"), ("買兩打雞蛋", "買 24 顆雞蛋"), ("ビールを一ダース", "ビールを12本"), ("맥주 반 다스", "맥주 6병"), ("我一打開門", "我一打開門"),
            ("跑了十一秒八", "跑了 11.8 秒"), ("長一米六寬八十公分", "長 1.6 公尺、寬 80 公分"), ("電費一度五塊五", "電費每度 5.5 元"), ("一公斤三塊五", "每公斤 3.5 元"), ("直徑兩厘米半", "直徑 2.5 厘米"), ("等了兩秒半", "等了 2.5 秒"), ("고기 반 근 주세요", "고기 300g 주세요"), ("半キロの砂糖", "500gの砂糖"), ("seven hundred fifty mils", "750 ml"),
        ])
        assertDifferent([
            ("我要半打啤酒", "我要 12 瓶啤酒"), ("買兩打雞蛋", "買 2 顆雞蛋"), ("ビールを一ダース", "ビールを10本"), ("맥주 반 다스", "맥주 5병"),
            ("跑了十一秒八", "跑了 11.8 分鐘"), ("跑了十一秒八", "跑了 118 秒"), ("長一米六寬八十公分", "長 1.6 公分、寬 80 公分"), ("長一米六寬八十公分", "長 1.6 箱、寬 80 公分"), ("跑了十一秒八", "跑了 11.8 圈"), ("電費一度五塊五", "電費每度 55 元"), ("一公斤三塊五", "每公斤 35 元"), ("直徑兩厘米半", "直徑 2.5 毫米"), ("等了兩秒半", "等了 2.5 分鐘"), ("고기 반 근 주세요", "고기 300kg 주세요"), ("半キロの砂糖", "0.5本の砂糖"), ("seven hundred fifty mils", "750 L"),
        ])
    }

    func testOtherWaysToWriteTheSameAmount() {
        assertSame([
            ("하루에 세 번 먹어요", "하루 3회 복용"), ("세 명이 왔어요", "3인이 왔습니다"), ("看了三遍", "看了 3 次"), ("三つください", "3個ください"),
            ("half a cup of sugar", "½ cup of sugar"), ("two thirds of a cup", "⅔ cup"), ("two and a third cups", "2⅓ cups"), ("two and a third cups", "2 1/3 cups"), ("四分之一杯", "¼ 杯"), ("大さじ二分の一", "大さじ½"),
            ("二十九塊九", "29.90 元"), ("一公斤半", "1.50 公斤"), ("飯後半小時吃", "飯後 30 分鐘服用"), ("开会前半个小时", "开会前 30 分钟"), ("一千六百多米", "1,600+ m"), ("五十多個人", "50+ people"), ("over fifty people", "50+ people"),
            ("I'm down to a quarter.", "I'm down to 25%."), ("I'm down to a third.", "I'm down to 1/3."), ("one twenty over eighty", "120/80"), ("eighteen and a quarter inches", "18 1/4\""), ("兩吋半", "2 1/2 吋"),
            ("用一小時五十八分跑完", "用 1:58 跑完"), ("三時間五分で走った", "3:05で走った"), ("二歳半です", "2歳6か月です"), ("兩公斤半", "2 公斤 500 公克"), ("one in four users", "25% of users"), ("首重一公斤十二，續重五塊", "首重 1 kg 12 元，續重 5 元"), ("四十二碼半", "42.5 碼"),
            ("晚點了一小時四十", "晚點了 1 小時 40 分"), ("two hours twenty", "2 h 20 min"), ("跑了一小時四十", "跑了 1:40"), ("water it twice a week", "water it 2 times a week"), ("once a day", "1x daily"),
            ("放半勺盐", "放 1/2 勺盐"), ("喝半杯水", "喝 0.5 杯水"), ("吃半顆藥", "吃 1/2 顆藥"), ("半茶匙", "0.5 茶匙"), ("반 잔", "1/2잔"), ("due on the first", "due on the 1st"), ("five cents a page", "5¢ a page"), ("five cents a page", "$0.05 per page"), ("二分三十秒温めて", "2分半温めて"), ("两块两T的硬盘", "2 块 2 TB 的硬盘"), ("體脂從二十八降到十九", "體脂從 28% 降到 19%"),
            ("誤差正負五秒", "誤差 ±5 秒"), ("plus or minus five degrees", "±5 degrees"), ("誤差五秒上下", "誤差 ±5 秒"), ("三个亿", "3 亿"), ("from thirty seconds to two minutes", "from 30 s to 120 s"), ("백 그램에서 백이십 그램", "100~120g"), ("一到兩週", "7–14 天"), ("酒精濃度十三點五", "酒精濃度 13.5%"),
            ("存十萬一年", "存 10 萬元一年"), ("利率一點七二", "利率 1.72%"), ("the interest rate is six point two five", "the interest rate is 6.25%"), ("from two percent to three and a half", "from 2% to 3.5%"), ("從兩趴到五", "從 2% 到 5%"), ("三パーセントから五パーセント", "3〜5%"), ("a timer for a minute and a half", "a timer for 1:30"), ("四分半なので", "4分30秒なので"),
            ("석 달에 십오만 원", "3개월에 15만 원"), ("넉 달 걸려요", "4개월 걸려요"), ("사흘에서 닷새 걸려요", "3~5일 걸려요"), ("두 시간에서 세 시간", "2~3시간"), ("이삼일 걸려요", "2~3일 걸려요"), ("三人から五人", "3〜5人"), ("三個到五個", "3–5 個"), ("三到五公斤", "3–5 kg"), ("三公斤到五公斤", "3–5 kg"), ("三到五天", "3–5 日"), ("三到五個人", "3–5 位"), ("兩到三個星期", "2–3 週"), ("세 명에서 다섯 명", "3~5인"), ("an hour and twenty minutes", "1h 20m"),
        ])
        assertDifferent([
            ("하루에 세 번 먹어요", "하루 4회 복용"), ("하루에 세 번 먹어요", "3일에 한 번 먹어요"), ("看了三遍", "看了 3 天"), ("三つください", "3本ください"), ("세 번째예요", "3회예요"),
            ("half a cup of sugar", "½ tbsp of sugar"), ("two thirds of a cup", "⅓ cup"), ("two and a third cups", "2⅔ cups"), ("two and a third cups", "3 1/3 cups"), ("四分之一杯", "¾ 杯"),
            ("二十九塊九", "29.09 元"), ("一公斤半", "1.05 公斤"), ("Python three point ten", "Python 3.1"), ("飯後半小時吃", "飯後 30 小時服用"), ("飯後半小時吃", "飯後 1 小時服用"), ("飯後半小時吃", "飯後 0.5 箱服用"), ("一千六百米", "1,600+ 公尺"),
            ("I'm down to a quarter.", "I'm down to 75%."), ("I'm down to a third.", "I'm down to 2/3."), ("one twenty over eighty", "120/90"), ("one twenty over eighty", "80/120"), ("eighteen and a quarter inches", "18 3/4\""), ("兩吋半", "2 1/4 吋"),
            ("用一小時五十八分跑完", "用 1:48 跑完"), ("用一小時五十八分跑完", "用 1:58:00 分跑完 2 次"), ("二歳半です", "2歳5か月です"), ("兩公斤半", "2 公斤 50 公克"), ("one in four users", "20% of users"), ("首重一公斤十二，續重五塊", "首重 1 kg 21 元，續重 5 元"), ("四十二碼半", "45.2 碼"),
            ("晚點了一小時四十", "晚點了 1 小時 14 分"), ("跑了兩小時二十公里", "跑了 2 小時 20 分"), ("two hours twenty", "3 h 20 min"), ("跑了一小時四十", "跑了 1:14"), ("water it twice a week", "water it 3 times a week"), ("water it twice a week", "water it 2 times a month"), ("once a day", "2x daily"),
            ("放半勺盐", "放 1.5 勺盐"), ("喝半杯水", "喝 0.5 公升水"), ("吃半顆藥", "吃 1/4 顆藥"), ("半茶匙", "0.5 湯匙"), ("반 잔", "1/4잔"), ("due on the first", "due on the 2nd"), ("five cents a page", "$5 a page"), ("five cents a page", "$0.50 per page"), ("二分三十秒温めて", "2分15秒温めて"), ("两块两T的硬盘", "2 块 2 GB 的硬盘"), ("體脂從二十八降到十九", "體脂從 28% 降到 29%"), ("팔십사 제곱미터고", "84평이고"),
            ("誤差正負五秒", "誤差 ±15 秒"), ("誤差正負五秒", "誤差 5 秒"), ("誤差正負五秒", "誤差 ±5 分鐘"), ("三个亿", "30 亿"), ("三个亿", "3 万"), ("thirty minutes", "30 s"), ("백 그램에서 백이십 그램", "100~120kg"), ("一到兩週", "7–10 天"), ("酒精濃度十三點五", "酒精濃度 15.3%"),
            ("房租三千一個月", "房租每月 3,100 元"), ("存十萬一年", "存 1 萬元一年"), ("利率一點七二", "利率 17.2%"), ("匯率三十二點五", "匯率 32.5%"), ("the exchange rate is six point two five", "the exchange rate is 6.25%"), ("薪水三萬一", "薪水 30,000"), ("from two percent to three and a half", "from 2% to 35%"), ("從兩趴到五", "從 2% 到 5 元"), ("三パーセントから五パーセント", "3〜8%"), ("a timer for a minute and a half", "a timer for 1:50"), ("meet in an hour and a half", "meet at 2:30"), ("四分半なので", "4分50秒なので"),
            ("석 달에 십오만 원", "4개월에 15만 원"), ("석 달 걸려요", "3주 걸려요"), ("사흘에서 닷새 걸려요", "3~5주 걸려요"), ("사흘에서 닷새 걸려요", "3~4일 걸려요"), ("두 시간에서 세 시간", "2~3분"), ("이삼일 걸려요", "3~4일 걸려요"), ("이삼일 걸려요", "2~3주 걸려요"), ("세 명에서 다섯 명", "3~5개"), ("세 명에서 다섯 명", "3~5시간"), ("三到五個", "3–5 天"), ("三到五天", "3–5 次"), ("an hour and twenty minutes", "1h 12m"),
        ])
    }

    /// Review shows these because the words moved, but nothing holds the send.
    func testAPriceForOneOfThem() {
        for (raw, final) in [("房租三千一個月", "房租每月 3,000 元"), ("兩百一次", "每次 200 元"), ("五百一個人", "每人 500 元"), ("一千一晚", "每晚 1,000 元")] {
            XCTAssertFalse(isFlagged(raw, final), "\(raw) → \(final)")
        }
        assertDifferent([("兩百一次", "每次 210 元"), ("五百一個人", "每人 5,000 元"), ("一千一晚", "每晚 1,100 元"), ("總共三千一", "總共 3,000")])
    }

    func testOneSecondOfALength() {
        assertSame([("a ten second pause", "a 10-second pause"), ("a ninety second video", "a 1.5-minute video"), ("the thirty second floor", "the 32nd floor"), ("five second graders came", "5 second graders came"), ("ten second hand shops", "10 second-hand shops")])
        assertDifferent([("a ten second pause", "a 10-minute pause"), ("a six minute mile", "a 6-second mile"), ("a ninety second video", "a 90-minute video"), ("the thirty second floor", "the 33rd floor"), ("five second graders came", "6 second graders came")])
    }

    func testOneOrTwoOfAUnit() {
        assertSame([("a cup or two of tea", "1–2 cups of tea"), ("an hour or two", "1–2 hours"), ("a mile or two", "1 or 2 miles"), ("it takes a day or two", "it takes one or two")])
        assertDifferent([("a cup or two of tea", "2–3 cups of tea"), ("an hour or two", "1–2 days"), ("a mile or two", "1 or 2 km"), ("a cup or two of tea", "1–2 slices of tea")])
    }

    func testAPartOfAUnitNeedsTheUnit() {
        assertSame([("a quarter teaspoon", "1/4 tsp"), ("half a pound of cheese", "1/2 lb of cheese"), ("半磅咖啡豆", "0.5 磅咖啡豆"), ("兩噸半的砂", "2.5 噸的砂"), ("一・五リットル買いました", "1.5L買いました"), ("오 리터 샀어요", "5L 샀어요"), ("走了四分之三公里", "走了 0.75 公里")])
        assertDifferent([("走了四分之三公里", "走了 0.75 箱"), ("보름 정도 걸려요", "15상자 정도 걸려요"), ("a quarter teaspoon", "1/4 bag"), ("半磅咖啡豆", "0.5 箱咖啡豆"), ("兩噸半的砂", "2.5 車的砂"), ("一・五リットル買いました", "1.5本買いました"), ("오 리터 샀어요", "5상자 샀어요")])
    }

    /// 七日 is a date or seven days, so it is a week only where the words beside it say so.
    func testDaysAndDates() {
        assertSame([
            ("十四日以内に", "2週間以内に"), ("七日ほどで", "1週間ほどで"), ("七日未満", "1週間未満"), ("會議在七日", "會議在 7 日"), ("三日内到貨", "3 天内到貨"), ("連續七日下雨", "連續 1 週下雨"),
            ("七日までに", "7日までに"), ("칠 일 안에", "일주일 안에"), ("칠 일에 만나요", "7일에 만나요"), ("사흘 안에", "3일 안에"), ("보름 정도", "15일 정도"), ("in a fortnight", "in two weeks"),
            ("하루 이틀이면", "1~2일이면"), ("three business days", "3 business days"), ("三營業日", "3 營業日"), ("삼 영업일", "3영업일"),
        ])
        assertDifferent([
            ("十四日以内に", "14週間以内に"), ("七日ほどで", "7時間ほどで"), ("七日未満", "7か月未満"), ("會議在七日", "會議在 7 週後"), ("三日内到貨", "3 小時内到貨"), ("連續七日下雨", "連續 2 週下雨"),
            ("七日までに", "7時までに"), ("칠 일 안에", "칠 주 안에"), ("칠 일에 만나요", "일주일에 만나요"), ("사흘 안에", "3시간 안에"), ("보름 정도", "15주 정도"), ("in a fortnight", "in two days"),
            ("하루 이틀이면", "2~3일이면"), ("three business days", "3 weeks"), ("三營業日", "3 週"), ("삼 영업일", "3주"),
        ])
    }

    /// 九時十五分 is a time, and 三時 no three hours.
    func testTimesAndLengthsStayApart() {
        assertSame([
            ("九時十五分の電車", "9:15の電車"), ("九點十五分的車", "9:15 的車"), ("아홉 시 십오 분의 기차", "9:15의 기차"), ("九時半の電車", "9:30の電車"), ("午後の三時", "15:00"),
            ("會議三點開始", "會議 3:00 開始"), ("拿了三點", "拿了 3 分"), ("十五分の一", "1/15"), ("십오 분의 일", "1/15"),
            ("這支影片三分二十秒", "這支影片 3:20"), ("an hour or two", "1–2 hours"), ("a mile or two", "1 or 2 miles"), ("a cup or two of tea", "1–2 cups of tea"), ("一兩個小時", "1–2 小時"),
        ])
        assertDifferent([
            ("九時十五分の電車", "9:50の電車"), ("九點十五分的車", "9:05 的車"), ("아홉 시 십오 분의 기차", "9:50의 기차"), ("九時半の電車", "9:15の電車"), ("午後の三時", "13:00"),
            ("會議三點開始", "會議 3 小時開始"), ("会議は三時です", "会議は3時間です"), ("회의는 세 시예요", "회의는 3시간이에요"), ("the meeting takes three hours", "the meeting is at 3:00"),
            ("十五分の一", "1/5"), ("십오 분의 일", "1/5"),
            ("這支影片三分二十秒", "這支影片 3:30"), ("an hour or two", "1–2 days"), ("a mile or two", "1 or 2 km"), ("a cup or two of tea", "2–3 cups of tea"), ("一兩個小時", "1–2 天"),
        ])
    }

    func testTemperaturesBelowZero() {
        assertSame([
            ("零下五度", "-5°C"), ("氷点下五度です", "-5℃です"), ("영하 오 도", "-5°C"), ("five degrees below zero", "-5°"), ("it is ten below zero.", "it is -10."), ("twenty below last night", "-20° last night"),
            ("two floors below us", "2 floors below us"), ("five percent below last year", "5% below last year"),
        ])
        assertDifferent([
            ("零下五度", "5°C"), ("氷点下五度です", "5℃です"), ("영하 오 도", "5°C"), ("five degrees below zero", "5°"), ("it is ten below zero.", "it is 10."), ("twenty below last night", "-2° last night"),
        ])
    }

    /// "Second" is an ordinal only beside words that rank or date something.
    func testPlacesInARanking() {
        assertSame([
            ("he came in second", "he came in 2nd"), ("on the second floor", "on the 2nd floor"), ("on June first", "on June 1"), ("wait a second", "wait a second"),
            ("the second item costs five dollars", "the second item costs $5"), ("이 등 했어요", "2등 했어요"), ("이 등은 어두워요", "이 등은 어둡습니다"),
        ])
        assertDifferent([
            ("he came in second", "he came in 3rd"), ("on the second floor", "on the 3rd floor"), ("on June first", "on June 3"), ("이 등 했어요", "3등 했어요"),
            ("the second item costs five dollars", "the second item costs $2"),
        ])
    }

    func testSpoonsAndMeat() {
        assertSame([
            ("兩大匙醬油", "2 大匙醬油"), ("一湯匙", "15 ml"), ("大さじ二杯", "大さじ2"), ("설탕 두 큰술", "설탕 2큰술"), ("two tablespoons", "2 tbsp"), ("三小匙", "1 大匙"), ("한 근", "600g"),
        ])
        assertDifferent([
            ("兩大匙醬油", "2 小匙醬油"), ("一湯匙", "5 ml"), ("大さじ二杯", "小さじ2"), ("설탕 두 큰술", "설탕 2작은술"), ("two tablespoons", "2 tsp"), ("三小匙", "3 大匙"), ("한 근", "60g"),
        ])
    }

    /// A unit that is left out, that is not understood or that may be several others changes nothing.
    func testUnitsThatSayNothing() {
        assertSame([
            ("體重七十", "體重 70 公斤"), ("三個蘋果", "3 顆蘋果"), ("時速一百公里", "100 公里"), ("三節課", "3 節課"), ("車速大概一百公里", "100 km/h"), ("三到五公斤", "3–5 kg"), ("一百 M 的網路", "100 Mbps 的網路"),
            ("十キロ走りました", "10km走りました"), ("一キロの肉", "1kgの肉"), ("오백 밀리 맥주", "500ml 맥주"), ("thirty minutes", "30 m"), ("it's seventy degrees", "It's 70°F."), ("今天三十度", "今天 30°C"), ("向左轉九十度", "向左轉 90°"),
            ("這台用美金報價，總共五百塊", "這台以美金報價，總共 500 美元"), ("一美元換三十塊", "1 美元換 30 元"), ("營收 3.5M 美元", "營收 350 萬美元"), ("五克拉的鑽石", "5 克拉的鑽石"), ("iPhone 十升級", "iPhone 10 升級"),
            // A price for each of them, and no 20 gallons.
            ("twenty a gallon", "$20 a gallon"), ("five a pound", "$5 a pound"), ("fifty an hour", "$50 an hour"), ("eighteen hundred a month", "$1,800 a month"),
            ("三到五公斤", "3–5 kg"), ("三から五キロ", "3〜5kg"), ("二、三日", "2〜3日"),
            ("the twenty second floor", "The 22nd floor."), ("five dollars an hour", "$5 an hour"),
        ])
    }

    /// An ID may be longer than any amount. Nothing is worked out from it, and nothing overflows.
    func testVeryLongNumbersHaveNoUnit() {
        let id = "12345678901234567", other = "12345678901234568", long = String(repeating: "9", count: 200)
        for unit in ["公尺", "GB", "km/h", "坪", "°C", "美元", "天", "週", "年", "小時", " miles an hour", "ギガ", "킬로미터"] {
            assertSame([(id + unit, id + unit), (long + unit, long + unit)])
            assertDifferent([(id + unit, other + unit), (long + unit, String(long.dropLast()) + "8" + unit)])
        }
        assertSame([("https://example.com/\(id)/\(other)", "https://example.com/\(id)/\(other)"), (id + " 公分", id + " 公尺")])
    }

    func testScoresAndThousandsOfTokens() {
        assertSame([("平均七十八點六分", "平均 78.6 分"), ("評價八點六分", "評價 8.6 分"), ("八點六分出發", "8:06 出發"), ("八千個 token", "8K token"), ("five thousand users", "5K users")])
        assertDifferent([("平均七十八點六分", "平均 76.8 分"), ("評價八點六分", "評價 6.8 分"), ("八點六分出發", "8:16 出發"), ("八千個 token", "80K token"), ("8K token", "8 token")])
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
