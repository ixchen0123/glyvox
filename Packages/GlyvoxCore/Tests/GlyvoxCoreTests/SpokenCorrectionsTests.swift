import XCTest
@testable import GlyvoxCore

/// AD-427: what refinement made of words the speaker took back.
final class SpokenCorrectionsTests: XCTestCase {
    private func holds(_ raw: String, _ final: String) -> [DictationFlag] {
        HighRiskFlags.holdingSend(HighRiskFlags.flags(raw: raw, final: final))
    }

    private func asks(_ raw: String, _ final: String) -> Bool {
        ReviewMarks.compare(raw: raw, final: final).marks.contains { $0.level == .check }
    }

    func testNegatingWhatTheSpeakerSettledOnHoldsTheSend() {
        for (raw, final) in [
            ("我們約星期四不對是星期五下午兩點見", "我們約星期四，不是星期五下午兩點見。"),
            ("週一不對週二早上開會", "是週一而不是週二早上開會。"),
            ("約三點不對約四點", "約三點而不是四點。"),
            ("訂位五個人喔不對六個人", "訂位五個人，不是六個人。"),
            ("寄給小陳不對寄給小林", "寄給小陳，不是小林。"),
            ("找王經理不對找李經理簽名", "找王經理，不是李經理簽名。"),
            ("send it to john no i mean jane by friday", "Send it to John, not Jane, by Friday."),
            ("let's meet at three no at four", "Let's meet at three, not at four."),
            ("we ship on thursday no wait friday", "We ship on Thursday, not Friday."),
            ("book six seats no wait eight seats", "Book six seats instead of eight."),
            ("call anna sorry maya after lunch", "Call Anna, not Maya, after lunch."),
            ("木曜日いや金曜日にしましょう", "金曜日ではなく木曜日にしましょう。"),
            ("六枚じゃなくて八枚予約して", "八枚じゃなくて六枚予約して。"),
            ("목요일 아니 금요일에 만나요", "금요일이 아니라 목요일에 만나요."),
            // Both begin alike, the day is written in another way, or a filler follows the cue.
            ("寄給陳小明不對陳小華", "寄給陳小明，不是陳小華。"),
            ("約星期四下午三點不對星期五下午三點", "約星期四下午三點，不是星期五下午三點。"),
            ("send it to john smith no wait john miller", "Send it to John Smith, not John Miller."),
            ("約禮拜四不對禮拜五", "約週四，不是週五。"),
            ("星期四不對啦是星期五", "星期四，不是星期五。"),
            ("thursday no wait um friday", "Thursday, not Friday."),
        ] {
            XCTAssertFalse(holds(raw, final).isEmpty, final)
            XCTAssertTrue(asks(raw, final), final)
        }
        XCTAssertEqual(holds("我們約星期四不對是星期五下午兩點見", "我們約星期四，不是星期五下午兩點見。").map(\.text), ["不是"])
    }

    func testKeepingWhatTheSpeakerTookBackHoldsTheSend() {
        for (raw, final) in [
            ("我們約星期四不對是星期五下午兩點見", "我們約星期四下午兩點見。"),
            ("木曜日いや金曜日にしましょう", "木曜日にしましょう。"),
            ("목요일 아니 금요일에 만나요", "목요일에 만나요."),
            ("다섯 개 아니 여섯 개 주세요", "다섯 개 주세요."),
            ("send it to john no i mean jane by friday", "Send it to John by Friday."),
            ("寄給小陳不對寄給小林", "寄給小陳。"),
            ("寄給小陳我說錯了寄給小林", "寄給小陳。"),
            ("寄给小陈我说错了寄给小林", "寄給小陳。"),
            ("寄給陳小明我說錯了寄給陳小華", "寄給陳小明。"),
            ("send it to john smith no wait john miller", "Send it to John Smith."),
            ("i'm at the office no sorry at home", "I'm at the office."),
        ] {
            XCTAssertFalse(holds(raw, final).isEmpty, final)
            XCTAssertTrue(asks(raw, final), final)
        }
    }

    /// Words that take something back also apologise, ask and answer, often between two alike things.
    func testWordsThatTakeNothingBackAddNoFlag() {
        for (raw, final) in [
            ("開會是星期四不是星期五", "開會是星期四，不是星期五。"),
            ("這樣不對我們再想想", "這樣不對，我們再想想。"),
            ("抱歉星期四不行星期五可以", "抱歉，星期四不行，星期五可以。"),
            ("星期四不行不好意思星期五可以嗎", "星期四不行，不好意思，星期五可以嗎？"),
            ("會議三點不好意思四點我有事", "會議三點，不好意思，四點我有事。"),
            ("是星期四對不對星期五也可以嗎", "是星期四對不對？星期五也可以嗎？"),
            ("是不是星期五不對我記錯了", "是不是星期五？不對，我記錯了。"),
            ("三樓不對稱四樓才對稱", "三樓不對稱，四樓才對稱。"),
            ("數字不對是五萬不是三萬", "數字不對，是五萬，不是三萬。"),
            ("星期四不對嗎星期五呢", "星期四不對嗎？星期五呢？"),
            ("sorry thursday does not work friday does", "Sorry, Thursday does not work. Friday does."),
            ("thursday is full sorry friday is not", "Thursday is full. Sorry, Friday is not."),
            ("i actually have two no three is fine", "I actually have two. No, three is fine."),
            ("at three no at four yes", "At three, no. At four, yes."),
            ("no friday works better than thursday", "No, Friday works better than Thursday."),
            ("木曜はすみません金曜なら行けます", "木曜はすみません。金曜なら行けます。"),
            ("三時は無理ですすみません四時なら大丈夫です", "三時は無理です。すみません、四時なら大丈夫です。"),
            ("목요일은 죄송해요 금요일은 괜찮아요", "목요일은 죄송해요. 금요일은 괜찮아요."),
            ("월요일 아니 화요일에 가요", "화요일에 가요."),
            ("寄給小陳我說錯了寄給小林", "寄給小林。"),
            // Said without taking anything back, and written in other words.
            ("他以為我說錯了什麼", "他以為我講錯了話。"),
            ("場所を間違えたみたいです", "場所を間違えました。"),
            ("予定が違ったので連絡します", "予定が違うので連絡します。"),
            ("이건 아니 그러니까 다시 할게요", "이건 다시 할게요."),
            // It is what was taken back that the text negates, though both begin alike.
            ("寄給陳小明不對陳小華", "寄給陳小華，不是陳小明。"),
            ("約星期四下午三點不對星期五下午三點", "不是星期四下午三點，是星期五下午三點。"),
            ("send it to john smith no wait john miller", "Send it to John Miller, not John Smith."),
            // The words are still there, with a comma between them.
            ("i'm at the office no sorry gotta go", "I'm at the office. No, sorry, I've got to go."),
            // Part of another word.
            ("このアプリは使いやすいので二時に送ります", "このアプリは使いやすいため、二時に送ります。"),
        ] {
            XCTAssertEqual(holds(raw, final), [], raw)
        }
    }

    /// Not caught, as before AD-427. 訂六張票喔不是八張票 can mean either, so it is not guessed.
    func testKnownMisses() {
        for (raw, final) in [
            ("訂六張票喔不是八張票", "訂六張票，不是八張票。"),
            ("下午兩點啊不是是三點集合", "下午兩點，不是三點集合。"),
            // The first half is gone, which nothing here looks for.
            ("火曜はいやだ水曜がいい", "火曜がいい。"),
            ("목요일은 아니에요 금요일이에요", "목요일이에요. 금요일이에요."),
            // The cue the other way round, Japanese names, and a name without the verb that led to the first one.
            ("thursday wait no friday", "Thursday, not Friday."),
            ("田中さんいや鈴木さんに送って", "鈴木さんではなく田中さんに送って。"),
            ("田中さんいや鈴木さんに送って", "田中さんに送って。"),
            ("寄給小陳我說錯了小林", "寄給小陳。"),
        ] {
            XCTAssertEqual(holds(raw, final), [], raw)
        }
    }
}
