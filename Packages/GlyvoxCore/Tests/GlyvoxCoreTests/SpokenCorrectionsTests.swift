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
            // AD-476: the verb that led to both names went from one of them, and a name ends in an honorific or a particle.
            ("鑰匙拿給小美不對拿給小華", "鑰匙給小美，而不是給小華"),
            ("鑰匙拿給小美不對拿給小華", "鑰匙給小美比較好，而不是給小華。"),
            ("交給王經理不對交給李經理", "給王經理，不是給李經理。"),
            ("借給小陳不對借給小林", "給小陳而非給小林。"),
            ("田中さんいや鈴木さんに送って", "鈴木さんではなく田中さんに送って。"),
            ("荷物は大阪いや神戸に送ってください", "荷物は神戸ではなく大阪に送ってください。"),
            ("열쇠는 안내 데스크에 아니 경비실에 맡겼어요", "열쇠는 경비실이 아니라 안내 데스크에 맡겼어요."),
        ] {
            XCTAssertFalse(holds(raw, final).isEmpty, final)
            XCTAssertTrue(asks(raw, final), final)
        }
        XCTAssertEqual(holds("我們約星期四不對是星期五下午兩點見", "我們約星期四，不是星期五下午兩點見。").map(\.text), ["不是"])
    }

    /// AD-476: 大阪いや神戸 takes 大阪 back, and 大阪か神戸 leaves both open.
    func testLeavingBothOpenHoldsTheSend() {
        for (raw, final, word) in [
            ("荷物は大阪いや神戸に送ってください", "荷物は大阪か神戸に送ってください", "か"),
            ("椅子は十二脚いや十五脚必要です", "椅子は十二脚か十五脚必要です", "か"),
            ("リハーサルは三時いや五時からです", "リハーサルは三時か五時からです", "か"),
            ("リハーサルは三時いや五時からです", "リハーサルは三時や五時から始まります", "や"),
            ("会議は火曜いや月曜です", "会議は火曜日か月曜日です", "か"),
            ("月曜いや木曜の朝に電話してください", "月曜か木曜の朝に電話してください", "か"),
            ("鍵は田中さんいや佐藤さんに渡してください", "鍵は田中さんか佐藤さんに渡してください", "か"),
            ("佐藤さんにいや鈴木さんにお礼のメールを書いて", "佐藤さんか鈴木さんにお礼のメールを書いて。", "か"),
            ("二時いや三時です", "二時から三時です。", "から"),
            ("寄給小陳不對寄給小林", "寄給小陳或小林。", "或"),
            ("帶給媽媽不對帶給爸爸", "帶給媽媽和爸爸。", "和"),
            ("訂六張不對八張", "訂六張或八張。", "或"),
            ("send it to john no i mean jane", "Send it to John or Jane.", "or"),
            ("the shop closes at three i mean at five", "The shop closes at three, then at five.", "then"),
            ("부산으로 아니 대구로 가는 표", "부산이나 대구로 가는 표", "이나"),
            ("두 시 아니 세 시에 만나요", "두 시나 세 시에 만나요.", "나"),
        ] {
            XCTAssertFalse(holds(raw, final).isEmpty, final)
            XCTAssertTrue(asks(raw, final), final)
            XCTAssertTrue(holds(raw, final).map(\.text).contains(word), final)
        }
    }

    /// AD-476: the words that take something back are still there, and now they take the other one back.
    func testSwappingWhatWasTakenBackHoldsTheSend() {
        for (raw, final) in [
            ("包裹寄到台中我說錯了是台南", "包裹寄到台南，我說錯了是台中。"),
            ("包裹寄到台中我說錯了是台南", "包裹寄到台南，我说错了，是台中。"),
            ("會議三點不對四點", "會議四點，不對，三點。"),
            ("荷物は大阪いや神戸に送ってください", "荷物は神戸、いや大阪に送ってください。"),
            ("send it to john no i mean jane by friday", "Send it to Jane, no, I mean John, by Friday."),
            ("두 시 아니 세 시에 만나요", "세 시, 아니 두 시에 만나요."),
        ] {
            XCTAssertFalse(holds(raw, final).isEmpty, final)
            XCTAssertTrue(asks(raw, final), final)
        }
        for (raw, final) in [
            ("包裹寄到台中我說錯了是台南", "包裹寄到臺中，我說錯了，是臺南。"),
            ("會議三點不對四點", "會議三點，不對，四點。"),
            ("荷物は大阪いや神戸に送ってください", "荷物は大阪、いや、神戸に送ってください。"),
            ("send it to john no i mean jane by friday", "Send it to John, no, I mean Jane, by Friday."),
            ("三樓不對四樓才對", "三樓不對，四樓才對。"),
        ] {
            XCTAssertEqual(holds(raw, final), [], final)
        }
    }

    /// The speaker said both, or what was taken back is gone.
    func testSayingBothAsSpokenDoesNotHoldTheSend() {
        for (raw, final) in [
            ("荷物は大阪か神戸に送ってください", "荷物は大阪か神戸に送ってください。"),
            ("椅子は十二脚か十五脚必要です", "椅子は12脚か15脚必要です。"),
            ("大阪か神戸いや京都に送って", "大阪か京都に送って。"),
            ("大阪いや神戸か京都に送って", "神戸か京都に送って。"),
            ("会議は三時か四時いや五時です", "会議は三時か五時です。"),
            ("三時いや四時は無理です", "三時か四時は無理です。"),
            // 鈴木さん was taken back, not 田中さん, though both end in さん.
            ("田中さんと鈴木さんいや佐藤さんに送って", "田中さんと佐藤さんに送って。"),
            ("山田先生いや木村先生に聞いて", "木村先生に聞いてください。"),
            // The speaker came back to the first one.
            ("민수한테 아니 지훈이한테 보내고 민수한테도 보내", "민수와 지훈이한테 보내."),
            ("荷物は大阪いや神戸に送ってください", "荷物は神戸に送ってください。"),
            ("荷物は大阪いや神戸に送ってください", "荷物は大阪ではなく神戸に送ってください。"),
            ("荷物は大阪いや神戸に送ってください", "荷物は大阪、いや神戸に送ってください。"),
            ("鑰匙拿給小美不對拿給小華", "鑰匙拿給小華。"),
            ("鑰匙拿給小美不對拿給小華", "鑰匙給小華，而不是給小美。"),
            ("星期四不對星期五或星期六", "星期五或星期六。"),
            ("兩點不對三點到四點開會", "三點到四點開會。"),
            ("from two no wait three to five", "From three to five."),
            ("田中さんいや鈴木さんは大阪ではなく神戸に行きます", "鈴木さんは大阪ではなく神戸に行きます。"),
            ("의자 열 개 아니 열두 개가 필요해요", "의자 열 개가 아니라 열두 개가 필요해요"),
        ] {
            XCTAssertEqual(holds(raw, final), [], raw)
        }
    }

    private func reversed(_ raw: String, _ final: String) -> [String] {
        let numbers = SpokenNumbers.match(raw: raw, final: final), days = SpokenDays.match(raw: raw, final: final, numbers: numbers)
        return SpokenCorrections(raw: raw, final: final, numbers: numbers, days: days).reversed.map { (final as NSString).substring(with: $0) }
    }

    /// What else changed may hold these, but the words that join or swap the two are no reason.
    func testWordsThatOnlyLookLikeBothOrSwapped() {
        for (raw, final) in [
            // The speaker came back to the first one.
            ("寄給小陳不對寄給小林和小陳", "寄給小陳和小林。"),
            ("三時いや四時かな三時か四時です", "三時か四時です。"),
            ("send it to john no i mean jane and john", "Send it to John and Jane."),
            // Nothing was taken back: an apology, an answer, or something that is wrong.
            ("會議三點不好意思四點我有事", "會議三點和四點我有事。"),
            ("did you ask john no sorry jane did", "Did you ask John and Jane?"),
            ("價格不對數量有問題", "價格和數量有問題。"),
            ("這三個不對四個", "這三個或四個。"),
            ("三樓不對四樓才對", "四樓才對，不對的是三樓。"),
            // Only one of the two is there.
            ("訂三張不對四張", "訂三張或五張。"),
            ("會議三點不對四點然後五點吃飯", "會議四點，不對，五點吃飯。"),
            ("寄給小陳不對寄給小林", "不對，寄給小陳。"),
        ] {
            XCTAssertEqual(reversed(raw, final), [], final)
        }
        // A mere "no" counts where the same word leads to both.
        XCTAssertEqual(reversed("move the call to three no to two tomorrow", "Move the call to three, then to two tomorrow."), ["then"])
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

    func testACorrectionMadeAsMeantDoesNotHoldTheSend() {
        for (raw, final) in [
            ("我們約星期四不對是星期五下午兩點見", "我們約星期五下午兩點見。"),
            ("這個方案的預算是三萬不對五萬", "這個方案的預算是五萬。"),
            ("會議在三樓喔不對四樓不要遲到", "會議在四樓，不要遲到。"),
            ("不要約星期一不對不要約星期二", "不要約星期二。"),
            ("預算兩百萬我說錯了是三百萬", "預算三百萬。"),
            ("寄給小陳不對寄給小林", "寄給小林。"),
            ("找王經理不對找李經理簽名", "找李經理簽名。"),
            ("send it to john no i mean jane by friday", "Send it to Jane by Friday."),
            ("push to staging no i mean production", "Push to production."),
            ("let's meet at three no at four", "Let's meet at four."),
            ("do not send it on monday no on tuesday", "Do not send it on Tuesday."),
            ("we have two sorry three", "We have three."),
            ("六枚じゃなくて八枚予約して", "八枚予約して。"),
            ("会議は二時いや三時からです", "会議は三時からです。"),
            // The words beside it stay, and so does the half of the day.
            ("寄給小陳不對寄給小林的媽媽", "寄給小林的媽媽。"),
            ("預算三萬美元不對五萬美元", "預算五萬美元。"),
            ("給小陳三本不對五本給小林兩本", "給小陳五本，給小林兩本。"),
            ("第三章喔不對第四章要重寫", "第四章要重寫。"),
            // Two in one text.
            ("三點不對四點開會寄給小陳不對寄給小林", "四點開會，寄給小林。"),
        ] {
            XCTAssertEqual(holds(raw, final), [], raw)
            XCTAssertFalse(asks(raw, final), raw)
        }
        // Review may still show what the text says it is not.
        XCTAssertEqual(holds("約三點不對約四點", "約四點，不是三點。"), [])
        XCTAssertEqual(holds("明天早上十點，喔不對，十點半，我們在二號出口集合。", "明天早上 10:30，我們在二號出口集合。"), [])
        XCTAssertEqual(holds("book six seats no wait eight seats", "Book eight seats instead of six."), [])
    }

    /// Every one of these held the send before AD-427. Only a sure correction may stop holding it.
    func testAnythingElseThatChangedStillHoldsTheSend() {
        for (raw, final) in [
            // Not a correction, or nobody can tell.
            ("我們覺得這樣不對我們再想想", "我們再想想。"),
            ("這個人不對這種人很危險", "這種人很危險。"),
            ("答案三不對四也不對", "答案四也不對。"),
            ("三樓不對四樓才對", "四樓才對。"),
            ("他說的不對他太太說的才對", "他太太說的才對。"),
            ("會議三點不好意思四點我有事", "會議四點，我有事。"),
            ("會議三點，不好意思，四點，我有事", "會議四點，我有事。"),
            ("我們有三萬抱歉五萬不夠", "我們有五萬，不夠。"),
            ("星期四不行不好意思星期五可以嗎", "星期四，星期五可以嗎？"),
            ("they said no wait until friday", "Wait until Friday."),
            ("i actually have two no three is fine", "I actually have three."),
            ("at three no at four yes", "At four, yes."),
            ("at three no wait four is not free", "At four."),
            ("三時いや四時は無理です", "四時です。"),
            ("三點不對四點不對五點", "五點。"),
            ("三枚で安いやつ四枚で高いやつ", "四枚で高いやつ。"),
            // One of two was made as meant, and the other was not.
            ("三點不對四點開會寄給小陳不對寄給小林", "四點開會，寄給小陳。"),
            ("三點不對四點開會寄給小陳不對寄給小林", "三點開會，寄給小林。"),
            ("約星期四不對星期五訂三桌不對五桌", "約星期五，訂三桌。"),
            ("約星期四不對星期五訂三桌不對五桌", "約星期四，不是星期五，訂五桌。"),
            ("meet on monday no wait tuesday and book six seats no wait eight seats", "Meet on Tuesday and book six seats."),
            ("send it to john no i mean jane and copy tom no i mean sara", "Send it to Jane and copy Tom, not Sara."),
            // Something else changed too.
            ("約星期四不對是星期五不要遲到", "約星期五，要遲到。"),
            ("不要約星期一不對不要約星期二", "約星期二。"),
            ("三萬不對五萬另外兩萬給小陳", "五萬，另外給小陳。"),
            ("三萬不對五萬另外兩萬給小陳", "五萬，另外三萬給小陳。"),
            ("三萬不對五萬", "五千。"),
            ("三萬不對五萬", "五萬美元。"),
            ("寄給小陳不對寄給小林", "寄給小林和小陳。"),
            ("寄給小陳不對寄給小林不要寄給小王", "寄給小林，寄給小王。"),
            ("send it to john no i mean jane not bob", "Send it to Jane and Bob."),
            // Another word went, or changed.
            ("寄給小陳不對寄給小林的媽媽", "寄給小林。"),
            ("send it to john no i mean jane doe", "Send it to Jane."),
            ("預算三萬美元不對五萬美元", "預算五萬。"),
            ("預算三萬不對五萬以上", "預算五萬以下。"),
            ("會議三點不對四點前到", "會議四點後到。"),
            ("六枚じゃなくて八枚以上予約して", "八枚予約して。"),
            ("メールは田中さんに二時いや三時に送って", "メールは鈴木さんに三時に送って。"),
            ("星期四不對是星期五", "下星期五。"),
            ("三樓不對四樓", "第四棟。"),
            ("下午三點不對四點", "四點。"),
            ("明天早上十點不對十點半集合", "明天晚上十點半集合。"),
            ("三本不對五本手冊放在櫃台然後打電話給王經理", "五本手冊放在櫃台，然後打電話給李經理。"),
            // The speaker went back to the first one.
            ("send it to john no i mean jane actually john", "Send it to Jane."),
            ("寄給小陳不對寄給小林明天早上十點以前要收到還是寄給小陳好了", "寄給小林，明天早上十點以前要收到。"),
            // Something is said to be wrong, or somebody says so.
            ("第三題不對第四題對", "第四題對。"),
            ("第三章不對第四章要重寫", "第四章要重寫。"),
            ("三個人說不對四個人說對", "四個人說對。"),
        ] {
            XCTAssertFalse(holds(raw, final).isEmpty, final)
        }
        XCTAssertTrue(asks("不要約星期一不對不要約星期二", "約星期二。"))
        XCTAssertTrue(asks("約星期四不對是星期五不要遲到", "約星期五，要遲到。"))
        XCTAssertTrue(asks("三萬不對五萬", "五萬美元。"))
    }

    /// AD-426: the short form of a unit or half of the day that was said, beside the same amount.
    func testTheShortFormOfASaidUnitIsNoNewName() {
        for (raw, final) in [
            ("the file is thirty five gigabytes", "The file is 35 GB."),
            ("it runs at three gigahertz", "It runs at 3 GHz."),
            ("it uses five megawatts", "It uses 5 MW."),
            ("電池有四千毫安時", "電池有 4,000 mAh。"),
            ("總共五百美元", "總共 500 USD。"),
            ("ファイルは三十五ギガです", "ファイルは35 GBです。"),
            ("下午三點半開會", "3:30 PM 開會。"),
            ("at seven in the morning", "At 7:00 AM."),
            ("meet at three thirty in the afternoon", "Meet at 3:30 PM."),
        ] {
            XCTAssertEqual(holds(raw, final), [], raw)
            XCTAssertFalse(asks(raw, final), raw)
        }
        for (raw, final) in [
            ("it needs thirty five gigabytes", "It needs 35 Gb."),
            ("it needs thirty five gigabytes", "It needs 35 GiB."),
            ("it needs thirty five gigabytes", "It needs 35 MB."),
            ("it uses five milliwatts", "It uses 5 MW."),
            ("總共五百塊", "總共 500 USD。"),
            ("上午三點半開會", "3:30 PM 開會。"),
            ("meet at three thirty in the morning", "Meet at 3:30 PM."),
            ("meet at three thirty", "Meet at 3:30 PM."),
            ("ask the pm at three thirty", "Ask the PM at 3:30 PM."),
            ("the patch went from ten gigs to six", "The patch went from 10 GB to 6 GB."),
            // The second one is somebody or something else.
            ("下午三點開會請產品經理參加", "3 PM 開會，請 PM 參加。"),
            ("the drive holds two terabytes for the study", "The drive holds 2 TB for the TB study."),
        ] {
            XCTAssertFalse(holds(raw, final).isEmpty, final)
        }
    }

    /// Right answers that still hold the send, because nothing here can be sure of them.
    func testKnownNeedlessHolds() {
        for (raw, final) in [
            ("訂六張不好意思八張票", "訂八張票。"),
            ("三時すみません四時に来てください", "四時に来てください。"),
            ("two no wait three people are coming", "Three people are coming."),
            ("it costs five hundred u s dollars", "It costs 500 USD."),
        ] {
            XCTAssertFalse(holds(raw, final).isEmpty, raw)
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
            ("田中さんいや鈴木さんに送って", "田中さんに送って。"),
            ("寄給小陳我說錯了小林", "寄給小陳。"),
            // The new name was also said shortly before.
            ("跟小林說寄給小陳不對小林", "跟小林說寄給小陳，不是小林。"),
            ("다섯 개 아니 여섯 개 말고 일곱 개", "일곱 개."),
            ("i want two sorry three is too many", "I want three."),
            // One negation went with 不對 and another came.
            ("寄給小陳不對寄給小林", "別寄給小林。"),
            // Only GB used to stop this one: a Chinese name that changed holds no send, with a unit or without.
            ("三十五gigabytes的檔案寄給王經理", "35 GB 的檔案寄給李經理。"),
            ("檔案寄給王經理", "檔案寄給李經理。"),
            // Whether GB is a specification cannot be told.
            ("請看第三節的 GB 規格", "請看第 3 GB 規格。"),
        ] {
            XCTAssertEqual(holds(raw, final), [], raw)
        }
    }
}
