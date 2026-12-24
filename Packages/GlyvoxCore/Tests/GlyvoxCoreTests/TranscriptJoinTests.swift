import XCTest
@testable import GlyvoxCore

/// AD-307: the space between two decoded pieces of one recording.
final class TranscriptJoinTests: XCTestCase {
    func testEachLanguageKeepsItsOwnSpacingAtTheSeam() {
        let cases: [([String], String)] = [
            // English and Spanish.
            (["We ship on Friday", "and test on Monday."], "We ship on Friday and test on Monday."),
            (["Nos vemos el lunes.", "¿Qué hora prefieres?"], "Nos vemos el lunes. ¿Qué hora prefieres?"),
            (["Hola", "¡Qué bien!"], "Hola ¡Qué bien!"),
            // Japanese, Simplified and Traditional Chinese.
            (["会議は三時からです。", "資料を送ってください"], "会議は三時からです。資料を送ってください"),
            (["カレンダ", "ーを開く"], "カレンダーを開く"),
            (["我们明天开会", "讨论预算"], "我们明天开会讨论预算"),
            (["我們明天開會，", "討論預算。"], "我們明天開會，討論預算。"),
            (["他說", "「明天見」"], "他說「明天見」"),
            // Korean puts a space between words; Thai does not.
            (["회의를 시작합니다.", "다음 안건"], "회의를 시작합니다. 다음 안건"),
            (["내일", "오후"], "내일 오후"),
            (["พรุ่งนี้ช่วยส่ง", "รายงานให้ฉันด้วย"], "พรุ่งนี้ช่วยส่งรายงานให้ฉันด้วย"),
            (["أرسل التقرير", "غدًا"], "أرسل التقرير غدًا"), (["कल रिपोर्ट", "भेजनी है"], "कल रिपोर्ट भेजनी है"),
        ]
        for (parts, expected) in cases { check(parts, expected) }
    }

    func testMarksNumbersNamesAndAddresses() {
        let cases: [([String], String)] = [
            // Full-width marks carry their own spacing; closing marks stay with their word.
            (["部署到 main", "，然後測試"], "部署到 main，然後測試"), (["先開會。", "Next step"], "先開會。Next step"),
            (["Done", ", next"], "Done, next"), (["Really", "?"], "Really?"), (["我們開會.", "然後"], "我們開會.然後"),
            (["see (", "page two)"], "see (page two)"), (["the plan", "(draft)"], "the plan (draft)"),
            // Numbers.
            (["version", "2.5"], "version 2.5"), (["總共", "300 元"], "總共 300 元"), (["up 20", "% today"], "up 20% today"),
            // Code and addresses: nothing is guessed about a name cut in two.
            (["edit", ".env first"], "edit .env first"), (["run", "git push"], "run git push"),
            (["open https://", "example.com/a"], "open https://example.com/a"),
            (["go to example.com/a", "and sign in"], "go to example.com/a and sign in"),
            (["call user_id", "next"], "call user_id next"),
        ]
        for (parts, expected) in cases { check(parts, expected) }
    }

    /// Between Chinese or Japanese and Latin text, each model has its own habit.
    func testMixedSeamsFollowTheRecordingsOwnSpacing() {
        // Without an example: letters apart, digits not.
        check(["我們用", "Swift"], "我們用 Swift")
        check(["第", "3"], "第3")
        // Whisper and SenseVoice write none; Qwen3-ASR usually writes both.
        check(["我用Swift寫", "Python也會"], "我用Swift寫Python也會")
        check(["我用 Swift 寫", "Python 也會"], "我用 Swift 寫 Python 也會")
        check(["我們用", "Swift寫App給他"], "我們用Swift寫App給他")
        check(["買 3 個", "5 天後到"], "買 3 個 5 天後到")
        // FireRedASR2 writes a space before English only.
        check(["用 SWIFT寫", "APP"], "用 SWIFT寫 APP")
        check(["用 SWIFT寫 APP", "給他"], "用 SWIFT寫 APP給他")
        // Marks between the two say nothing.
        check(["好，Swift", "很好"], "好，Swift 很好")
        // The habit is read from the whole recording, wherever the seam is.
        check(["我們", "PR", "用Git合併Code再部署"], "我們PR用Git合併Code再部署")
    }

    func testEmptyPiecesAndOuterSpaceDisappearButWordsNever() {
        XCTAssertEqual(TranscriptJoin.join([]), "")
        check(["", " only ", "\n"], "only")
        let pieces = ["Hola", "¿qué", "我們", "，用", "PR#12", "https://", "a.b/c?d=e", "でした。", "ภาษา", "ไทย", "안녕", "...", "3", "%"]
        for first in pieces { for second in pieces { for third in pieces {
            let joined = TranscriptJoin.join([first, second, third])
            XCTAssertEqual(joined.filter { $0 != " " }, first + second + third)
            XCTAssertFalse(joined.contains("  "))
        } } }
    }

    func testSegmentsAreSeparatedOnceTheNextOneIsKnown() {
        func words(_ texts: [String], timing: TranscriptWord.Timing? = .segment) -> [TranscriptWord] {
            texts.enumerated().map { .init(start: Double($0.offset), end: Double($0.offset + 1), text: $0.element, timing: timing) }
        }
        let parts = ["我們先看", "PR", "，然後", "Hello there.", "¿Listo?"]
        var document: [TranscriptWord] = []
        for word in words(parts) { document = TranscriptJoin.separated(document + [word], from: document.count) }
        XCTAssertEqual(document.map(\.text).joined(), "我們先看 PR，然後 Hello there. ¿Listo?")
        XCTAssertEqual(document, TranscriptJoin.separated(document), "Deciding again changes nothing")
        // A document saved with the earlier rule, continued.
        XCTAssertEqual(TranscriptJoin.separated(words(["Okay. ", "，好"]), from: 1).map(\.text), ["Okay.", "，好"])
        // Whisper's words carry their own spaces.
        let timed = words(["Hello", " there", "."], timing: nil)
        XCTAssertEqual(TranscriptJoin.separated(timed), timed)
    }

    private func check(_ parts: [String], _ expected: String, line: UInt = #line) {
        XCTAssertEqual(TranscriptJoin.join(parts), expected, line: line)
    }
}
