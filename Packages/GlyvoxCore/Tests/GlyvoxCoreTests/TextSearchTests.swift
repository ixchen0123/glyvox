import XCTest
@testable import GlyvoxCore

/// AD-395: one way of comparing words for every search.
final class TextSearchTests: XCTestCase {
    private func found(_ query: String, in text: String) throws -> Bool { try XCTUnwrap(TextSearch(query)).matches(text) }

    func testCaseAccentsAndWidthMakeNoDifference() throws {
        for (text, query) in [
            ("La reunión es hoy", "reunion"), ("La reunion es hoy", "reunión"), ("Reunión", "REUNIÓN"),
            ("Привет, Москва", "москва"), ("Ещё раз", "еще"), ("Élan", "élan"), ("Hello", "hello"),
            ("ΑΘΗΝΑ", "αθήνα"), ("İstanbul", "istanbul"), ("ＡＢＣ１２３", "abc123"), ("カタカナ", "ｶﾀｶﾅ"),
            // Letters written as two scalars, on either side.
            ("e\u{301}lan", "élan"), ("élan", "e\u{301}lan"), ("か\u{3099}っこう", "がっこう"),
            // One letter that is written as two.
            ("Hauptstraße", "strasse"), ("Hauptstrasse", "straße"),
            ("請確認預算表。", "預算表"), ("会議のレポート", "レポート"), ("회의 일정", "일정"), ("समीक्षा कल है", "कल"),
            ("ship it 👍🏽", "👍🏽"), ("two\nlines", "o\nl"),
        ] { XCTAssertTrue(try found(query, in: text), "\(query) in \(text)") }
    }

    func testDifferentLettersStayDifferent() throws {
        for (text, query) in [
            ("かっこう", "がっこう"), ("がっこう", "かっこう"), ("ハン", "パン"), ("하국", "한국"), ("की", "कि"),
            ("ひらがな", "ヒラガナ"), ("預算", "预算"), ("Hello", "help"), ("ab", "abc"), ("", "a"),
        ] { XCTAssertFalse(try found(query, in: text), "\(query) in \(text)") }
    }

    func testEveryOtherCharacterStandsForItself() throws {
        XCTAssertFalse(try found("a_b", in: "a1b"))
        XCTAssertFalse(try found("a%b", in: "a12b"))
        XCTAssertFalse(try found(".*", in: "anything"))
        XCTAssertTrue(try found("100%", in: "send 100% today"))
        XCTAssertTrue(try found("snake_case", in: "use Snake_Case here"))
        XCTAssertTrue(try found("C:\\temp", in: "in c:\\Temp"))
    }

    /// What SQLite's `LIKE` found before is still found, also a consonant without its vowel sign.
    func testTheSameLettersAlwaysMatch() throws {
        let texts = ["कि", "ไม้", "مُحَمَّد", "👩‍👩‍👧", "x² + ½", "नमस्ते दुनिया", "co\u{AD}operate"]
        for text in texts {
            for scalar in text.unicodeScalars where !scalar.properties.isWhitespace {
                XCTAssertTrue(try found(String(scalar), in: text), "U+\(String(scalar.value, radix: 16)) in \(text)")
            }
        }
    }

    func testSpacesAroundTheQueryDoNotCount() throws {
        XCTAssertNil(TextSearch(""))
        XCTAssertNil(TextSearch(" \n\u{3000}"))
        XCTAssertTrue(try found("  budget\n", in: "the Budget"))
    }

    func testAWholeName() throws {
        XCTAssertTrue(try XCTUnwrap(TextSearch("почта")).isAll(of: "Почта"))
        XCTAssertTrue(try XCTUnwrap(TextSearch(" notes ")).isAll(of: "Notes"))
        XCTAssertFalse(try XCTUnwrap(TextSearch("Note")).isAll(of: "Notes"))
    }
}
