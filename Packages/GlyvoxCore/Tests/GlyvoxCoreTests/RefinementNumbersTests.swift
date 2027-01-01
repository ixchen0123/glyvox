import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-473: a number that refinement changed is put back where it stood, and nothing else of its answer changes.
final class RefinementNumbersTests: XCTestCase {
    private func request(_ raw: String, profile: UUID = RefinementProfile.cleanID, baseRules: String = PromptBuilder.defaultBaseRules,
                         context: AppContext = .empty, dictionary: [DictionaryEntry] = [], languages: [String] = ["en", "zh", "ja", "ko"]) throws -> RefineRequest {
        RefineRequest(transcript: raw, profile: try XCTUnwrap(RefinementProfile.defaults.first { $0.id == profile }), baseRules: baseRules,
                      context: context, family: .general, dictionary: dictionary, speechLanguages: languages)
    }

    /// Every changed number stands beside an answer that looks much like it and is right.
    func testOnlyAChangedNumberIsPutBack() throws {
        let cases: [(raw: String, changed: String, putBack: String, right: [String])] = [
            ("can we meet at six to go through the last two pages", "Can we meet at seven to go through the last two pages?",
             "Can we meet at six to go through the last two pages?",
             ["Can we meet at 6 to go through the last two pages?", "Can we meet at 6:00 to go through the last 2 pages?"]),
            ("please prepare the slides for the meeting at five this afternoon", "Please prepare the slides for the meeting at six.",
             "Please prepare the slides for the meeting at five this afternoon.",
             ["Please prepare the slides for the meeting at 5 PM this afternoon."]),
            ("the repair takes um fifteen hours", "The repair takes 50 hours.", "The repair takes fifteen hours.",
             ["The repair takes 15 hours."]),
            ("we close at five pm", "We close at 6 p.m.", "We close at five pm.", ["We close at 5 p.m.", "We close at 17:00."]),
            ("fifteen people came and nobody left", "50 people came, and nobody left.", "Fifteen people came, and nobody left.",
             ["15 people came, and nobody left."]),
            ("這台電腦要四萬八千九百元比上個月便宜兩千", "這台電腦要三萬八千九百元，比上個月便宜兩千。", "這台電腦要四萬八千九百元，比上個月便宜兩千。",
             ["這台電腦要 48,900 元，比上個月便宜 2,000。", "這台電腦要 4.89 萬元，比上個月便宜兩千。"]),
            ("包裹重量是三點五公斤運費一百二十元", "包裹重量是 3.5 公斤，運費 112 元。", "包裹重量是 3.5 公斤，運費一百二十元。",
             ["包裹重量是 3.5 公斤，運費 120 元。"]),
            ("折扣是百分之十五", "折扣是 50%。", "折扣是百分之十五。", ["折扣是 15%。"]),
            ("會議改到下午三點半", "會議改到下午四點半。", "會議改到下午三點半。", ["會議改到 15:30。", "會議改到下午 3:30。"]),
            ("載了兩噸半的砂", "載了 2.5 公斤的砂。", "載了兩噸半的砂。", ["載了 2.5 噸的砂。"]),
            ("請跟李經理說明天的會議改到下午兩點", "請跟李經理說昨天的會議改到下午兩點。", "請跟李經理說明天的會議改到下午兩點。",
             ["請跟李經理說，明天的會議改到下午 2 點。"]),
            ("みっつください", "2つください。", "みっつください。", ["3つください。"]),
            ("달걀 열두 개 샀어요", "달걀 20개 샀어요.", "달걀 열두 개 샀어요.", ["달걀 12개 샀어요."]),
        ]
        for item in cases {
            let request = try request(item.raw)
            XCTAssertEqual(CheckedRefinement(item.changed, for: request).text, item.putBack)
            XCTAssertEqual(CheckedRefinement(item.changed, for: request).restored, 1, item.changed)
            XCTAssertNil(CheckedRefinement(item.changed, for: request).violation, item.changed)
            XCTAssertFalse(HighRiskFlags.flags(raw: item.raw, final: item.putBack, speechLanguages: request.speechLanguages).contains { $0.kind == .number })
            for right in item.right {
                let checked = CheckedRefinement(right, for: request)
                XCTAssertEqual(checked.text, right)
                XCTAssertEqual(checked.restored, 0, right)
                XCTAssertNil(checked.violation, right)
            }
        }
    }

    /// What may be another way to write the same, or has no certain place, is left to the flags.
    func testInDoubtNothingIsPutBack() throws {
        let cases: [(raw: String, final: String)] = [
            ("move it to four", "Move it to 16:00."),
            ("we are open nine to five", "We are open 9:00 to 17:00."),
            ("it was built in ninety six", "It was built in 1996."),
            ("we need version two six four", "We need version 2.6.4."),
            ("the sensor reads five five", "The sensor reads 5.5."),
            ("提前六十天通知", "提前 2 個月通知。"),
            ("這件打八五折", "這件打 8.5 折。"),
            ("大概三兩天會好", "大概兩三天會好。"),
            ("三萬不對五萬", "五萬。"),
            ("我們有蘋果跟香蕉", "我們有 3 顆蘋果跟香蕉。"),
            ("買了五個蘋果跟一些香蕉", "買了一些蘋果跟香蕉。"),
            ("four people came", "People came."),
            ("大約三分之二的人同意", "大約 66.7% 的人同意。"),
            ("價格是去年的兩倍", "價格是去年的 200%。"),
            ("今年十二月開始上班", "2026 年 12 月開始上班。"),
            ("大概要半天才會好", "大概要四小時才會好。"),
            ("it takes forty five minutes to an hour", "It takes 45–60 minutes."),
            // Wrong, but where the number belongs is not certain, or only half of it would go back.
            ("大概要花個五六萬", "大約要花六、七萬。"),
            ("my pace was five thirty six a mile", "My pace was 5'46\" a mile."),
            ("薬は一日二回食後に飲んでください", "薬は2日に1回、食後に飲んでください。"),
            ("这个箱子六十乘四十厘米", "这个箱子 60×40 mm。"),
            ("會議時間是三點地點在五樓", "五樓開會，時間是 4 點。"),
            ("訂五個便當三杯飲料", "訂 3 個便當、5 杯飲料。"),
            ("meet at six in room twelve", "Meet in room 12 at 7."),
        ]
        for item in cases {
            let checked = CheckedRefinement(item.final, for: try request(item.raw))
            XCTAssertEqual(checked.text, item.final)
            XCTAssertEqual(checked.restored, 0, item.final)
        }
    }

    /// Several places go back at once; one more that stays wrong means that the words as recognized are used.
    func testAnAnswerThatStillHoldsAnotherNumberIsRejected() throws {
        let two = CheckedRefinement("預算是 30 萬，會議在下午四點。", for: try request("預算是五十萬會議在下午三點"))
        XCTAssertEqual(two.text, "預算是五十萬，會議在下午三點。")
        XCTAssertEqual(two.restored, 2)
        XCTAssertNil(two.violation)
        let swapped = CheckedRefinement("這個藥每天吃一次，一次兩顆，飯後服用。", for: try request("這個藥每天吃兩次，一次一顆，吃完飯再吃。"))
        XCTAssertEqual(swapped.violation, .addsUnspoken)
        XCTAssertEqual(CheckedRefinement("這個藥每天吃兩次，一次一顆，飯後服用。", for: try request("這個藥每天吃兩次，一次一顆，吃完飯再吃。")).violation, nil)
    }

    /// The number of an example in a note refuses an answer. Once the said one is back, only other unsaid words still do.
    func testTheNumberOfAnExampleIsPutBackToo() throws {
        let cases: [(raw: String, answer: String, putBack: String)] = [
            ("the bank closes at three", "The bank closes at four.", "The bank closes at three."),
            ("we board at three and leave soon after", "We board at four and leave soon after.", "We board at three and leave soon after."),
            ("은행은 세 시에 문을 닫아요", "은행은 네 시에 문을 닫아요.", "은행은 세 시에 문을 닫아요."),
        ]
        for item in cases {
            let request = try request(item.raw)
            XCTAssertEqual(RefinementFidelity.check(output: item.answer, for: request).violation, .addsUnspoken, item.answer)
            let checked = CheckedRefinement(item.answer, for: request)
            XCTAssertEqual(checked.text, item.putBack)
            XCTAssertEqual(checked.restored, 1, item.answer)
            XCTAssertNil(checked.violation, item.answer)
        }
        for answer in ["The bank closes at four. Send it to Maya.", "The bank closes at three. Send it to Maya.", "At four."] {
            XCTAssertEqual(CheckedRefinement(answer, for: try request("the bank closes at three")).violation, .addsUnspoken, answer)
        }
    }

    /// Vocabulary and recent dictations may correct a name that holds a number. The same number elsewhere is no name.
    func testNumbersOfKnownNamesStay() throws {
        let raw = "send it to studio fifteen please"
        let known = try request(raw, dictionary: [DictionaryEntry(term: "Studio 54")])
        XCTAssertEqual(CheckedRefinement("Send it to Studio 54, please.", for: known).text, "Send it to Studio 54, please.")
        XCTAssertEqual(CheckedRefinement("Send it to Studio 54, please.", for: try request(raw)).text, "Send it to Studio fifteen, please.")
        XCTAssertEqual(CheckedRefinement("Send it to studio 50, please.", for: known).text, "Send it to studio fifteen, please.")
    }

    /// Refinement may write such a name where only a part of it was heard, which is no reason to refuse the rest.
    func testANameWithANumberDoesNotRefuseWhatWasPutBack() throws {
        let cases: [(term: String, raw: String, answer: String, putBack: String)] = [
            ("iPhone 17", "the new iphone costs three hundred dollars", "The new iPhone 17 costs 400 dollars.", "The new iPhone 17 costs three hundred dollars."),
            ("GPT-5.5", "ask gpt for a summary of three hundred words", "Ask GPT-5.5 for a summary of 400 words.", "Ask GPT-5.5 for a summary of three hundred words."),
            ("Qwen3", "qwen answered in three hundred seconds", "Qwen3 answered in 400 seconds.", "Qwen3 answered in three hundred seconds."),
            ("Windows 11", "windows needs sixty four gigabytes here", "Windows 11 needs 46 gigabytes here.", "Windows 11 needs sixty four gigabytes here."),
        ]
        for item in cases {
            let checked = CheckedRefinement(item.answer, for: try request(item.raw, dictionary: [DictionaryEntry(term: item.term)]))
            XCTAssertEqual(checked.text, item.putBack)
            XCTAssertEqual(checked.restored, 1, item.term)
            XCTAssertNil(checked.violation, item.term)
            XCTAssertEqual(CheckedRefinement(item.answer, for: try request(item.raw)).violation, .addsUnspoken, item.term)
        }
        // The same number beside the name, and another number heard in digits, still do.
        let known = [DictionaryEntry(term: "Windows 11"), DictionaryEntry(term: "iPhone 17")]
        for (raw, answer) in [("windows needs sixty four gigabytes here", "Windows 11 needs 46 gigabytes here for 11 people."),
                              ("the iphone 16 costs three hundred dollars", "The iPhone 17 costs 400 dollars.")] {
            XCTAssertEqual(CheckedRefinement(answer, for: try request(raw, dictionary: known)).violation, .addsUnspoken, answer)
        }
        // A name corrected from Vocabulary stays, as in "studio fifteen", and still holds a send.
        let raw = "the iphone sixteen costs three hundred dollars"
        let corrected = CheckedRefinement("The iPhone 17 costs 400 dollars.", for: try request(raw, dictionary: known))
        XCTAssertEqual(corrected.text, "The iPhone 17 costs three hundred dollars.")
        XCTAssertNil(corrected.violation)
        XCTAssertTrue(HighRiskFlags.holdingSend(HighRiskFlags.flags(raw: raw, final: corrected.text, vocabulary: known.map(\.term))).contains { $0.kind == .number })
    }

    /// A TASK, selected text and the person's own rules may ask for other numbers.
    func testOnlyAnUneditedCleanupIsChanged() throws {
        let raw = "the meeting is on page fifteen of the plan", other = "The meeting is on page 50 of the plan."
        XCTAssertEqual(CheckedRefinement(other, for: try request(raw)).restored, 1)
        var selected = AppContext.empty
        selected.selectedText = "page 50"
        var translated = try request(raw)
        translated.profile.task = "Double every number."
        var notes = try request(raw)
        notes.languageNoteOverrides = [try XCTUnwrap(PromptBuilder.languageNoteIDs.first): "Write numbers as you like."]
        for request in [try request(raw, profile: RefinementProfile.conciseID), try request(raw, baseRules: "Double every number."),
                        try request(raw, context: selected), translated, notes] {
            let checked = CheckedRefinement(other, for: request)
            XCTAssertEqual(checked.restored, 0)
            XCTAssertEqual(checked.text, other)
        }
    }

    /// An answer that is refused for another reason keeps that reason.
    func testARejectedAnswerIsNotRepaired() throws {
        let checked = CheckedRefinement("会議は四時に始まります。", for: try request("the meeting starts at three in the large room"))
        XCTAssertEqual(checked.violation, .changesLanguage)
        XCTAssertEqual(checked.restored, 0)
        // The four is the notes' own example (AD-433): more of the answer may come from there.
        let copied = CheckedRefinement("The meeting is at four.", for: try request("the meeting is at three"))
        XCTAssertNotNil(copied.violation)
        XCTAssertEqual(copied.restored, 0)
    }

    func testTheSameAnswerOnAThreadOfItsOwn() async throws {
        let request = try request("折扣是百分之十五")
        let checked = await CheckedRefinement.of("折扣是 50%。", for: request)
        XCTAssertEqual(checked, CheckedRefinement("折扣是 50%。", for: request))
        XCTAssertEqual(checked.text, "折扣是百分之十五。")
    }
}
