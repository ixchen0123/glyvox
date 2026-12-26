import AppKit
import Foundation
import GlyvoxCore
import XCTest

final class ReviewDraftTests: XCTestCase {
    private func item(_ original: String, _ proposed: String, at location: Int,
                      reasons: Set<ReviewMark.Reason> = [.number]) -> DictationReview.Item {
        DictationReview.Item(reasons: reasons, original: original, proposed: proposed,
                             range: NSRange(location: location, length: (proposed as NSString).length))
    }

    func testOriginalReplacesOnlyItsOwnWordsAndLaterRangesFollow() {
        var draft = ReviewDraft(proposed: "Deposit 50, rest 7000.",
                                items: [item("15", "50", at: 8), item("70", "7000", at: 17)])
        draft.choose(0, .original)
        XCTAssertEqual(draft.text, "Deposit 15, rest 7000.")
        XCTAssertEqual(draft.composed.ranges[1], NSRange(location: 17, length: 4))
        draft.choose(1, .original)
        XCTAssertEqual(draft.text, "Deposit 15, rest 70.")
        XCTAssertEqual(draft.composed.ranges, [NSRange(location: 8, length: 2), NSRange(location: 17, length: 2)])
        XCTAssertNil(draft.nextOpen(after: 0))
    }

    func testRemovedWordsComeBackWithTheirSpacesAndCJKStaysUnspaced() {
        var english = ReviewDraft(proposed: "Delete it.", items: [item("do not", "", at: 0, reasons: [.negation])])
        english.choose(0, .original)
        XCTAssertEqual(english.text, "do not Delete it.")
        XCTAssertEqual(english.composed.ranges, [NSRange(location: 0, length: 6)])
        var chinese = ReviewDraft(proposed: "寄。", items: [item("先不要", "", at: 0, reasons: [.negation])])
        chinese.choose(0, .original)
        XCTAssertEqual(chinese.text, "先不要寄。")
    }

    func testDroppingAddedWordsLeavesOneSpace() {
        var draft = ReviewDraft(proposed: "Ask John and Mary to review it.",
                                items: [item("", "and Mary", at: 9, reasons: [.name])])
        draft.choose(0, .original)
        XCTAssertEqual(draft.text, "Ask John to review it.")
        var tail = ReviewDraft(proposed: "Call me never.", items: [item("", "never", at: 8, reasons: [.negation])])
        tail.choose(0, .original)
        XCTAssertEqual(tail.text, "Call me.")
    }

    /// AD-403: the dictated answer brings its unit back, and the refined one keeps the text as it is.
    func testAChangedUnitIsAnsweredWithItsNumber() {
        for (raw, final, dictated) in [
            ("桌子寬九十公分", "桌子寬 90 公尺。", "桌子寬 九十公分。"),
            ("the room is fifty square meters", "The room is 50 square feet.", "The room is fifty square meters."),
        ] {
            let review = DictationReview(transcript: Transcript(text: raw, engine: "test", latencyMs: 1), final: final, sampleCount: 16_000)
            var draft = ReviewDraft(review: review)
            XCTAssertEqual(draft.rows.count, 1, raw)
            draft.choose(0, .proposed)
            XCTAssertEqual(draft.text, final)
            draft.choose(0, .original)
            XCTAssertEqual(draft.text, dictated)
        }
    }

    func testTypedWordsNormalizeToTheMatchingAnswer() {
        var draft = ReviewDraft(proposed: "Pay 50.", items: [item("15", "50", at: 4)])
        draft.choose(0, .typed("15"))
        XCTAssertEqual(draft.rows[0].choice, .original)
        draft.choose(0, .typed("16"))
        XCTAssertEqual(draft.rows[0].choice, .typed("16"))
        XCTAssertEqual(draft.text, "Pay 16.")
        draft.choose(0, .typed(""))
        XCTAssertEqual(draft.text, "Pay.")
    }

    func testUndoAndRedoRestoreAnswersTogether() {
        var draft = ReviewDraft(proposed: "50 to 15", items: [item("15", "50", at: 0), item("50", "15", at: 6)])
        XCTAssertFalse(draft.canUndo)
        draft.choose(0, .original)
        draft.choose(1, .original)
        XCTAssertEqual(draft.text, "15 to 50")
        draft.undo()
        XCTAssertEqual(draft.text, "15 to 15")
        XCTAssertFalse(draft.rows[1].answered)
        draft.undo()
        XCTAssertEqual(draft.text, "50 to 15")
        XCTAssertFalse(draft.canUndo)
        draft.redo()
        XCTAssertEqual(draft.text, "15 to 15")
        // Choosing the same answer again only marks the row answered once.
        draft.choose(0, .original)
        draft.undo()
        XCTAssertEqual(draft.text, "50 to 15")
    }

    func testStaleOrOverlappingRangesNeverChangeText() {
        let draft = ReviewDraft(proposed: "50 apples", items: [
            item("15", "50", at: 0), item("1", "5", at: 0), item("9", "99", at: 30),
            DictationReview.Item(reasons: [.number], original: "2", proposed: "x", range: NSRange(location: 3, length: 1)),
        ])
        XCTAssertEqual(draft.rows.count, 1)
        XCTAssertEqual(draft.text, "50 apples")
    }

    func testAnswersFollowTheEvidence() {
        let unsure = DictationReview.Item(reasons: [.uncertain], original: "Mara", proposed: "Mara",
                                          range: NSRange(location: 0, length: 4))
        let identifier = DictationReview.Item(reasons: [.identifier], original: "kubectl", proposed: "kubectl",
                                              range: NSRange(location: 0, length: 7))
        XCTAssertTrue(ReviewDraft.Row(item: unsure).typesAnswer)
        XCTAssertTrue(ReviewDraft.Row(item: identifier).editsOnly)
        XCTAssertFalse(ReviewDraft.Row(item: item("15", "50", at: 0)).editsOnly)
    }

    func testExcerptKeepsTwoLinesAroundTheMarkAndMarksCutEnds() {
        let font = NSFont.systemFont(ofSize: 13)
        let bold = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let words = (1...80).map { "word\($0)" }.joined(separator: " ")
        let text = words + " amount 3000 " + words
        let range = (text as NSString).range(of: "3000")
        let excerpt = ReviewExcerpt.make(text: text, range: range, width: 300, font: font, markFont: bold)
        XCTAssertEqual(excerpt.mark, "3000")
        XCTAssertTrue(excerpt.before.hasPrefix("…") && excerpt.after.hasSuffix("…"))
        XCTAssertEqual(excerpt.lines, 2)
        XCTAssertLessThan(excerpt.plain.count, text.count / 4)

        let short = ReviewExcerpt.make(text: "Pay 50.", range: NSRange(location: 4, length: 2), width: 300,
                                       font: font, markFont: bold)
        XCTAssertEqual(short.plain, "Pay 50.")
        XCTAssertEqual(short.lines, 1)

        let removed = ReviewExcerpt.make(text: "Delete it.", range: NSRange(location: 0, length: 0), ghost: "do not",
                                         width: 300, font: font, markFont: bold)
        XCTAssertTrue(removed.struck)
        XCTAssertEqual(removed.mark, "do not")
    }

    func testEveryReviewSampleOpensWithItsRows() {
        for language in ["en", "es", "ja", "zh-Hans", "zh-Hant"] {
            let rows = { (state: ReviewSamples.State) in ReviewDraft(review: ReviewSamples.review(state, language: language)).rows }
            XCTAssertEqual(rows(.number).count, 1, "number \(language)")
            XCTAssertEqual(rows(.misheard).count, 1, "misheard \(language)")
            XCTAssertTrue(rows(.misheard)[0].typesAnswer, "misheard \(language)")
            XCTAssertGreaterThanOrEqual(rows(.three).count, 3, "three \(language)")
            XCTAssertGreaterThan(rows(.overflow).count, 4, "overflow \(language)")
            XCTAssertEqual(rows(.removal).count, 1, "removal \(language)")
        }
    }

    /// Answers keep their natural widths while both fit; otherwise the longer gives
    /// way first, and neither goes below the minimum.
    func testAnswersShareTheWidthLongerGivesWayFirst() {
        func widths(_ natural: [CGFloat], _ available: CGFloat) -> [CGFloat] {
            ReviewAnswersLayout.widths(natural: natural, available: available, spacing: 8, minimum: 64)
        }
        XCTAssertEqual(widths([90, 150], 260), [90, 150])
        XCTAssertEqual(widths([90, 200], 260), [90, 162])
        XCTAssertEqual(widths([180, 200], 260), [126, 126])
        XCTAssertEqual(widths([100, 100], 100), [64, 64])
        XCTAssertEqual(widths([300], 200), [200])
    }

    /// A busy Mac can create the field after the update that asked for it. The
    /// field must still take the focus, or typing would reach the answer keys.
    @MainActor
    func testAFieldMadeLateStillTakesTheFocus() async throws {
        let session = ReviewSession(review: ReviewSamples.review(.three, language: "en"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let keys = ReviewKeyView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        keys.session = session
        session.keyView = keys
        window.contentView?.addSubview(keys)
        func mainQueueDrained() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }

        session.start()
        await mainQueueDrained()
        XCTAssertTrue(window.firstResponder === keys)
        session.beginEditing(1)
        await mainQueueDrained()
        XCTAssertTrue(window.firstResponder === keys, "No field exists yet")

        let field = ReviewTextField(string: "words")
        field.frame = NSRect(x: 0, y: 40, width: 200, height: 24)
        session.register(field, for: 1)
        window.contentView?.addSubview(field)
        await mainQueueDrained()
        XCTAssertNotNil(field.currentEditor())
        XCTAssertEqual(session.fieldFocused, 1)

        // A field that arrives after the focus moved on leaves it alone.
        session.focus(0)
        await mainQueueDrained()
        let late = ReviewTextField(string: "late")
        session.register(late, for: 1)
        window.contentView?.addSubview(late)
        await mainQueueDrained()
        XCTAssertNil(late.currentEditor())
        XCTAssertTrue(window.firstResponder === keys)
    }
}
