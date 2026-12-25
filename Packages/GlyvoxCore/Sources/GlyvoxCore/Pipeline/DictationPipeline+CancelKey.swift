#if os(macOS)
// Shortcuts and the recording window are the Mac app's; iOS uses MobileDictation.

import Foundation

/// While recording, Esc discards the words only when it is held (AD-384). Every app uses Esc, so a
/// short press may have been meant for another one: it loses nothing, and the recording window says
/// how to cancel. The menu, App Intents and commands still cancel at once.
extension DictationPipeline {
    /// How long Esc has to be held.
    public static let cancelHoldSeconds: TimeInterval = 0.8
    /// Then a moment more. When the main thread was busy, the end of the hold can be handed out before
    /// a release that waits in the event queue; that release arrives while this one waits.
    static let cancelSettleSeconds: TimeInterval = 0.05
    /// How long the hint stays after Esc was let go.
    public static let cancelHintSeconds: TimeInterval = 3

    /// Esc went down. One press still stops a send that waits, since the text is already pasted.
    public func pressCancelKey() {
        endCancelHold()
        if isSendPending { cancelPendingSend(); return }
        guard isRecording else { return }
        cancelHintTask?.cancel()
        setCancelHint(true)
        let token = generation
        cancelHold = Task { [weak self, clock] in
            await clock.sleep(Self.cancelHoldSeconds)
            guard !Task.isCancelled else { return }
            await clock.sleep(Self.cancelSettleSeconds)
            guard let self, !Task.isCancelled else { return }
            self.cancelHold = nil
            self.finishCancelHold(token)
        }
    }

    /// Esc came up. The hint stays a little longer; pressing again starts that time anew.
    public func releaseCancelKey() {
        let wasShort = cancelHold != nil
        endCancelHold()
        guard showsCancelHint else { return }
        if wasShort { cancelHintSession = generation }
        hideCancelHintLater()
    }

    /// Nobody can see whether Esc is still held: the Mac was locked, sleeps or shows another user,
    /// or the key is no longer listened to. That is no release and cancels nothing.
    public func interruptCancelKey() {
        endCancelHold()
        hideCancelHint()
    }

    /// Once per launch, for VoiceOver: a recording during which Esc was only tapped has ended as
    /// usual. While it ran, the microphone would have recorded the sentence.
    public func takeCancelHintToSpeak() -> Bool {
        guard !hasSpokenCancelHint, cancelHintSession == generation else { return false }
        hasSpokenCancelHint = true
        return true
    }

    /// Esc was held long enough. The same dictation is cancelled even when its recording ended
    /// meanwhile; one already delivered stays as it is.
    private func finishCancelHold(_ token: UUID) {
        guard generation == token, state.isBusy, cancelKeyIsDown() else { return }
        if isSendPending { cancelPendingSend(); return }
        // The paste is under way and stays; Return was not asked for yet and is left out.
        if deliveryCommitted { unsentSession = token; return }
        // Words that are already known go to History and are not discarded, also while the
        // delivery still waits for the clipboard.
        isDiscardingRecording = state != .inserting && keepCancelledText == nil && onKeepReviewDraft == nil
        defer { isDiscardingRecording = false }
        cancel()
    }

    /// Also when the recording ends: what Esc is held for goes on, the hint does not.
    func hideCancelHint() {
        cancelHintTask?.cancel()
        cancelHintTask = nil
        setCancelHint(false)
    }

    /// Nothing of this dictation is left to cancel.
    func forgetCancelKey() {
        endCancelHold()
        hideCancelHint()
    }

    private func hideCancelHintLater() {
        cancelHintTask?.cancel()
        cancelHintTask = Task { [weak self, clock] in
            await clock.sleep(Self.cancelHintSeconds)
            guard !Task.isCancelled else { return }
            self?.hideCancelHint()
        }
    }

    private func endCancelHold() {
        cancelHold?.cancel()
        cancelHold = nil
    }

    private func setCancelHint(_ shows: Bool) {
        guard showsCancelHint != shows else { return }
        showsCancelHint = shows
        onCancelHintChange?()
    }
}

#endif
