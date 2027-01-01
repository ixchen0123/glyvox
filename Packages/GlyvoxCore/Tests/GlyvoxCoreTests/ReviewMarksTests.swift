import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-190: what review before pasting marks in the full text. Punctuation, case,
/// width, spacing, fillers and Vocabulary replacements stay unmarked; numbers,
/// negations, names, identifiers and unsure words are marked to check; any
/// other rewording is marked as changed.
final class ReviewMarksTests: XCTestCase {
    /// One expected mark: its level, its reasons and the words on each side.
    private struct Expected: Equatable, CustomStringConvertible {
        let level: ReviewMark.Level
        let reasons: Set<ReviewMark.Reason>
        let original: String
        let proposed: String
        var description: String { "\(level) \(reasons.map(\.rawValue).sorted()) [\(original)]→[\(proposed)]" }
    }

    private func check(_ reason: ReviewMark.Reason, _ original: String, _ proposed: String) -> Expected {
        Expected(level: .check, reasons: [reason], original: original, proposed: proposed)
    }

    private func changed(_ reason: ReviewMark.Reason, _ original: String, _ proposed: String) -> Expected {
        Expected(level: .changed, reasons: [reason], original: original, proposed: proposed)
    }

    private func assertMarks(_ cases: [(String, String, [Expected])], file: StaticString = #filePath, line: UInt = #line) {
        for (raw, final, expected) in cases {
            let result = ReviewMarks.compare(raw: raw, final: final)
            let marks = result.marks.map {
                Expected(level: $0.level, reasons: $0.reasons, original: $0.original, proposed: $0.proposed)
            }
            XCTAssertEqual(marks, expected, "\(raw) → \(final)", file: file, line: line)
            for mark in result.marks {
                XCTAssertEqual((final as NSString).substring(with: mark.range), mark.proposed, file: file, line: line)
                if let source = mark.source {
                    XCTAssertEqual((raw as NSString).substring(with: source), mark.original, file: file, line: line)
                }
            }
        }
    }

    func testEnglish() {
        assertMarks([
            ("so i think we should ship it tomorrow", "So I think we should ship it tomorrow.", []),
            ("um can you send the report by friday", "Can you send the report by Friday?", []),
            ("set the timeout to fifteen seconds", "Set the timeout to 15 seconds.", []),
            ("we need three hundred and twenty units", "We need 320 units.", []),
            ("set the timeout to fifteen seconds", "Set the timeout to 50 seconds.", [check(.number, "fifteen", "50")]),
            ("we need three hundred units", "We need 3,000 units.", [check(.number, "three hundred", "3,000")]),
            ("do not restart the server", "Restart the server.", [check(.negation, "do not", "")]),
            ("ask john to review it", "Ask Jonathan to review it.", [check(.name, "john", "Jonathan")]),
            ("rename getUserName first", "Rename getUsername first.", [check(.identifier, "getUserName", "getUsername")]),
            ("the meeting went really well overall", "The meeting went well overall.", [changed(.removal, "really", "")]),
        ])
    }

    func testTraditionalChinese() {
        assertMarks([
            ("我覺得明天可以上線", "我覺得明天可以上線。", []),
            ("請把會議改到下午三點", "請把會議改到下午 3 點。", []),
            ("今天先不要部署", "今天先部署。", [check(.negation, "不要", "")]),
            ("我們三百塊就好", "我們三千塊就好。", [check(.number, "三百", "三千")]),
            ("請先部屬到測試機", "請先部署到測試機。", [changed(.rewording, "部屬", "部署")]),
            ("麻煩聯繫田中先生", "麻煩聯繫田仲先生。", [check(.name, "田中", "田仲")]),
        ])
    }

    func testSimplifiedChinese() {
        assertMarks([
            ("那个我们三百块就好", "我們三百塊就好。", []),
            ("明天我们开会讨论预算", "明天我們開會討論預算。", []),
            ("我们三百块就好", "我們三千塊就好。", [check(.number, "三百", "三千")]),
            ("今天先不要部署", "今天先部署。", [check(.negation, "不要", "")]),
            ("帮我联系田中先生", "幫我聯繫田仲先生。", [check(.name, "田中", "田仲")]),
            ("请先部属到测试机", "请先部署到测试机。", [changed(.rewording, "部属", "部署")]),
        ])
    }

    func testJapanese() {
        assertMarks([
            ("えーと明日の会議は十時からです", "明日の会議は10時からです。", []),
            ("あの資料を送ってください", "資料を送ってください。", []),
            ("明日の会議は十時からです", "明日の会議は11時からです。", [check(.number, "十", "11")]),
            ("田中さんに連絡してください", "田仲さんに連絡してください。", [check(.name, "田中", "田仲")]),
            ("今日は行かない", "今日は行く。", [check(.negation, "行かない", "行く")]),
            ("ファイルを保存して閉じてください", "ファイルを保存してから閉じてください。",
             [changed(.rewording, "", "から")]),
        ])
    }

    func testSpanish() {
        assertMarks([
            ("eh necesito tres mil unidades", "Necesito 3.000 unidades.", []),
            ("este creo que está bien", "Creo que está bien.", []),
            ("necesito tres mil unidades", "Necesito 4.000 unidades.", [check(.number, "tres mil", "4.000")]),
            ("no borres el archivo", "Borra el archivo.", [check(.negation, "no borres", "Borra")]),
            ("llama a juan mañana", "Llama a Julián mañana.", [check(.name, "juan", "Julián")]),
            ("envía el informe el lunes", "Envía el informe el martes.", [changed(.rewording, "lunes", "martes")]),
        ])
    }

    /// Every filler a language note tells refinement to remove, including ones
    /// of several words, is cleanup; the same words alone are still words.
    func testLanguageNoteFillersAreCleanup() {
        assertMarks([
            ("o sea el lunes volvemos y bueno revisamos el calendario", "El lunes volvemos y revisamos el calendario.", []),
            ("so you know we ship it friday", "So we ship it Friday.", []),
            ("du coup on se voit demain", "On se voit demain.", []),
            ("ну вот как бы я согласен", "Я согласен.", []),
            ("uno o dos", "Uno y dos.", [changed(.rewording, "o", "y")]),
            ("i know you are here", "I know you're here.", [changed(.rewording, "you are", "you're")]),
        ])
    }

    /// Review knows every filler a language note asks refinement to remove.
    func testFillersCoverEveryLanguageNote() throws {
        let list = try NSRegularExpression(pattern: "[Ff]illers: (.+?) (?:when used as fillers|as a filler)")
        for id in PromptBuilder.languageNoteIDs {
            let note = try XCTUnwrap(PromptBuilder.defaultLanguageNote(id))
            let matches = list.matches(in: note, range: NSRange(note.startIndex..., in: note))
            XCTAssertEqual(matches.count, 1, "\(id) lists its fillers once")
            for match in matches {
                let words = (note as NSString).substring(with: match.range(at: 1)).components(separatedBy: ", ")
                for word in words {
                    XCTAssertTrue(ReviewMarks.fillers.contains(ReviewMarks.fold(word)), "\(id): \(word)")
                }
            }
        }
    }

    /// List numbering, joined words and number words in other languages are
    /// formatting, not amounts.
    func testFormattingNeverMarksAnAmount() {
        for (raw, final) in [
            ("first buy milk then call mom", "1. Buy milk\n2. Call mom"),
            ("swift UI", "SwiftUI"),
            ("dix minutes", "10 minutes"),
            ("um zehn Uhr", "Um 10 Uhr"),
            ("sepuluh menit", "10 menit"),
            ("quatre-vingts euros", "80 euros"),
        ] {
            let marks = ReviewMarks.compare(raw: raw, final: final).marks
            XCTAssertFalse(marks.contains { $0.level == .check }, "\(raw) → \(final): \(marks)")
        }
        XCTAssertEqual(SpokenNumbers.amounts(in: "1. Buy milk\n2. Call mom").count, 0)
        XCTAssertEqual(SpokenNumbers.amounts(in: "二〇二六年").map(\.readings), [["n:2026"]])
        XCTAssertEqual(SpokenNumbers.amounts(in: "三點五公斤").map { $0.readings.contains("n:3.5") }, [true])
    }

    func testVocabularyReplacementsAreTheUsersOwnRule() {
        let entry = DictionaryEntry(term: "Glyvox", aliases: ["glyvocks"])
        let result = ReviewMarks.compare(raw: "open glyvocks settings", final: "Open Glyvox settings.", dictionary: [entry])
        XCTAssertEqual(result.marks, [])
        XCTAssertEqual(ReviewMarks.compare(raw: "open glyvocks settings", final: "Open Glyvox settings.").marks.count, 1)
    }

    func testNamesTheSpeakerAlreadyUsedAreNotChecked() {
        let raw = "the xbox build passed", final = "The Glyvox build passed."
        let isCheck: (ReviewMark) -> Bool = { $0.level == .check }
        XCTAssertEqual(ReviewMarks.compare(raw: raw, final: final).marks.filter(isCheck).count, 1)
        // A preferred Vocabulary spelling with no alias, as `<recent_terms>` would carry it.
        XCTAssertEqual(ReviewMarks.compare(raw: raw, final: final, dictionary: [DictionaryEntry(term: "Glyvox")])
            .marks.filter(isCheck), [])
        let recent = PromptBuilder.recentTerms(["Shipped the new Glyvox menu today."])
        XCTAssertEqual(recent, ["Glyvox"])
        XCTAssertEqual(ReviewMarks.compare(raw: raw, final: final, recentTerms: recent).marks.filter(isCheck), [])
        // Only the names refinement brings from there: another new name still asks.
        XCTAssertEqual(ReviewMarks.compare(raw: "the xbox build passed", final: "The Zephyr build passed.",
                                           recentTerms: recent).marks.filter(isCheck).count, 1)
    }

    func testUnsureWordsAndIdentifiersAreMarkedEvenWhenUnchanged() throws {
        let raw = "meet at the cafe on friday", final = "Meet at the café on Friday."
        let friday = (raw as NSString).range(of: "friday")
        let marks = ReviewMarks.compare(raw: raw, final: final, uncertain: [friday]).marks
        XCTAssertEqual(marks.map(\.proposed), ["café", "Friday"], "An accent is a spelling change; case alone is not")
        let mark = try XCTUnwrap(marks.last)
        XCTAssertEqual(mark.reasons, [.uncertain])
        XCTAssertEqual(mark.proposed, "Friday")

        let code = ReviewMarks.compare(raw: "open user_settings.json", final: "Open user_settings.json.",
                                       identifiers: ["user_settings.json"])
        XCTAssertEqual(code.marks.map(\.reasons), [[.identifier]])
        XCTAssertEqual(code.marks.first?.proposed, "user_settings.json")

        let guarded = ReviewMarks.compare(raw: "hello there my friend", final: "Hello there, my friend.", recognition: true)
        XCTAssertEqual(guarded.marks.map(\.reasons), [[.recognition]])
    }

    func testOnlyTwentyChecksAreListedAndRewritesKeepOnlyNewAmounts() {
        let raw = (1...25).map { "item \($0)" }.joined(separator: ", ")
        let final = (1...25).map { "item \($0 + 100)" }.joined(separator: ", ")
        let result = ReviewMarks.compare(raw: raw, final: final)
        XCTAssertEqual(result.marks.filter { $0.level == .check }.count, ReviewMarks.maximumListed)
        XCTAssertEqual(result.hiddenChecks, 25 - ReviewMarks.maximumListed)
        XCTAssertEqual(result.marks.count, 25)

        let rewrite = ReviewMarks.compare(
            raw: "so basically what i wanted to say is that the launch went fine and people liked it",
            final: "Launch recap: customers responded positively; 40 sign-ups on day one.")
        XCTAssertTrue(rewrite.rewritten)
        XCTAssertEqual(rewrite.marks.map(\.proposed), ["40"])
        XCTAssertTrue(rewrite.marks.allSatisfy { $0.level == .check && $0.reasons == [.number] })
    }

    /// Removing words is ordinary cleanup unless they carried an amount, a
    /// negation or a name; a "no" that takes back what was just said is not one.
    func testRemovalsAndSelfCorrectionsOnlyCheckWhatMatters() {
        func checks(_ raw: String, _ final: String) -> [Set<ReviewMark.Reason>] {
            ReviewMarks.compare(raw: raw, final: final).marks.filter { $0.level == .check }.map(\.reasons)
        }
        for (raw, final) in [
            ("let's meet on Tuesday no Wednesday at ten", "Let's meet on Wednesday at ten."),
            ("la reunión es el martes no perdón el miércoles", "La reunión es el miércoles."),
            ("the meeting went really really well overall", "The meeting went well overall."),
            ("我觉得礼物风格的按钮比较好", "我覺得擬物風格的按鈕比較好。"),
            ("لدينا عشرة أيام", "لدينا 10 أيام"),
            ("у нас пять дней", "У нас 5 дней."),
            // A name taken back within six words, with the later name kept.
            ("send it to Tom I mean Mara", "Send it to Mara."),
            ("send it to Tom actually Mara please", "Send it to Mara, please."),
            ("寄給王小明 不對 陳大文", "寄給陳大文。"),
            ("寄給王小明 我是說陳大文", "寄給陳大文。"),
            ("田中さんじゃなくて佐藤さんに送って", "佐藤さんに送って。"),
            ("envíalo a Tomás mejor dicho a Mara", "Envíalo a Mara."),
        ] {
            XCTAssertEqual(checks(raw, final), [], raw)
        }
        XCTAssertEqual(checks("Ask John and Mary to review it.", "Ask John to review it."), [[.name]])
        XCTAssertEqual(checks("send it to Tom", "Send it."), [[.name]], "Nothing corrects Tom")
        XCTAssertEqual(checks("三部だけ印刷して", "印刷して。"), [[.number]])
        XCTAssertEqual(checks("we have no time today", "We have time today."), [[.negation]])
        XCTAssertEqual(checks("el servidor no funciona", "El servidor funciona."), [[.negation]])
        XCTAssertEqual(checks("لدينا عشرة أيام", "لدينا 12 يوما").count, 1)
    }

    /// The text after taking the dictated words back at every place to check.
    private func dictated(_ raw: String, _ final: String) -> String {
        let text = NSMutableString(string: final)
        for mark in ReviewMarks.compare(raw: raw, final: final).marks.filter({ $0.level == .check }).reversed() {
            text.replaceCharacters(in: mark.range, with: mark.original)
        }
        return text as String
    }

    /// AD-403: a changed unit is one place with its number, or taking the dictated words back would keep the wrong unit.
    func testAChangedUnitIsOnePlaceWithItsNumber() {
        for (raw, final, places, dictatedText) in [
            ("請買五百公克的麵粉", "請買 500 公斤的麵粉。", [("五百公克", "500 公斤")], "請買 五百公克的麵粉。"),
            ("桌子寬九十公分", "桌子寬 90 公尺。", [("九十公分", "90 公尺")], "桌子寬 九十公分。"),
            ("the room is fifty square meters", "The room is 50 square feet.", [("fifty square meters", "50 square feet")], "The room is fifty square meters."),
            ("請買 500 公克的麵粉", "請買 500 公斤的麵粉。", [("500 公克", "500 公斤")], "請買 500 公克的麵粉。"),
            ("請買五百公克的麵粉", "請買500公斤的麵粉。", [("五百公克", "500公斤")], "請買五百公克的麵粉。"),
            ("add five hundred grams of flour", "Add 500 kilograms of flour.", [("five hundred grams", "500 kilograms")], "Add five hundred grams of flour."),
            ("記憶體要三十五 GB", "記憶體要 35 MB。", [("三十五 GB", "35 MB")], "記憶體要 三十五 GB。"),
            // The number changed as well.
            ("請買五百公克的麵粉", "請買 300 公斤的麵粉。", [("五百公克", "300 公斤")], "請買 五百公克的麵粉。"),
            ("the limit is fifty miles per hour", "The limit is 50 kilometers per hour.", [("fifty miles per hour", "50 kilometers per hour")], "The limit is fifty miles per hour."),
            ("部屋は二十平方メートルです", "部屋は20平方キロメートルです。", [("二十平方メートル", "20平方キロメートル")], "部屋は二十平方メートルです。"),
            ("请买五百克的面粉", "请买 500 公斤的面粉。", [("五百克", "500 公斤")], "请买 五百克的面粉。"),
            ("櫃子寬九十公分，深六十公分", "櫃子寬 90 公尺，深 60 公尺。", [("九十公分", "90 公尺"), ("六十公分", "60 公尺")], "櫃子寬 九十公分，深 六十公分。"),
            // A unit written before its number.
            ("i paid six thousand yen for it", "I paid $6,000 for it.", [("six thousand yen", "$6,000")], "I paid six thousand yen for it."),
            ("it was €55 at the door", "It was $55 at the door.", [("€55", "$55")], "It was €55 at the door."),
            // One unit for two numbers.
            ("shipping takes three to five days", "Shipping takes 3 to 7 weeks.", [("three to five days", "3 to 7 weeks")], "Shipping takes three to five days."),
            ("加三到五公克的鹽", "加 3–5 公斤的鹽。", [("三到五公克", "3–5 公斤")], "加 三到五公克的鹽。"),
            // Almost every word changed, so only the amounts are listed.
            ("파일 크기가 700메가예요. 메일로는 못 보내요.", "파일 크기가 700GB입니다. 메일로는 못 보냅니다.", [("700메가", "700GB")], "파일 크기가 700메가입니다. 메일로는 못 보냅니다."),
            ("這個課程一共六個禮拜", "這個課程一共 6 個月。", [("六個禮拜", "6 個月")], "這個課程一共 六個禮拜。"),
        ] as [(String, String, [(String, String)], String)] {
            let marks = ReviewMarks.compare(raw: raw, final: final).marks
            XCTAssertEqual(marks.map { [$0.original, $0.proposed] }, places.map { [$0.0, $0.1] }, "\(raw) → \(final)")
            XCTAssertTrue(marks.allSatisfy { $0.level == .check && $0.reasons.contains(.number) }, raw)
            for mark in marks { XCTAssertEqual((final as NSString).substring(with: mark.range), mark.proposed, raw) }
            XCTAssertEqual(dictated(raw, final), dictatedText, raw)
            let left = SpokenNumbers.match(raw: raw, final: dictated(raw, final))
            XCTAssertTrue(left.added.isEmpty && left.missing.isEmpty, raw)
        }
    }

    /// Amounts that say the same open nothing, an unchanged unit stays out of the place, and so do other changed words.
    func testOnlyAChangedUnitJoinsItsNumber() {
        assertMarks([
            ("走一千公尺", "走 1 公里。", [changed(.rewording, "公尺", "公里")]),
            ("買半公斤的糖", "買 500 公克的糖。", [changed(.rewording, "公斤", "公克")]),
            ("買五百公斤的米", "買 300 公斤的米。", [check(.number, "五百", "300")]),
            ("買五百公克的麵粉跟糖", "買 500 公斤的麵粉和糖。", [check(.number, "五百公克", "500 公斤"), changed(.rewording, "跟", "和")]),
            ("it goes fifty miles per hour fast", "It goes 50 kilometers per hour quickly.",
             [check(.number, "fifty miles per hour", "50 kilometers per hour"), changed(.rewording, "fast", "quickly")]),
        ])
    }

    /// In a sentence written anew, two numbers with one unit are listed once: places never overlap.
    func testARangeInARewrittenSentenceIsOnePlace() {
        let raw = "그 상자는 무게가 3에서 5그램이에요. 메일로는 못 보내요.", final = "해당 박스의 중량은 3–5kg입니다. 이메일 발송은 불가합니다."
        let marks = ReviewMarks.compare(raw: raw, final: final).marks
        XCTAssertEqual(marks.map { [$0.original, $0.proposed] }, [["3에서 5그램", "3–5kg"]])
    }

    func testManyChangedUnitsAreComparedQuickly() {
        let start = ContinuousClock.now
        let marks = ReviewMarks.compare(raw: String(repeating: "買五百公克的麵粉，", count: 400), final: String(repeating: "買 500 公斤的麵粉，", count: 400)).marks
        XCTAssertEqual(marks.count, 400)
        XCTAssertTrue(marks.allSatisfy { $0.original == "五百公克" && $0.proposed == "500 公斤" })
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(20))
    }

    /// Only some terms are split into words, and the answer is that of splitting all of them.
    func testVocabularyHoldsTheWordsOfItsTerms() {
        let terms = ["Glyvox", "SwiftUI", "getUserName", "C++", "3kg", "5G", "K歌", "Café Noir", "Cafe\u{301}", "O’Neill", "Straße", "ΟΔΥΣΣΕΥΣ", "臺灣大學", "台积电",
                     "東京タワー", "ｶﾞｷﾞ", "ＡＢＣ商店", "서울역", "iPhone 17", "3getUser", "foo_bar", "a--flag", "Vitamin C", "三百公克", "U.S.A", "cannot", "`npm`", "Ёлка", "أحمد", "กรุงเทพ", " spaced "]
        let entries = terms.map { DictionaryEntry(term: $0, aliases: ["alias"]) }
        let all = Set(DictionaryPostProcessor.vocabulary(entries).flatMap { [ReviewMarks.fold($0)] + ReviewMarks.tokens(in: $0).map(\.key) })
        let others = ["Gly", "vox", "Swift", "swiftui", "username", "getUsername", "k", "g", "G", "歌", "Cafe", "CAFÉ", "strasse", "οδυσσευς", "台灣", "湾", "东", "タ", "ガ", "abc",
                      "서울", "phone", "Foo", "flag", "vitamin", "B", "c", "can", "npm", "елка", "أحم", "กรุง", "alias", "spaced"]
        var vocabulary = ReviewMarks.VocabularyWords(entries)
        for token in (terms + others).flatMap(ReviewMarks.tokens(in:)) where token.kind != .number {
            XCTAssertEqual(vocabulary.contains(token), all.contains(token.key), token.key)
        }
    }

    /// Splitting a long list into words before every paste took seconds.
    func testALongVocabularyIsComparedQuickly() {
        let filler = (0..<20_000).map { DictionaryEntry(term: "Kes\($0)trel", aliases: ["kes trel \($0)"]) }
        let entries = filler + [DictionaryEntry(term: "Marlow"), DictionaryEntry(term: "Glyvox", aliases: ["glyvocks"])]
        let start = ContinuousClock.now
        let marks = ReviewMarks.compare(raw: "send it to the team and open glyvocks", final: "Send it to Marlow and Tobin and open Glyvox.", dictionary: entries).marks
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))
        XCTAssertEqual(marks.map(\.reasons), [[.rewording], [.name]], "Vocabulary holds Marlow, not Tobin")
        XCTAssertEqual(ReviewMarks.compare(raw: "send it to the team", final: "Send it to Marlow.", dictionary: entries).marks.map(\.reasons), [[.rewording]])
    }
}
