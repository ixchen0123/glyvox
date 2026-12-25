#if os(macOS)
// Shortcuts and the recording window are the Mac app's; iOS uses MobileDictation.

import Foundation

/// A shortcut pressed while an earlier dictation is processed starts nothing, and says so (AD-378):
/// at once in the recording window, and in words after the earlier result. The press is never kept
/// to start later, since the first words would be missing without a sign.
extension DictationPipeline {
    /// What the current dictation's ignored presses still have to say.
    struct IgnoredPress {
        /// Held as long as a recording needs, or pressed in Toggle: a dictation was meant.
        var counts = false
        /// VoiceOver is told once the microphone has closed, or it would be recorded.
        var isUnspoken = false
        /// The earlier dictation says its own part first, once History has answered.
        var waitsForSave = false
    }

    public enum IgnoredPressEvent: Equatable, Sendable {
        /// VoiceOver says that nothing is being recorded.
        case notRecording
        /// The recording window has closed, and a review waits for an answer, maybe in another Space.
        case reviewWaits(String)
        /// `state` now ends with this line.
        case explained(String)
    }

    /// The recording window shows Not recording beside Processing. Once shown it stays until the
    /// earlier dictation ends, so the window widens once.
    public var showsIgnoredPress: Bool {
        ignoredPress != nil && state.isBusy && !isRecording && recordingRequest == nil
    }

    /// For the picture that fades out: `state` has moved on by then.
    public var hasIgnoredPress: Bool { ignoredPress != nil }

    /// The recording window stays after delivery and turns into what still has to be said, instead of fading.
    public var keepsRecordingWindow: Bool { holdsRecordingWindow || ignoredHold != nil || ignoredPress?.counts == true }

    /// The explanation, or a message it was added to, is still on screen.
    var isExplainingIgnoredPress: Bool {
        ignoredPressExplainedAt.map { clock.uptime() - $0 < Self.messageSeconds * resetDelayScale } ?? false
    }

    /// The next press stops or cancels a recording. Any other press starts one, or is ignored,
    /// and so keeps the trigger delay.
    public var pressEndsRecording: Bool { isRecording ? !stopping : recordingRequest != nil }

    public static var ignoredPressNotice: String {
        String(localized: "What you said while the previous dictation was processing wasn’t recorded. Press the shortcut and say it again.", bundle: .module)
    }
    public static var reviewWaitsNotice: String {
        String(localized: "The previous dictation is waiting for your review. Paste it or keep the draft first.", bundle: .module)
    }

    /// The earlier speech is complete. A recording that still runs or only starts is not over, and
    /// another press then means something else.
    private var isEndingEarlierDictation: Bool {
        if isRecording { return stopping }
        if recordingRequest != nil { return pendingStartupStop?.token == generation }
        return state.isBusy
    }

    /// `isHeld` is false for Toggle, whose every press counts.
    func ignorePress(isHeld: Bool) {
        guard isEndingEarlierDictation else { return }
        noteIgnoredPressMetric()
        // The notice about the limit already says that nothing after it was recorded.
        let isCovered = limitNoticeCoversSpeech == generation && limitStop?.token == generation
        if ignoredPress == nil, !isReviewOpen { ignoredPress = IgnoredPress() }
        ignoredHold?.task.cancel()
        ignoredHold = nil
        guard isHeld else { return countIgnoredPress(isCovered: isCovered) }
        let task = Task { [weak self, clock] in
            await clock.sleep(Self.minimumRecordingSeconds)
            guard let self, !Task.isCancelled else { return }
            self.ignoredHold = nil
            self.countIgnoredPress(isCovered: isCovered)
        }
        ignoredHold = (clock.uptime(), isCovered, task)
    }

    /// The held shortcut was let go.
    func releaseIgnoredPress() {
        guard let hold = ignoredHold else { return }
        hold.task.cancel()
        ignoredHold = nil
        if clock.uptime() - hold.since >= Self.minimumRecordingSeconds {
            countIgnoredPress(isCovered: hold.isCovered)
        } else if isRecording || recordingRequest != nil, ignoredPress?.counts == false, ignoredPress?.isUnspoken == false {
            // Nothing showed it: the window still said that it records.
            ignoredPress = nil
        }
    }

    private func countIgnoredPress(isCovered: Bool) {
        if isReviewOpen {
            onIgnoredPress?(.reviewWaits(Self.reviewWaitsNotice))
            return
        }
        var press = ignoredPress ?? IgnoredPress()
        press.counts = press.counts || !isCovered
        let isBusy = state.isBusy || recordingRequest != nil
        press.isUnspoken = isBusy
        ignoredPress = press
        if isBusy {
            speakIgnoredPress(in: state)
        } else if !press.waitsForSave {
            // The earlier dictation ended during the first 0.3 seconds. What it said stays.
            guard press.counts, !isExplainingIgnoredPress else { ignoredPress = nil; return }
            let shown = state
            set(shown)
            if shown != .idle { resetLater(after: 3) }
        }
    }

    private func speakIgnoredPress(in state: PipelineState) {
        guard ignoredPress?.isUnspoken == true, state.isBusy, state != .recording, recordingRequest == nil else { return }
        ignoredPress?.isUnspoken = false
        onIgnoredPress?(.notRecording)
    }

    /// `new` with the explanation as its last line, when one is due. An earlier message keeps every word.
    func explainingIgnoredPress(_ new: PipelineState) -> PipelineState {
        guard !new.isBusy else {
            // Other work, such as a retry, ends the wait for the save: its end explains the press.
            ignoredPress?.waitsForSave = false
            ignoredPressExplainedAt = nil
            speakIgnoredPress(in: new)
            return new
        }
        if new == .idle, ignoredPress?.waitsForSave == true { return new }
        let isDue = ignoredPress?.counts == true && !isQuitting
        // A later message about the same dictation, such as a failed save, replaces the first one.
        guard isDue || (new != .idle && isExplainingIgnoredPress) else { return new }
        if isDue { ignoredPressExplainedAt = clock.uptime() }
        let explanation = Self.ignoredPressNotice
        func added(to message: String) -> String { message.hasSuffix(explanation) ? message : message + "\n" + explanation }
        return switch new {
        case .failed(let message): .failed(added(to: message))
        case .notice(let message, _): .notice(added(to: message), requiresAttention: true)
        default: .notice(explanation, requiresAttention: true)
        }
    }

    /// A start that ended without a new state still has the press to explain.
    func settleIgnoredPress() {
        if let ignoredPress, !ignoredPress.waitsForSave, !state.isBusy { set(state) }
    }

    /// Nothing more to say: the person cancelled the earlier dictation, a new one records, or Glyvox quits.
    /// `ignoredPress` itself goes with the next idle state, so the window fades as it looks.
    func forgetIgnoredPress() {
        ignoredHold?.task.cancel()
        ignoredHold = nil
        ignoredPressExplainedAt = nil
        if ignoredPress != nil { ignoredPress = IgnoredPress() }
    }
}

#endif
