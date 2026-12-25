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

/// A keyboard over disposable shared storage and a field the test can swap.
@MainActor
private final class KeyboardFixture {
    let store: KeyboardBridge.Store
    var field = FixtureField()
    var allowsFullAccess = true
    private(set) var posted: [KeyboardBridge.Signal] = []
    private(set) var model: KeyboardModel!
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-keyboard-\(UUID().uuidString)")

    init(answerTimeout: Duration = .seconds(60)) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        let store = try XCTUnwrap(KeyboardBridge.Store(defaults: defaults))
        self.store = store
        model = KeyboardModel(proxy: { [weak self] in self?.field }, hasFullAccess: { [weak self] in self?.allowsFullAccess == true }, nextKeyboard: {},
                              answerTimeout: answerTimeout, openStore: { store },
                              post: { [weak self] in self?.posted.append($0) })
    }

    func show(_ phase: KeyboardBridge.State.Phase, kept: Bool = false, endsIn seconds: TimeInterval = 300, age: TimeInterval = 0) {
        write(phase, kept: kept, endsIn: seconds, age: age)
        model.refresh()
    }

    /// What the app shares, without the signal that tells the keyboard.
    func write(_ phase: KeyboardBridge.State.Phase, kept: Bool = false, endsIn seconds: TimeInterval = 300, age: TimeInterval = 0) {
        store.state = KeyboardBridge.State(phase: phase, endsAt: Date().addingTimeInterval(seconds),
                                           recordingStartedAt: nil, message: nil, updatedAt: Date(timeIntervalSinceNow: -age),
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
    private(set) var typed = ""

    init(isNamed: Bool = true) { self.isNamed = isNamed }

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
