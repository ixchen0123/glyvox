import Foundation
import Observation
import UIKit

/// The keyboard's side of `KeyboardBridge`: shows the app's session state,
/// asks it to start or stop, and inserts the text it delivers for this
/// keyboard's own request.
@MainActor
@Observable
final class KeyboardModel {
    enum Mode: Equatable {
        /// Without Full Access the keyboard cannot reach the app.
        case needsFullAccess
        /// No running session: start one in Glyvox.
        case needsSession
        case ready
        /// `limit`: seconds after which the recording stops by itself.
        case recording(since: Date?, limit: TimeInterval?)
        case processing

        var isRecording: Bool {
            if case .recording = self { return true }
            return false
        }
    }

    enum Page {
        /// The microphone key with the status above it.
        case microphone
        /// Digits and punctuation in the same place.
        case numbers
    }

    private(set) var mode: Mode = .needsSession {
        didSet { if mode != oldValue { stopAskingToCancel() } }
    }
    /// Cancel was pressed once. Only a second press throws the recording away: people who reach for
    /// `123` there, out of habit, would otherwise lose what they said (AD-371).
    private(set) var asksToCancel = false
    private(set) var page: Page = .microphone
    private(set) var markRows: [KeyboardMarkRow]
    private(set) var markRowIndex = 0
    private(set) var message: String?
    private var keepsRecording = false
    /// A recording that gave no text waits in the app, and the app can take a request now.
    var canRetry: Bool { mode == .ready && keepsRecording }

    var markRow: KeyboardMarkRow { markRows[markRowIndex] }
    /// The language's comma and period, beside the space key.
    var quickMarks: [String] { Array(markRows[0].marks.prefix(2)) }
    /// While Glyvox listens or writes, the finish key and the countdown stay in view.
    var canShowNumbers: Bool {
        switch mode {
        case .recording, .processing: false
        case .needsFullAccess, .needsSession, .ready: true
        }
    }

    /// What to do before the keyboard can dictate; nil when it can. A keyboard cannot do it for
    /// the user: only Glyvox itself may open the microphone.
    var nextStep: String? {
        switch mode {
        case .needsFullAccess:
            String(localized: "To dictate, open Glyvox in Settings, then Keyboards, and turn on Allow Full Access.")
        case .needsSession:
            String(localized: "To dictate, open Glyvox, tap Start Keyboard Session, then come back here.")
        case .ready, .recording, .processing: nil
        }
    }

    @ObservationIgnored private let proxy: () -> UITextDocumentProxy?
    @ObservationIgnored private let hasFullAccess: () -> Bool
    @ObservationIgnored let nextKeyboard: () -> Void
    @ObservationIgnored private let listener = DarwinSignalListener()
    @ObservationIgnored private let post: (KeyboardBridge.Signal) -> Void
    @ObservationIgnored private let openStore: () -> KeyboardBridge.Store?
    @ObservationIgnored private let answerTimeout: Duration
    @ObservationIgnored private let cancelTimeout: Duration
    @ObservationIgnored private let cancelWaits: () -> Bool
    @ObservationIgnored private var cancelTask: Task<Void, Never>?
    @ObservationIgnored private let interfaceLanguage: String
    @ObservationIgnored private let preferredLanguages: [String]
    @ObservationIgnored private var fieldKind = KeyboardField.text
    @ObservationIgnored private var store: KeyboardBridge.Store?
    /// This keyboard process's pending request; only its delivery is inserted.
    @ObservationIgnored private var request: KeyboardBridge.Request?
    /// The field the request was made in, when iOS names it.
    @ObservationIgnored private var requestField: UUID?
    @ObservationIgnored private var inserted: Set<UUID> = []
    @ObservationIgnored private var startTimeout: Task<Void, Never>?
    /// Looks again when a recording or transcription would run out unless the app renewed it.
    @ObservationIgnored private var busyCheck: Task<Void, Never>?

    init(proxy: @escaping () -> UITextDocumentProxy?, hasFullAccess: @escaping () -> Bool,
         nextKeyboard: @escaping () -> Void,
         answerTimeout: Duration = .seconds(1.5),
         cancelTimeout: Duration = .seconds(3),
         cancelWaits: @escaping () -> Bool = { UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning },
         interfaceLanguage: String = Bundle.main.preferredLocalizations.first ?? "en",
         preferredLanguages: [String] = KeyboardMarks.preferredLanguages,
         openStore: @escaping () -> KeyboardBridge.Store? = { KeyboardBridge.Store() },
         post: @escaping (KeyboardBridge.Signal) -> Void = KeyboardBridge.post) {
        self.proxy = proxy
        self.hasFullAccess = hasFullAccess
        self.nextKeyboard = nextKeyboard
        self.answerTimeout = answerTimeout
        self.cancelTimeout = cancelTimeout
        self.cancelWaits = cancelWaits
        self.openStore = openStore
        self.post = post
        self.interfaceLanguage = interfaceLanguage
        self.preferredLanguages = preferredLanguages
        markRows = KeyboardMarks.rows(interface: interfaceLanguage, preferred: preferredLanguages, field: .text)
        listener.observe(.state) { [weak self] in self?.refresh() }
    }

    func refresh() {
        guard hasFullAccess() else {
            mode = .needsFullAccess
            return
        }
        if store == nil { store = openStore() }
        guard let store else {
            mode = .needsFullAccess
            return
        }
        let state = store.state
        let now = Date()
        message = state.message
        keepsRecording = state.keepsRecording == true
        busyCheck?.cancel()
        busyCheck = nil
        if state.isLive(at: now) {
            switch state.phase {
            case .ready: mode = .ready
            case .recording: mode = .recording(since: state.recordingStartedAt, limit: state.recordingLimit)
            case .processing: mode = .processing
            case .off: mode = .needsSession
            }
            // Any newer state is an answer, also one that is ready again because
            // the request failed at once.
            if state.phase != .ready || request.map({ state.updatedAt >= $0.createdAt }) == true { startTimeout?.cancel() }
            if let end = state.busyUntil { lookAgain(after: end.timeIntervalSince(now)) }
        } else {
            mode = .needsSession
            // The session has time left, but iOS closed the app while it recorded or wrote.
            if state.isBusy, let end = state.endsAt, end > now {
                message = String(localized: "Glyvox stopped answering, so this dictation may be lost.")
            }
        }
        // Also for a recording started elsewhere, such as from Control Center.
        if !canShowNumbers { page = .microphone }
        insertDeliveryIfOurs(store)
    }

    private func lookAgain(after seconds: TimeInterval) {
        busyCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds + 0.1))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// The first press only asks; the recording goes on until the second. With VoiceOver or Switch
    /// Control the question stays, since hearing it alone takes most of the three seconds.
    func cancelTapped() {
        let shown = mode
        refresh()
        // Another recording than the one on the key, or none any more: this press was not meant for it.
        guard mode == shown, case .recording = mode else { return }
        UIDevice.current.playInputClick()
        guard !asksToCancel else {
            stopAskingToCancel()
            // The request stays: when this comes too late, its text still arrives here.
            post(.discard)
            return
        }
        asksToCancel = true
        guard !cancelWaits() else { return }
        cancelTask = Task { [weak self, cancelTimeout] in
            try? await Task.sleep(for: cancelTimeout)
            guard !Task.isCancelled else { return }
            self?.stopAskingToCancel()
        }
    }

    private func stopAskingToCancel() {
        cancelTask?.cancel()
        cancelTask = nil
        if asksToCancel { asksToCancel = false }
    }

    func microphoneTapped() {
        stopAskingToCancel()
        // A dimmed key still looks again: an app that answered late, or not at all, may be
        // running after all, and its session then takes this press (AD-352).
        let looksAgain = nextStep != nil || mode == .processing
        if looksAgain { refresh() }
        switch mode {
        case .ready:
            if let store { ask(.start, store: store) }
        // A recording found only now is shown first; the press was not meant to end it.
        case .recording where !looksAgain:
            post(.stop)
            UIDevice.current.playInputClick()
        case .recording, .processing, .needsSession, .needsFullAccess: break
        }
    }

    /// Transcribes the kept recording again, for the field the keyboard is in now.
    func retryTapped() {
        guard canRetry, let store else { refresh(); return }
        ask(.retry, store: store)
    }

    /// Makes this keyboard's request and asks the app to serve it.
    private func ask(_ signal: KeyboardBridge.Signal, store: KeyboardBridge.Store) {
        let request = KeyboardBridge.Request(id: UUID(), createdAt: Date())
        self.request = request
        requestField = currentField()
        store.request = request
        post(signal)
        UIDevice.current.playInputClick()
        // The app answers within a moment while its session runs; if it
        // does not, its process has ended and the session with it.
        startTimeout?.cancel()
        startTimeout = Task { [weak self, answerTimeout] in
            try? await Task.sleep(for: answerTimeout)
            guard !Task.isCancelled, let self else { return }
            // The answer may be there although its signal never came; reading it cancels this wait.
            self.refresh()
            guard !Task.isCancelled, self.mode == .ready else { return }
            self.message = String(localized: "Glyvox didn’t answer.")
            self.mode = .needsSession
        }
    }

    /// iOS's identifier for the field being edited. Read by name: the property is
    /// declared non-optional, and a keyboard between two fields may have none.
    private func currentField() -> UUID? {
        guard let proxy = proxy() as? NSObject, proxy.responds(to: NSSelectorFromString("documentIdentifier")) else { return nil }
        return proxy.value(forKey: "documentIdentifier") as? UUID
    }

    /// The user moved to another field of the same app while the text was made:
    /// the keyboard stays open, so `leave()` never ran. The app then copies the text.
    private var movedToAnotherField: Bool {
        guard let requestField, let field = currentField() else { return false }
        return field != requestField
    }

    /// The keyboard went away, perhaps for a call or by accident, so what was said is never dropped:
    /// the recording made for this field ends and the app copies its text, since nothing here takes
    /// it any more. A request the app has not answered is withdrawn, so no recording begins that
    /// nobody would stop; if it began already, the stop ends it.
    func leave() {
        stopAskingToCancel()
        guard let request else { return }
        self.request = nil
        startTimeout?.cancel()
        guard mode != .processing else { return }
        if store?.request?.id == request.id { store?.request = nil }
        post(.stop)
    }

    private func insertDeliveryIfOurs(_ store: KeyboardBridge.Store) {
        guard let delivery = store.delivery, let request, delivery.requestID == request.id,
              !inserted.contains(delivery.id), delivery.isFresh(at: Date()), !movedToAnotherField, let proxy = proxy() else { return }
        inserted.insert(delivery.id)
        self.request = nil
        proxy.insertText(delivery.text)
        let confirmed = KeyboardBridge.confirms(delivery.text, contextBeforeInput: proxy.documentContextBeforeInput)
        store.receipt = KeyboardBridge.Receipt(id: delivery.id, confirmed: confirmed)
        post(.consumed)
    }

    // MARK: - Pages

    /// The keyboard opened: on the microphone, or on the digits where only numbers fit.
    func appear() {
        refresh()
        useField(currentFieldKind)
    }

    /// The keyboard may stay open while the user moves to another kind of field.
    func fieldChanged() {
        let kind = currentFieldKind
        if kind != fieldKind { useField(kind) }
    }

    private var currentFieldKind: KeyboardField { KeyboardField(proxy()?.keyboardType ?? .default) }

    private func useField(_ kind: KeyboardField) {
        fieldKind = kind
        markRows = KeyboardMarks.rows(interface: interfaceLanguage, preferred: preferredLanguages, field: kind)
        markRowIndex = 0
        page = kind == .digits && canShowNumbers ? .numbers : .microphone
    }

    func numbersTapped() {
        guard canShowNumbers else { return }
        page = page == .numbers ? .microphone : .numbers
        markRowIndex = 0
        UIDevice.current.playInputClick()
    }

    func moreMarksTapped() {
        markRowIndex = (markRowIndex + 1) % markRows.count
        UIDevice.current.playInputClick()
    }

    /// The microphone beside the digits: shows the microphone page, then acts as its key does.
    func numbersMicrophoneTapped() {
        page = .microphone
        refresh()
        // A kept recording says first what the next one may replace, and a recording found only
        // now is shown; this press was not meant to end it.
        guard !canRetry, canShowNumbers else {
            UIDevice.current.playInputClick()
            return
        }
        microphoneTapped()
    }

    // MARK: - Keys

    /// Types what the key shows, with or without Full Access.
    func insert(_ text: String) {
        stopAskingToCancel()
        proxy()?.insertText(text)
        UIDevice.current.playInputClick()
    }

    func insertSpace() { insert(" ") }

    func insertReturn() { insert("\n") }

    func deleteBackward() {
        stopAskingToCancel()
        proxy()?.deleteBackward()
        UIDevice.current.playInputClick()
    }
}
