import UIKit
import XCTest
@testable import Glyvox

/// The keyboard's requests: which keys it offers, and that a text reaches only
/// the field it was asked for (AD-262 added Retry to the microphone's rules).
@MainActor
final class KeyboardModelTests: XCTestCase {
    func testRetryAppearsOnlyWhileTheAppCanServeIt() throws {
        let kit = try KeyboardFixture()
        defer { kit.remove() }
        kit.show(.ready)
        XCTAssertFalse(kit.model.canRetry)
        kit.show(.ready, kept: true)
        XCTAssertTrue(kit.model.canRetry)
        for phase in [KeyboardBridge.State.Phase.recording, .processing, .off] {
            kit.show(phase, kept: true)
            XCTAssertFalse(kit.model.canRetry, "\(phase)")
        }
        kit.show(.ready, kept: true, endsIn: -1)
        XCTAssertFalse(kit.model.canRetry, "after the session the keyboard cannot tell whether the recording still exists")
        kit.model.retryTapped()
        XCTAssertTrue(kit.posted.isEmpty)
    }

    /// AD-352: a key that can do nothing is dimmed, and the keyboard says what to do instead.
    func testAKeyboardThatCannotDictateNamesTheNextStep() throws {
        let kit = try KeyboardFixture()
        defer { kit.remove() }
        for phase in [KeyboardBridge.State.Phase.ready, .recording, .processing] {
            kit.show(phase)
            XCTAssertNil(kit.model.nextStep, "\(phase)")
        }
        kit.show(.off)
        let session = try XCTUnwrap(kit.model.nextStep)
        XCTAssertTrue(session.contains("Start Keyboard Session"), "the button's own name: \(session)")
        kit.model.microphoneTapped()
        XCTAssertTrue(kit.posted.isEmpty)

        kit.allowsFullAccess = false
        kit.show(.ready)
        let access = try XCTUnwrap(kit.model.nextStep)
        XCTAssertTrue(access.contains("Allow Full Access"), access)
        XCTAssertEqual(kit.model.mode, .needsFullAccess)

        // The app says when a session starts, so a dimmed key comes back without a tap.
        kit.allowsFullAccess = true
        kit.show(.ready)
        XCTAssertNil(kit.model.nextStep)
        kit.model.microphoneTapped()
        XCTAssertEqual(kit.posted, [.start])
    }

    /// AD-352: iOS closed the app while it recorded or wrote. The keyboard finds out by itself,
    /// and keeps waiting for an app that says it is still at work.
    func testAnAppClosedWhileBusyDoesNotKeepTheKeyboardWaiting() async throws {
        let kit = try KeyboardFixture()
        defer { kit.remove() }
        for phase in [KeyboardBridge.State.Phase.recording, .processing] {
            kit.show(phase, age: KeyboardBridge.State.busyLifetime - 1)
            XCTAssertNil(kit.model.nextStep, "\(phase)")
            // Renewed without a signal: the next look finds it at work.
            kit.write(phase)
            kit.model.refresh()
            XCTAssertNil(kit.model.nextStep, "\(phase)")

            kit.show(phase, age: KeyboardBridge.State.busyLifetime - 1)
            let deadline = ContinuousClock.now + .seconds(20)
            while kit.model.mode != .needsSession, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNotNil(kit.model.nextStep, "\(phase)")
            XCTAssertEqual(kit.model.message, "Glyvox stopped answering, so this dictation may be lost.", "\(phase)")
        }
        kit.show(.ready, age: 200)
        XCTAssertEqual(kit.model.mode, .ready, "Standby is not renewed")
        kit.show(.processing, endsIn: -1, age: 200)
        XCTAssertNil(kit.model.message, "The session simply ended")
    }

    /// AD-265: the keyboard counts down from the app's own limit, then says why it stopped.
    func testRecordingBringsItsLimitAndProcessingItsReason() throws {
        let kit = try KeyboardFixture()
        defer { kit.remove() }
        let now = Date()
        var state = KeyboardBridge.State(phase: .recording, endsAt: now.addingTimeInterval(300), recordingStartedAt: now,
                                         message: nil, updatedAt: now, recordingLimit: 600)
        kit.store.state = state
        kit.model.refresh()
        XCTAssertEqual(kit.model.mode, .recording(since: now, limit: 600))
        kit.model.microphoneTapped()
        XCTAssertEqual(kit.posted, [.stop], "the user can still finish during the countdown")

        state.phase = .processing
        state.message = "Reason"
        kit.store.state = state
        kit.model.refresh()
        XCTAssertEqual(kit.model.mode, .processing)
        XCTAssertEqual(kit.model.message, "Reason")
    }

    /// AD-371: the first press only asks, and whatever else happens takes the question back.
    func testOnlyASecondPressDiscardsTheRecording() async throws {
        do { // Twice
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            let request = try XCTUnwrap(kit.store.request)
            kit.show(.recording)
            kit.model.cancelTapped()
            XCTAssertTrue(kit.model.asksToCancel)
            XCTAssertEqual(kit.posted, [.start], "the recording goes on")
            // The app renews its state during a recording.
            kit.show(.recording)
            XCTAssertTrue(kit.model.asksToCancel)
            kit.model.cancelTapped()
            XCTAssertFalse(kit.model.asksToCancel)
            XCTAssertEqual(kit.posted, [.start, .discard])
            // It came too late: the text is typed as usual.
            kit.show(.processing)
            kit.deliver("Already written.", to: request.id)
            XCTAssertEqual(kit.field.typed, "Already written.")
        }

        let others: [(String, (KeyboardFixture) -> Void)] = [
            ("space", { $0.model.insertSpace() }), ("return", { $0.model.insertReturn() }),
            ("delete", { $0.model.deleteBackward() }), ("finish", { $0.model.microphoneTapped() }),
            ("leaving", { $0.model.leave() }), ("the end", { $0.show(.processing) }), ("the session's end", { $0.show(.off) })]
        for (name, other) in others {
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            kit.show(.recording)
            kit.model.cancelTapped()
            other(kit)
            XCTAssertFalse(kit.model.asksToCancel, name)
            kit.show(.recording)
            kit.model.cancelTapped()
            XCTAssertFalse(kit.posted.contains(.discard), "\(name): asked anew")
        }

        do { // Another recording, or none, behind the key
            for next in [KeyboardBridge.State.Phase.recording, .processing, .ready] {
                let kit = try KeyboardFixture()
                defer { kit.remove() }
                kit.show(.recording)
                kit.model.cancelTapped()
                kit.write(next, startedAt: Date())
                kit.model.cancelTapped()
                XCTAssertFalse(kit.model.asksToCancel, "\(next)")
                XCTAssertTrue(kit.posted.isEmpty, "\(next)")
            }
        }

        do { // Nothing records
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            for phase in [KeyboardBridge.State.Phase.ready, .processing, .off] {
                kit.show(phase)
                kit.model.cancelTapped()
                kit.model.cancelTapped()
                XCTAssertFalse(kit.model.asksToCancel, "\(phase)")
            }
            XCTAssertTrue(kit.posted.isEmpty)
        }
    }

    func testTheQuestionGoesAwayByItselfUnlessItIsReadAloud() async throws {
        for waits in [false, true] {
            let kit = try KeyboardFixture(cancelTimeout: .milliseconds(20), cancelWaits: waits)
            defer { kit.remove() }
            kit.show(.recording)
            kit.model.cancelTapped()
            if waits {
                // A slow Mac only makes this wait longer; it cannot fail a correct model.
                try await Task.sleep(for: .milliseconds(200))
                XCTAssertTrue(kit.model.asksToCancel)
            } else {
                let deadline = ContinuousClock.now + .seconds(20)
                while kit.model.asksToCancel, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertFalse(kit.model.asksToCancel)
            }
            XCTAssertTrue(kit.posted.isEmpty)
        }
    }

    func testRetriedTextGoesToTheFieldThatAsked() throws {
        let kit = try KeyboardFixture()
        defer { kit.remove() }
        // A request that failed leaves its identifier behind; the retry makes its own.
        kit.show(.ready)
        kit.model.microphoneTapped()
        let failed = try XCTUnwrap(kit.store.request)
        kit.show(.ready, kept: true)
        kit.model.retryTapped()
        let request = try XCTUnwrap(kit.store.request)
        XCTAssertNotEqual(request.id, failed.id)
        XCTAssertEqual(kit.posted, [.start, .retry])

        kit.deliver("for the failed request", to: failed.id)
        XCTAssertEqual(kit.field.typed, "")
        kit.deliver("Retried text.", to: request.id)
        XCTAssertEqual(kit.field.typed, "Retried text.")
        XCTAssertEqual(kit.store.receipt?.confirmed, true)
        XCTAssertEqual(kit.posted.last, .consumed)
        kit.model.refresh()
        XCTAssertEqual(kit.field.typed, "Retried text.", "one delivery is typed once")
    }

    /// Without a receipt the app copies the text, so nothing is lost.
    func testTextNeverLandsInAnotherField() throws {
        for ask in [KeyboardModel.retryTapped, KeyboardModel.microphoneTapped] {
            do { // AnotherFieldOfTheSameApp: the keyboard stays open
                let kit = try KeyboardFixture()
                defer { kit.remove() }
                kit.show(.ready, kept: true)
                ask(kit.model)()
                let request = try XCTUnwrap(kit.store.request)
                let first = kit.field
                kit.field = FixtureField()
                kit.deliver("Retried text.", to: request.id)
                XCTAssertEqual(kit.field.typed, "")
                XCTAssertEqual(first.typed, "")
                XCTAssertNil(kit.store.receipt)
                XCTAssertFalse(kit.posted.contains(.consumed))
            }

            do { // AnotherApp: the keyboard closes and may open again elsewhere
                let kit = try KeyboardFixture()
                defer { kit.remove() }
                kit.show(.ready, kept: true)
                ask(kit.model)()
                let request = try XCTUnwrap(kit.store.request)
                kit.show(.processing, kept: true)
                kit.model.leave()
                XCTAssertFalse(kit.posted.contains(.stop), "the app is at work on it already")
                kit.field = FixtureField()
                kit.deliver("Retried text.", to: request.id)
                XCTAssertEqual(kit.field.typed, "")
                XCTAssertNil(kit.store.receipt)
            }

            do { // iOSNamesNoField: the request alone decides, as before
                let kit = try KeyboardFixture()
                defer { kit.remove() }
                kit.field = FixtureField(isNamed: false)
                kit.show(.ready, kept: true)
                ask(kit.model)()
                kit.deliver("Retried text.", to: try XCTUnwrap(kit.store.request).id)
                XCTAssertEqual(kit.field.typed, "Retried text.")
            }
        }
    }

    /// A keyboard that goes away, for a call or by accident, ends its recording and never discards
    /// it, and leaves none behind that nobody would stop. Its text types nowhere afterwards (AD-367).
    func testAKeyboardThatGoesAwayEndsItsRecording() async throws {
        do { // Recording
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            let left = try XCTUnwrap(kit.store.request)
            kit.show(.recording)
            kit.model.leave()
            XCTAssertEqual(kit.posted, [.start, .stop])
            kit.model.leave()
            XCTAssertEqual(kit.posted, [.start, .stop], "said once")

            // Open again, in another field, with the text under way and then with a new recording
            kit.field = FixtureField()
            kit.show(.processing)
            kit.deliver("Old text.", to: left.id)
            XCTAssertEqual(kit.field.typed, "")
            XCTAssertNil(kit.store.receipt)
            kit.show(.ready)
            kit.model.microphoneTapped()
            let next = try XCTUnwrap(kit.store.request)
            kit.deliver("Old text.", to: left.id)
            XCTAssertEqual(kit.field.typed, "")
            kit.deliver("New text.", to: next.id)
            XCTAssertEqual(kit.field.typed, "New text.")
        }

        do { // Just pressed: the app has not answered, and finds no request when it does
            let kit = try KeyboardFixture(answerTimeout: .milliseconds(20))
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            kit.model.leave()
            XCTAssertNil(kit.store.request)
            XCTAssertEqual(kit.posted, [.start, .stop])
            // A slow Mac only makes this wait longer; it cannot fail a correct model.
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertNil(kit.model.message, "nothing waits for an answer any more")
        }

        do { // Just pressed: the app records already, but the keyboard has not heard of it
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            kit.write(.recording)
            kit.model.leave()
            XCTAssertEqual(kit.posted, [.start, .stop])
        }

        do { // The keyboard had given up on an app that may still answer
            let kit = try KeyboardFixture(answerTimeout: .milliseconds(20))
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            try await kit.untilDimmed()
            kit.model.leave()
            XCTAssertNil(kit.store.request)
            XCTAssertEqual(kit.posted, [.start, .stop])
        }

        do { // Another keyboard asked meanwhile: its request stays
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            let other = KeyboardBridge.Request(id: UUID(), createdAt: Date())
            kit.store.request = other
            kit.model.leave()
            XCTAssertEqual(kit.store.request?.id, other.id)
        }

        do { // A recording this keyboard did not ask for goes on
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            kit.show(.recording)
            kit.model.leave()
            XCTAssertTrue(kit.posted.isEmpty)
        }
    }

    /// The session was ended during the recording, and the keyboard is still open in its field.
    func testTextOfARecordingThatEndedWithItsSessionStillArrives() throws {
        let kit = try KeyboardFixture()
        defer { kit.remove() }
        kit.show(.ready)
        kit.model.microphoneTapped()
        let request = try XCTUnwrap(kit.store.request)
        kit.show(.recording)
        kit.store.state = KeyboardBridge.State(phase: .processing, endsAt: nil, recordingStartedAt: nil, message: nil, updatedAt: Date())
        kit.model.refresh()
        XCTAssertNil(kit.model.message, "nothing is lost")
        kit.deliver("Last words.", to: request.id)
        XCTAssertEqual(kit.field.typed, "Last words.")
        XCTAssertEqual(kit.store.receipt?.confirmed, true)
    }

    func testAnAnswerEndsTheWaitAlsoWhenTheRetryFailsAtOnce() async throws {
        let kit = try KeyboardFixture(answerTimeout: .milliseconds(20))
        defer { kit.remove() }
        kit.show(.ready, kept: true)
        kit.model.retryTapped()
        kit.show(.ready, kept: true)
        // A slow Mac only makes this wait longer; it cannot fail a correct model.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(kit.model.canRetry)
        XCTAssertNil(kit.model.message)

        kit.model.retryTapped()
        let deadline = ContinuousClock.now + .seconds(20)
        while kit.model.mode == .ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kit.model.mode, .needsSession, "an app that does not answer has ended")
        XCTAssertEqual(kit.model.message, "Glyvox didn’t answer.", "nothing was recorded for this press, so nothing is lost")
        XCTAssertNotNil(kit.model.nextStep)
        XCTAssertFalse(kit.model.canRetry)
    }

    /// AD-352: an app that only took longer never leaves the key dimmed for good.
    func testAnAppThatDidNotAnswerInTimeCanStillBeUsed() async throws {
        do { // AnswersLate: its signal alone brings the keyboard back, and the text arrives
            let kit = try KeyboardFixture(answerTimeout: .milliseconds(20))
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            let request = try XCTUnwrap(kit.store.request)
            try await kit.untilDimmed()
            kit.show(.recording)
            XCTAssertNil(kit.model.nextStep)
            XCTAssertNil(kit.model.message)
            kit.deliver("Late text.", to: request.id)
            XCTAssertEqual(kit.field.typed, "Late text.")
        }

        do { // SessionStillRuns: the request got lost, and nothing signals the keyboard again
            let kit = try KeyboardFixture(answerTimeout: .milliseconds(20))
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            let lost = try XCTUnwrap(kit.store.request)
            try await kit.untilDimmed()
            kit.model.microphoneTapped()
            XCTAssertEqual(kit.posted, [.start, .start], "one press on the dimmed key asks again")
            XCTAssertNotEqual(kit.store.request?.id, lost.id)
            XCTAssertNil(kit.model.nextStep)
            kit.show(.recording)
            kit.model.microphoneTapped()
            XCTAssertEqual(kit.posted.last, .stop)
        }

        do { // SignalLost: the state was written, but the keyboard was never told
            let kit = try KeyboardFixture(answerTimeout: .milliseconds(20))
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            kit.write(.recording)
            let deadline = ContinuousClock.now + .seconds(20)
            while kit.model.mode == .ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(kit.model.mode, .recording(since: nil, limit: nil))
            XCTAssertNil(kit.model.message)
        }

        do { // FoundRecording: the press that finds it does not end it
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            kit.show(.off)
            kit.write(.recording)
            kit.model.microphoneTapped()
            XCTAssertEqual(kit.model.mode, .recording(since: nil, limit: nil))
            XCTAssertTrue(kit.posted.isEmpty)
        }

        do { // SessionEnded: looking again asks for nothing
            let kit = try KeyboardFixture(answerTimeout: .milliseconds(20))
            defer { kit.remove() }
            kit.show(.ready)
            kit.model.microphoneTapped()
            try await kit.untilDimmed()
            kit.write(.off)
            kit.model.microphoneTapped()
            XCTAssertEqual(kit.posted, [.start])
            XCTAssertNotNil(kit.model.nextStep)
        }
    }
}

/// AD-368: digits and punctuation, on a second page of the same keyboard.
@MainActor
final class KeyboardMarksTests: XCTestCase {
    private static let languages = ["en", "es", "ja", "zh-Hans", "zh-Hant"]

    func testEveryLanguageHasTwoFullRowsWithNamedMarks() throws {
        XCTAssertEqual(KeyboardMarks.rows.keys.sorted(), Self.languages)
        for (language, rows) in KeyboardMarks.rows {
            XCTAssertEqual(rows.map(\.count), [9, 9], language)
            XCTAssertEqual(Set(rows.joined()).count, 18, "\(language) offers no mark twice")
            XCTAssertTrue(rows[0].contains("."), "\(language) types a decimal point without another row")
        }
        XCTAssertEqual(Set(KeyboardMarks.rows.values.joined().joined()), Set(KeyboardMarks.names.keys))
        for language in Self.languages {
            let bundle = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)), language)
            // English is the source language: its built table leaves these names out and the app shows the key.
            let names = KeyboardMarks.names.values.map {
                bundle.localizedString(forKey: $0.key, value: language == "en" ? $0.key : "missing", table: nil)
            }
            XCTAssertFalse(names.contains("missing"), language)
            XCTAssertEqual(Set(names).count, names.count, "\(language) tells every mark apart")
        }
    }

    func testRowsFollowTheInterfaceLanguageAndTheField() {
        func languages(_ interface: String, _ preferred: [String], _ field: KeyboardField = .text) -> [String] {
            KeyboardMarks.rows(interface: interface, preferred: preferred, field: field).map(\.language)
        }
        XCTAssertEqual(languages("en", ["en-US"]), ["en", "en"])
        XCTAssertEqual(languages("en", ["en-US", "fr-FR", "zh-Hant-TW", "ja-JP"]), ["en", "en", "zh-Hant"])
        XCTAssertEqual(languages("en", ["en-US", "es-MX"]), ["en", "en", "es"])
        XCTAssertEqual(languages("es", ["es-ES", "en-US"]), ["es", "es"])
        XCTAssertEqual(languages("es", ["es-ES", "en-US", "ja-JP"]), ["es", "es", "ja"])
        for language in ["ja", "zh-Hans", "zh-Hant"] {
            XCTAssertEqual(languages(language, [language]), [language, language, "en"])
            for field in [KeyboardField.latin, .digits] {
                XCTAssertEqual(languages(language, [language], field), ["en", "en"], "no full-width marks in an address or a number")
            }
        }
        XCTAssertEqual(languages("fr", ["fr-FR"]), ["en", "en"])
        for type in [UIKeyboardType.numberPad, .decimalPad, .asciiCapableNumberPad] { XCTAssertEqual(KeyboardField(type), .digits) }
        for type in [UIKeyboardType.asciiCapable, .emailAddress, .URL] { XCTAssertEqual(KeyboardField(type), .latin) }
        for type in [UIKeyboardType.default, .webSearch, .numbersAndPunctuation] { XCTAssertEqual(KeyboardField(type), .text) }
    }

    /// The App Store asks a keyboard to work without Full Access (Guideline 4.4.1).
    func testEveryKeyTypesWhatItShowsWithoutFullAccess() throws {
        for language in Self.languages {
            let kit = try KeyboardFixture(interfaceLanguage: language)
            defer { kit.remove() }
            kit.allowsFullAccess = false
            kit.model.appear()
            XCTAssertEqual(kit.model.mode, .needsFullAccess)
            XCTAssertEqual(kit.model.quickMarks, Array(try XCTUnwrap(KeyboardMarks.rows[language])[0].prefix(2)))
            for mark in kit.model.quickMarks { kit.model.insert(mark) }
            var expected = kit.model.quickMarks.joined()
            XCTAssertEqual(kit.field.typed, expected, language)
            kit.model.numbersTapped()
            XCTAssertEqual(kit.model.page, .numbers)
            for row in kit.model.markRows.indices {
                XCTAssertEqual(kit.model.markRowIndex, row)
                for key in KeyboardMarks.digits + kit.model.markRow.marks {
                    kit.model.insert(key)
                    expected += key
                    XCTAssertEqual(kit.field.typed, expected, "\(language) \(key)")
                }
                kit.model.moreMarksTapped()
            }
            XCTAssertEqual(kit.model.markRowIndex, 0, "after the last row comes the first")
            kit.model.insertSpace()
            kit.model.insertReturn()
            XCTAssertEqual(kit.field.typed, expected + " \n")
            XCTAssertTrue(kit.posted.isEmpty)
        }
    }

    func testListeningAndWritingKeepTheMicrophonePage() throws {
        let kit = try KeyboardFixture()
        defer { kit.remove() }
        for phase in [KeyboardBridge.State.Phase.recording, .processing] {
            kit.show(.ready)
            kit.model.numbersTapped()
            XCTAssertEqual(kit.model.page, .numbers)
            // Such as a dictation started from Control Center.
            kit.show(phase)
            XCTAssertEqual(kit.model.page, .microphone, "\(phase)")
            kit.model.numbersTapped()
            XCTAssertEqual(kit.model.page, .microphone, "\(phase)")
        }
        kit.show(.ready)
        kit.model.numbersTapped()
        kit.model.moreMarksTapped()
        kit.model.numbersTapped()
        XCTAssertEqual(kit.model.page, .microphone)
        kit.model.numbersTapped()
        XCTAssertEqual(kit.model.markRowIndex, 0, "the page opens on its first row")
        kit.model.appear()
        XCTAssertEqual(kit.model.page, .microphone, "the keyboard opens on the microphone")
    }

    func testTheMicrophoneBesideTheDigitsShowsItsPageThenActsLikeTheLargeOne() throws {
        /// What pressing it asks of the app, when `phase` was shown or is found only now.
        func press(_ phase: KeyboardBridge.State.Phase, kept: Bool = false, foundNow: Bool = false) throws -> [KeyboardBridge.Signal] {
            let kit = try KeyboardFixture()
            defer { kit.remove() }
            kit.show(foundNow ? .off : phase, kept: kept)
            kit.model.numbersTapped()
            if foundNow { kit.write(phase, kept: kept) }
            kit.model.numbersMicrophoneTapped()
            XCTAssertEqual(kit.model.page, .microphone)
            return kit.posted
        }
        XCTAssertEqual(try press(.ready), [.start])
        XCTAssertEqual(try press(.ready, foundNow: true), [.start], "a dimmed key looks again")
        XCTAssertEqual(try press(.off), [])
        XCTAssertEqual(try press(.ready, kept: true), [], "first shows what the next recording may replace")
        XCTAssertEqual(try press(.ready, kept: true, foundNow: true), [])
        XCTAssertEqual(try press(.recording, foundNow: true), [], "never ends a recording it only just found")
    }

    func testNumberFieldsOpenOnTheDigits() throws {
        let kit = try KeyboardFixture(interfaceLanguage: "ja")
        defer { kit.remove() }
        kit.show(.ready)
        kit.field = FixtureField(keyboardType: .decimalPad)
        kit.model.appear()
        XCTAssertEqual(kit.model.page, .numbers)
        XCTAssertEqual(kit.model.quickMarks, [",", "."])
        // The keyboard stays open while the user moves on, and what they chose there holds.
        kit.field = FixtureField()
        kit.model.fieldChanged()
        XCTAssertEqual(kit.model.page, .microphone)
        XCTAssertEqual(kit.model.quickMarks, ["、", "。"])
        kit.model.numbersTapped()
        kit.model.moreMarksTapped()
        kit.model.fieldChanged()
        XCTAssertEqual(kit.model.page, .numbers)
        XCTAssertEqual(kit.model.markRowIndex, 1)
        // A recording under way stays in view in any field.
        kit.show(.recording)
        kit.field = FixtureField(keyboardType: .numberPad)
        kit.model.fieldChanged()
        XCTAssertEqual(kit.model.page, .microphone)
    }
}

/// A keyboard over disposable shared storage and a field the test can swap.
@MainActor
private final class KeyboardFixture {
    let store: KeyboardBridge.Store
    var field = FixtureField()
    var allowsFullAccess = true
    private(set) var posted: [KeyboardBridge.Signal] = []
    private(set) var model: KeyboardModel!
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-keyboard-\(UUID().uuidString)")

    init(answerTimeout: Duration = .seconds(60), cancelTimeout: Duration = .seconds(60), cancelWaits: Bool = false, interfaceLanguage: String = "en") throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        let store = try XCTUnwrap(KeyboardBridge.Store(defaults: defaults))
        self.store = store
        model = KeyboardModel(proxy: { [weak self] in self?.field }, hasFullAccess: { [weak self] in self?.allowsFullAccess == true }, nextKeyboard: {},
                              answerTimeout: answerTimeout, cancelTimeout: cancelTimeout, cancelWaits: { cancelWaits }, interfaceLanguage: interfaceLanguage, preferredLanguages: [interfaceLanguage],
                              openStore: { store },
                              post: { [weak self] in self?.posted.append($0) })
    }

    func show(_ phase: KeyboardBridge.State.Phase, kept: Bool = false, endsIn seconds: TimeInterval = 300, age: TimeInterval = 0) {
        write(phase, kept: kept, endsIn: seconds, age: age)
        model.refresh()
    }

    /// What the app shares, without the signal that tells the keyboard.
    func write(_ phase: KeyboardBridge.State.Phase, kept: Bool = false, endsIn seconds: TimeInterval = 300, age: TimeInterval = 0, startedAt: Date? = nil) {
        store.state = KeyboardBridge.State(phase: phase, endsAt: Date().addingTimeInterval(seconds),
                                           recordingStartedAt: startedAt, message: nil, updatedAt: Date(timeIntervalSinceNow: -age),
                                           keepsRecording: kept ? true : nil)
    }

    /// Waits until the keyboard gave up on an answer.
    func untilDimmed() async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while model.mode == .ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.mode, .needsSession)
        XCTAssertNotNil(model.message)
    }

    func deliver(_ text: String, to request: UUID) {
        store.delivery = KeyboardBridge.Delivery(id: UUID(), requestID: request, text: text, createdAt: Date())
        model.refresh()
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

/// A text field as a keyboard sees it.
@MainActor
private final class FixtureField: NSObject, UITextDocumentProxy {
    let documentIdentifier = UUID()
    /// iOS may have no field to name while the keyboard moves between two.
    let isNamed: Bool
    var keyboardType: UIKeyboardType
    private(set) var typed = ""

    init(isNamed: Bool = true, keyboardType: UIKeyboardType = .default) {
        self.isNamed = isNamed
        self.keyboardType = keyboardType
    }

    override func value(forKey key: String) -> Any? { isNamed ? super.value(forKey: key) : nil }

    var documentContextBeforeInput: String? { typed.isEmpty ? nil : typed }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    var hasText: Bool { !typed.isEmpty }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
    func insertText(_ text: String) { typed += text }
    func deleteBackward() { if !typed.isEmpty { typed.removeLast() } }
}
