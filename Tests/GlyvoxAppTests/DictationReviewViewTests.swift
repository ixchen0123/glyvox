import Foundation
import GlyvoxCore
import XCTest

final class DictationReviewViewTests: XCTestCase {
    private func item(_ original: String, _ proposed: String, at offset: Int?) -> DictationReviewItem {
        DictationReviewItem(original: original, proposed: proposed, context: "stale",
                            range: offset.map { NSRange(location: $0, length: proposed.utf16.count) },
                            isApproximate: false)
    }

    func testReasonsReflectTheFlagEvenWhenTheWordingIsUnchanged() {
        var word = item("Friday", "Friday", at: 0)
        let reasons = DictationFlag.Kind.allCases.map { kind in
            word.kind = kind
            return word.reason
        }
        XCTAssertFalse(reasons.contains(""))
        XCTAssertEqual(Set(reasons).count, DictationFlag.Kind.allCases.count)
        XCTAssertFalse(word.hasDifferentWording)
        XCTAssertTrue(item("15", "50", at: 0).hasDifferentWording)
        XCTAssertEqual(Set(DictationFlag.Kind.allCases.map { kind in
            word.kind = kind
            return word.heading
        }).count, reasons.count)
    }

    func testExpandedSentenceFollowsTheDraftWithoutMovingTheHighlight() throws {
        let prefix = String(repeating: "語音 ", count: 10)
        let suffix = String(repeating: " test", count: 10)
        let amount = item("15", "50", at: prefix.utf16.count)
        var draft = DictationReviewDraft(proposed: prefix + "50" + suffix, items: [amount])
        draft.apply(.choose(0, .restore), onChangeDraft: nil)
        let full = try XCTUnwrap(draft.context(at: 0, expanded: true))
        XCTAssertEqual(full.before, prefix)
        XCTAssertEqual(full.word, "15")
        XCTAssertEqual(full.after, suffix)
        XCTAssertNotEqual(full, draft.context(at: 0))
    }

    func testRecoveringAClearedWordPreservesItsCurrentEditAndRange() {
        var draft = DictationReviewDraft(proposed: "50", items: [item("15", "50", at: 0)])
        draft.apply(.choose(0, .edit), onChangeDraft: nil)
        draft.apply(.replace(0, "3,000"), onChangeDraft: nil)
        draft.apply(.replace(0, ""), onChangeDraft: { _ in XCTFail() })
        XCTAssertTrue(draft.canRecover)
        XCTAssertEqual(draft.textToKeep, "3,000")
        var recovered: String?
        draft.apply(.recover, onChangeDraft: { recovered = $0 })
        XCTAssertEqual(recovered, "3,000")
        XCTAssertEqual(draft.choice(at: 0), .edit)
        XCTAssertEqual(draft.context(at: 0)?.word, "3,000")
        draft.apply(.choose(0, .keep), onChangeDraft: nil)
        draft.apply(.choose(0, .edit), onChangeDraft: nil)
        XCTAssertEqual(draft.text, "3,000")
    }

    func testRecoveryUsesThePreviewAndNeverOverwritesSubsequentTyping() {
        var draft = DictationReviewDraft(proposed: "Use 50", items: [item("15", "50", at: 4)])
        draft.apply(.fullText("Use 17"), onChangeDraft: nil)
        draft.apply(.fullText("  "), onChangeDraft: { _ in XCTFail() })
        XCTAssertTrue(draft.canRecover)
        XCTAssertEqual(draft.textToKeep, "Use 17")
        draft.apply(.recover, onChangeDraft: nil)
        XCTAssertEqual(draft.text, "Use 17")
        XCTAssertFalse(draft.canReplace(at: 0))
        XCTAssertFalse(draft.canRecover)
        draft.apply(.fullText("U"), onChangeDraft: nil)
        draft.apply(.fullText(""), onChangeDraft: nil)
        XCTAssertEqual(draft.textToKeep, "U")
        draft.apply(.recover, onChangeDraft: nil)
        XCTAssertEqual(draft.text, "U")
        draft.apply(.fullText(""), onChangeDraft: nil)
        draft.apply(.fullText("New"), onChangeDraft: nil)
        draft.apply(.recover, onChangeDraft: { _ in XCTFail() })
        XCTAssertEqual(draft.text, "New")
        XCTAssertEqual(draft.textToKeep, "New")
    }

    func testRepeatedAmountsFollowTheExactOccurrenceEvenWhenAnEarlierEditGrows() throws {
        // Both amounts look identical. The emoji occupies two UTF-16 code units.
        var draft = DictationReviewDraft(proposed: "📦 50 / 50", items: [
            item("15", "50", at: 8), item("3,000", "50", at: 3)
        ])
        var changes: [String] = []
        let changed: (String) -> Void = { changes.append($0) }
        XCTAssertEqual(draft.context(at: 0), DictationReviewDraft.Context(before: "📦 50 / ", word: "50", after: ""))
        draft.apply(.choose(1, .restore), onChangeDraft: changed)
        XCTAssertEqual(draft.context(at: 0), DictationReviewDraft.Context(before: "📦 3,000 / ", word: "50", after: ""))
        draft.apply(.choose(0, .edit), onChangeDraft: changed)
        draft.apply(.replace(0, "九十"), onChangeDraft: changed)
        XCTAssertEqual(draft.context(at: 1), DictationReviewDraft.Context(before: "📦 ", word: "3,000", after: " / 九十"))
        let focus = try XCTUnwrap(draft.context(at: 0))
        XCTAssertEqual(focus.word, "九十")
        XCTAssertEqual(String(focus.highlighted.characters), draft.text)
        XCTAssertEqual(changes, ["📦 3,000 / 50", "📦 3,000 / 九十"])
    }

    func testUntouchedEditorFollowsTheLatestChoiceWithoutChangingTheDraft() {
        var draft = DictationReviewDraft(proposed: "50", items: [item("15", "50", at: 0)])
        var changes: [String] = []
        let changed: (String) -> Void = { changes.append($0) }
        draft.apply(.choose(0, .edit), onChangeDraft: changed)
        draft.apply(.choose(0, .restore), onChangeDraft: changed)
        draft.apply(.choose(0, .edit), onChangeDraft: changed)
        XCTAssertEqual(draft.context(at: 0)?.word, "15")
        XCTAssertEqual(draft.textToKeep, "15")
        // An unchanged binding write must not turn the preview into a custom value.
        draft.apply(.replace(0, "15"), onChangeDraft: changed)
        draft.apply(.choose(0, .keep), onChangeDraft: changed)
        draft.apply(.choose(0, .edit), onChangeDraft: changed)
        XCTAssertEqual(draft.replacement(at: 0), "50")
        XCTAssertEqual(draft.text, "50")
        XCTAssertEqual(changes, ["15", "50"])
    }

    func testRecoveryPreservesWhetherEachWordWasActuallyEdited() {
        var draft = DictationReviewDraft(proposed: "50 20", items: [item("15", "50", at: 0), item("10", "20", at: 3)])
        draft.apply(.choose(0, .restore), onChangeDraft: nil)
        draft.apply(.choose(0, .edit), onChangeDraft: nil)
        draft.apply(.choose(1, .edit), onChangeDraft: nil)
        draft.apply(.replace(1, "300"), onChangeDraft: nil)
        draft.apply(.replace(1, ""), onChangeDraft: nil)
        draft.apply(.replace(0, ""), onChangeDraft: nil)
        XCTAssertTrue(draft.canRecover)
        draft.apply(.recover, onChangeDraft: nil)
        XCTAssertEqual(draft.text, "15 ")
        for index in 0...1 {
            draft.apply(.choose(index, .keep), onChangeDraft: nil)
            draft.apply(.choose(index, .edit), onChangeDraft: nil)
        }
        XCTAssertEqual(draft.text, "50 ")
        XCTAssertEqual(draft.replacement(at: 1), "")
    }

    func testSwitchingChoicesPreservesEditsAndOnlyReportsActualChanges() {
        var draft = DictationReviewDraft(proposed: "A 20", items: [item("10", "20", at: 2)])
        var changes: [String] = []
        let changed: (String) -> Void = { changes.append($0) }
        draft.apply(.choose(0, .restore), onChangeDraft: changed)
        draft.apply(.choose(0, .edit), onChangeDraft: changed)
        XCTAssertEqual(draft.replacement(at: 0), "10")
        draft.apply(.replace(0, "15"), onChangeDraft: changed)
        draft.apply(.replace(0, "15"), onChangeDraft: changed)
        draft.apply(.choose(0, .keep), onChangeDraft: changed)
        draft.apply(.choose(0, .edit), onChangeDraft: changed)
        XCTAssertEqual(draft.context(at: 0)?.word, "15")
        XCTAssertEqual(changes, ["A 10", "A 15", "A 20", "A 15"])
    }

    func testSwitchingToAnAmbiguousWordNeverShowsAnAmountFromBeforeTheEdit() {
        let tail = " fooBar fooBar " + String(repeating: "後續說明。", count: 33)
        let ambiguous = DictationReviewItem(original: "fooBar", proposed: "fooBar",
                                           context: "50 fooBar fooBar…", range: nil, isApproximate: true)
        var draft = DictationReviewDraft(proposed: "50" + tail, items: [item("15", "50", at: 0), ambiguous])
        XCTAssertGreaterThan(draft.text.utf16.count, 160)
        XCTAssertEqual(draft.unlocatedContext(at: 1), ambiguous.context)

        draft.apply(.choose(0, .restore), onChangeDraft: nil)
        XCTAssertEqual(draft.text, "15" + tail)
        XCTAssertNil(draft.context(at: 1))
        XCTAssertNil(draft.unlocatedContext(at: 1))
        XCTAssertEqual(draft.context(at: 0)?.word, "15")

        draft.apply(.choose(0, .edit), onChangeDraft: nil)
        draft.apply(.replace(0, "3,000"), onChangeDraft: nil)
        XCTAssertEqual(draft.text, "3,000" + tail)
        XCTAssertNil(draft.unlocatedContext(at: 1))
        draft.apply(.choose(0, .keep), onChangeDraft: nil)
        XCTAssertEqual(draft.unlocatedContext(at: 1), ambiguous.context)
        draft.apply(.fullText("25" + tail), onChangeDraft: nil)
        XCTAssertNil(draft.unlocatedContext(at: 1))
    }

    func testFullTextInvalidatesOldRangesWithoutLosingEarlierChanges() {
        var draft = DictationReviewDraft(proposed: "50 then stop", items: [
            item("15", "50", at: 0), item("not", "", at: nil)
        ])
        XCTAssertNil(draft.context(at: 1))
        draft.apply(.choose(0, .restore), onChangeDraft: nil)
        draft.apply(.fullText("15 then stop"), onChangeDraft: nil)
        XCTAssertTrue(draft.canReplace(at: 0))
        var changes: [String] = []
        draft.apply(.fullText("15 then continue"), onChangeDraft: { changes.append($0) })
        XCTAssertFalse(draft.canReplace(at: 0))
        XCTAssertNil(draft.context(at: 0))
        draft.apply(.choose(0, .keep), onChangeDraft: { changes.append($0) })
        XCTAssertEqual(draft.text, "15 then continue")
        XCTAssertEqual(changes, [draft.text])
    }

    func testUnsafeRangesNeverHighlightOrReplaceAnUnrelatedWord() {
        for items in [[item("A", "12", at: 0), item("B", "23", at: 1)],
                      [item("A", "12", at: 1)], [item("A", "12", at: Int.max)]] {
            var draft = DictationReviewDraft(proposed: "123", items: items)
            XCTAssertFalse(draft.canReplace(at: 0))
            XCTAssertNil(draft.context(at: 0))
            draft.apply(.choose(0, .restore), onChangeDraft: { _ in XCTFail() })
            XCTAssertEqual(draft.text, "123")
        }
    }

    func testLongExcerptKeepsTheSelectedOccurrenceBetweenWholeCharacters() throws {
        let side = String(repeating: "🧑🏽‍💻", count: 20)
        let draft = DictationReviewDraft(proposed: side + "42" + side,
                                         items: [item("24", "42", at: side.utf16.count)])
        let context = try XCTUnwrap(draft.context(at: 0))
        XCTAssertEqual(context.before, "…" + String(side.suffix(16)))
        XCTAssertEqual(context.word, "42")
        XCTAssertEqual(context.after, String(side.prefix(16)) + "…")
    }

    func testClearingEditorKeepsLastNonemptyEditForBothExitPaths() {
        var draft = DictationReviewDraft(proposed: "Use 50", items: [item("15", "50", at: 4)])
        var latest: String?
        draft.apply(.choose(0, .restore), onChangeDraft: { latest = $0 })
        draft.apply(.fullText("   "), onChangeDraft: { latest = $0 })
        XCTAssertTrue(draft.isBlank)
        XCTAssertEqual(draft.textToKeep, "Use 15")
        XCTAssertEqual(latest, draft.textToKeep)
        draft.apply(.fullText("New"), onChangeDraft: { latest = $0 })
        XCTAssertFalse(draft.isBlank)
        XCTAssertEqual(latest, "New")
        XCTAssertEqual(draft.textToKeep, "New")
    }

    func testRemovingAWordShowsTheGapWithoutPastingTheMarker() {
        var draft = DictationReviewDraft(proposed: "甲不去", items: [item("", "不", at: 1)])
        draft.apply(.choose(0, .restore), onChangeDraft: nil)
        XCTAssertEqual(draft.context(at: 0), DictationReviewDraft.Context(before: "甲", word: "", after: "去"))
        XCTAssertEqual(draft.text, "甲去")
    }
}
