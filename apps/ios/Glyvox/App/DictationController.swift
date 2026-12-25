import GlyvoxCore
import Foundation
import Observation
import os
import UIKit

/// Runs dictation for the app and for the Glyvox keyboard.
///
/// A keyboard has no microphone, so the keyboard asks the app over
/// `KeyboardBridge`. iOS lets a background app record only from an input that
/// is already running, so the keyboard works during a *session*: the app keeps
/// its input in standby for a few minutes, shows a Live Activity, and starts
/// recording at once when the keyboard asks. The finished text goes back to
/// the keyboard that asked; if it does not confirm within a few seconds, the
/// text is copied instead, and History records which happened.
@MainActor
@Observable
final class DictationController {
    enum Origin: Equatable {
        case app
        case keyboard(request: UUID)
    }

    private(set) var sessionEndsAt: Date?
    private(set) var origin: Origin?
    /// A short confirmation or problem for the Home screen.
    private(set) var notice: String?
    /// What took the microphone from the latest recording or from the keyboard session; nil once
    /// something new starts. It is told where a reached limit is (AD-265).
    private(set) var interruption: PhoneFailure.Interruption?
    private(set) var lastResult: MobileDictationResult?
    /// Counts the attempts that left a recording waiting, so Home can show and say it each time.
    private(set) var keptFailures = 0

    var isSessionActive: Bool { sessionEndsAt != nil }
    /// Set by the container: a long Transcribe recording holds the microphone.
    @ObservationIgnored var otherCaptureActive: () -> Bool = { false }
    /// Set by the container: stops a recording that plays.
    @ObservationIgnored var stopPlayback: () -> Void = {}

    @ObservationIgnored private let dictation: MobileDictation
    @ObservationIgnored private let recorder: AudioRecorder
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let mobile: MobileSettings
    @ObservationIgnored private let factory: EngineFactory
    @ObservationIgnored private let backgroundTime: BackgroundTime
    @ObservationIgnored private let store: KeyboardBridge.Store?
    @ObservationIgnored private let copy: (String) -> Void
    @ObservationIgnored private let listener = DarwinSignalListener()
    @ObservationIgnored private let activity: LiveActivityController
    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    /// Wakes once, when the recording's countdown starts, to update the Live Activity.
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    /// Tells the keyboard that the app still runs while it records or writes.
    @ObservationIgnored private var renewal: Task<Void, Never>?
    /// The recording or retry in progress. A cancelled one that returns late must
    /// not touch the origin or notice of what the user started since.
    @ObservationIgnored private var attempt = UUID()
    /// The latest recording that began, for a stop that comes a moment after its reason (`stopSoon`).
    @ObservationIgnored private var recording = UUID()
    @ObservationIgnored private var receiptWaiter: (id: UUID, continuation: CheckedContinuation<KeyboardBridge.Receipt?, Never>)?

    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "dictation-controller")
    /// How long the keyboard has to confirm an insertion before the text is copied instead.
    static let receiptTimeout: Duration = .seconds(6)

    init(dictation: MobileDictation, recorder: AudioRecorder, settings: AppSettings,
         mobile: MobileSettings, factory: EngineFactory, backgroundTime: BackgroundTime = .system("Dictation"),
         activity: LiveActivityController = .shared, store: KeyboardBridge.Store? = KeyboardBridge.Store(),
         copy: @escaping (String) -> Void = { UIPasteboard.general.string = $0 }) {
        self.activity = activity
        self.store = store
        self.copy = copy
        self.dictation = dictation
        self.recorder = recorder
        self.settings = settings
        self.mobile = mobile
        self.factory = factory
        self.backgroundTime = backgroundTime
        dictation.onAutomaticStop = { [weak self] in self?.stopSoon() }
        recorder.interruptionHandler = { [weak self] cause in
            // On the main queue already. Later, it could end a recording that began since (AD-382).
            MainActor.assumeIsolated { self?.interrupted(by: cause) }
        }
        listener.observe(.start) { [weak self] in self?.keyboardAskedToStart() }
        listener.observe(.stop) { [weak self] in self?.stopSoon() }
        listener.observe(.discard) { [weak self] in self?.discardRecording() }
        listener.observe(.retry) { [weak self] in self?.keyboardAskedToRetry() }
        listener.observe(.consumed) { [weak self] in self?.keyboardConsumed() }
        // A new process has no input open: any session from before is over.
        store?.delivery = nil
        publish()
    }

    // MARK: - Recording

    var isRecording: Bool { dictation.phase == .recording }

    #if DEBUG
    /// A failure for simulator screenshots (`DebugFailure`).
    func debugShow(failure: String) { notice = failure }
    #endif

    func toggleRecording() {
        if isRecording {
            stopSoon()
        } else if dictation.phase == .idle {
            start(origin: .app)
        }
    }

    func start(origin: Origin) {
        notice = nil
        // Refused while another is under way, it leaves that one its reason.
        if dictation.phase == .idle { interruption = nil }
        guard !otherCaptureActive() else {
            notice = String(localized: "Finish the Transcribe recording first.")
            publish(message: notice)
            return
        }
        stopPlayback()
        do {
            try dictation.start()
            stopWaitingForReceipt()
            recording = UUID()
            self.origin = origin
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if isSessionActive { extendSession() }
            publish()
            publishWhenCountdownStarts()
        } catch {
            notice = PhoneFailure.recordingStart(error)
            // The keyboard has little room, and shows by itself that nothing records.
            publish(message: FailureText.reason(error))
        }
    }

    /// Stops the recording in progress from where nothing can wait for it. Other work may run first: when
    /// this recording was discarded and another began meanwhile, the new one goes on (AD-382).
    private func stopSoon() {
        let current = recording
        Task {
            guard recording == current else { return }
            await stop()
        }
    }

    func stop() async {
        guard dictation.phase == .recording, let origin else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let current = UUID()
        attempt = current
        let waiting = dictation.kept?.id
        // Held until the text is delivered, whether the app is in the background already
        // or leaves the screen on the way.
        await backgroundTime.hold(current, expired: { [weak self] in self?.ranOutOfTime(current) }) {
            publishSoon()
            let result = await dictation.stop()
            guard attempt == current else { return }
            await finish(result, origin: origin, keptNow: dictation.kept?.id != waiting)
        }
    }

    /// Transcribes the kept recording again with the current settings. The text goes
    /// where a new recording from `origin` would go.
    func retry(origin: Origin = .app) async {
        guard dictation.phase == .idle, dictation.kept != nil else { return }
        stopWaitingForReceipt()
        let current = UUID()
        attempt = current
        self.origin = origin
        notice = nil
        interruption = nil
        await backgroundTime.hold(current, expired: { [weak self] in self?.ranOutOfTime(current) }) {
            publishSoon(extendingSession: true)
            let result = await dictation.retry()
            guard attempt == current else { return }
            await finish(result, origin: origin, keptNow: result == nil)
        }
    }

    /// iOS suspends the app when this returns, and may close it later: leave a recording
    /// to retry, never one that still looks busy.
    private func ranOutOfTime(_ current: UUID) {
        guard attempt == current else { return }
        // The keyboard session's open input keeps the app running without this time.
        guard !(isSessionActive && recorder.isInputRunning) else { return }
        let waiting = dictation.kept?.id, retrying = dictation.isRetrying
        guard dictation.runOutOfTime() else {
            // The text is ready and only the keyboard has not answered: copy it instead.
            if let receiptWaiter { resolveReceipt(id: receiptWaiter.id, receipt: nil) }
            return
        }
        attempt = UUID()
        origin = nil
        showFailure(keptNow: retrying || dictation.kept?.id != waiting)
    }

    /// The person withdrew a service (AD-367): speech on its way there stops, and its recording waits.
    func stopSending(to service: OnlineService) {
        let current = attempt, waiting = dictation.kept?.id, retrying = dictation.isRetrying
        guard dictation.stopSending(to: service) else { return }
        attempt = UUID()
        origin = nil
        showFailure(keptNow: retrying || dictation.kept?.id != waiting)
        backgroundTime.end(current)
    }

    /// Drops the kept recording the user confirmed, unless another one took its place meanwhile.
    func discardKept(_ id: UUID) {
        guard dictation.kept?.id == id else { return }
        if notice == Self.discardedNotice(earlierWaits: true) { notice = Self.discardedNotice(earlierWaits: false) }
        dictation.discardKept()
        publish()
    }

    private func finish(_ result: MobileDictationResult?, origin: Origin, keptNow: Bool) async {
        self.origin = nil
        guard let result else {
            showFailure(keptNow: keptNow)
            return
        }
        lastResult = result
        let message = await deliver(result, origin: origin)
        if isSessionActive { extendSession(message: message) }
    }

    private func showFailure(keptNow: Bool) {
        if keptNow { keptFailures += 1 }
        // The kept recording's card says itself that the recording reached its limit.
        let stopped = keptNow ? nil : dictation.limitStop
        notice = Self.lines(dictation.lastError, stopped?.notice, interruption?.notice)
        publish(message: Self.keyboardMessage(dictation.lastError, stopped: stopped, interruption: interruption))
    }

    /// The person throws away what they are saying (AD-371): it is neither transcribed, sent, copied
    /// nor saved. A recording that waits for a retry stays, and so does the keyboard session. Once
    /// the recording ended it is too late: its words are on their way, and nothing claims otherwise.
    func discardRecording() {
        guard dictation.phase == .recording else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        countdownTask?.cancel()
        dictation.cancel()
        origin = nil
        interruption = nil
        let discarded = Self.discardedNotice(earlierWaits: dictation.kept != nil)
        notice = discarded
        if isSessionActive { extendSession(message: discarded) } else { publish(message: discarded) }
        Self.log.notice("recording discarded")
    }

    /// Stops a retry, whose recording then stays. `discardRecording()` is the only one that throws
    /// words away.
    func cancel() {
        backgroundTime.end(attempt)
        attempt = UUID()
        dictation.cancel()
        origin = nil
        interruption = nil
        publish()
    }

    private func interrupted(by cause: AudioRecorderError) {
        guard dictation.phase == .recording else {
            guard isSessionActive else { return }
            let ended = PhoneFailure.Interruption.session(cause)
            interruption = ended
            // The latest dictation may still have its own notice there.
            notice = Self.lines(notice, ended.notice)
            endSession(message: ended.shortNotice)
            return
        }
        let stopped = PhoneFailure.Interruption.recording(cause)
        interruption = stopped
        notice = stopped.notice
        // A call or Siri took the input; process what was captured.
        stopSoon()
        sessionEndsAt = nil
        sessionTask?.cancel()
    }

    // MARK: - Keyboard session

    /// Opens the input in standby so the Glyvox keyboard can record from any app.
    func startSession() {
        notice = nil
        if dictation.phase == .idle { interruption = nil }
        guard !otherCaptureActive() else {
            notice = String(localized: "Finish the Transcribe recording first.")
            return
        }
        if let issue = dictation.readinessIssue() {
            notice = issue
            publish(message: issue)
            return
        }
        stopPlayback()
        do {
            try recorder.startStandby()
        } catch {
            notice = PhoneFailure.sessionStart(error)
            publish(message: FailureText.reason(error))
            return
        }
        extendSession()
        let speech = dictation.currentSnapshot().asr
        if speech.kind.isLocal {
            // Load the model while the user switches apps, not after they speak.
            let factory = self.factory
            Task.detached(priority: .utility) { try? await factory.prepare(speech) }
        }
        Self.log.notice("keyboard session started minutes=\(self.mobile.sessionMinutes)")
    }

    /// Ends the keyboard session. A recording in progress ends as if it had been stopped, and its
    /// text follows; the session stays over.
    func endSession(message: String? = nil) {
        sessionTask?.cancel()
        sessionTask = nil
        sessionEndsAt = nil
        if dictation.phase == .recording {
            // The input closes with the recording; `stop` asks for time of its own and says what follows.
            recorder.endStandby()
            stopSoon()
            Self.log.notice("keyboard session ended while recording")
            return
        }
        if dictation.isBusy {
            // The input kept the app running so far; what is left needs time of its own.
            let current = attempt
            backgroundTime.begin(current) { [weak self] in self?.ranOutOfTime(current) }
        }
        recorder.endStandby()
        publish(message: message)
        Self.log.notice("keyboard session ended")
    }

    private func extendSession(message: String? = nil) {
        let ends = Date().addingTimeInterval(TimeInterval(mobile.sessionMinutes * 60))
        sessionEndsAt = ends
        sessionTask?.cancel()
        sessionTask = Task { [weak self] in
            try? await Task.sleep(until: .now + .seconds(ends.timeIntervalSinceNow), clock: .continuous)
            guard !Task.isCancelled, let self, self.sessionEndsAt == ends else { return }
            if self.dictation.phase == .idle { self.endSession() } else { self.extendSession() }
        }
        publish(message: message)
    }

    func keyboardAskedToStart() {
        // The keyboard went away before the app got to it.
        guard let request = store?.request else { return }
        guard isSessionActive, recorder.isInputRunning else {
            publish(message: String(localized: "Start a keyboard session in Glyvox first."))
            return
        }
        guard dictation.phase == .idle else { return }
        start(origin: .keyboard(request: request.id))
    }

    /// The retry needs no microphone, but the keyboard offers it only while its session
    /// runs; the text goes to the field whose keyboard asked.
    private func keyboardAskedToRetry() {
        guard let request = store?.request, isSessionActive, dictation.phase == .idle, dictation.kept != nil else {
            // The recording is gone or the app is busy: show the keyboard what is true now.
            publish()
            return
        }
        Task { await retry(origin: .keyboard(request: request.id)) }
    }

    // MARK: - Delivery

    /// Hands the text over and returns what the keyboard should keep saying about it.
    private func deliver(_ result: MobileDictationResult, origin: Origin) async -> String? {
        let stopped = Self.lines(dictation.limitStopNotice, interruption?.notice)
        let refinementNotice = result.refinementError.map { _ in Self.refinementNotice(rejected: result.refinementRejected) }
        switch origin {
        case .app:
            if mobile.copiesResult {
                copy(result.final)
                dictation.record(result, delivery: .copied)
                notice = Self.lines(stopped, refinementNotice ?? String(localized: "Copied"))
            } else {
                dictation.record(result, delivery: .shown)
                notice = Self.lines(stopped, refinementNotice)
            }
            publish()
            return nil
        case .keyboard(let request):
            // Home says it too, for a user who comes back to Glyvox.
            notice = stopped
            // Read again after the wait: a call may take the microphone meanwhile.
            var message: String? { Self.keyboardMessage(refinementNotice, stopped: dictation.limitStop, interruption: interruption) }
            guard let store else {
                copy(result.final)
                dictation.record(result, delivery: .copied)
                return message
            }
            let delivery = KeyboardBridge.Delivery(id: result.id, requestID: request, text: result.final, createdAt: Date())
            store.receipt = nil
            store.delivery = delivery
            publish(message: message)
            let receipt = await waitForReceipt(delivery.id)
            store.delivery = nil
            if let receipt {
                dictation.record(result, delivery: .keyboard(confirmed: receipt.confirmed))
                publish(message: message)
                return message
            } else {
                copy(result.final)
                dictation.record(result, delivery: .copied)
                // Unless something new began meanwhile, which has Home to itself.
                if dictation.phase == .idle { notice = Self.lines(notice, String(localized: "Dictation copied")) }
                let copied = Self.keyboardMessage(String(localized: "Dictation copied"), stopped: dictation.limitStop, interruption: interruption)
                publish(message: copied)
                return copied
            }
        }
    }

    /// Retry stands beside it while an earlier recording waits, and never brings back this one.
    static func discardedNotice(earlierWaits: Bool) -> String {
        earlierWaits ? String(localized: "Recording discarded. The earlier one is still here to retry.")
            : String(localized: "Recording discarded")
    }

    static func refinementNotice(rejected: Bool) -> String {
        rejected ? String(localized: "Refinement didn't match your speech; the original text was used.")
            : String(localized: "Refinement unavailable; the original text was used.")
    }

    /// What the keyboard says once a recording is over. What became of the words comes first: the
    /// keyboard shows four lines at most, and the end is what a large text size cuts off.
    static func keyboardMessage(_ outcome: String?, stopped: RecordingLimitStop?, interruption: PhoneFailure.Interruption? = nil) -> String? {
        lines(outcome, stopped?.shortNotice, interruption?.shortNotice)
    }

    /// Each notice on its own line; nil when there is none.
    private static func lines(_ notices: String?...) -> String? {
        let present = notices.compactMap { $0 }
        return present.isEmpty ? nil : present.joined(separator: "\n")
    }

    private func waitForReceipt(_ id: UUID) async -> KeyboardBridge.Receipt? {
        if let receipt = store?.receipt, receipt.id == id { return receipt }
        return await withCheckedContinuation { continuation in
            receiptWaiter = (id, continuation)
            Task { [weak self] in
                try? await Task.sleep(for: Self.receiptTimeout)
                self?.resolveReceipt(id: id, receipt: nil)
            }
        }
    }

    /// Something new begins while the last text still waits for its keyboard. Only one wait fits
    /// here, so that text is settled now: inserted if the keyboard said so, otherwise copied.
    private func stopWaitingForReceipt() {
        guard let waiter = receiptWaiter else { return }
        let receipt = store?.receipt
        resolveReceipt(id: waiter.id, receipt: receipt?.id == waiter.id ? receipt : nil)
    }

    private func keyboardConsumed() {
        guard let receipt = store?.receipt else { return }
        resolveReceipt(id: receipt.id, receipt: receipt)
    }

    private func resolveReceipt(id: UUID, receipt: KeyboardBridge.Receipt?) {
        guard let waiter = receiptWaiter, waiter.id == id else { return }
        receiptWaiter = nil
        waiter.continuation.resume(returning: receipt)
    }

    // MARK: - State

    /// Shares the state with the keyboard and the Live Activity.
    private func publish(message: String? = nil) {
        let phase: KeyboardBridge.State.Phase
        switch dictation.phase {
        case .recording: phase = .recording
        case .transcribing, .refining: phase = .processing
        case .idle: phase = isSessionActive && recorder.isInputRunning ? .ready : .off
        }
        let state = KeyboardBridge.State(phase: phase, endsAt: sessionEndsAt,
                                         recordingStartedAt: dictation.recordingStartedAt,
                                         // While the text is made, only its own recording has something to say.
                                         message: phase == .processing ? Self.lines(dictation.limitStopNotice, interruption?.notice) : message, updatedAt: Date(),
                                         keepsRecording: dictation.kept == nil ? nil : true,
                                         recordingLimit: dictation.recordingLimit)
        store?.state = state
        KeyboardBridge.post(.state)
        activity.show(state, inApp: origin == .app)
        renewWhileBusy(state)
    }

    /// No signal goes with it: the keyboard looks by itself when the last state would run out.
    private func renewWhileBusy(_ state: KeyboardBridge.State) {
        renewal?.cancel()
        renewal = nil
        guard state.isBusy, let store else { return }
        renewal = Task {
            var state = state
            while true {
                try? await Task.sleep(for: .seconds(KeyboardBridge.State.busyRenewal))
                guard !Task.isCancelled else { return }
                state.updatedAt = Date()
                store.state = state
            }
        }
    }

    /// The keyboard and Home count down by themselves; the Live Activity needs this one update.
    private func publishWhenCountdownStarts() {
        countdownTask?.cancel()
        guard let started = dictation.recordingStartedAt,
              let countdown = RecordingLimitCountdown(limit: dictation.recordingLimit) else { return }
        countdownTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(countdown.limit - Double(countdown.lead)))
            guard !Task.isCancelled, let self, self.isRecording, self.dictation.recordingStartedAt == started else { return }
            self.publish()
        }
    }

    /// Processing starts inside `stop()` and `retry()`; publish once the phase has moved,
    /// so the keyboard never sees it ready again in between.
    private func publishSoon(extendingSession: Bool = false) {
        Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            if extendingSession, self.isSessionActive { self.extendSession() } else { self.publish() }
        }
    }

    #if DEBUG
    /// Sample result for simulator screenshots (`DebugLaunch`).
    func debugShow(_ result: MobileDictationResult) {
        lastResult = result
    }

    /// Home after a recording that stopped at its limit.
    func debugShow(notice: String?, copied: Bool = true) {
        self.notice = Self.lines(notice, copied ? String(localized: "Copied") : nil)
    }

    /// Home's session card without opening the microphone or a Live Activity.
    func debugShowSession(endingAt date: Date) {
        sessionEndsAt = date
    }

    /// The Live Activity of a session with a recording waiting for a retry.
    func debugShowKeptActivity(endingAt date: Date) {
        activity.show(KeyboardBridge.State(phase: .ready, endsAt: date, updatedAt: Date(), keepsRecording: true), inApp: false)
    }
    #endif

    /// Called when the app returns to the foreground.
    func refresh() {
        if let ends = sessionEndsAt, ends <= Date(), dictation.phase == .idle { endSession() } else { publish() }
    }
}
