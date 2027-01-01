import AppKit
import ApplicationServices
import XCTest
@testable import GlyvoxCore

/// These tests call the production capture and insert entry points. Only OS
/// reads and the posted key event are replaced by a disposable editor.
@MainActor
final class TextDeliveryRegressionTests: XCTestCase {
    private func enableReview(_ pipeline: DictationPipeline) {
        var profile = pipeline.profiles.activeProfile
        profile.reviewBeforePasting = true
        pipeline.profiles.update(profile)
    }

    func testReviewEvidenceUsesTheSettledDestinationProfile() async throws {
        for reviewAtDestination in [false, true] {
            let fixture = try DeliveryPipelineFixture(texts: ["Use user_service"])
            defer { fixture.close() }
            let pipeline = fixture.pipeline
            pipeline.frontmostBundleID = { "test.startingApp" }
            let store = pipeline.profiles
            var destination = try XCTUnwrap(store.profiles.first { $0.id == RefinementProfile.conciseID })
            destination.reviewBeforePasting = reviewAtDestination
            store.update(destination)
            if !reviewAtDestination { enableReview(pipeline) }
            store.setChoosesProfileByApp(true)
            _ = store.addAppRule(.app(bundleID: fixture.editor.bundleID), profileID: destination.id)
            fixture.editor.range = CFRange(location: 0, length: 0)
            pipeline.startRecording()
            try await waitUntil("recording starts") { pipeline.isRecording }
            XCTAssertEqual(pipeline.recordingAtStart?.profile.id, destination.id)
            XCTAssertEqual(fixture.editor.countReads > 0, reviewAtDestination)
            pipeline.cancel()
        }
    }

    func testReviewedDictationKeepsEditedHistoryAndNewClipboardWhenTargetIsLost() async throws {
        for dropped in [false, true] {
            let fixture = try DeliveryPipelineFixture(texts: ["Use user_service"])
            defer { fixture.close() }
            let editor = fixture.editor
            enableReview(fixture.pipeline)
            fixture.pipeline.reviewBeforePaste = { _, _ in
                editor.clipboard.clearContents()
                editor.clipboard.setString("Copied during review", forType: .string)
                if dropped { editor.dropPaste = true }
                else { editor.currentField = editor.otherField }
                return .paste("Use customer_service")
            }
            // AD-278: the review closed the recording window, so nothing said that Paste had not pasted.
            var notices: [String] = [], reopened: [Bool] = []
            fixture.pipeline.onStateChange = { [weak pipeline = fixture.pipeline] state in
                guard case .notice(let text, _) = state, let pipeline else { return }
                notices.append(text)
                reopened.append(pipeline.reopensRecordingWindow)
            }
            try await fixture.dictate(toggle: false)
            try await waitUntil("the dictation ends") { !fixture.outcomes.isEmpty }
            await fixture.pipeline.finishPendingDelivery()
            XCTAssertEqual(fixture.outcomes, ["Use customer_service"])
            // A posted paste may have arrived after all, so its notice asks to look first.
            XCTAssertEqual(notices, [dropped ? "Paste couldn’t be confirmed. If the text is missing, copy it from History."
                                     : TextInserter.refusedPasteNotice])
            XCTAssertEqual(reopened, [true])
            XCTAssertFalse(fixture.pipeline.reopensRecordingWindow, "Only that notice reopens it")
            XCTAssertEqual(fixture.delivered, 0)
            XCTAssertEqual(editor.posts, dropped ? 1 : 0)
            XCTAssertTrue(editor.pasted.isEmpty)
            XCTAssertEqual(editor.clipboard.string(forType: .string), "Copied during review")
            let saved = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(saved.rawTranscript, "Use user_service")
            XCTAssertEqual(saved.finalText, "Use customer_service")
            XCTAssertEqual(saved.deliveryStatus, .notDelivered)
            XCTAssertEqual(saved.error, dropped ? "Paste couldn't be confirmed." : "Destination changed.")
        }
    }

    func testReviewedPasteKeepsDraftWhenSameRangeNowSelectsDifferentText() async throws {
        let fixture = try DeliveryPipelineFixture(texts: ["Use user_service"])
        defer { fixture.close() }
        let editor = fixture.editor
        let change = editor.clipboard.changeCount
        enableReview(fixture.pipeline)
        fixture.pipeline.reviewBeforePaste = { _, _ in
            XCTAssertEqual(editor.value, "cat")
            editor.value = "dog" // Same field and selection (0, 3).
            return .paste("Use customer_service")
        }
        try await fixture.dictate(toggle: false)
        try await waitUntil("the dictation ends") { !fixture.outcomes.isEmpty }
        await fixture.pipeline.finishPendingDelivery()
        XCTAssertEqual(editor.value, "dog")
        XCTAssertEqual(editor.posts, 0)
        XCTAssertEqual(editor.clipboard.changeCount, change)
        let saved = try XCTUnwrap(fixture.history.recent().first)
        XCTAssertEqual(saved.finalText, "Use customer_service")
        XCTAssertEqual(saved.deliveryStatus, .notDelivered)
    }

    func testReviewedPasteRechecksSelectedTextAfterStaging() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget(forReview: true)
        editor.onSystemFocusRead = { [unowned editor] in
            if editor.clipboard.string(forType: .string) == Editor.dictation { editor.value = "dog" }
        }
        let result = await inserter.insertReviewed(Editor.dictation, target: target)
        XCTAssertEqual(result.delivery, .notDelivered)
        XCTAssertEqual(editor.value, "dog")
        XCTAssertEqual(editor.posts, 0)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
    }

    func testReviewedPasteSkipsProtectedOrUnverifiableSelections() async throws {
        for scenario in ["secure", "secureCaret", "oversized", "unreadable", "lostRead"] {
            let editor = Editor()
            defer { editor.close() }
            editor.secure = scenario.hasPrefix("secure")
            if scenario == "secureCaret" { editor.range = CFRange(location: 0, length: 0) }
            if scenario == "oversized" {
                editor.value = String(repeating: "a", count: 5001)
                editor.range = CFRange(location: 0, length: 5001)
            }
            editor.unreadableTextRange = scenario == "unreadable"
            let inserter = editor.inserter()
            let target = await inserter.captureTarget(forReview: true)
            editor.unreadableTextRange = scenario == "lostRead"
            let result = await inserter.insertReviewed(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, .notDelivered, scenario)
            XCTAssertEqual(editor.posts, 0, scenario)
            XCTAssertEqual(editor.valueReads, 0, scenario)
            if editor.secure { XCTAssertEqual(editor.countReads, 0, scenario) }
            if editor.secure || scenario == "oversized" { XCTAssertEqual(editor.rangeReads, 0, scenario) }
        }
    }

    func testOrdinaryPasteCanSkipReadingSelectedText() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.delivery, .delivered)
        XCTAssertEqual(editor.value, Editor.dictation)
        XCTAssertEqual(editor.rangeReads, 0)
        await inserter.finishClipboardRestoration(immediately: true)
    }

    func testReviewedCaretKeepsEditedDraftWhenFieldChangesInPlace() async throws {
        let fixture = try DeliveryPipelineFixture(texts: ["Use user_service"])
        defer { fixture.close() }
        let editor = fixture.editor
        editor.range = CFRange(location: 3, length: 0)
        let change = editor.clipboard.changeCount
        enableReview(fixture.pipeline)
        fixture.pipeline.reviewBeforePaste = { _, _ in
            XCTAssertEqual(editor.value, "cat")
            editor.value = "dog" // Same window, field, UTF-16 length and empty selection.
            return .paste("Use customer_service")
        }
        try await fixture.dictate(toggle: false)
        try await waitUntil("the dictation ends") { !fixture.outcomes.isEmpty }
        await fixture.pipeline.finishPendingDelivery()
        XCTAssertEqual(editor.posts, 0)
        XCTAssertEqual(editor.value, "dog")
        XCTAssertEqual(editor.valueReads, 0)
        XCTAssertEqual(editor.clipboard.changeCount, change)
        let saved = try XCTUnwrap(fixture.history.recent().first)
        XCTAssertEqual(saved.finalText, "Use customer_service")
        XCTAssertEqual(saved.deliveryStatus, .notDelivered)
    }

    func testReviewedCaretSamplesOnlyBoundedUTF16NeighborsAndReadsBackJustThePaste() async throws {
        for (value, location) in [("", 0), ("   ", 0), ("🙂cat", 0), ("cat", 3),
                                  ("🙂123456🙂123456", 8),
                                  ("0123456789🙂中🙂0123456789", 12)] {
            let editor = Editor()
            defer { editor.close() }
            editor.value = value
            editor.range = CFRange(location: location, length: 0)
            let inserter = editor.inserter()
            let target = await inserter.captureTarget(forReview: true)
            let result = await inserter.insertReviewed(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, .delivered)
            XCTAssertEqual(editor.posts, 1)
            XCTAssertEqual(editor.valueReads, 0)
            XCTAssertEqual(editor.value, (value as NSString).replacingCharacters(
                in: NSRange(location: location, length: 0), with: Editor.dictation))
            XCTAssertEqual(editor.readRanges.last, NSRange(location: location, length: Editor.dictation.utf16.count))
            let samples = editor.readRanges.dropLast()
            XCTAssertEqual(samples.count, value.isEmpty ? 0 : 3)
            for sample in samples {
                let left = min(8, location)
                let right = min(8, value.utf16.count - location)
                XCTAssertEqual(sample, NSRange(location: location - left, length: left + right))
            }
            await inserter.finishClipboardRestoration(immediately: true)
        }
    }

    func testReviewedCaretRejectsMissingOrInvalidEvidenceWithoutReadingAXValue() async throws {
        for scenario in ["missingCount", "lostCount", "missingText", "lostText", "splitEmoji", "cutEdge", "pastEnd", "ordinary"] {
            let editor = Editor()
            defer { editor.close() }
            editor.value = scenario == "cutEdge" ? "123456789🙂" : "🙂cat"
            let location = scenario == "splitEmoji" ? 1 : scenario == "pastEnd" ? 6 : 2
            editor.range = CFRange(location: location, length: 0)
            editor.unreadableCount = scenario == "missingCount"
            editor.unreadableTextRange = scenario == "missingText"
            let change = editor.clipboard.changeCount
            let inserter = editor.inserter()
            let target = await inserter.captureTarget(forReview: scenario != "ordinary")
            editor.unreadableCount = scenario == "lostCount"
            editor.unreadableTextRange = scenario == "lostText"
            let result = await inserter.insertReviewed(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, .notDelivered, scenario)
            XCTAssertEqual(editor.posts, 0, scenario)
            XCTAssertEqual(editor.valueReads, 0, scenario)
            XCTAssertEqual(editor.clipboard.changeCount, change, scenario)
            if scenario == "ordinary" { XCTAssertEqual(editor.countReads, 0) }
        }
    }

    func testReviewedCaretRechecksLengthAndBothSidesAfterStaging() async throws {
        let original = "012345678🙂yzabcdef"
        // The final change is outside the eight-unit sample. Only the count differs.
        for replacement in ["01234567X🙂yzabcdef", "012345678🙃yzabcdef", original + "!"] {
            let editor = Editor()
            defer { editor.close() }
            editor.value = original
            editor.range = CFRange(location: 9, length: 0)
            let inserter = editor.inserter()
            let target = await inserter.captureTarget(forReview: true)
            editor.onSystemFocusRead = { [unowned editor] in
                if editor.clipboard.string(forType: .string) == Editor.dictation { editor.value = replacement }
            }
            let result = await inserter.insertReviewed(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, .notDelivered)
            XCTAssertEqual(editor.value, replacement)
            XCTAssertEqual(editor.posts, 0)
            XCTAssertEqual(editor.valueReads, 0)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
        }
    }

    func testReviewedPasteRejectsStaleDestinationsWithoutCopyingOrActivating() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget(forReview: true)
        let change = editor.clipboard.changeCount
        @MainActor func expectDraft(_ destination: InsertionTarget?) async {
            let result = await inserter.insertReviewed(Editor.dictation, target: destination)
            XCTAssertEqual(result.delivery, .notDelivered)
            XCTAssertEqual(result.notice, TextInserter.refusedPasteNotice)
            XCTAssertEqual(editor.clipboard.changeCount, change)
            XCTAssertEqual(editor.activations, 0)
            XCTAssertEqual(editor.posts, 0)
        }
        await expectDraft(nil)
        editor.frontmostPID = 999
        await expectDraft(target)
        editor.frontmostPID = 101
        editor.focusedWindow = editor.otherWindow
        await expectDraft(target)
        editor.focusedWindow = editor.mainWindow
        editor.systemField = editor.otherField
        await expectDraft(target)
        editor.systemField = nil
        editor.trusted = false
        await expectDraft(target)
        editor.trusted = true
        editor.range = CFRange(location: 0, length: 0)
        await expectDraft(target)
        editor.range = nil
        await expectDraft(await inserter.captureTarget(forReview: true))
    }

    /// The panel had the keyboard until it closed, and the app gets it back a moment later. Paste was
    /// refused in between, as if the field had changed.
    func testReviewedPasteWaitsUntilTheFieldHasTheKeyboardAgain() async throws {
        for returns in [true, false] {
            let editor = Editor()
            defer { editor.close() }
            let inserter = editor.inserter()
            let target = await inserter.captureTarget(forReview: true)
            let change = editor.clipboard.changeCount
            if returns { inserter.reviewedFocusTimeout = .seconds(30) }
            var reads = 0
            editor.systemField = editor.foreignField
            editor.onSystemFocusRead = { [unowned editor] in
                XCTAssertEqual(editor.clipboard.changeCount, change, "Nothing is written while it waits")
                reads += 1
                if returns, reads == 4 {
                    editor.systemField = nil
                    editor.onSystemFocusRead = nil
                }
            }
            let result = await inserter.insertReviewed(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, returns ? .delivered : .notDelivered)
            XCTAssertEqual(editor.posts, returns ? 1 : 0)
            XCTAssertEqual(editor.activations, 0)
            XCTAssertEqual(editor.value, returns ? Editor.dictation : "cat")
            await inserter.finishClipboardRestoration(immediately: true)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
        }
    }

    func testReviewedPasteRechecksFocusAndOwnershipAfterStaging() async throws {
        for replaceClipboard in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            let inserter = editor.inserter()
            let target = await inserter.captureTarget(forReview: true)
            editor.onSystemFocusRead = { [unowned editor] in
                guard editor.clipboard.string(forType: .string) == Editor.dictation else { return }
                if replaceClipboard {
                    editor.clipboard.clearContents()
                    editor.clipboard.setString("New owner", forType: .string)
                } else {
                    editor.currentField = editor.otherField
                }
            }
            let result = await inserter.insertReviewed(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, .notDelivered)
            XCTAssertEqual(editor.posts, 0)
            XCTAssertEqual(editor.clipboard.string(forType: .string), replaceClipboard ? "New owner" : Editor.previousClipboard)
        }
    }

    func testReviewedPasteFailureRestoresOnlyWhileStillOwner() async throws {
        for replaced in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            editor.rejectPost = true
            if replaced {
                editor.onPost = { [unowned editor] in
                    editor.clipboard.clearContents()
                    editor.clipboard.setString("Replacement", forType: .string)
                }
            }
            let inserter = editor.inserter()
            let target = await inserter.captureTarget(forReview: true)
            let result = await inserter.insertReviewed(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, .notDelivered)
            XCTAssertEqual(editor.posts, 1)
            XCTAssertFalse(inserter.hasPendingClipboardRestoration)
            XCTAssertEqual(editor.clipboard.string(forType: .string), replaced ? "Replacement" : Editor.previousClipboard)
        }
    }

    func testReviewedPasteRespectsClipboardReplacementAfterPosting() async throws {
        for dropped in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            editor.dropPaste = dropped
            let inserter = editor.inserter()
            inserter.restoreDelay = 0.2
            inserter.unverifiedRestoreDelay = 0.2
            let target = await inserter.captureTarget(forReview: true)
            let result = await inserter.insertReviewed(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, dropped ? .notDelivered : .delivered)
            XCTAssertEqual(editor.posts, 1)
            XCTAssertEqual(editor.valueReads, 0)
            XCTAssertEqual(editor.pasted, dropped ? [] : [Editor.dictation])
            XCTAssertTrue(inserter.hasPendingClipboardRestoration)
            editor.clipboard.clearContents()
            editor.clipboard.setString("Copy after paste", forType: .string)
            await inserter.finishClipboardRestoration(immediately: true)
            XCTAssertEqual(editor.clipboard.string(forType: .string), "Copy after paste")
        }
    }

    func testIgnoredPasteKeepsRecoveryTextAndDoesNotReportDelivery() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.dropPaste = true
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        var delivered = 0
        let result = await inserter.insert(Editor.dictation, target: target) { delivered += 1 }
        XCTAssertFalse(result.didInsert, "Posting a key event is not proof that the editor received text")
        XCTAssertNotNil(result.notice)
        XCTAssertTrue(result.noticeRequiresAttention)
        XCTAssertEqual(delivered, 0, "Unconfirmed delivery must not dismiss the HUD")
        XCTAssertEqual(editor.posts, 1, "Never retry an uncertain paste")
        XCTAssertTrue(editor.pasted.isEmpty)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
    }

    func testDelayedPasteReportsDeliveryOnlyAfterExpectedTextArrives() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.pasteDelay = .milliseconds(100)
        let inserter = editor.inserter()
        inserter.confirmationTimeout = .milliseconds(300)
        let target = await inserter.captureTarget()
        var delivered = 0
        let result = await inserter.insert(Editor.dictation, target: target) {
            delivered += 1
            XCTAssertEqual(editor.value, Editor.dictation)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
        }
        XCTAssertTrue(result.didInsert)
        XCTAssertEqual(delivered, 1)
        XCTAssertEqual(editor.posts, 1)
        await inserter.finishClipboardRestoration()
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
    }

    func testPartialPasteOrCaretMovementCannotConfirmDelivery() async throws {
        for changedText in ["Dictated text", "something else", "cat"] {
            let editor = Editor()
            defer { editor.close() }
            editor.replacement = changedText
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            let result = await inserter.insert(Editor.dictation, target: target) {
                XCTFail("A changed value/caret alone must not report success")
            }
            XCTAssertFalse(result.didInsert)
            XCTAssertNotNil(result.notice)
            XCTAssertEqual(editor.posts, 1)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
        }
    }

    func testSlowReceiverCanReadClipboardAfterConfirmationDeadline() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.pasteDelay = .milliseconds(200)
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertFalse(result.didInsert)
        XCTAssertNotNil(result.notice)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
        try await waitUntil("the slow editor takes the paste") { !editor.pasted.isEmpty }
        XCTAssertEqual(editor.value, Editor.dictation)
        XCTAssertEqual(editor.posts, 1)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
    }

    func testUnobservablePasteKeepsRecoveryTextEvenWhenItWasPosted() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.unreadableValue = true
        editor.unreadableTextRange = true
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertFalse(result.didInsert)
        XCTAssertNotNil(result.notice)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
    }

    func testConfirmedPasteReplacesUTF16SelectionAndPreservesSurroundingText() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.value = "前🙂cat後"
        editor.range = CFRange(location: 3, length: 3)
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertTrue(result.didInsert)
        XCTAssertEqual(editor.value, "前🙂" + Editor.dictation + "後")
        XCTAssertEqual(editor.posts, 1)
    }

    func testAlwaysPasteCapturesAndDeliversToNativeEditor() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        var delivered = 0
        let result = await inserter.insert(Editor.dictation, method: .paste, target: target) { delivered += 1 }
        XCTAssertEqual(result.method, .paste)
        XCTAssertNil(result.notice)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
        XCTAssertEqual(delivered, 1)
        await inserter.finishClipboardRestoration()
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
    }

    func testEveryPersistedMethodPastesExactlyOnceWithoutAXTextWrites() async throws {
        for method in InsertionMethod.allCases {
            let editor = Editor()
            defer { editor.close() }
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured)
            var delivered = 0
            let result = await inserter.insert(Editor.dictation, method: method, target: target) { delivered += 1 }
            XCTAssertEqual(result.method, .paste)
            XCTAssertNil(result.notice)
            XCTAssertEqual(editor.pasted, [Editor.dictation])
            XCTAssertEqual(delivered, 1)
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
        }
    }

    func testDefaultMethodDoesNotRequireAXValueOrWritableSelectedText() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.unreadableValue = true
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertNil(result.notice)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testAlternateSelectionRangeStillDelivers() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.alternateRangeOnly = true
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        let result = await inserter.insert(Editor.dictation, method: .paste, target: target)
        XCTAssertTrue(result.didInsert)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testWebEditorCaptureWaitsForItsFieldThenDelivers() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.focusAvailable = false
        editor.canEnableWebAccessibility = true
        editor.onFocusRead = {
            if editor.webEnabled && editor.focusReads >= 3 { editor.focusAvailable = true }
        }
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        let result = await inserter.insert(Editor.dictation, method: .paste, target: target)
        XCTAssertTrue(editor.webEnabled)
        XCTAssertTrue(result.didInsert)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testApplicationWindowFallsBackToSystemEditorFocus() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.applicationReportsWindow = true
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        let result = await inserter.insert(Editor.dictation, method: .paste, target: target)
        XCTAssertTrue(result.didInsert)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testNativeEditorCaptureWaitsWhenWebAccessibilityIsUnsupported() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.focusAvailable = false
        editor.onFocusRead = { if editor.focusReads >= 3 { editor.focusAvailable = true } }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertFalse(editor.webEnabled)
        XCTAssertEqual(result.method, .paste)
        XCTAssertEqual(result.delivery, .delivered, "A native caret, once exposed, still confirms delivery")
        XCTAssertNil(result.notice)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testFrontmostEditorWaitsForTemporarilyUnavailableAXFocus() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.focusAvailable = false
        editor.focusReads = 0
        editor.onFocusRead = { if editor.focusReads >= 3 { editor.focusAvailable = true } }
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertEqual(result.delivery, .delivered)
        XCTAssertNil(result.notice)
        XCTAssertEqual(editor.activations, 0)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testAppActivationWaitsForOriginalFieldBeforePaste() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        editor.frontmostPID = 999
        editor.focusAvailable = false
        editor.focusReads = 0
        editor.onFocusRead = { if editor.activations > 0 && editor.focusReads >= 3 { editor.focusAvailable = true } }
        let result = await inserter.insert(Editor.dictation, method: .paste, target: target)
        XCTAssertTrue(result.didInsert)
        XCTAssertEqual(editor.activations, 1)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testCaptureFollowsAppSwitchBeforeRecordingStarts() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.frontmostPID = 999
        editor.onFocusRead = { editor.frontmostPID = 101 }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        XCTAssertEqual(target?.processID, 101)
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertEqual(editor.activations, 0)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testCaptureUsesSystemEditorWhenApplicationFocusIsStaleAfterSwitch() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.systemField = editor.otherField
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.currentField = editor.otherField // The app's cached focus finally catches up.
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertNil(result.notice)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testRestorationUsesSystemEditorWhileApplicationFocusIsStale() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.frontmostPID = 999
        editor.systemField = editor.field
        editor.currentField = editor.otherField
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertNil(result.notice)
        XCTAssertEqual(editor.activations, 1)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testTransientFocusLossAtFinalValidationRetriesBeforePostingPaste() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.focusReads = 0
        editor.onFocusRead = { editor.focusAvailable = editor.focusReads != 2 }
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertNil(result.notice)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    /// An app may produce what it copied only when someone asks for it, which takes seconds for a large
    /// picture. Whoever moves on meanwhile must not get the words into the new place.
    func testPasteIsNotPostedWhenTheDestinationChangesWhileTheClipboardIsRead() async throws {
        let changes: [(InsertionFailure, (Editor) -> Void)] = [
            (.otherApp, { $0.frontmostPID = 999 }),
            (.otherField, { $0.currentField = $0.otherField }),
            (.caretMoved, { $0.range = CFRange(location: 1, length: 0) }),
            (.away, { $0.away = true }),
        ]
        for (reason, change) in changes {
            let editor = Editor()
            defer { editor.close() }
            let contents = LateContents { change(editor) }
            try contents.copy(to: editor.clipboard)
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            XCTAssertEqual(contents.requests, 0)
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(contents.requests, 1, "The old clipboard is read before the paste")
            XCTAssertEqual(result.failure, reason)
            XCTAssertEqual(result.delivery, .notDelivered)
            XCTAssertEqual(result.notice, TextInserter.copiedNotice)
            XCTAssertEqual(editor.posts, 0, "\(reason)")
            XCTAssertEqual(editor.value, "cat")
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation, "The words stay ready to paste")
        }
    }

    /// The old contents that were being read are gone by then, and the newer copy is what returns.
    func testSomethingCopiedWhileTheClipboardIsReadReturnsAfterThePaste() async throws {
        let editor = Editor()
        defer { editor.close() }
        let contents = LateContents {
            editor.clipboard.clearContents()
            editor.clipboard.setString("Copied meanwhile", forType: .string)
        }
        try contents.copy(to: editor.clipboard)
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(contents.requests, 1)
        XCTAssertEqual(result.method, .paste)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
        await inserter.finishClipboardRestoration()
        XCTAssertEqual(editor.clipboard.string(forType: .string), "Copied meanwhile")
    }

    /// An app that hangs never hands over what it copied. Reading it stopped Glyvox for good, and whoever
    /// forced it to quit lost the words (AD-447).
    func testAPasteWaitsFiveSecondsAtMostForTheOldClipboard() async throws {
        for kind in ["field", "terminal", "checked", "checkedUnconfirmed"] {
            let editor = Editor()
            defer { editor.close() }
            if kind == "terminal" { editor.showXterm() }
            if kind == "checkedUnconfirmed" { editor.dropPaste = true }
            let inserter = editor.inserter()
            let isChecked = kind.hasPrefix("checked")
            let target = await inserter.captureTarget(forReview: isChecked)
            let app = UnansweredCopy()
            defer { app.answer() }
            app.copy(to: editor.clipboard)
            let time = ClipboardSteps { _ in app.waiting == 1 }
            inserter.clock.pause = time.pause
            inserter.confirmationTimeout = .milliseconds(50)
            inserter.restoreDelay = 0
            inserter.unverifiedRestoreDelay = 0
            var followed: [TextInserter.OldClipboard] = []
            let result = isChecked
                ? await inserter.insertReviewed(Editor.dictation, target: target, onOldClipboard: { followed.append($0) })
                : await inserter.insert(Editor.dictation, target: target, onOldClipboard: { followed.append($0) })
            XCTAssertEqual(time.count, 50, kind)
            XCTAssertEqual(editor.posts, 1, kind)
            XCTAssertEqual(result.wasSent, kind != "checkedUnconfirmed", kind)
            XCTAssertEqual(followed, [.reading, .lost], kind)
            XCTAssertTrue(result.losesClipboard, kind)
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.clipboard.pasteboardItems?.isEmpty, true, "The words do not stay there (\(kind))")
        }
    }

    /// Only a format is missing, or the words stay on the clipboard: nothing to say about the old contents.
    func testALostClipboardIsNotMentionedWithoutReason() async throws {
        for isConfirmed in [true, false] {
            let editor = Editor()
            defer { editor.close() }
            editor.dropPaste = !isConfirmed
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            let app = UnansweredCopy()
            defer { app.answer() }
            app.copy(to: editor.clipboard, isConfirmed ? [[(.tiff, nil), (.string, "Plain")]] : [[(.string, nil)]])
            inserter.clock.pause = ClipboardSteps { _ in app.waiting == 1 }.pause
            inserter.confirmationTimeout = .milliseconds(50)
            inserter.restoreDelay = 0
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(editor.posts, 1)
            XCTAssertEqual(result.didInsert, isConfirmed)
            XCTAssertEqual(result.notice, isConfirmed ? nil : TextInserter.unconfirmedNotice)
            XCTAssertFalse(result.losesClipboard)
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.clipboard.string(forType: .string), isConfirmed ? "Plain" : Editor.dictation)
        }
    }

    func testCancellingWhileTheClipboardIsReadWritesNothing() async throws {
        for isChecked in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            let inserter = editor.inserter()
            let target = await inserter.captureTarget(forReview: isChecked)
            let app = UnansweredCopy()
            defer { app.answer() }
            app.copy(to: editor.clipboard)
            var delivery: Task<InsertionResult, Never>?
            let time = ClipboardSteps(onStep: { if $0 == 3 { delivery?.cancel() } }, whileStuck: { _ in app.waiting == 1 })
            inserter.clock.pause = time.pause
            delivery = Task {
                isChecked ? await inserter.insertReviewed(Editor.dictation, target: target) : await inserter.insert(Editor.dictation, target: target)
            }
            let result = await delivery?.value
            XCTAssertEqual(result?.isCancelled, true)
            XCTAssertEqual(time.count, 3)
            XCTAssertEqual(editor.posts, 0)
            XCTAssertEqual(editor.clipboard.changeCount, app.changeCount)
        }
    }

    /// The person moves on, or copies something else, while the app does not answer. A checked text
    /// then leaves the clipboard alone, which could not be put back.
    func testWhatHappensWhileAnAppDoesNotAnswerCounts() async throws {
        for isChecked in [false, true] {
            for copies in [false, true] {
                let editor = Editor()
                defer { editor.close() }
                let inserter = editor.inserter()
                let target = await inserter.captureTarget(forReview: isChecked)
                let app = UnansweredCopy()
                defer { app.answer() }
                app.copy(to: editor.clipboard)
                let time = ClipboardSteps(onStep: { step in
                    guard step == 3 else { return }
                    if copies {
                        editor.clipboard.clearContents()
                        editor.clipboard.setString("Copied meanwhile", forType: .string)
                    } else { editor.currentField = editor.otherField }
                }, whileStuck: { _ in editor.clipboard.changeCount == app.changeCount && app.waiting == 1 })
                inserter.clock.pause = time.pause
                inserter.reviewedFocusTimeout = .zero
                inserter.restoreDelay = 0
                let result = isChecked ? await inserter.insertReviewed(Editor.dictation, target: target)
                    : await inserter.insert(Editor.dictation, target: target)
                let label = "checked \(isChecked), copies \(copies)"
                XCTAssertEqual(time.count, copies ? 3 : 50, label)
                XCTAssertEqual(editor.posts, copies && !isChecked ? 1 : 0, label)
                XCTAssertFalse(result.losesClipboard, label)
                await inserter.finishClipboardRestoration()
                switch (isChecked, copies) {
                case (_, true): XCTAssertEqual(editor.clipboard.string(forType: .string), "Copied meanwhile", label)
                case (true, false): XCTAssertEqual(editor.clipboard.changeCount, app.changeCount, label)
                case (false, false):
                    XCTAssertEqual(result.failure, .otherField, label)
                    XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation, label)
                }
            }
        }
    }

    /// Reading back the words must not ask another app for what it copied right after them: that wait has
    /// no limit, and it would be on the main thread (AD-447).
    func testWhatAnAppCopiesRightAfterTheWordsIsNeverRead() async throws {
        for isPasted in [true, false] {
            let editor = Editor()
            defer { editor.close() }
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            let app = LateContents {}
            editor.clipboard.afterNextWrite { try app.copy(to: editor.clipboard) }
            let result = isPasted ? await inserter.insert(Editor.dictation, target: target)
                : inserter.copyOnly(Editor.dictation, notice: TextInserter.copiedNotice)
            XCTAssertEqual(app.requests, 0, "pasted \(isPasted)")
            XCTAssertEqual(editor.posts, 0)
            XCTAssertEqual(result.failure, .clipboard)
            XCTAssertEqual(editor.clipboard.string(forType: .string), "Produced late", "It stays there")
        }
    }

    func testCaptureWaitsForInitiallyValidButUnsettledEditor() async throws {
        let editor = Editor()
        defer { editor.close() }
        // The editor moves focus while capture is still confirming it: on its
        // second focus read, independent of how fast the machine polls.
        editor.onFocusRead = { if editor.focusReads == 2 { editor.currentField = editor.otherField } }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.onFocusRead = nil
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testSlowAppActivationKeepsOriginalDestinationAndPastesOnce() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.frontmostPID = 999
        editor.activationDelay = .milliseconds(650)
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertEqual(editor.activations, 1)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testForeignSystemFocusCannotUseCachedApplicationEditor() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.systemField = editor.foreignField
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertFalse(result.didInsert)
        XCTAssertTrue(editor.pasted.isEmpty)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
    }

    func testChangedFieldOrSelectionPreservesRecoveryTextWithoutPasting() async throws {
        for changeField in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured)
            if changeField { editor.currentField = editor.otherField }
            else { editor.range = CFRange(location: 1, length: 0) }
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertFalse(result.didInsert)
            XCTAssertTrue(editor.pasted.isEmpty)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
        }
    }

    func testForeignSystemFocusCannotAuthorizeCaretlessPaste() async throws {
        for foreignAtCapture in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            editor.range = nil
            if foreignAtCapture { editor.applicationReportsWindow = true; editor.systemOwnerPID = 999 }
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            if !foreignAtCapture { editor.systemField = editor.foreignField }
            let result = await inserter.insert(Editor.dictation, method: .paste, target: target)
            XCTAssertFalse(result.didInsert)
            XCTAssertTrue(editor.pasted.isEmpty)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
        }
    }

    /// Zed, Warp and other editors that draw their own text publish no caret:
    /// no focused element, a container without selection attributes, or a
    /// text role without a readable range. Each must still receive one paste,
    /// reported as sent but unverifiable rather than as a failed delivery.
    /// The user may click a field only after recording began. Delivery looks
    /// again, so a field that appeared meanwhile receives the paste.
    func testFieldClickedAfterRecordingStartReceivesPaste() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.focusAvailable = false
        // Clicked, with nothing selected: selected text is never replaced (AD-261).
        editor.range = CFRange(location: 3, length: 0)
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget(timeout: .milliseconds(400))
        XCTAssertTrue(captured?.isCaretless ?? true)
        editor.focusAvailable = true
        let refreshed = await inserter.refreshedTarget(captured)
        let target = try XCTUnwrap(refreshed)
        XCTAssertFalse(target.isCaretless)
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertTrue(result.didInsert)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
        XCTAssertEqual(editor.posts, 1)
    }

    /// AD-261: a field found only at delivery may hold text the user selected for something else.
    /// The dictation was never meant to replace it, in the same app or in another one.
    func testTextSelectedInAFieldFoundAtDeliveryIsNeverReplaced() async throws {
        enum Start { case sameApp, otherApp, nowhere }
        for start in [Start.sameApp, .otherApp, .nowhere] {
            for selected in [true, false] {
                let label = "\(start) selected=\(selected)", editor = Editor()
                defer { editor.close() }
                let inserter = editor.inserter()
                var captured: InsertionTarget?
                switch start {
                case .sameApp: editor.focusAvailable = false; captured = await inserter.captureTarget(timeout: .milliseconds(400))
                case .otherApp: editor.frontmostPID = 999; captured = await inserter.captureTarget(timeout: .milliseconds(400))
                case .nowhere: break
                }
                XCTAssertTrue(captured?.isCaretless ?? true, label)
                editor.focusAvailable = true
                editor.frontmostPID = 101
                editor.range = CFRange(location: 0, length: selected ? 3 : 0)
                let target = await inserter.refreshedTarget(captured)
                var delivered = 0
                let result = await inserter.insert(Editor.dictation, target: target) { delivered += 1 }
                XCTAssertEqual(result.didInsert, !selected, label)
                XCTAssertEqual(editor.posts, selected ? 0 : 1, label)
                XCTAssertEqual(delivered, selected ? 0 : 1, label)
                XCTAssertEqual(editor.value, selected ? "cat" : Editor.dictation + "cat", label)
                guard selected else { continue }
                XCTAssertEqual(result.failure, .selectedText, label)
                XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation, label)
                XCTAssertEqual(result.notice, TextInserter.unconfirmedNotice, "\(label): ⌘V would replace it after all")
                XCTAssertNotNil(result.detail, label)
            }
        }
    }

    /// The same when the field becomes readable too late for the second look: the app-level
    /// paste would land on the selection. An editor that draws its own text is not affected.
    func testAnAppLevelPasteNeverReplacesASelectionThatAppeared() async throws {
        for drawsOwnText in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            if drawsOwnText { editor.bundleID = Editor.selfDrawingBundleID }
            editor.focusAvailable = false
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget(timeout: .milliseconds(400))
            let target = try XCTUnwrap(captured)
            editor.focusAvailable = true
            if drawsOwnText {
                let refreshed = await inserter.refreshedTarget(target)
                XCTAssertEqual(refreshed?.isCaretless, true, "It keeps its first destination")
            }
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(editor.posts, drawsOwnText ? 1 : 0)
            XCTAssertEqual(result.delivery, drawsOwnText ? .sentUnverified : .notDelivered)
            XCTAssertEqual(result.failure, drawsOwnText ? nil : .selectedText)
            if !drawsOwnText { XCTAssertEqual(editor.value, "cat") }
        }
    }

    /// An edit belongs where its selection was read. It never looks for another field, and a
    /// place it cannot recognize gets no paste. Ordinary dictation keeps the second look.
    func testAnEditIsNeverPastedIntoAFieldFoundAtDelivery() async throws {
        // Unchanged destination: the edit replaces its selection.
        do {
            let fixture = try DeliveryPipelineFixture(texts: ["Make it bigger"], edited: "lion")
            defer { fixture.close() }
            try await fixture.process(RecordingRequest(intent: .editSelection))
            XCTAssertEqual(fixture.editor.value, "lion")
            XCTAssertEqual(fixture.editor.posts, 1)
        }
        for length in [0, 3] {
            let fixture = try DeliveryPipelineFixture(texts: ["Make it bigger"], edited: "lion")
            defer { fixture.close() }
            fixture.editor.focusAvailable = false
            try await fixture.process(RecordingRequest(intent: .editSelection)) {
                fixture.editor.focusAvailable = true
                fixture.editor.range = CFRange(location: 0, length: length)
            }
            XCTAssertEqual(fixture.editor.posts, 0, "length=\(length)")
            XCTAssertEqual(fixture.editor.value, "cat", "length=\(length)")
            XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), "lion")
            XCTAssertEqual(fixture.pipeline.lastIssue, TextInserter.unconfirmedNotice)
            let record = try XCTUnwrap(fixture.history.recent(limit: 1).first)
            XCTAssertEqual(record.deliveryStatus, .notDelivered)
            XCTAssertNotNil(record.error, "History keeps the reason")
        }
        for length in [0, 3] {
            let fixture = try DeliveryPipelineFixture(texts: ["Hello "])
            defer { fixture.close() }
            fixture.editor.focusAvailable = false
            try await fixture.process(RecordingRequest()) {
                fixture.editor.focusAvailable = true
                fixture.editor.range = CFRange(location: 0, length: length)
            }
            XCTAssertEqual(fixture.editor.posts, length == 0 ? 1 : 0)
            XCTAssertTrue(fixture.editor.value.hasSuffix("cat"), "length=\(length)")
            XCTAssertEqual(fixture.delivered, length == 0 ? 1 : 0)
        }
    }

    func testCaretlessEditorPastesIntoItsFocusedWindow() async throws {
        for shape in ["no focused element", "container", "text without range"] {
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = Editor.selfDrawingBundleID
            switch shape {
            case "no focused element": editor.focusAvailable = false
            case "container": editor.applicationReportsWindow = true; editor.systemField = editor.window
            default: editor.range = nil
            }
            let inserter = editor.inserter()
            // The deadline is far away, so a busy Mac cannot be mistaken for waiting it out.
            let timeout = Duration.seconds(30), deadline = ContinuousClock.now + timeout
            let captured = await inserter.captureTarget(timeout: timeout)
            let target = try XCTUnwrap(captured, shape)
            XCTAssertLessThan(ContinuousClock.now, deadline,
                              "\(shape): a caretless editor must not hold recording for the full capture deadline")
            XCTAssertFalse(editor.webEnabled, shape)
            XCTAssertNil(target.selection, shape)
            var delivered = 0
            let result = await inserter.insert(Editor.dictation, target: target) { delivered += 1 }
            XCTAssertEqual(result.delivery, .sentUnverified, shape)
            XCTAssertFalse(result.didInsert, "\(shape): nothing confirmed the text")
            XCTAssertTrue(result.wasSent, shape)
            XCTAssertNil(result.notice, "\(shape): an unverifiable paste is not an error")
            XCTAssertEqual(editor.activations, 0, shape)
            XCTAssertEqual(editor.pasted, [Editor.dictation], shape)
            XCTAssertEqual(editor.posts, 1, "\(shape): never repeat the paste")
            XCTAssertEqual(delivered, 1, "\(shape): the HUD finishes as after delivery")
            XCTAssertTrue(inserter.hasPendingClipboardRestoration, shape)
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard,
                           "\(shape): the user's clipboard returns; the transcript stays in History")
        }
    }

    /// A caretless destination cannot prove it read the clipboard, so its
    /// restore waits longer than a confirmed paste's and yields to a newer copy.
    func testCaretlessPasteRestoresClipboardLaterUnlessReplaced() async throws {
        for replaced in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = Editor.selfDrawingBundleID
            editor.range = nil
            let inserter = editor.inserter()
            inserter.restoreDelay = 0
            inserter.unverifiedRestoreDelay = 0.3
            let target = await inserter.captureTarget()
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, .sentUnverified)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation,
                           "A slow receiver still reads the transcript after the confirmed-paste delay")
            if replaced {
                editor.clipboard.clearContents()
                editor.clipboard.setString("Copied by the user", forType: .string)
            }
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.clipboard.string(forType: .string), replaced ? "Copied by the user" : Editor.previousClipboard)
            XCTAssertEqual(editor.posts, 1)
        }
    }

    /// Cancellation after posting cannot undo the paste. The unverified result
    /// and its pending restore stay owned by the inserter.
    func testCancellationAfterCaretlessPasteKeepsSingleDeliveryAndRestore() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.bundleID = Editor.selfDrawingBundleID
        editor.focusAvailable = false
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        var task: Task<InsertionResult, Never>?
        editor.onPost = { task?.cancel() }
        task = Task { @MainActor in await inserter.insert(Editor.dictation, target: target) }
        let result = await task!.value
        XCTAssertEqual(result.delivery, .sentUnverified)
        XCTAssertEqual(editor.posts, 1)
        await inserter.finishClipboardRestoration()
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
    }

    /// Only line endings, typographic quotes and non-breaking spaces may differ.
    func testEditorNormalizedPasteStillConfirmsDelivery() async throws {
        let cases = [
            ("Say \"hi\", it's done", "Say \u{201C}hi\u{201D}, it\u{2019}s done"),
            ("First line\nSecond line", "First line\r\nSecond line"),
            ("Price 10 kg", "Price 10\u{00A0}kg"),
            // ProseMirror (Claude, ChatGPT, Codex) turns blank lines into one paragraph break.
            ("First paragraph.\n\nSecond paragraph.", "First paragraph.\nSecond paragraph."),
            ("One\r\n\r\n\r\nTwo", "One\nTwo"),
        ]
        for (text, stored) in cases {
            let editor = Editor()
            defer { editor.close() }
            editor.replacement = stored
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            var delivered = 0
            let result = await inserter.insert(text, target: target) { delivered += 1 }
            XCTAssertEqual(result.delivery, .delivered, stored)
            XCTAssertNil(result.notice, stored)
            XCTAssertEqual(delivered, 1, stored)
            XCTAssertEqual(editor.posts, 1, stored)
        }
        // Any other change, including auto-indent or dropped words, stays unconfirmed.
        for stored in ["First line\n    Second line", "Say hi, it's done", "say \"hi\", it's done"] {
            let editor = Editor()
            defer { editor.close() }
            editor.replacement = stored
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            let text = stored.hasPrefix("First") ? "First line\nSecond line" : "Say \"hi\", it's done"
            let result = await inserter.insert(text, target: target) { XCTFail("\(stored) must not confirm") }
            XCTAssertEqual(result.delivery, .notDelivered, stored)
            XCTAssertNotNil(result.notice, stored)
            XCTAssertEqual(editor.clipboard.string(forType: .string), text, stored)
        }
        XCTAssertTrue(TextInserter.equivalentDeliveredText("a\rb\r\n", "a\nb\n"))
        XCTAssertTrue(TextInserter.equivalentDeliveredText("a\n\nb", "a\nb"))
        XCTAssertFalse(TextInserter.equivalentDeliveredText("a b", "a  b"))
        XCTAssertFalse(TextInserter.equivalentDeliveredText("a\nb", "ab"), "A removed break is still a change")
        XCTAssertFalse(TextInserter.equivalentDeliveredText("a\n\nb", "a\n \nb"), "Whitespace between breaks is still a change")
    }

    private func partialAccessResult(selfDrawing: Bool, allowed: Bool?, refuses: Bool)
        async -> (result: InsertionResult, editor: Editor, inserter: TextInserter, target: InsertionTarget?) {
        let editor = Editor()
        if selfDrawing { editor.bundleID = Editor.selfDrawingBundleID; editor.range = nil }
        editor.allowed = allowed
        editor.refusesRequests = refuses
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        return (await inserter.insert(Editor.dictation, target: target), editor, inserter, target)
    }

    /// macOS 27.3 can allow only some apps. The chosen ones get their paste as before.
    func testPartialAccessPastesIntoAnAllowedApp() async throws {
        for selfDrawing in [false, true] {
            let run = await partialAccessResult(selfDrawing: selfDrawing, allowed: true, refuses: false)
            defer { run.editor.close() }
            XCTAssertEqual(run.editor.posts, 1)
            XCTAssertEqual(run.result.delivery, selfDrawing ? .sentUnverified : .delivered)
        }
    }

    /// macOS drops keys posted to any other app without a word. The text stays on the
    /// clipboard, the app is not brought forward and receives nothing.
    func testPartialAccessKeepsTextForAnAppThatIsNotAllowed() async throws {
        let run = await partialAccessResult(selfDrawing: false, allowed: false, refuses: true)
        defer { run.editor.close() }
        XCTAssertNotNil(run.target, "The destination is known even when it refuses to be read")
        XCTAssertEqual(run.editor.posts, 0)
        XCTAssertEqual(run.result.failure, .appNotAllowed)
        XCTAssertEqual(run.result.notice, TextInserter.copiedNotice)
        XCTAssertEqual(run.result.detail, "Glyvox isn’t allowed in this app.")
        // The notice says to press ⌘V, so nothing may put the old clipboard back.
        XCTAssertFalse(run.inserter.hasPendingClipboardRestoration)
        XCTAssertEqual(run.editor.clipboard.string(forType: .string), Editor.dictation)
        let returned = await run.inserter.pressReturn(target: run.target)
        XCTAssertFalse(returned)
        run.editor.frontmostPID = 202
        _ = await run.inserter.insert(Editor.dictation, target: run.target)
        XCTAssertEqual(run.editor.activations, 0)

        // Access taken away after the capture still stops the paste.
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.onSystemFocusRead = { editor.allowed = false; editor.refusesRequests = true }
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(editor.posts, 0)
        XCTAssertNotNil(result.failure)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
    }

    /// Without a clear no the paste goes out and the read-back decides: macOS cannot tell, or
    /// it says no although the app has just let its field be read.
    func testPartialAccessPastesWhenTheAnswerIsUnclear() async throws {
        for allowed in [nil, false] as [Bool?] {
            let run = await partialAccessResult(selfDrawing: false, allowed: allowed, refuses: false)
            defer { run.editor.close() }
            XCTAssertEqual(run.editor.posts, 1)
            XCTAssertEqual(run.result.delivery, .delivered)
        }
    }

    /// An editor that draws its own text could never confirm a dropped paste, and its clipboard
    /// would return after two seconds: a clear no keeps the text there instead.
    func testPartialAccessNeverSendsUnverifiedToASelfDrawingEditorThatIsNotAllowed() async throws {
        let run = await partialAccessResult(selfDrawing: true, allowed: false, refuses: true)
        defer { run.editor.close() }
        XCTAssertEqual(run.editor.posts, 0)
        XCTAssertEqual(run.result.failure, .appNotAllowed)
        XCTAssertFalse(run.inserter.hasPendingClipboardRestoration)
        XCTAssertEqual(run.editor.clipboard.string(forType: .string), Editor.dictation)
        let unclear = await partialAccessResult(selfDrawing: true, allowed: nil, refuses: false)
        defer { unclear.editor.close() }
        XCTAssertEqual(unclear.result.delivery, .sentUnverified)
    }

    /// A posted paste may have arrived although nothing confirmed it. Asking for another ⌘V
    /// would then paste twice; only text that was never sent asks for one.
    func testOnlyTextThatWasNeverPastedAsksForAnotherPaste() async throws {
        for setUp in [{ $0.dropPaste = true }, { $0.replacement = "something else" }, { $0.rejectPost = true }] as [(Editor) -> Void] {
            let editor = Editor()
            defer { editor.close() }
            setUp(editor)
            let inserter = editor.inserter()
            let result = await inserter.insert(Editor.dictation, target: await inserter.captureTarget())
            XCTAssertFalse(result.didInsert)
            XCTAssertEqual(result.notice, editor.rejectPost ? "Dictation copied. Press ⌘V to paste." : "Dictation copied")
        }
    }

    /// Recording is never refused for partial access; the window says so once per launch.
    func testPartialAccessRemindsOnceWithoutBlockingRecording() async throws {
        let fixture = try DeliveryPipelineFixture(texts: ["Unused"])
        defer { fixture.close() }
        fixture.pipeline.accessibilityAccess = { .someApps }
        for expected in [true, false] {
            fixture.pipeline.startRecording()
            try await waitUntil("recording starts") { fixture.pipeline.isRecording }
            XCTAssertEqual(fixture.pipeline.accessReminder != nil, expected)
            fixture.pipeline.cancel()
            XCTAssertNil(fixture.pipeline.accessReminder)
        }
    }

    /// Every undelivered outcome names its cause for the local counters, so a
    /// paste the editor ignored is told apart from one it rewrote and from a
    /// destination that changed before anything was posted. The changed
    /// destinations wait out the production 1.5 s focus-restore deadline.
    func testUndeliveredPasteNamesItsCause() async throws {
        func outcome(_ setUp: (Editor) -> Void, afterCapture: (Editor) -> Void = { _ in }) async throws -> (InsertionResult, Int) {
            let editor = Editor()
            defer { editor.close() }
            setUp(editor)
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            afterCapture(editor)
            let result = await inserter.insert(Editor.dictation, target: target)
            return (result, editor.posts)
        }
        let ignored = try await outcome { $0.dropPaste = true }
        XCTAssertEqual(ignored.0.failure, .pasteIgnored)
        XCTAssertEqual(ignored.1, 1)
        let rewritten = try await outcome { $0.replacement = "something else" }
        XCTAssertEqual(rewritten.0.failure, .textDiffers)
        let otherField = try await outcome({ _ in }, afterCapture: { $0.currentField = $0.otherField })
        XCTAssertEqual(otherField.0.failure, .otherField)
        XCTAssertEqual(otherField.1, 0, "A changed destination never receives a paste")
        let moved = try await outcome({ _ in }, afterCapture: { $0.range = CFRange(location: 1, length: 0) })
        XCTAssertEqual(moved.0.failure, .caretMoved)
        XCTAssertEqual(moved.1, 0)
        let foreign = try await outcome({ _ in }, afterCapture: { $0.systemField = $0.foreignField })
        XCTAssertEqual(foreign.0.failure, .otherApp)
        XCTAssertEqual(foreign.1, 0)
        let untrusted = try await outcome({ _ in }, afterCapture: { $0.trusted = false })
        XCTAssertEqual(untrusted.0.failure, .accessibilityOff)
        XCTAssertEqual(untrusted.0.notice, TextInserter.copiedNotice)
        // The lock screen, before or after the destination app has to come forward again.
        for isInFront in [true, false] {
            let editor = Editor()
            defer { editor.close() }
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            editor.away = true
            if !isInFront { editor.frontmostPID = 999 }
            let away = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(away.failure, .away)
            XCTAssertEqual(away.notice, TextInserter.copiedNotice)
            XCTAssertEqual(editor.posts, 0)
            XCTAssertEqual(editor.activations, 0, "No app comes forward behind the lock screen")
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
            let returned = await inserter.pressReturn(target: target)
            XCTAssertFalse(returned)
            XCTAssertEqual(editor.returns, 0)
        }
        // The screen locks between the first check and the paste.
        let locking = Editor()
        defer { locking.close() }
        let lockingInserter = locking.inserter()
        let lockingTarget = await lockingInserter.captureTarget()
        locking.onSystemFocusRead = { locking.away = true }
        let locked = await lockingInserter.insert(Editor.dictation, target: lockingTarget)
        XCTAssertEqual(locked.failure, .away)
        XCTAssertEqual(locking.posts, 0)
        locking.onSystemFocusRead = nil
        locking.away = false
        let returned = await lockingInserter.pressReturn(target: lockingTarget)
        XCTAssertTrue(returned, "Return works again once the person is back")
        let editor = Editor()
        defer { editor.close() }
        let missing = await editor.inserter().insert(Editor.dictation, target: nil)
        XCTAssertEqual(missing.failure, .noDestination)
        XCTAssertEqual(editor.posts, 0)
        let delivered = try await outcome { _ in }
        XCTAssertTrue(delivered.0.didInsert)
        XCTAssertNil(delivered.0.failure)
    }

    /// AD-360: after its window a send still waits up to a second for Shift to be let go. A cancel
    /// then was ignored, and Return went out. Now it ends the wait, or finds the key already on its way.
    func testASendCanBeCancelledUntilReturnIsPressed() async throws {
        enum Step: CaseIterable { case nothing, escape, escapeAtTheLastMoment, personLeaves }
        for step in Step.allCases {
            let fixture = try DeliveryPipelineFixture(texts: ["Message for the team"])
            defer { fixture.close() }
            let editor = fixture.editor, pipeline = fixture.pipeline
            let ahead = Locked(0.0)
            pipeline.clock.uptime = { ProcessInfo.processInfo.systemUptime + ahead.value }
            pipeline.modifierFlags = { 0 }
            var pendingAtReturn: Bool?
            editor.onReturn = {
                pendingAtReturn = pipeline.isSendPending
                pipeline.cancelPendingSend()
            }
            pipeline.startRecording()
            try await waitUntil("recording starts") { pipeline.isRecording }
            pipeline.sendLocked = true
            editor.modifiers = Hotkey.maskShift
            pipeline.stopAndProcess()
            try await waitUntil("the send waits") { pipeline.isSendPending }
            ahead.value = DictationPipeline.personSendWindow
            try await waitUntil("Return waits for Shift") { editor.modifierReads > 0 }
            XCTAssertTrue(pipeline.isSendPending, "\(step)")
            let reads = editor.modifierReads
            switch step {
            case .nothing: editor.modifiers = 0
            case .escape: pipeline.cancelPendingSend()
            case .escapeAtTheLastMoment:
                // Esc arrives while the app is asked for its focus, after Shift was let go.
                editor.onFocusRead = { pipeline.cancelPendingSend() }
                editor.modifiers = 0
            case .personLeaves: pipeline.personLeft()
            }
            try await waitUntil("the dictation ends") { !pipeline.isBusy && !pipeline.isFinishingDelivery }
            editor.onFocusRead = nil
            let sends = step == .nothing
            XCTAssertEqual(editor.pasted, ["Message for the team"], "\(step): the paste stays, once")
            XCTAssertEqual(editor.returns, sends ? 1 : 0, "\(step)")
            XCTAssertEqual(pendingAtReturn, sends ? false : nil, "\(step): once Return is pressed there is nothing left to cancel")
            XCTAssertEqual(try fixture.history.recent().first?.submitted, sends, "\(step)")
            if step == .escape || step == .personLeaves {
                XCTAssertEqual(editor.modifierReads, reads, "\(step): the wait ends without Shift being let go")
            }
        }
    }

    /// AD-342: a paste that cannot be confirmed still counts as delivered, so OpenRouter is asked about
    /// its date. Text that was only copied, before or after a paste, asks nothing.
    func testOpenRouterIsAskedAfterAnUnconfirmedPasteButNotAfterACopy() async throws {
        enum Ending: CaseIterable { case sentUnverified, copiedAfterPaste, copiedInstead }
        let model = "example/sample-model"
        for ending in Ending.allCases {
            let fixture = try DeliveryPipelineFixture(texts: ["Message for the team"], caretless: ending == .sentUnverified,
                                                      refined: "Message for the team.")
            defer { fixture.close() }
            let editor = fixture.editor, pipeline = fixture.pipeline, dates = pipeline.settings.openRouterDates
            fixture.inserter.unverifiedRestoreDelay = 0.05
            editor.dropPaste = ending == .copiedAfterPaste
            let asked = Locked<[String]>([])
            dates.fetch = { model in asked.withLock { $0.append(model) }; return .distantFuture }
            var llm = LLMConfig()
            llm.select(.openRouter)
            (llm.model, llm.minWordsForLLM) = (model, 0)
            pipeline.settings.llm = llm

            try await fixture.process(RecordingRequest()) {
                if ending == .copiedInstead { editor.trusted = false }
            }
            // Already gone when the answer was quicker than this test.
            await dates.request?.value

            let isDelivered = ending == .sentUnverified
            let record = try XCTUnwrap(fixture.history.recent(limit: 1).first)
            XCTAssertEqual(record.refinedText, "Message for the team.", "\(ending)")
            XCTAssertEqual(record.outputSucceeded, isDelivered, "\(ending)")
            XCTAssertEqual(record.deliveryStatus, isDelivered ? .sentUnverified : .notDelivered, "\(ending)")
            XCTAssertEqual(editor.posts, ending == .copiedInstead ? 0 : 1, "\(ending)")
            XCTAssertEqual(asked.value, isDelivered ? [model] : [], "\(ending)")
            XCTAssertEqual(dates.answers[model]?.lastDay, isDelivered ? .distantFuture : nil, "\(ending)")
        }
    }

    /// The same wait belongs to one dictation: when another has begun, Return is no longer wanted.
    func testANewDictationWithdrawsAPendingReturn() async throws {
        let fixture = try DeliveryPipelineFixture(texts: ["Unused"])
        defer { fixture.close() }
        let editor = fixture.editor, pipeline = fixture.pipeline
        pipeline.modifierFlags = { 0 }
        let target = await fixture.inserter.captureTarget()
        XCTAssertNotNil(target)
        editor.modifiers = Hotkey.maskShift
        let token = pipeline.generation
        let send = Task { await pipeline.performSend(window: 0, target: target, stopRequested: nil, token: token) }
        try await waitUntil("Return waits for Shift") { editor.modifierReads > 0 }
        let reads = editor.modifierReads
        pipeline.startRecording()
        XCTAssertNotEqual(pipeline.generation, token)
        let pressed = await send.value
        XCTAssertNil(pressed, "Cancelled, not a changed field")
        XCTAssertEqual(editor.returns, 0)
        XCTAssertEqual(editor.modifierReads, reads, "The wait ends without Shift being let go")
    }

    func testCaretlessEditorIsReactivatedBeforePaste() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.bundleID = Editor.selfDrawingBundleID
        editor.focusAvailable = false
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.frontmostPID = 999
        editor.activationDelay = .milliseconds(100)
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.delivery, .sentUnverified)
        XCTAssertNil(result.notice)
        XCTAssertEqual(editor.activations, 1)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    func testCaretlessEditorRefusesAnotherWindow() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.focusAvailable = false
        let inserter = editor.inserter()
        let target = await inserter.captureTarget()
        editor.focusedWindow = editor.otherWindow
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertFalse(result.didInsert)
        XCTAssertEqual(result.notice, "Dictation copied. Press ⌘V to paste.", "The HUD only says the text was copied")
        XCTAssertEqual(result.detail, "Destination changed.")
        XCTAssertTrue(editor.pasted.isEmpty)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
    }

    func testWebEditorStillWaitsForItsCaretAfterCaretlessSettleTime() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.focusAvailable = false
        editor.canEnableWebAccessibility = true
        let started = ContinuousClock.now
        editor.onFocusRead = {
            if editor.webEnabled, started.duration(to: .now) >= .milliseconds(400) { editor.focusAvailable = true }
        }
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        XCTAssertNotNil(target.selection, "Electron editors publish their caret after the caretless settle time")
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.method, .paste)
        XCTAssertEqual(editor.pasted, [Editor.dictation])
    }

    /// AD-064 review: only editors that draw their own text are sent unverified.
    /// Finder-like apps without a text field, and an Electron app that accepted
    /// `AXManualAccessibility` but never exposed its caret, keep the previous
    /// outcome: one paste, transcript kept on the clipboard, recovery notice.
    func testOnlySelfDrawingEditorsAreSentUnverified() async throws {
        let unconfirmed = "Dictation copied"
        for shape in ["finder without field", "finder container", "electron without caret", "self-drawing editor"] {
            let editor = Editor()
            defer { editor.close() }
            switch shape {
            case "finder without field": editor.bundleID = "com.apple.finder"; editor.focusAvailable = false
            case "finder container":
                editor.bundleID = "com.apple.finder"
                editor.applicationReportsWindow = true; editor.systemField = editor.window
            case "electron without caret":
                editor.bundleID = "com.tinyspeck.slackmacgap"
                editor.focusAvailable = false; editor.canEnableWebAccessibility = true
            default: editor.bundleID = Editor.selfDrawingBundleID; editor.focusAvailable = false
            }
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured, shape)
            XCTAssertNil(target.selection, shape)
            var delivered = 0
            let result = await inserter.insert(Editor.dictation, target: target) { delivered += 1 }
            XCTAssertEqual(editor.posts, 1, "\(shape): the one paste is still posted")
            if shape == "self-drawing editor" {
                XCTAssertEqual(result.delivery, .sentUnverified, shape)
                XCTAssertNil(result.notice, shape)
                XCTAssertEqual(delivered, 1, shape)
            } else {
                XCTAssertEqual(result.delivery, .notDelivered, shape)
                XCTAssertEqual(result.notice, unconfirmed, shape)
                XCTAssertEqual(result.detail, "Paste couldn't be confirmed.", shape)
                XCTAssertEqual(delivered, 0, "\(shape): nothing confirmed the text")
                XCTAssertFalse(inserter.hasPendingClipboardRestoration, "\(shape): no restore replaces the transcript")
                XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation,
                               "\(shape): the transcript stays on the clipboard")
            }
        }
        for bundle in ["dev.warp.Warp-Stable", "dev.warp.Warp-Preview", "dev.zed.Zed", "dev.zed.Zed-Preview",
                       "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm"] {
            XCTAssertTrue(TextInserter.drawsOwnText(bundleID: bundle), bundle)
        }
        for bundle in ["com.apple.finder", "com.apple.Preview", "com.apple.systempreferences", "com.google.Chrome",
                       "com.tinyspeck.slackmacgap", "com.apple.Terminal", "com.googlecode.iterm2", "dev.zedx", nil] {
            XCTAssertFalse(TextInserter.drawsOwnText(bundleID: bundle), bundle ?? "nil")
        }
    }

    /// Ghostty 1.3 publishes a field and caret but draws the pasted text itself:
    /// the caret is still validated, an echoed paste is confirmed, and one the
    /// field never shows is sent unverified instead of failing (AD-002 matrix).
    func testSelfDrawingEditorWithCaretIsSentUnverifiedWhenReadBackFails() async throws {
        for echoes in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = "com.mitchellh.ghostty"
            if !echoes { editor.dropPaste = true }
            let inserter = editor.inserter()
            inserter.confirmationTimeout = .milliseconds(200)
            inserter.unverifiedRestoreDelay = 0.05
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured)
            XCTAssertNotNil(target.selection, "the caret is captured and validated")
            var delivered = 0
            let result = await inserter.insert(Editor.dictation, target: target) { delivered += 1 }
            XCTAssertEqual(editor.posts, 1, "never retry the paste")
            XCTAssertNil(result.notice)
            XCTAssertEqual(delivered, 1)
            XCTAssertEqual(result.delivery, echoes ? .delivered : .sentUnverified)
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
        }
    }

    /// AD-369: Claude Code in Terminal or iTerm2 folds, wraps and redraws what it is given, so
    /// words that arrived were reported as a failed paste. Simulated, since a live terminal needs
    /// control of another app: the field has a caret and changes, but never holds the sentence.
    func testTerminalWhoseProgramShowsThePasteDifferentlyIsSentUnverified() async throws {
        let shapes: [(name: String, receive: (Editor) -> Void)] = [
            ("folded", { $0.value = "cat\n> [Pasted text #1 +12 lines]"; $0.range = CFRange(location: 34, length: 0) }),
            ("wrapped", { $0.value = "> Dictated\n  text 中文🙂"; $0.range = CFRange(location: 24, length: 0) }),
            ("caret outside the prompt", { $0.value = "cat\n> … 中文🙂\n? for shortcuts"; $0.range = CFRange(location: 0, length: 0) }),
            ("no readable text", { $0.unreadableValue = true; $0.unreadableTextRange = true }),
            ("not shown yet", { _ in }),
        ]
        for bundleID in ["com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.VSCode"] {
            let isTerminal = bundleID != "com.microsoft.VSCode"
            for shape in shapes {
                let label = "\(bundleID), \(shape.name)"
                let editor = Editor()
                defer { editor.close() }
                editor.bundleID = bundleID
                editor.range = CFRange(location: 3, length: 0)
                editor.dropPaste = true
                editor.onPost = { shape.receive(editor) }
                let inserter = editor.inserter()
                let captured = await inserter.captureTarget()
                let target = try XCTUnwrap(captured, label)
                XCTAssertNotNil(target.selection, label)
                var delivered = 0
                let result = await inserter.insert(Editor.dictation, target: target) { delivered += 1 }
                XCTAssertEqual(editor.posts, 1, "\(label): never retry the paste")
                XCTAssertEqual(result.delivery, isTerminal ? .sentUnverified : .notDelivered, label)
                XCTAssertEqual(result.notice, isTerminal ? nil : TextInserter.unconfirmedNotice, label)
                XCTAssertEqual(delivered, isTerminal ? 1 : 0, label)
                await inserter.finishClipboardRestoration()
                XCTAssertEqual(editor.clipboard.string(forType: .string), isTerminal ? Editor.previousClipboard : Editor.dictation, label)
            }
        }
    }

    /// The rest stays as in any editor with a caret: an echo confirms, and a destination that
    /// changed, lost its caret or was to be edited is never called sent.
    func testTerminalKeepsEveryOtherInsertionCheck() async throws {
        for bundleID in TextInserter.caretTerminalBundlePrefixes {
            XCTAssertFalse(TextInserter.drawsOwnText(bundleID: bundleID), bundleID)
            let changes: [(name: String, posts: Int, delivery: TextDeliveryStatus, change: (Editor) -> Void)] = [
                ("echoed", 1, .delivered, { _ in }),
                ("another field", 0, .notDelivered, { $0.currentField = $0.otherField }),
                ("moved caret", 0, .notDelivered, { $0.range = CFRange(location: 1, length: 0) }),
                ("another app's field", 0, .notDelivered, { $0.systemField = $0.foreignField }),
                ("locked", 0, .notDelivered, { $0.away = true }),
                ("access turned off", 0, .notDelivered, { $0.trusted = false }),
            ]
            for item in changes {
                let label = "\(bundleID), \(item.name)"
                let editor = Editor()
                defer { editor.close() }
                editor.bundleID = bundleID
                let inserter = editor.inserter()
                let captured = await inserter.captureTarget()
                let target = try XCTUnwrap(captured, label)
                item.change(editor)
                let result = await inserter.insert(Editor.dictation, target: target)
                XCTAssertEqual(editor.posts, item.posts, label)
                XCTAssertEqual(result.delivery, item.delivery, label)
                if item.delivery == .notDelivered {
                    XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation, label)
                }
            }
            for name in ["no caret", "edit"] {
                let label = "\(bundleID), \(name)"
                let editor = Editor()
                defer { editor.close() }
                editor.bundleID = bundleID
                editor.dropPaste = true
                if name == "no caret" { editor.focusAvailable = false }
                let inserter = editor.inserter()
                let captured = await inserter.captureTarget()
                var target = try XCTUnwrap(captured, label)
                XCTAssertEqual(target.isCaretless, name == "no caret", label)
                target.isEdit = name == "edit"
                let result = await inserter.insert(Editor.dictation, target: target)
                XCTAssertEqual(editor.posts, 1, label)
                XCTAssertEqual(result.delivery, .notDelivered, label)
                XCTAssertEqual(result.notice, TextInserter.unconfirmedNotice, label)
                XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation, label)
            }
        }
    }

    /// AD-372: the terminal in VS Code, Cursor and other apps built on xterm.js empties its field on
    /// every paste, so each one was reported as failed. Only the exact class of that field counts;
    /// an editor in the same app that cannot be read back is still a failed paste.
    func testOnlyTheXtermFieldOfAnAppIsSentUnverified() async throws {
        let answers: [(name: String, isTerminal: Bool, answer: (AXError, CFTypeRef?))] = [
            ("terminal", true, (.success, ["xterm-helper-textarea"] as CFArray)),
            ("terminal with another class", true, (.success, ["focus", "xterm-helper-textarea"] as CFArray)),
            ("editor", false, (.success, ["native-edit-context"] as CFArray)),
            ("no class", false, (.success, [] as CFArray)),
            ("longer name", false, (.success, ["xterm-helper-textarea-2"] as CFArray)),
            ("shorter name", false, (.success, ["xterm-helper"] as CFArray)),
            ("other case", false, (.success, ["XTERM-helper-textarea"] as CFArray)),
            ("one string", false, (.success, "xterm-helper-textarea" as CFString)),
            ("mixed list", false, (.success, ["xterm-helper-textarea", 1] as NSArray)),
            ("nothing returned", false, (.success, nil)),
            ("not supported", false, (.attributeUnsupported, nil)),
            ("timed out", false, (.cannotComplete, ["xterm-helper-textarea"] as CFArray)),
        ]
        for bundleID in ["com.microsoft.VSCode", "com.google.Chrome"] {
            for item in answers {
                let label = "\(bundleID), \(item.name)"
                let editor = Editor()
                defer { editor.close() }
                editor.bundleID = bundleID
                editor.showXterm()
                editor.domClasses = { _ in item.answer }
                let inserter = editor.inserter()
                let captured = await inserter.captureTarget()
                let target = try XCTUnwrap(captured, label)
                XCTAssertNotNil(target.selection, label)
                XCTAssertEqual(target.isXtermInput, item.isTerminal, label)
                XCTAssertEqual(editor.classReads, 1, "\(label): read once, after focus settled")
                var delivered = 0
                let result = await inserter.insert(Editor.dictation, target: target) { delivered += 1 }
                XCTAssertEqual(editor.posts, 1, "\(label): never retry the paste")
                XCTAssertEqual(editor.classReads, 1, "\(label): the captured answer decides")
                XCTAssertEqual(result.delivery, item.isTerminal ? .sentUnverified : .notDelivered, label)
                XCTAssertEqual(result.notice, item.isTerminal ? nil : TextInserter.unconfirmedNotice, label)
                XCTAssertEqual(delivered, item.isTerminal ? 1 : 0, label)
                await inserter.finishClipboardRestoration()
                XCTAssertEqual(editor.clipboard.string(forType: .string),
                               item.isTerminal ? Editor.previousClipboard : Editor.dictation, label)
            }
        }
    }

    /// Nothing before the paste is relaxed for that field, and an edit there still says that
    /// nothing confirmed it: ⌘V goes to the prompt and never replaces the selected text.
    func testXtermFieldKeepsEveryOtherInsertionCheck() async throws {
        let changes: [(name: String, change: (Editor) -> Void)] = [
            ("the editor of the same app", { $0.currentField = $0.otherField }),
            ("moved caret", { $0.range = CFRange(location: 1, length: 0) }),
            ("another app's field", { $0.systemField = $0.foreignField }),
            ("locked", { $0.away = true }),
            ("access turned off", { $0.trusted = false }),
            ("not allowed", { $0.allowed = false; $0.refusesRequests = true }),
        ]
        for item in changes {
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = "com.microsoft.VSCode"
            editor.showXterm()
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured, item.name)
            XCTAssertTrue(target.isXtermInput, item.name)
            item.change(editor)
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(editor.posts, 0, item.name)
            XCTAssertEqual(result.delivery, .notDelivered, item.name)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation, item.name)
        }

        let editor = Editor()
        defer { editor.close() }
        editor.bundleID = "com.microsoft.VSCode"
        editor.showXterm()
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        var target = try XCTUnwrap(captured)
        target.isEdit = true
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(editor.posts, 1)
        XCTAssertEqual(result.delivery, .notDelivered)
        XCTAssertEqual(result.notice, TextInserter.unconfirmedNotice)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
    }

    /// The answer belongs to the captured field: a terminal clicked after recording began is found
    /// with its own, and apps whose list already answers are not asked at all.
    func testXtermFieldIsReadWithTheFieldThatReceivesThePaste() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.bundleID = "com.microsoft.VSCode"
        editor.showXterm()
        editor.focusAvailable = false
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let early = try XCTUnwrap(captured)
        XCTAssertTrue(early.isCaretless)
        XCTAssertFalse(early.isXtermInput)
        XCTAssertEqual(editor.classReads, 0, "Without a field there is nothing to ask")
        editor.focusAvailable = true
        let refreshed = await inserter.refreshedTarget(early)
        XCTAssertEqual(refreshed?.isXtermInput, true)
        let result = await inserter.insert(Editor.dictation, target: refreshed)
        XCTAssertEqual(result.delivery, .sentUnverified)
        XCTAssertEqual(editor.posts, 1)

        for bundleID in TextInserter.caretTerminalBundlePrefixes + [Editor.selfDrawingBundleID] {
            let listed = Editor()
            defer { listed.close() }
            listed.bundleID = bundleID
            _ = await listed.inserter().captureTarget()
            XCTAssertEqual(listed.classReads, 0, bundleID)
        }
    }

    /// Nothing can confirm this paste, so delivery ends without the read-back wait. The terminal may
    /// still have to read the clipboard: that keeps its two seconds, and Return waits them out too.
    func testXtermPasteEndsAtOnceButKeepsTheReceiverWindow() async throws {
        for cancels in [false, true] {
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = "com.microsoft.VSCode"
            editor.showXterm()
            let inserter = editor.inserter()
            inserter.confirmationTimeout = .seconds(60)
            inserter.unverifiedRestoreDelay = 60
            let window = Locked<CheckedContinuation<Void, Never>?>(nil)
            inserter.clock.sleep = { _ in await withCheckedContinuation { next in window.withLock { $0 = next } } }
            let target = await inserter.captureTarget()
            let started = ContinuousClock.now
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertLessThan(ContinuousClock.now - started, .seconds(30), "Delivery never waits for a read-back")
            XCTAssertEqual(result.delivery, .sentUnverified)
            XCTAssertEqual(editor.valueReads, 0, "No text of the field is needed")
            XCTAssertTrue(inserter.hasPendingClipboardRestoration)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)

            let withdrawn = Locked(false), asked = Locked(0)
            let send = Task {
                await inserter.pressReturn(target: target, isWithdrawn: {
                    asked.withLock { $0 += 1 }
                    return withdrawn.value
                })
            }
            // Without the wait Return follows the third question, so a fourth proves it.
            try await waitUntil("Return waits for the terminal") { asked.value >= 4 && window.value != nil }
            XCTAssertEqual(editor.returns, 0, "Return must not overtake the words")
            if cancels {
                withdrawn.value = true
                let pressed = await send.value
                XCTAssertFalse(pressed)
                XCTAssertTrue(inserter.hasPendingClipboardRestoration, "Esc ends the wait at once")
            }
            window.withLock { next in next?.resume(); next = nil }
            if !cancels {
                let pressed = await send.value
                XCTAssertTrue(pressed)
            }
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.returns, cancels ? 0 : 1)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
        }
    }

    /// AD-373: Google's editors draw their text themselves and keep the focus in a hidden input that
    /// never shows a paste. Only the exact ID counts, in any browser, with or without a caret; a cell
    /// that is being edited shows its text and is read back like any field. A document's input has
    /// that ID only with the page's screen reader support on; the next test covers the other case.
    func testOnlyGooglesHiddenInputIsSentUnverified() async throws {
        let document = "docs-texteventtarget-descendant", sheet = "waffle-rich-text-editor"
        typealias Answer = (AXError, CFTypeRef?)
        let empty: Answer = (.success, [] as CFArray)
        let cases: [(name: String, id: Answer, classes: Answer, value: String, hasCaret: Bool, isHidden: Bool, reads: Int)] = [
            ("document", (.success, document as CFString), empty, "", true, true, 1),
            ("document without a caret", (.success, document as CFString), empty, "", false, true, 1),
            ("document without a class list", (.success, document as CFString), (.noValue, nil), "", true, true, 1),
            ("selected cell", (.success, sheet as CFString), empty, "", true, true, 1),
            ("selected cell without a caret", (.success, sheet as CFString), empty, "", false, true, 1),
            ("selected cell as Google fills it", (.success, sheet as CFString), empty, "\n\n", true, true, 1),
            ("cell being edited on a new line", (.success, sheet as CFString), empty, "\n1", true, false, 1),
            ("cell being edited", (.success, sheet as CFString), empty, "=SUM(", true, false, 1),
            ("longer ID", (.success, (document + "-2") as CFString), empty, "", true, false, 1),
            ("shorter ID", (.success, "docs-texteventtarget" as CFString), empty, "", true, false, 1),
            ("other case", (.success, document.uppercased() as CFString), empty, "", true, false, 1),
            ("ID in a list", (.success, [document] as CFArray), empty, "", true, false, 1),
            ("empty ID", (.success, "" as CFString), empty, "", false, false, 1),
            ("timed out", (.cannotComplete, document as CFString), empty, "", true, false, 1),
            ("not a web field", (.success, document as CFString), (.attributeUnsupported, nil), "", true, false, 0),
        ]
        for (index, item) in cases.enumerated() {
            let bundleID = index.isMultiple(of: 2) ? "com.google.Chrome" : "com.apple.Safari"
            let label = "\(bundleID), \(item.name)"
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = bundleID
            editor.showGoogleInput(id: item.id, value: item.value, hasCaret: item.hasCaret)
            editor.domClasses = { _ in item.classes }
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured, label)
            XCTAssertEqual(target.isCaretless, !item.hasCaret, label)
            XCTAssertEqual(target.googleInput?.hidesText == true, item.isHidden, label)
            XCTAssertEqual(editor.idReads, item.reads, "\(label): only a web field is asked, once")
            var delivered = 0
            let result = await inserter.insert(Editor.dictation, target: target) { delivered += 1 }
            XCTAssertEqual(editor.posts, 1, "\(label): never retry the paste")
            XCTAssertEqual(editor.idReads, item.reads, "\(label): the captured answer decides")
            XCTAssertEqual(result.delivery, item.isHidden ? .sentUnverified : .notDelivered, label)
            XCTAssertEqual(result.notice, item.isHidden ? nil : TextInserter.unconfirmedNotice, label)
            XCTAssertEqual(delivered, item.isHidden ? 1 : 0, label)
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.clipboard.string(forType: .string),
                           item.isHidden ? Editor.previousClipboard : Editor.dictation, label)
        }
    }

    /// Without screen reader support, which is off for most people, the input of a document or
    /// presentation has no ID. An empty element beside it in the same small frame does.
    func testGoogleInputWithoutAnIDIsKnownByTheElementBesideIt() async throws {
        let document = "docs-texteventtarget-descendant"
        let cases: [(name: String, isHidden: Bool, requests: Int, change: (Editor, TextInserter) -> Void)] = [
            ("document", true, 4, { _, _ in }),
            ("document without a caret", true, 4, { editor, _ in editor.range = nil }),
            ("no answer for the missing ID", true, 4, { editor, _ in editor.domIdentifier = (.noValue, nil) }),
            ("a field with its own ID", false, 0, { editor, _ in editor.domIdentifier = (.success, "title" as CFString) }),
            ("an ID that could not be read", false, 0, { editor, _ in editor.domIdentifier = (.cannotComplete, nil) }),
            ("longer ID beside it", false, 4, { editor, _ in editor.siblingID = document + "-2" }),
            ("the sheet's ID beside it", false, 4, { editor, _ in editor.siblingID = "waffle-rich-text-editor" }),
            ("no ID beside it", false, 4, { editor, _ in editor.siblingID = nil }),
            ("a group instead of a frame", false, 2, { editor, _ in editor.frameRole = "AXGroup" }),
            ("alone in its frame", false, 3, { editor, _ in editor.frameChildren = [editor.field] }),
            ("deeper in the page", false, 3, { editor, _ in editor.frameChildren = [editor.sibling] }),
            ("an ordinary page", false, 3, { editor, _ in
                editor.frameChildren = [editor.field, editor.otherField, editor.otherField, editor.otherField, editor.sibling]
            }),
            ("no frame", false, 1, { editor, _ in editor.frameChildren = nil }),
            ("no time left", false, 0, { _, inserter in inserter.webReadTime = .zero }),
        ]
        for (index, item) in cases.enumerated() {
            let bundleID = index.isMultiple(of: 2) ? "com.google.Chrome" : "com.apple.Safari"
            let label = "\(bundleID), \(item.name)"
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = bundleID
            editor.showGoogleInputWithoutID()
            let inserter = editor.inserter()
            item.change(editor, inserter)
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured, label)
            XCTAssertEqual(target.googleInput?.hidesText == true, item.isHidden, label)
            XCTAssertEqual(editor.relatedSeconds.count, item.requests, "\(label): only what is needed is read")
            XCTAssertTrue(editor.relatedSeconds.allSatisfy { $0 > 0 && $0 <= 0.2 }, "\(label): every request has a limit")
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(editor.posts, 1, label)
            XCTAssertEqual(editor.relatedSeconds.count, item.requests, "\(label): the captured answer decides")
            XCTAssertEqual(result.delivery, item.isHidden ? .sentUnverified : .notDelivered, label)
            XCTAssertEqual(result.allowsReturn, !item.isHidden, label)
            let pressed = await inserter.pressReturn(target: target)
            if item.isHidden { XCTAssertFalse(pressed, "\(label): Return would add a line") }
        }
    }

    /// Nothing before the paste is relaxed for that input. Without a caret only the window can be
    /// matched, so the input must still have the focus, and an edit still says that nothing
    /// confirmed it.
    func testGoogleInputKeepsEveryOtherInsertionCheck() async throws {
        for (name, hasCaret, posts, change) in [
            ("another field", true, 0, { $0.currentField = $0.otherField }),
            ("another field without a caret", false, 1, { $0.currentField = $0.otherField }),
            ("another window without a caret", false, 0, { $0.focusedWindow = $0.otherWindow }),
            ("locked", true, 0, { $0.away = true }),
        ] as [(String, Bool, Int, (Editor) -> Void)] {
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = "com.google.Chrome"
            editor.showGoogleInput(hasCaret: hasCaret)
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured, name)
            XCTAssertNotNil(target.googleInput, name)
            change(editor)
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(editor.posts, posts, name)
            XCTAssertEqual(result.delivery, .notDelivered, name)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation, name)
        }

        for hasCaret in [true, false] {
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = "com.google.Chrome"
            editor.showGoogleInput(hasCaret: hasCaret)
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            var target = try XCTUnwrap(captured)
            target.isEdit = true
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(editor.posts, 1, "caret: \(hasCaret)")
            XCTAssertEqual(result.delivery, .notDelivered, "caret: \(hasCaret)")
            XCTAssertEqual(result.notice, TextInserter.unconfirmedNotice, "caret: \(hasCaret)")
        }

        // Clicked only after recording began: found with its own answer just before delivery.
        let editor = Editor()
        defer { editor.close() }
        editor.bundleID = "com.google.Chrome"
        editor.showGoogleInput(hasCaret: false)
        editor.focusAvailable = false
        let inserter = editor.inserter()
        let early = await inserter.captureTarget()
        XCTAssertNotNil(early)
        XCTAssertNil(early?.googleInput)
        editor.focusAvailable = true
        let refreshed = await inserter.refreshedTarget(early)
        XCTAssertNotNil(refreshed?.googleInput)
        let result = await inserter.insert(Editor.dictation, target: refreshed)
        XCTAssertEqual(result.delivery, .sentUnverified)
    }

    /// The last check before the paste is never repeated, so a busy app that fails a request or two
    /// must still be asked again there (AD-373). Only a clear "not supported" ends the questions.
    func testFocusedFieldIsAskedAgainOnlyWithoutAClearAnswer() async throws {
        for (status, failures) in [(.cannotComplete, 1), (.cannotComplete, 2), (.noValue, 1), (.noValue, 2)] as [(AXError, Int)] {
            let label = "error \(status.rawValue), \(failures) in a row"
            let editor = Editor()
            defer { editor.close() }
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured, label)
            XCTAssertFalse(target.isCaretless, label)
            var left = failures
            // The first value read is the baseline; only the last check comes after it.
            editor.selectionFailure = {
                guard editor.valueReads == 1, left > 0 else { return nil }
                left -= 1
                return status
            }
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(left, 0, "\(label): the failures reached the last check")
            XCTAssertEqual(editor.posts, 1, label)
            XCTAssertEqual(result.delivery, .delivered, label)
            await inserter.finishClipboardRestoration()
        }

        // Three checks and the search for a web body each find the focus, then ask its element themselves.
        for (name, isSameElement, reads) in [("one element", true, 8), ("two elements", false, 12)] {
            let editor = Editor()
            defer { editor.close() }
            editor.showWebBody("Hello")
            if !isSameElement { editor.systemField = editor.otherField }
            let inserter = editor.inserter()
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured, name)
            XCTAssertTrue(target.isCaretless, name)
            editor.selectionReads = 0
            var readsBeforePaste = 0
            editor.onPost = { readsBeforePaste = editor.selectionReads }
            _ = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(editor.posts, 1, name)
            XCTAssertEqual(readsBeforePaste, reads, name)
            await inserter.finishClipboardRestoration()
        }
    }

    /// Recognizing Google's input uses the focus that ended the capture instead of reading it again.
    func testCaretlessWebInputIsRecognizedFromTheLastFocusReading() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.bundleID = "com.google.Chrome"
        editor.showGoogleInput(hasCaret: false)
        var afterCapture = 0, whenAsked = 0
        editor.onWindowRead = { afterCapture = editor.focusReads }
        editor.domClasses = { _ in
            whenAsked = editor.focusReads
            return (.success, [] as CFArray)
        }
        let captured = await editor.inserter().captureTarget()
        let input = try XCTUnwrap(captured?.googleInput)
        XCTAssertTrue(CFEqual(input.field, editor.field))
        XCTAssertGreaterThan(afterCapture, 0)
        XCTAssertEqual(whenAsked, afterCapture)
    }

    /// Return adds a line to a document and leaves a cell, so nothing sends there: not Shift, not
    /// "Send in terminals that can't confirm", not a profile, and not a cell that confirmed the text.
    func testReturnIsNeverPressedInGooglesInput() async throws {
        for (value, hasCaret) in [("", true), ("", false), ("\n\n", true), ("cell", true)] {
            let isHidden = value != "cell"
            let label = "\(value), caret: \(hasCaret)"
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = "com.google.Chrome"
            editor.showGoogleInput(id: (.success, "waffle-rich-text-editor" as CFString), value: value, hasCaret: hasCaret)
            editor.dropPaste = isHidden
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(result.delivery, isHidden ? .sentUnverified : .delivered, label)
            XCTAssertFalse(result.allowsReturn, label)
            let pressed = await inserter.pressReturn(target: target)
            XCTAssertFalse(pressed, label)
            XCTAssertEqual(editor.returns, 0, label)
        }
    }

    func testNoRequestSendsWhereReturnIsNotAllowed() async throws {
        var options = SpeedOptions(ownRuleApps: ["example.docs"])
        options.sendsWhenUnconfirmed = true
        for request in [SendRequest.shift, .auto] {
            for delivered in [TextDeliveryStatus.delivered, .sentUnverified] {
                let decision = DictationPipeline.sendDecision(request: request, delivered: delivered, bundleID: "example.docs",
                                                              flags: [], options: options, allowsReturn: false)
                guard case .blocked = decision else { XCTFail("\(request), \(delivered): \(decision)"); continue }
            }
        }
        let fixture = try DeliveryPipelineFixture(texts: [Editor.dictation])
        defer { fixture.close() }
        let editor = fixture.editor, pipeline = fixture.pipeline
        editor.showGoogleInput()
        pipeline.modifierFlags = { 0 }
        pipeline.settings.sendsWhenUnconfirmed = true
        pipeline.startRecording()
        try await waitUntil("recording starts") { pipeline.isRecording }
        pipeline.sendLocked = true
        pipeline.stopAndProcess()
        try await waitUntil("the dictation ends") { pipeline.lastOutcome != nil && !pipeline.isBusy && !pipeline.isFinishingDelivery }
        XCTAssertEqual(editor.posts, 1)
        XCTAssertEqual(editor.returns, 0)
        let record = try XCTUnwrap(fixture.history.recent(limit: 1).first)
        XCTAssertEqual(record.deliveryStatus, .sentUnverified)
        XCTAssertEqual(record.submitted, false)
    }

    /// AD-373: the body of a message in Mail is a web area without a caret or a value, so every paste
    /// there looked unconfirmed. A web page without a focused field looks exactly the same and
    /// ignores the paste: only text that was gained counts, never text that is merely there.
    func testWebBodyIsConfirmedOnlyWhenItGainsTheText() async throws {
        let words = Editor.dictation
        let cases: [(name: String, body: String, arrives: Bool, change: (Editor, TextInserter) -> Void)] = [
            ("empty message", "", true, { _, _ in }),
            ("message with text", "Hello,\n\nRegards", true, { _, _ in }),
            ("message that already has the words", "\(words)\nRegards", true, { _, _ in }),
            ("page that ignores the paste", "An article", false, { editor, _ in editor.dropPaste = true }),
            ("page that already has the words", "\(words) and \(words)", false, { editor, _ in editor.dropPaste = true }),
            ("another message with the words", "Hello", false, { editor, _ in
                editor.dropPaste = true
                editor.onPost = { editor.body = "A different and much longer message that quotes \(words) somewhere" }
            }),
            ("longest body", String(repeating: "a", count: TextInserter.maximumBodyLength - words.utf16.count), true, { _, _ in }),
            ("too long", String(repeating: "a", count: TextInserter.maximumBodyLength + 1), false, { _, _ in }),
            ("not readable", "Hello", false, { editor, _ in editor.unreadableBody = true }),
            ("no time to read", "Hello", false, { _, inserter in inserter.webReadTime = .zero }),
        ]
        // The role decides, never the app, so the apps take turns.
        for (index, item) in cases.enumerated() {
            let bundleID = index.isMultiple(of: 2) ? "com.apple.mail" : "com.apple.Safari"
            let label = "\(bundleID), \(item.name)"
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = bundleID
            editor.showWebBody(item.body)
            let inserter = editor.inserter()
            item.change(editor, inserter)
            let captured = await inserter.captureTarget()
            let target = try XCTUnwrap(captured, label)
            XCTAssertTrue(target.isCaretless, label)
            XCTAssertEqual(editor.bodyRequests.count, 0, "\(label): nothing is read while recording begins")
            var delivered = 0
            let result = await inserter.insert(words, target: target) { delivered += 1 }
            XCTAssertEqual(editor.posts, 1, "\(label): the one paste is posted either way")
            XCTAssertEqual(result.delivery, item.arrives ? .delivered : .notDelivered, label)
            XCTAssertEqual(result.notice, item.arrives ? nil : TextInserter.unconfirmedNotice, label)
            XCTAssertEqual(result.failure, item.arrives ? nil : .caretless, label)
            XCTAssertFalse(result.allowsReturn, label)
            XCTAssertEqual(delivered, item.arrives ? 1 : 0, label)
            XCTAssertTrue(editor.bodyRequests.allSatisfy { $0.seconds > 0 && $0.seconds <= 0.2 }, label)
            if item.name == "too long" {
                XCTAssertFalse(editor.bodyRequests.contains { $0.attribute == "AXStringForTextMarkerRange" },
                               "\(label): its text never leaves the app")
            }
            await inserter.finishClipboardRestoration()
            XCTAssertEqual(editor.clipboard.string(forType: .string), item.arrives ? Editor.previousClipboard : words, label)
        }
    }

    /// The words must appear in the body the paste went to. Anything that changed since keeps the notice.
    func testWebBodyMustStayFocusedToConfirm() async throws {
        let changes: [(name: String, change: (Editor) -> Void)] = [
            ("another field", { $0.currentField = $0.otherField }),
            ("another window", { $0.focusedWindow = $0.otherWindow }),
            ("another app", { $0.frontmostPID = 202 }),
            ("no focus", { $0.focusAvailable = false }),
            ("locked", { $0.away = true }),
        ]
        for item in changes {
            let editor = Editor()
            defer { editor.close() }
            editor.bundleID = "com.apple.mail"
            editor.showWebBody("Hello")
            let inserter = editor.inserter()
            let target = await inserter.captureTarget()
            editor.onPost = { item.change(editor) }
            let result = await inserter.insert(Editor.dictation, target: target)
            XCTAssertEqual(editor.posts, 1, item.name)
            XCTAssertEqual(result.delivery, .notDelivered, item.name)
            XCTAssertEqual(result.notice, TextInserter.unconfirmedNotice, item.name)
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation, item.name)
        }
    }

    func testGainedTextCountsOccurrencesInOneChangedPlace() {
        let gains: [(String, String, String)] = [
            ("Hi", "", "Hi"), ("Hi", "Hi", "HiHi"), ("Hi", "Hi there", "Hi there Hi"),
            ("Hi", "Old words here", "Hi here"),                       // Replaced a selection.
            ("One\nTwo", "Start", "Start\n\nOne\n\nTwo\n"),             // The editor's own line breaks.
            ("It's \"fine\"", "", "It’s “fine”"), (" Hi ", "a", "a Hi"), ("中文", "中文。", "中文中文。"),
        ]
        for (text, before, after) in gains { XCTAssertTrue(TextInserter.gained(text, before: before, after: after), "\(before) > \(after)") }
        let others: [(String, String, String)] = [
            ("Hi", "", ""), ("Hi", "Hi", "Hi"), ("Hi", "Hi Hi", "Hi"), ("Hi", "a", "a hi"), ("", "a", "ab"), (" \n", "a", "a \n b"),
            ("Hi", "", "Hi, a completely different text"),             // Another message with the words.
            ("Hi", "Start and end", "Hi Start and end, changed"),      // Changed in two places.
        ]
        for (text, before, after) in others { XCTAssertFalse(TextInserter.gained(text, before: before, after: after), "\(before) > \(after)") }
    }

    /// History records the words as delivered, and Return never follows: there is no caret to say
    /// where it would go.
    func testWebBodyThroughPipelineIsDeliveredAndNeverSent() async throws {
        let fixture = try DeliveryPipelineFixture(texts: [Editor.dictation])
        defer { fixture.close() }
        let editor = fixture.editor, pipeline = fixture.pipeline
        editor.showWebBody("Hello")
        pipeline.modifierFlags = { 0 }
        pipeline.settings.sendsWhenUnconfirmed = true
        pipeline.startRecording()
        try await waitUntil("recording starts") { pipeline.isRecording }
        pipeline.sendLocked = true
        pipeline.stopAndProcess()
        try await waitUntil("the dictation ends") { pipeline.lastOutcome != nil && !pipeline.isBusy && !pipeline.isFinishingDelivery }
        XCTAssertEqual(editor.body, "Hello" + Editor.dictation)
        XCTAssertEqual(editor.posts, 1)
        XCTAssertEqual(editor.returns, 0)
        XCTAssertEqual(pipeline.state, .notice("Pasted, not sent.", requiresAttention: true))
        let record = try XCTUnwrap(fixture.history.recent(limit: 1).first)
        XCTAssertEqual(record.deliveryStatus, .delivered)
        XCTAssertEqual(record.submitted, false)
    }

    /// Quit restores a confirmed paste's clipboard at once, but waits out the
    /// remaining unverified delay so a busy caretless receiver can still read it.
    func testQuitWaitsOutUnverifiedPasteBeforeRestoringClipboard() async throws {
        let editor = Editor()
        defer { editor.close() }
        editor.bundleID = Editor.selfDrawingBundleID
        editor.focusAvailable = false
        let inserter = editor.inserter()
        inserter.unverifiedRestoreDelay = 3
        let target = await inserter.captureTarget()
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertEqual(result.delivery, .sentUnverified)
        let started = ContinuousClock.now
        await inserter.finishClipboardRestoration(immediately: true)
        XCTAssertGreaterThanOrEqual(started.duration(to: .now), .milliseconds(250),
                                    "Quit must not hand the old clipboard to an unverified receiver early")
        XCTAssertLessThan(started.duration(to: .now), .seconds(10), "The wait stays bounded by the delay")
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
        XCTAssertFalse(inserter.hasPendingClipboardRestoration)
    }

    /// A retry may run long after the recording; the caretless window may now
    /// show anything. Retries copy instead of activating and pasting blindly.
    func testRetryOfCaretlessRecordingCopiesWithoutPasting() async throws {
        for selfDrawing in [true, false] {
            let fixture = try RetryDeliveryFixture(caretless: true, bundleID: selfDrawing ? Editor.selfDrawingBundleID : "com.apple.finder")
            defer { fixture.close() }
            try await fixture.recordFailure()
            fixture.editor.frontmostPID = 999
            fixture.editor.focusedWindow = fixture.editor.otherWindow
            fixture.pipeline.retryRecording()
            try await fixture.waitUntilFinished()
            XCTAssertEqual(fixture.editor.posts, 0, "No paste is posted for a retried caretless target")
            XCTAssertEqual(fixture.editor.activations, 0, "The old app is not re-activated")
            XCTAssertEqual(fixture.delivered, 0)
            XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), Editor.dictation)
            XCTAssertEqual(fixture.pipeline.state, .notice("Dictation copied. Press ⌘V to paste.", requiresAttention: true),
                           "AD-297: a window set to None still says that nothing was pasted")
            XCTAssertFalse(fixture.inserter.hasPendingClipboardRestoration, "Nothing restores over the copied text")
            let record = try XCTUnwrap(fixture.history.recent(limit: 1).first)
            XCTAssertEqual(record.deliveryStatus, .notDelivered)
            XCTAssertNil(record.error, "A copy is no failure in History")
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording, "The copied result resolves the kept recording")
        }
    }

    func testRetryWithReviewOnSkipsReviewAndCopiesWhenOriginalFocusIsLost() async throws {
        let fixture = try RetryDeliveryFixture(caretless: false, bundleID: "test.editor",
                                               speech: [.failure, .text("Use user_service")])
        defer { fixture.close() }
        enableReview(fixture.pipeline)
        try await fixture.recordFailure()
        // AD-190: a retry never opens review; its destination may show something else now.
        fixture.pipeline.reviewBeforePaste = { _, _ in
            XCTFail("A retry never opens review")
            return .draft("")
        }
        fixture.editor.currentField = fixture.editor.otherField
        fixture.pipeline.retryRecording()
        try await fixture.waitUntilFinished()
        await fixture.pipeline.finishPendingDelivery()
        XCTAssertEqual(fixture.editor.posts, 0)
        XCTAssertEqual(fixture.editor.activations, 0)
        XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), "Use user_service")
        XCTAssertEqual(try fixture.history.recent().map(\.finalText), ["Use user_service"])
        XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
    }

    /// A retry into a field with a caret is still verified by read-back.
    func testRetryOfCaretRecordingStillPastesAndConfirms() async throws {
        let fixture = try RetryDeliveryFixture(caretless: false, bundleID: "test.editor")
        defer { fixture.close() }
        try await fixture.recordFailure()
        fixture.pipeline.retryRecording()
        try await fixture.waitUntilFinished()
        XCTAssertEqual(fixture.editor.pasted, [Editor.dictation])
        XCTAssertEqual(fixture.delivered, 1)
        XCTAssertEqual(try fixture.history.recent(limit: 1).first?.deliveryStatus, .delivered)
    }

    /// AD-076 review: Try It's editor lives inside Glyvox, which is never a
    /// paste target. The practice channel delivers the real pipeline's final
    /// text to it, and only that delivery reports success.
    func testPracticeDictationReachesPracticeEditorThroughPipeline() async throws {
        for shape in ["accepted", "editor unfocused", "editor gone"] {
            let fixture = try RetryDeliveryFixture(caretless: false, bundleID: try XCTUnwrap(Bundle.main.bundleIdentifier),
                                                   speech: [.text(Editor.dictation)])
            defer { fixture.close() }
            let practice = PracticeEditor()
            practice.accepting = shape != "editor unfocused"
            fixture.pipeline.practiceTarget = practice
            fixture.settings.outputDestination = .script
            fixture.settings.outputScriptPath = "/nonexistent/never-run.sh"
            fixture.settings.llm.select(.appleIntelligence)
            fixture.settings.beginOnboardingPractice()
            XCTAssertEqual(fixture.pipeline.recordingSnapshot().output.target, .cursor, "Practice uses cursor insertion")
            if shape == "editor gone" { practice.present = false }
            try await fixture.record()
            try await fixture.waitUntilFinished()
            let record = try XCTUnwrap(fixture.history.recent(limit: 1).first)
            XCTAssertEqual(fixture.editor.posts, 0, "\(shape): Glyvox never pastes into itself")
            XCTAssertEqual(record.llmEngine, nil, "\(shape): practice refinement is off")
            switch shape {
            case "accepted":
                XCTAssertEqual(practice.received, [Editor.dictation])
                XCTAssertEqual(fixture.delivered, 1, "Real delivery reports success")
                XCTAssertEqual(record.deliveryStatus, .delivered)
                XCTAssertFalse(try fixture.history.hasDeliveredDictation(), "Practice alone is no working setup")
                XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), Editor.previousClipboard,
                               "The practice editor leaves the clipboard alone")
                XCTAssertEqual(fixture.pipeline.state, .idle)
            default:
                XCTAssertTrue(practice.received.isEmpty, shape)
                XCTAssertEqual(fixture.delivered, 0, "\(shape): a copy does not complete practice")
                XCTAssertEqual(record.deliveryStatus, .notDelivered, shape)
                XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), Editor.dictation, shape)
                XCTAssertEqual(fixture.pipeline.state, .notice(TextInserter.copiedNotice, requiresAttention: false), shape)
            }
            fixture.settings.endOnboardingPractice()
        }
    }

    /// AD-266: Try It says why nothing appeared, at any length, and keeps no practice audio.
    func testPracticeWithoutWordsSaysWhyAndKeepsNothing() async throws {
        let unheard = "No speech was recognized. Try again, a little closer to the microphone."
        let silent = "No sound was heard from System Default. Check that it isn’t muted, or choose another microphone."
        let cases: [(seconds: Int, amplitude: Float, message: String)] = [(2, 0.1, unheard), (4, 0.1, unheard), (2, 0, unheard), (4, 0, silent)]
        for (seconds, amplitude, message) in cases {
            let label = "\(seconds) s at \(amplitude)"
            let fixture = try RetryDeliveryFixture(caretless: false, bundleID: try XCTUnwrap(Bundle.main.bundleIdentifier), speech: [.text("")])
            defer { fixture.close() }
            fixture.recorder.samples = [Float](repeating: amplitude, count: seconds * 16_000)
            let practice = PracticeEditor()
            fixture.pipeline.practiceTarget = practice
            fixture.settings.beginOnboardingPractice()
            try await fixture.record()
            try await fixture.waitUntilFinished()
            XCTAssertEqual(fixture.pipeline.lastIssue, message, label)
            XCTAssertEqual(fixture.pipeline.state, .failed(message), label)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording, label)
            XCTAssertTrue(practice.received.isEmpty, label)
            XCTAssertEqual(fixture.delivered, 0, label)
            fixture.settings.endOnboardingPractice()
        }
    }

    /// AD-369: someone new taps the shortcut or lets go at once. Practice says how their own
    /// shortcut works, and an ordinary dictation that short stays quiet (AD-266).
    func testPracticeThatEndsTooEarlySaysHowTheShortcutWorks() async throws {
        let hold = "Keep holding while you speak, then let go when you’re done."
        let toggle = "Speak first, then press the shortcut again when you’re done."
        for (behavior, message) in [(HotkeyBehavior.hold, hold), (.toggle, toggle)] {
            for practices in [true, false] {
                // Nil lets go before the microphone has opened; 0.2 s is below the shortest recording.
                for seconds in [nil, 0.2, 1] as [Double?] {
                    let label = "\(behavior), practice \(practices), \(seconds.map { "\($0) s" } ?? "before capture")"
                    let fixture = try RetryDeliveryFixture(caretless: false, bundleID: try XCTUnwrap(Bundle.main.bundleIdentifier), speech: [.text("")])
                    defer { fixture.close() }
                    fixture.settings.hotkeyBehavior = behavior
                    let practice = PracticeEditor()
                    fixture.pipeline.practiceTarget = practice
                    if practices { fixture.settings.beginOnboardingPractice() }
                    if let seconds {
                        fixture.recorder.samples = [Float](repeating: 0.1, count: Int(seconds * 16_000))
                        try await fixture.record()
                        try await fixture.waitUntilFinished()
                    } else if behavior == .hold {
                        fixture.pipeline.startRecording()
                        fixture.pipeline.stopAndProcess()
                    } else {
                        fixture.pipeline.toggle()
                        fixture.pipeline.toggle()
                    }
                    XCTAssertEqual(fixture.pipeline.state, practices ? .failed(message) : .idle, label)
                    XCTAssertEqual(fixture.pipeline.lastIssue, practices ? message : nil, label)
                    XCTAssertFalse(fixture.pipeline.isBusy, label)
                    XCTAssertFalse(fixture.pipeline.hasRecoverableRecording, label)
                    XCTAssertTrue(practice.received.isEmpty, label)
                    fixture.settings.endOnboardingPractice()
                }
            }
        }
    }

    /// Escape is not a release, and the lock ends a recording for its own reason.
    func testPracticeBlamesNoReleaseThatWasNotOne() async throws {
        let fixture = try RetryDeliveryFixture(caretless: false, bundleID: try XCTUnwrap(Bundle.main.bundleIdentifier), speech: [.text("")])
        defer { fixture.close() }
        let practice = PracticeEditor()
        fixture.pipeline.practiceTarget = practice
        fixture.settings.beginOnboardingPractice()
        defer { fixture.settings.endOnboardingPractice() }
        fixture.pipeline.startRecording()
        fixture.pipeline.cancel()
        XCTAssertEqual(fixture.pipeline.state, .idle)
        for seconds in [0.2, 1] {
            fixture.recorder.samples = [Float](repeating: 0.1, count: Int(seconds * 16_000))
            fixture.pipeline.startRecording()
            try await waitUntil("recording starts") { fixture.pipeline.isRecording }
            fixture.pipeline.personLeft()
            try await fixture.waitUntilFinished()
            XCTAssertFalse(fixture.pipeline.lastIssue?.contains("Keep holding") == true, "\(seconds) s")
        }
    }

    /// Outside practice the self-target stays copy-only, even with a channel set.
    func testPracticeChannelIsIgnoredOutsidePractice() async throws {
        let fixture = try RetryDeliveryFixture(caretless: false, bundleID: try XCTUnwrap(Bundle.main.bundleIdentifier),
                                               speech: [.text(Editor.dictation)])
        defer { fixture.close() }
        let practice = PracticeEditor()
        fixture.pipeline.practiceTarget = practice
        try await fixture.record()
        try await fixture.waitUntilFinished()
        XCTAssertTrue(practice.received.isEmpty)
        XCTAssertEqual(fixture.delivered, 0)
        XCTAssertEqual(fixture.pipeline.state, .notice(TextInserter.copiedNotice, requiresAttention: true))
        let record = try XCTUnwrap(fixture.history.recent(limit: 1).first)
        XCTAssertEqual(record.deliveryStatus, .notDelivered)
        XCTAssertNil(record.error, "A copy is no failure in History")
    }

    func testCancelledInsertionNeverChangesClipboardOrDestination() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        let task = Task { @MainActor in await inserter.insert(Editor.dictation, target: target) }
        task.cancel()
        let result = await task.value
        XCTAssertFalse(result.didInsert)
        XCTAssertTrue(editor.pasted.isEmpty)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
    }

    func testCancellationWhileRestoringFocusNeverCopiesOrPastes() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        editor.frontmostPID = 999
        editor.focusAvailable = false
        let waiting = expectation(description: "Waiting for restored focus")
        var first = true
        editor.onFocusRead = { if first { first = false; waiting.fulfill() } }
        let task = Task { @MainActor in await inserter.insert(Editor.dictation, target: target) }
        await fulfillment(of: [waiting], timeout: 20)
        task.cancel()
        let result = await task.value
        XCTAssertFalse(result.didInsert)
        XCTAssertTrue(editor.pasted.isEmpty)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard)
    }

    func testPermissionLossDoesNotDeliverText() async throws {
        let editor = Editor()
        defer { editor.close() }
        let inserter = editor.inserter()
        let captured = await inserter.captureTarget()
        let target = try XCTUnwrap(captured)
        editor.trusted = false
        let result = await inserter.insert(Editor.dictation, target: target)
        XCTAssertFalse(result.didInsert)
        XCTAssertTrue(editor.pasted.isEmpty)
        XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
    }

    func testPipelineWithContextOffCapturesPastesAndSavesDeliveredHistory() async throws {
        try await verifyPipelineDelivery()
    }

    func testCopyWithinGlyvoxProducesTemporaryNoticeAndUndeliveredHistory() async throws {
        try await verifyPipelineDelivery(copyWithinApp: true)
    }

    func testPermissionRecoveryCopyKeepsAttentionNoticeAndUndeliveredHistory() async throws {
        try await verifyPipelineDelivery(permissionLost: true)
    }

    func testCopyWithinGlyvoxAfterRefinementFailureStillProducesTemporaryNotice() async throws {
        try await verifyPipelineDelivery(copyWithinApp: true, refinementFails: true)
    }

    func testIgnoredPasteThroughPipelineKeepsNoticeClipboardAndUndeliveredHistory() async throws {
        try await verifyPipelineDelivery(dropPaste: true)
    }

    func testIgnoredPasteAfterRefinementKeepsFinalTextAndRecoveryNotice() async throws {
        try await verifyPipelineDelivery(dropPaste: true, refinementEnabled: true)
    }

    func testCaretlessPasteThroughPipelineIsSentUnverifiedWithoutError() async throws {
        try await verifyPipelineDelivery(caretless: true)
    }

    /// A caretless app that does not draw its own text keeps the recovery outcome.
    func testCaretlessNonEditorThroughPipelineKeepsRecoveryNoticeAndUndeliveredHistory() async throws {
        try await verifyPipelineDelivery(caretless: true, selfDrawing: false)
    }

    /// The fallback notice says what happened: the paste was sent, not confirmed.
    func testCaretlessPasteAfterRefinementFailureSaysRawTextPasted() async throws {
        try await verifyPipelineDelivery(refinementFails: true, caretless: true)
    }

    /// A caretless editor that ignores the paste cannot be told apart from one
    /// that accepted it. The text stays in History, without a recovery notice.
    func testCaretlessIgnoredPasteAfterRefinementIsSentUnverified() async throws {
        try await verifyPipelineDelivery(dropPaste: true, refinementEnabled: true, caretless: true)
    }

    /// A caret editor whose read-back fails keeps today's recovery outcome.
    func testCaretEditorUnreadablePasteThroughPipelineKeepsRecovery() async throws {
        try await verifyPipelineDelivery(unreadable: true)
    }

    /// The wait a person notices ends with ⌘V. A slow destination confirms the text later, and only
    /// a destination without a caret is looked for again.
    func testTimingsTellThePasteFromItsConfirmationAndFromTheSearchForAField() async throws {
        let slow = try DeliveryPipelineFixture(texts: ["Slow editor"])
        defer { slow.close() }
        slow.editor.pasteDelay = .milliseconds(400)
        slow.inserter.confirmationTimeout = .seconds(10)
        try await slow.process(RecordingRequest())
        var timings = try XCTUnwrap(slow.pipeline.lastOutcome).timings
        let pasted = try XCTUnwrap(timings.stopToPasteMs)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(timings.stopToDeliveryMs) - pasted, 300, "The confirmation is not part of it")
        XCTAssertGreaterThanOrEqual(pasted, 300, "The release grace is")
        XCTAssertNotNil(timings.targetRefreshMs)

        let caretless = try DeliveryPipelineFixture(texts: ["No field"])
        defer { caretless.close() }
        caretless.editor.focusAvailable = false
        try await caretless.process(RecordingRequest())
        timings = try XCTUnwrap(caretless.pipeline.lastOutcome).timings
        XCTAssertEqual(caretless.editor.posts, 1)
        let search = try XCTUnwrap(timings.targetRefreshMs)
        XCTAssertGreaterThanOrEqual(search, 200, "It waits for a field that may still appear")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(timings.stopToPasteMs), search)
        XCTAssertNil(timings.stopToDeliveryMs, "The paste could not be confirmed")

        let refused = try DeliveryPipelineFixture(texts: ["Not posted"])
        defer { refused.close() }
        refused.editor.rejectPost = true
        try await refused.process(RecordingRequest())
        XCTAssertNil(try XCTUnwrap(refused.pipeline.lastOutcome).timings.stopToPasteMs, "Nothing was pasted")
    }

    func testHoldShortcutImmediatelyAfterConfirmedDeliveryStartsRecording() async throws {
        try await verifyNextDictationAfterDelivery(toggle: false)
    }

    func testToggleShortcutImmediatelyAfterConfirmedDeliveryStartsRecording() async throws {
        try await verifyNextDictationAfterDelivery(toggle: true)
    }

    func testQuitAndMaintenanceWaitForDeliveredDictationHistory() async throws {
        let fixture = try DeliveryPipelineFixture(texts: ["First dictation"])
        defer { fixture.close() }
        fixture.inserter.restoreDelay = 30
        var releasedWhileFinishing: Bool?
        var maintenanceRefused: Bool?
        var previous = fixture.pipeline.state
        fixture.pipeline.onStateChange = { [weak pipeline = fixture.pipeline] state in
            defer { previous = state }
            guard let pipeline else { return }
            guard previous == .inserting, state == .idle else { return }
            releasedWhileFinishing = pipeline.isFinishingDelivery && pipeline.hasPendingDelivery
            do { try pipeline.beginDataMaintenance(); maintenanceRefused = false; pipeline.endDataMaintenance() }
            catch { maintenanceRefused = true }
        }
        try await fixture.dictate(toggle: false)
        try await fixture.waitUntilReleased()
        XCTAssertEqual(releasedWhileFinishing, true, "The pipeline is released before history is saved")
        XCTAssertEqual(maintenanceRefused, true, "Data maintenance cannot begin under an unsaved delivered dictation")
        XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), "First dictation")

        // Quit: bounded wait for the tail and an immediate clipboard restore.
        let started = ContinuousClock.now
        await fixture.pipeline.finishPendingDelivery(flushClipboard: true)
        XCTAssertLessThan(started.duration(to: .now), .seconds(5))
        XCTAssertFalse(fixture.pipeline.hasPendingDelivery)
        XCTAssertFalse(fixture.pipeline.isFinishingDelivery)
        XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), Editor.previousClipboard)
        XCTAssertEqual(try fixture.history.recent(limit: 5).map(\.finalText), ["First dictation"])
        XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "First dictation")
        XCTAssertNoThrow(try fixture.pipeline.beginDataMaintenance())
        fixture.pipeline.endDataMaintenance()
    }

    /// AD-064: after an unverified paste, the next delivery waits for that
    /// paste's receiver window before writing the clipboard. Cancel works during
    /// the wait: nothing is pasted afterwards and the earlier paste's clipboard
    /// restore keeps its delay, but the cancelled dictation is never lost: its
    /// text and audio reach History as not delivered.
    ///
    /// The receiver window is real time. When a busy Mac lets it pass before the wait can be
    /// observed, that run proves nothing and a longer window tries again; no check is relaxed.
    func testCancelWhileWaitingForUnverifiedReceiverPastesNothingAndKeepsTheText() async throws {
        for window in [3.0, 15, 60] {
            if try await cancelsWhileWaitingForUnverifiedReceiver(window: window) { return }
        }
        XCTFail("The receiver window always passed before the wait could be observed")
    }

    /// False when the window passed first.
    private func cancelsWhileWaitingForUnverifiedReceiver(window: TimeInterval) async throws -> Bool {
        let fixture = try DeliveryPipelineFixture(texts: ["First dictation", "Second dictation"], caretless: true)
        defer { fixture.close() }
        fixture.pipeline.settings.audioRetention = .forever
        fixture.inserter.unverifiedRestoreDelay = window
        // Starts before the paste, so it never ends after the real window.
        let deadline = ContinuousClock.now.advanced(by: .seconds(window))
        try await fixture.dictate(toggle: false)
        try await fixture.waitUntilReleased()
        guard ContinuousClock.now < deadline else { return false }
        XCTAssertEqual(fixture.editor.pasted, ["First dictation"])
        XCTAssertTrue(fixture.inserter.hasPendingClipboardRestoration)

        try await fixture.dictate(toggle: false)
        try await waitUntil("the second paste waits its turn") { fixture.pipeline.state == .inserting || ContinuousClock.now >= deadline }
        guard ContinuousClock.now < deadline else { return false }
        XCTAssertEqual(fixture.pipeline.state, .inserting)
        XCTAssertFalse(fixture.pipeline.deliveryCommitted, "Waiting for the clipboard writes nothing yet")
        try fixture.pipeline.cancelFromAutomation()
        XCTAssertEqual(fixture.pipeline.state, .idle, "Cancel is accepted during the wait")
        XCTAssertFalse(fixture.pipeline.isBusy)

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fixture.pipeline.state, .idle, "The cancelled session never shows a notice afterwards")
        XCTAssertEqual(fixture.editor.pasted, ["First dictation"], "Nothing is pasted after cancel")
        XCTAssertEqual(fixture.editor.posts, 1)
        guard ContinuousClock.now < deadline else { return false }
        XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), "First dictation",
                       "The unverified paste still owns the clipboard for its receiver")
        XCTAssertTrue(fixture.inserter.hasPendingClipboardRestoration)
        await fixture.pipeline.finishPendingDelivery()
        XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), Editor.previousClipboard,
                       "The displaced clipboard still returns after the receiver window")
        let records = try fixture.history.recent(limit: 5)
        XCTAssertEqual(records.map(\.finalText), ["Second dictation", "First dictation"], "The cancelled text is kept")
        let cancelled = try XCTUnwrap(records.first)
        XCTAssertFalse(cancelled.inserted)
        XCTAssertEqual(cancelled.outputSucceeded, false, "History shows it as not delivered")
        XCTAssertEqual(cancelled.error, "Cancelled before delivery. The text was not pasted.")
        XCTAssertFalse(try fixture.history.audioSamples(for: cancelled).isEmpty, "Its audio follows the retention setting")
        XCTAssertNil(fixture.pipeline.historyStorageError)
        XCTAssertEqual(fixture.delivered, 1, "Only the first dictation was delivered")
        XCTAssertEqual(fixture.outcomes, ["First dictation", "Second dictation"])
        XCTAssertFalse(fixture.pipeline.hasRecoverableRecording, "A saved dictation is not also kept for retry")
        return true
    }

    func testShortcutDuringExclusiveWorkShowsReasonInsteadOfDroppingPress() async throws {
        let fixture = try DeliveryPipelineFixture(texts: ["Unused"])
        defer { fixture.close() }
        fixture.pipeline.isProcessingMedia = true
        fixture.pipeline.startRecording()
        guard case .failed(let message) = fixture.pipeline.state else {
            return XCTFail("A rejected shortcut must be visible, got \(fixture.pipeline.state)")
        }
        XCTAssertTrue(message.contains("media transcription"))
        XCTAssertFalse(fixture.pipeline.isRecording)
        XCTAssertEqual(fixture.recorder.starts, 0)
        fixture.pipeline.isProcessingMedia = false
        fixture.pipeline.isCapturingMeeting = true
        fixture.pipeline.toggle()
        guard case .failed(let meeting) = fixture.pipeline.state else { return XCTFail("Meeting press was dropped") }
        XCTAssertTrue(meeting.contains("Transcribe"))
        XCTAssertEqual(fixture.recorder.starts, 0)

        // The reason names the work that is really going on (AD-365), also for Shortcuts.
        for (work, reason) in [
            (.savingRecording, "Wait for the recording to be saved before dictating."),
            (.summary, "Wait for the summary to finish before dictating, or cancel it in Transcribe."),
            (.modelDownload, "Wait for the model download to finish before dictating."),
        ] as [(TranscribeWork, String)] {
            fixture.pipeline.describeTranscribeWork = { work }
            fixture.pipeline.toggle()
            XCTAssertEqual(fixture.pipeline.state, .failed(reason))
            do {
                try await fixture.pipeline.startFromAutomation()
                XCTFail("Nothing may start")
            } catch { XCTAssertEqual(error.localizedDescription, reason) }
        }
        fixture.pipeline.describeTranscribeWork = nil

        // A copy blocked by another running copy names that cause, not a cleanup.
        fixture.pipeline.isCapturingMeeting = false
        let lease = "Another app copy may be changing local data."
        try fixture.pipeline.beginDataMaintenance(reason: lease)
        fixture.pipeline.startRecording()
        guard case .failed(let blocked) = fixture.pipeline.state else { return XCTFail("Blocked press was dropped") }
        XCTAssertEqual(blocked, lease)
        fixture.pipeline.endDataMaintenance()
        try fixture.pipeline.beginDataMaintenance()
        fixture.pipeline.startRecording()
        guard case .failed(let cleanup) = fixture.pipeline.state else { return XCTFail("Cleanup press was dropped") }
        XCTAssertTrue(cleanup.contains("manages its data"), "Ending maintenance clears the earlier reason")
        fixture.pipeline.endDataMaintenance()
        XCTAssertEqual(fixture.recorder.starts, 0)
    }

    private func verifyNextDictationAfterDelivery(toggle: Bool) async throws {
        let fixture = try DeliveryPipelineFixture(texts: ["First dictation", "Second dictation"])
        defer { fixture.close() }
        // A realistic restore delay: the old dead window lasted at least this long.
        fixture.inserter.restoreDelay = 1.5
        try await fixture.dictate(toggle: toggle)
        let released = try await fixture.waitUntilReleased()
        XCTAssertEqual(fixture.delivered, 1)
        XCTAssertLessThan(released, .milliseconds(750), "The pipeline must not wait out the clipboard restore")
        XCTAssertTrue(fixture.inserter.hasPendingClipboardRestoration)
        XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), "First dictation")

        // The very next press records instead of being swallowed.
        if toggle { fixture.pipeline.toggle() } else { fixture.pipeline.startRecording() }
        try await waitUntil("a press right after delivery starts recording") { fixture.pipeline.isRecording }
        XCTAssertEqual(fixture.recorder.starts, 2)
        XCTAssertTrue(fixture.inserter.hasPendingClipboardRestoration,
                      "The first restore is still pending when the next recording starts")
        if toggle { fixture.pipeline.toggle() } else { fixture.pipeline.stopAndProcess() }
        try await waitUntil("the second dictation arrives") { fixture.delivered >= 2 }
        XCTAssertEqual(fixture.delivered, 2)
        XCTAssertEqual(fixture.editor.pasted, ["First dictation", "Second dictation"],
                       "The second paste is the second transcript, not a restored clipboard")
        XCTAssertEqual(fixture.editor.value, "First dictationSecond dictation")

        await fixture.pipeline.finishPendingDelivery()
        XCTAssertEqual(fixture.editor.clipboard.string(forType: .string), Editor.previousClipboard,
                       "The user's clipboard returns after both dictations")
        XCTAssertEqual(try fixture.history.recent(limit: 5).map(\.finalText).sorted(),
                       ["First dictation", "Second dictation"])
        XCTAssertTrue(try fixture.history.recent(limit: 5).allSatisfy { $0.outputSucceeded == true })
        XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Second dictation")
        XCTAssertEqual(fixture.outcomes, ["First dictation", "Second dictation"], "Outcomes keep their order")
        XCTAssertNil(fixture.pipeline.historyStorageError)
    }

    private func verifyPipelineDelivery(copyWithinApp: Bool = false, permissionLost: Bool = false,
                                        refinementFails: Bool = false, dropPaste: Bool = false,
                                        refinementEnabled: Bool = false, caretless: Bool = false,
                                        selfDrawing: Bool = true, unreadable: Bool = false) async throws {
        let editor = Editor()
        defer { editor.close() }
        if caretless { editor.bundleID = selfDrawing ? Editor.selfDrawingBundleID : "com.apple.finder" }
        if copyWithinApp { editor.bundleID = try XCTUnwrap(Bundle.main.bundleIdentifier) }
        let unverified = caretless && selfDrawing
        editor.dropPaste = dropPaste
        if caretless { editor.range = nil }
        if unreadable { editor.unreadableValue = true; editor.unreadableTextRange = true }
        let suite = "glyvox.delivery-regression.\(UUID().uuidString)"
        let directory = TestScratch.directory.appendingPathComponent(suite)
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm.select(refinementFails || refinementEnabled ? .appleIntelligence : .none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        let history = try HistoryStore(directory: directory)
        let recorder = DeliveryRecorder()
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
            profiles: ProfileStore(directory: directory), history: history,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Delivery regression tests must not read credentials"); return nil
            }, transcriberBuilder: { _ in DeliverySpeech() },
               refinerBuilder: { _ in DeliveryRefiner(fails: refinementFails) }), recorder: recorder,
            inserter: editor.inserter(), recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        defer {
            pipeline.cancel()
            try? history.close()
            try? FileManager.default.removeItem(at: directory)
            TestScratch.removeDefaults(suite)
        }
        var delivered = 0
        pipeline.onOutputDelivered = { delivered += 1 }
        // A 3-second notice reset runs in 0.3 s.
        pipeline.resetDelayScale = 0.1
        pipeline.startRecording()
        try await waitUntil("recording starts") { pipeline.isRecording }
        if permissionLost { editor.trusted = false }
        pipeline.stopAndProcess()
        try await waitUntil("the dictation ends") { !pipeline.isBusy && !pipeline.isFinishingDelivery }
        let unconfirmed = (dropPaste && !unverified) || unreadable || (caretless && !selfDrawing)
        let copiedOnly = copyWithinApp || permissionLost || unconfirmed
        // An unreadable caret editor receives the paste; it just cannot confirm it.
        let received = !(copyWithinApp || permissionLost || dropPaste)
        XCTAssertEqual(editor.pasted, received ? [Editor.dictation] : [])
        XCTAssertEqual(delivered, copiedOnly ? 0 : 1)
        if copiedOnly {
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.dictation)
            let notice = unconfirmed
                ? TextInserter.unconfirmedNotice : TextInserter.copiedNotice
            XCTAssertEqual(pipeline.state, .notice(notice, requiresAttention: true))
            if unconfirmed {
                XCTAssertEqual(editor.posts, 1)
                // The HUD stays short; History keeps why the paste was not confirmed.
                XCTAssertEqual(try history.recent(limit: 1).first?.error, "Paste couldn't be confirmed.")
            }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(pipeline.state, .idle, "The notice timer must reset after three (scaled) seconds")
        } else if refinementFails {
            let notice = unverified ? "Refinement took too long; raw text pasted." : "Refinement took too long; raw text inserted."
            XCTAssertEqual(pipeline.state, .notice(notice, requiresAttention: true))
            XCTAssertEqual(editor.posts, 1)
            await pipeline.finishPendingDelivery()
        } else {
            XCTAssertNil(pipeline.lastIssue)
            XCTAssertEqual(pipeline.state, .idle, "Delivered and unverifiable pastes show no notice")
            XCTAssertEqual(editor.posts, 1)
            await pipeline.finishPendingDelivery()
            XCTAssertEqual(editor.clipboard.string(forType: .string), Editor.previousClipboard,
                           "The user's clipboard returns after delivery")
        }
        let record = try XCTUnwrap(history.recent(limit: 1).first)
        XCTAssertEqual(record.inserted, !copiedOnly && !unverified)
        XCTAssertEqual(record.outputSucceeded, !copiedOnly)
        XCTAssertEqual(record.deliveryStatus, copiedOnly ? .notDelivered : (unverified ? .sentUnverified : .delivered))
        if unverified, !refinementFails { XCTAssertNil(record.error, "An unverifiable paste records no error") }
        XCTAssertEqual(record.rawTranscript, Editor.dictation)
        XCTAssertEqual(record.finalText, Editor.dictation)
        if refinementEnabled { XCTAssertEqual(record.refinedText, Editor.dictation) }
        if refinementFails {
            XCTAssertEqual(record.error, RefinerError.timeout.localizedDescription)
            XCTAssertEqual(pipeline.lastOutcome?.llmSkippedReason, "LLM failed, using raw transcript")
        }
    }
}

/// Drives the production pipeline into the disposable editor for repeated dictations.
@MainActor
private final class DeliveryPipelineFixture {
    let editor = Editor()
    let inserter: TextInserter
    let recorder = DeliveryRecorder()
    let history: HistoryStore
    let pipeline: DictationPipeline
    private(set) var delivered = 0
    private(set) var outcomes: [String] = []
    private let suite = "glyvox.delivery-tail.\(UUID().uuidString)"
    private let directory: URL

    /// `edited` turns refinement on with that answer and reports the editor's text as selected.
    /// `refined` answers without a selection, once the test has chosen a provider.
    init(texts: [String], caretless: Bool = false, edited: String? = nil, refined: String? = nil) throws {
        if caretless {
            editor.bundleID = Editor.selfDrawingBundleID
            editor.range = nil
        }
        directory = TestScratch.directory.appendingPathComponent(suite)
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm.select(.none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        if edited != nil { settings.llm = LLMConfig(kind: .openAICompatible, model: "fixture-model") }
        history = try HistoryStore(directory: directory)
        inserter = editor.inserter()
        let script = SpeechScript(texts)
        let contextReader = edited == nil ? AppContextReader() : AppContextReader(reading: { AppContext(selectedText: "cat") })
        pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
            profiles: ProfileStore(directory: directory), history: history,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Delivery regression tests must not read credentials"); return nil
            }, transcriberBuilder: { _ in ScriptedSpeech(script: script) },
               refinerBuilder: { _ in (edited ?? refined).map(FixedEdit.init) }), recorder: recorder,
            contextReader: contextReader, inserter: inserter, recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        pipeline.onOutputDelivered = { [weak self] in self?.delivered += 1 }
        pipeline.onOutcome = { [weak self] in self?.outcomes.append($0.final) }
    }

    func dictate(toggle: Bool) async throws {
        if toggle { pipeline.toggle() } else { pipeline.startRecording() }
        try await waitUntil("recording starts") { pipeline.isRecording }
        if toggle { pipeline.toggle() } else { pipeline.stopAndProcess() }
    }

    /// Records and processes once, whatever the outcome. `beforeRelease` changes the editor
    /// after the destination was captured.
    func process(_ request: RecordingRequest, beforeRelease: () -> Void = {}) async throws {
        pipeline.startRecording(request)
        try await waitUntil("recording starts") { pipeline.isRecording }
        beforeRelease()
        pipeline.stopAndProcess()
        try await waitUntil("the dictation ends") { pipeline.lastOutcome != nil && !pipeline.isBusy && !pipeline.isFinishingDelivery }
    }

    /// Returns how long the pipeline stayed busy after confirmed delivery.
    @discardableResult
    func waitUntilReleased() async throws -> Duration {
        let target = delivered + 1
        try await waitUntil("delivery is confirmed") { delivered >= target }
        XCTAssertEqual(delivered, target, "Delivery must be confirmed")
        let confirmed = ContinuousClock.now
        try await waitUntil("the pipeline is free again") { !pipeline.isBusy }
        return confirmed.duration(to: .now)
    }

    func close() {
        pipeline.cancel()
        try? history.close()
        editor.close()
        try? FileManager.default.removeItem(at: directory)
        TestScratch.removeDefaults(suite)
    }
}

/// A failed recording kept for retry, then retried into the disposable editor.
@MainActor
private final class RetryDeliveryFixture {
    let editor = Editor()
    let inserter: TextInserter
    let recorder = DeliveryRecorder()
    let history: HistoryStore
    let settings: AppSettings
    let pipeline: DictationPipeline
    private(set) var delivered = 0
    private let suite = "glyvox.retry-delivery.\(UUID().uuidString)"
    private let directory: URL

    init(caretless: Bool, bundleID: String, speech: [FlakySpeech.Response] = [.failure, .text(Editor.dictation)]) throws {
        editor.bundleID = bundleID
        if caretless { editor.focusAvailable = false }
        directory = TestScratch.directory.appendingPathComponent(suite)
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm.select(.none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        history = try HistoryStore(directory: directory)
        inserter = editor.inserter()
        let flaky = FlakySpeech(speech)
        pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
            profiles: ProfileStore(directory: directory), history: history,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Delivery regression tests must not read credentials"); return nil
            }, transcriberBuilder: { _ in flaky }, refinerBuilder: { _ in
                XCTFail("Practice and retry fixtures never refine"); return nil
            }), recorder: recorder,
            inserter: inserter, recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        // Like the app, name no frontmost app while Glyvox itself is in front; never read the Mac's real one.
        pipeline.frontmostBundleID = { bundleID == Bundle.main.bundleIdentifier ? nil : bundleID }
        pipeline.onOutputDelivered = { [weak self] in self?.delivered += 1 }
    }

    func record() async throws {
        pipeline.startRecording()
        try await waitUntil("recording starts") { pipeline.isRecording }
        pipeline.stopAndProcess()
    }

    func recordFailure() async throws {
        try await record()
        try await waitUntil("the failed recording is kept") { pipeline.hasRecoverableRecording && !pipeline.isBusy }
        XCTAssertEqual(editor.posts, 0)
    }

    func waitUntilFinished() async throws {
        try await Task.sleep(for: .milliseconds(20))
        try await waitUntil("the dictation ends") { !pipeline.isBusy && !pipeline.isFinishingDelivery }
    }

    func close() {
        pipeline.cancel()
        try? history.close()
        editor.close()
        try? FileManager.default.removeItem(at: directory)
        TestScratch.removeDefaults(suite)
    }
}

@MainActor
private final class PracticeEditor: PracticeDeliveryTarget {
    var accepting = true
    var present = true
    private(set) var received: [String] = []
    var acceptsDictation: Bool { accepting }
    func insertDictation(_ text: String) -> Bool {
        guard present else { return false }
        received.append(text)
        return true
    }
}

private actor FlakySpeech: Transcriber {
    enum Response: Sendable { case text(String), failure }
    nonisolated let id = "delivery-regression-speech"
    private var responses: [Response]
    init(_ responses: [Response]) { self.responses = responses }
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let response = responses.count > 1 ? responses.removeFirst() : responses[0]
        switch response {
        case .failure: throw TranscriberError.timedOut
        case let .text(text): return Transcript(text: text, engine: id, latencyMs: 0)
        }
    }
}

private final class SpeechScript: Sendable {
    private let texts: Locked<[String]>
    init(_ texts: [String]) { self.texts = Locked(texts) }
    func next() -> String { texts.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
}

private struct ScriptedSpeech: Transcriber {
    let id = "delivery-regression-speech"
    let script: SpeechScript
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: script.next(), engine: id, latencyMs: 0)
    }
}

/// Unchecked: test double driven only by the MainActor pipeline under test;
/// it never touches its fields or handlers from another thread.
private final class DeliveryRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var starts = 0
    var samples = [Float](repeating: 0.1, count: 16000)
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { isRecording = true; starts += 1 }
    func stop() -> [Float] { isRecording = false; return samples }
    func cancel() { isRecording = false }
}

private struct DeliverySpeech: Transcriber {
    let id = "delivery-regression-speech"
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: "Dictated text 中文🙂", engine: id, latencyMs: 0)
    }
}

/// Answers every edit with the same text.
private struct FixedEdit: Refiner {
    let id = "fixed-edit"
    let text: String
    init(_ text: String) { self.text = text }
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        RefineResult(text: text, engine: id, latencyMs: 0, promptVersion: "fixture")
    }
}

private struct DeliveryRefiner: Refiner {
    let id = "delivery-regression-refiner"
    let fails: Bool
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        if fails { throw RefinerError.timeout }
        return RefineResult(text: "Dictated text 中文🙂", engine: id, latencyMs: 0, promptVersion: "fixture")
    }
}

/// Copied contents that are produced only when somebody reads them, as large pictures and tables are.
@MainActor
private final class LateContents: NSObject, NSPasteboardItemDataProvider {
    private let whileReading: () -> Void
    private(set) var requests = 0
    init(whileReading: @escaping () -> Void) { self.whileReading = whileReading }

    func copy(to clipboard: NSPasteboard) throws {
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setDataProvider(self, forTypes: [.string]))
        clipboard.clearContents()
        XCTAssertTrue(clipboard.writeObjects([item]))
    }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        item.supply("Produced late", as: type) { [self] in
            requests += 1
            whileReading()
        }
    }
}

/// A clipboard that another app writes to right after Glyvox did.
private final class SharedClipboard: NSPasteboard {
    @MainActor static var next: (() throws -> Void)?

    override func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        defer { interrupt() }
        return super.writeObjects(objects)
    }

    override func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        defer { interrupt() }
        return super.setString(string, forType: type)
    }

    private func interrupt() {
        MainActor.assumeIsolated {
            let work = Self.next
            Self.next = nil
            do { try work?() } catch { XCTFail("\(error)") }
        }
    }
}

private extension NSPasteboard {
    /// AppKit alone makes pasteboards, so this one changes its class. It adds no storage.
    @MainActor func afterNextWrite(_ work: @escaping () throws -> Void) {
        XCTAssertEqual(class_getInstanceSize(SharedClipboard.self), class_getInstanceSize(object_getClass(self)))
        object_setClass(self, SharedClipboard.self)
        SharedClipboard.next = work
    }
}

@MainActor
private final class Editor {
    static let dictation = "Dictated text 中文🙂"
    static let previousClipboard = "Disposable previous clipboard"
    /// An editor that draws its own text (`TextInserter.drawsOwnText`).
    static let selfDrawingBundleID = "dev.warp.Warp-Stable"
    let clipboard = TestScratch.clipboard()
    let field = AXUIElementCreateApplication(101)
    let otherField = AXUIElementCreateApplication(102)
    let window = AXUIElementCreateApplication(103)
    let mainWindow = AXUIElementCreateApplication(104)
    let otherWindow = AXUIElementCreateApplication(105)
    let foreignField = AXUIElementCreateApplication(999)
    /// The web area that holds `field` directly, and another element in it.
    let frame = AXUIElementCreateApplication(106)
    let sibling = AXUIElementCreateApplication(107)
    var currentField: AXUIElement
    var systemField: AXUIElement?
    var focusedWindow: AXUIElement?
    var frontmostPID: Int32 = 101
    var bundleID = "test.editor"
    var systemOwnerPID: Int32 = 101
    var range: CFRange? = CFRange(location: 0, length: 3)
    var trusted = true
    /// What macOS says about this app while it allows only some; nil when it cannot tell.
    var allowed: Bool? = true
    /// The app turns down every Accessibility request, as one that is not allowed does.
    var refusesRequests = false
    var focusAvailable = true
    var applicationReportsWindow = false
    var alternateRangeOnly = false
    var canEnableWebAccessibility = false
    var webEnabled = false
    var focusReads = 0
    var selectionReads = 0
    /// An error the next request for the selected range gets instead of its answer.
    var selectionFailure: (() -> AXError?)?
    var activations = 0
    var activationDelay: Duration?
    var secure = false
    var valueReads = 0
    var countReads = 0
    var unreadableCount = false
    var readRanges: [NSRange] = []
    var rangeReads: Int { readRanges.count }
    var unreadableValue = false
    var unreadableTextRange = false
    /// What each field answers for its web classes; one without an answer does not support them.
    var domClasses: (AXUIElement) -> (AXError, CFTypeRef?) = { _ in (.attributeUnsupported, nil) }
    var classReads = 0
    var domIdentifier: (AXError, CFTypeRef?) = (.attributeUnsupported, nil)
    var idReads = 0
    /// What the web area around `field` holds; nil when the field names no parent.
    var frameChildren: [AXUIElement]?
    var frameRole = "AXWebArea"
    var siblingID: String?
    /// The time limit of each request to an element around the field.
    var relatedSeconds: [TimeInterval] = []
    /// The text of a web area, readable only through text markers.
    var body: String?
    var unreadableBody = false
    var bodyRequests: [(attribute: String, seconds: TimeInterval)] = []
    var value = "cat"
    var replacement: String?
    var pasteDelay: Duration?
    var rejectPost = false
    var dropPaste = false
    var away = false
    var posts = 0
    var returns = 0
    /// Keys the person holds, in `CGEventFlags` bits.
    var modifiers: UInt64 = 0
    var modifierReads = 0
    var pasted: [String] = []
    var onSystemFocusRead: (() -> Void)?
    var onFocusRead: (() -> Void)?
    var onWindowRead: (() -> Void)?
    var onPost: (() -> Void)?
    var onReturn: (() -> Void)?

    init() {
        currentField = field
        focusedWindow = mainWindow
        clipboard.setString(Self.previousClipboard, forType: .string)
    }

    func close() { clipboard.releaseGlobally() }

    /// An xterm.js terminal: a hidden, empty text area that hands a paste to the program inside.
    func showXterm() {
        value = ""
        range = CFRange(location: 0, length: 0)
        dropPaste = true
        domClasses = { [field] in CFEqual($0, field) ? (.success, ["xterm-helper-textarea"] as CFArray) : (.success, [] as CFArray) }
    }

    /// The hidden input of a Google document with screen reader support on, or of a spreadsheet; the
    /// page draws the text and the input never shows it.
    func showGoogleInput(id: (AXError, CFTypeRef?) = (.success, "docs-texteventtarget-descendant" as CFString),
                         value: String = "", hasCaret: Bool = true) {
        self.value = value
        range = hasCaret ? CFRange(location: 0, length: 0) : nil
        dropPaste = true
        domClasses = { _ in (.success, [] as CFArray) }
        domIdentifier = id
    }

    /// The same input without screen reader support: it has no ID, an empty element beside it does.
    func showGoogleInputWithoutID() {
        showGoogleInput(id: (.success, "" as CFString))
        frameChildren = [field, sibling]
        siblingID = "docs-texteventtarget-descendant"
    }

    /// The body of a message in Mail, or a web page without a focused field.
    func showWebBody(_ text: String) {
        body = text
        range = nil
    }

    func inserter() -> TextInserter {
        let app = TextInserter.Environment.Application(processID: 101, bundleID: bundleID)
        let environment = TextInserter.Environment(frontmostApplication: {
            .init(processID: self.frontmostPID, bundleID: self.frontmostPID == 101 ? app.bundleID : "test.other")
        }, application: { $0 == 101 ? app : nil }, activate: { _ in
            self.activations += 1
            if let delay = self.activationDelay {
                Task { @MainActor in
                    try? await Task.sleep(for: delay)
                    self.frontmostPID = 101
                }
            } else { self.frontmostPID = 101 }
            return true
        }, isTrusted: { self.trusted }, applicationFocus: { _ in
            self.focusReads += 1
            self.onFocusRead?()
            guard self.focusAvailable, !self.refusesRequests else { return nil }
            return self.applicationReportsWindow ? self.window : self.currentField
        }, systemFocus: {
            self.onSystemFocusRead?()
            return self.focusAvailable && !self.refusesRequests ? (self.systemField ?? self.currentField) : nil
        },
        focusedWindow: { _ in
            self.onWindowRead?()
            return self.focusedWindow
        }, processID: { element in
            if CFEqual(element, self.foreignField) { return 999 }
            return CFEqual(element, self.window) ? 101 : self.systemOwnerPID
        }, readAttribute: { element, attribute in
            guard !self.refusesRequests else { return (.apiDisabled, nil) }
            guard !CFEqual(element, self.window) else { return (.attributeUnsupported, nil) }
            switch attribute as String {
            case kAXRoleAttribute as String: return (.success, (self.body == nil ? kAXTextAreaRole : "AXWebArea") as CFString)
            case kAXSubroleAttribute as String:
                if self.secure { return (.success, kAXSecureTextFieldSubrole as CFString) }
                return (.attributeUnsupported, nil)
            case kAXSelectedTextRangeAttribute as String:
                self.selectionReads += 1
                if let error = self.selectionFailure?() { return (error, nil) }
                guard !self.alternateRangeOnly, var range = self.range else { return (.attributeUnsupported, nil) }
                return (.success, AXValueCreate(.cfRange, &range))
            case kAXSelectedTextRangesAttribute as String:
                guard self.alternateRangeOnly, var range = self.range,
                      let value = AXValueCreate(.cfRange, &range) else { return (.attributeUnsupported, nil) }
                return (.success, [value] as CFArray)
            case "AXDOMClassList":
                self.classReads += 1
                return self.domClasses(element)
            case "AXDOMIdentifier":
                self.idReads += 1
                return CFEqual(element, self.field) ? self.domIdentifier : (.success, "" as CFString)
            case kAXNumberOfCharactersAttribute as String:
                self.countReads += 1
                if self.unreadableCount { return (.attributeUnsupported, nil) }
                return (.success, NSNumber(value: self.value.utf16.count))
            case kAXValueAttribute as String:
                self.valueReads += 1
                if self.unreadableValue { return (.attributeUnsupported, nil) }
                return (.success, self.value as CFString)
            default: return (.attributeUnsupported, nil)
            }
        }, enableWebAccessibility: { _ in
            self.webEnabled = self.canEnableWebAccessibility
            return self.webEnabled
        }, postPaste: {
            self.posts += 1
            self.onPost?()
            if self.rejectPost { return false }
            if self.dropPaste { return true }
            if let delay = self.pasteDelay {
                Task { @MainActor in
                    try? await Task.sleep(for: delay)
                    self.receivePaste()
                }
            } else { self.receivePaste() }
            return true
        }, pasteboard: clipboard, readText: { _, range in
            self.readRanges.append(NSRange(location: range.location, length: range.length))
            let source = self.value as NSString
            guard !self.unreadableTextRange, range.location <= source.length,
                  range.length <= source.length - range.location else { return nil }
            return source.substring(with: NSRange(location: range.location, length: range.length))
        }, readParameterized: { element, attribute, parameter, seconds in
            self.bodyRequests.append((attribute as String, seconds))
            guard let body = self.body, !self.unreadableBody, CFEqual(element, self.field) else { return nil }
            let markers = "every character" as CFString
            switch attribute as String {
            case "AXTextMarkerRangeForUIElement": return CFEqual(parameter, self.field) ? markers : nil
            case "AXLengthForTextMarkerRange": return CFEqual(parameter, markers) ? NSNumber(value: body.utf16.count) : nil
            case "AXStringForTextMarkerRange": return CFEqual(parameter, markers) ? body as CFString : nil
            default: return nil
            }
        }, readRelated: { element, attribute, seconds in
            self.relatedSeconds.append(seconds)
            switch attribute as String {
            case kAXParentAttribute where CFEqual(element, self.field): return self.frameChildren == nil ? nil : self.frame
            case kAXRoleAttribute where CFEqual(element, self.frame): return self.frameRole as CFString
            case kAXChildrenAttribute where CFEqual(element, self.frame): return self.frameChildren as CFArray?
            case "AXDOMIdentifier" where CFEqual(element, self.sibling): return self.siblingID as CFString?
            default: return nil
            }
        }, postReturn: {
            self.returns += 1
            self.onReturn?()
            return true
        }, modifierFlags: {
            self.modifierReads += 1
            return self.modifiers
        }, mayControl: { _ in self.allowed }, isAway: { self.away })
        let inserter = TextInserter(environment: environment)
        inserter.restoreDelay = 0
        inserter.unverifiedRestoreDelay = 0
        inserter.confirmationTimeout = .milliseconds(50)
        inserter.reviewedFocusTimeout = .zero
        return inserter
    }

    private func receivePaste() {
        guard let text = clipboard.string(forType: .string) else { return }
        pasted.append(text)
        if let body { self.body = body + (replacement ?? text) }
        if let range {
            value = (value as NSString).replacingCharacters(in: NSRange(location: range.location, length: range.length),
                                                           with: replacement ?? text)
            self.range = CFRange(location: range.location + (text as NSString).length, length: 0)
        }
    }
}
