import Foundation
import XCTest
@testable import GlyvoxCore

@MainActor
final class AppContextTests: XCTestCase {
    /// Whole Unicode characters, excluded selection and bounds, malformed AX ranges, whitespace-only selections.
    func testSurroundingTextBoundsMalformedRangesAndSelectionDetection() throws {
        // ContextBoundsPreserveWholeUnicodeCharacters
        do {
            let context = try XCTUnwrap(AppContextReader.surroundingText("🙂abcSELECTxyz🚀",
                range: CFRange(location: 5, length: 6), maxBefore: 4, maxAfter: 4))
            XCTAssertEqual(context.before, "🙂abc")
            XCTAssertEqual(context.after, "xyz🚀")
            XCTAssertFalse(context.before.contains("\u{FFFD}"))
            XCTAssertFalse(context.after.contains("\u{FFFD}"))
        }
        // ContextExcludesSelectionAndHonorsBounds
        do {
            let context = try XCTUnwrap(AppContextReader.surroundingText("beforeSELECTafter",
                range: CFRange(location: 6, length: 6), maxBefore: 3, maxAfter: 2))
            XCTAssertEqual(context.before, "ore")
            XCTAssertEqual(context.after, "af")
            let empty = try XCTUnwrap(AppContextReader.surroundingText("text",
                range: CFRange(location: 2, length: 0), maxBefore: -1, maxAfter: 0))
            XCTAssertEqual(empty.before, "")
            XCTAssertEqual(empty.after, "")
        }
        // MalformedAXRangesDoNotOverflowOrExposeText
        do {
            for range in [CFRange(location: -1, length: 0), CFRange(location: 0, length: -1),
                          CFRange(location: Int.max, length: 1), CFRange(location: 1, length: Int.max),
                          CFRange(location: 9, length: 0)] {
                XCTAssertNil(AppContextReader.surroundingText("text", range: range, maxBefore: 1000, maxAfter: 300))
            }
        }
        // WhitespaceSelectionDoesNotEnableSelectionSpecificRefinement
        do {
            XCTAssertFalse(AppContext(selectedText: " \n\t ").hasSelection)
            XCTAssertTrue(AppContext(selectedText: " 中文🙂 ").hasSelection)
            XCTAssertFalse(AppContext.empty.hasSelection)
        }
        // ALongSelectionIsCutAndSaysSo (AD-261): characters as people count them, not bytes or UTF-16.
        do {
            let limit = AppContext.maximumSelectionCharacters
            for character in ["a", "字", "🙂", "👨‍👩‍👧‍👦", "é"] {
                var exact = AppContext(), longer = AppContext()
                exact.setSelection(String(repeating: character, count: limit))
                XCTAssertEqual(exact.selectedText?.count, limit, character)
                XCTAssertFalse(exact.exceedsSelectionLimit, character)
                longer.setSelection(String(repeating: character, count: limit + 1))
                XCTAssertEqual(longer.selectedText, exact.selectedText, character)
                XCTAssertTrue(longer.exceedsSelectionLimit, character)
                // Text set directly is measured too.
                XCTAssertTrue(AppContext(selectedText: String(repeating: character, count: limit + 1)).exceedsSelectionLimit, character)
                // A later, shorter selection clears it.
                longer.setSelection(character)
                XCTAssertFalse(longer.exceedsSelectionLimit, character)
            }
            XCTAssertFalse(AppContext.empty.exceedsSelectionLimit)
            // Blank text at the start does not hide the rest.
            var blankStart = AppContext()
            blankStart.setSelection(String(repeating: " ", count: limit) + "text")
            XCTAssertTrue(blankStart.hasSelection)
            let read = AppContextReader(reading: { AppContext(bundleId: "com.apple.mail", appName: "Mail", selectedText: String(repeating: "字", count: limit + 1)) }).readSelection()
            XCTAssertEqual(read.selectedText?.count, limit)
            XCTAssertTrue(read.exceedsSelectionLimit)
            XCTAssertNil(read.bundleId, "What the Edit shortcut reads goes to refinement (AD-361)")
            XCTAssertNil(read.appName)
            // A request carries exactly as much as the reader keeps. PromptBuilder holds its own
            // number because its source is bound to the prompt evaluation.
            for (count, isWhole) in [(limit, true), (limit + 1, false)] {
                let request = RefineRequest(transcript: "Shorten it", profile: RefinementProfile.defaults[0], baseRules: "",
                                            context: AppContext(selectedText: String(repeating: "a", count: count - 1) + "Z"),
                                            family: .general, dictionary: [])
                XCTAssertEqual(PromptBuilder.userMessage(for: request).contains("aZ\n</selected_text>"), isWhole)
            }
        }
    }

}
