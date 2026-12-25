import GlyvoxCore
import Foundation

/// What a failure means for the person's words and audio, before its reason (AD-312).
/// Reasons come from Core's `FailureText`, whose sentences name this app's own pages.
enum PhoneFailure {
    static func recordingStart(_ error: any Error) -> String {
        FailureText.because(String(localized: "Recording didn’t start."), error)
    }

    static func sessionStart(_ error: any Error) -> String {
        FailureText.because(String(localized: "The keyboard session didn’t start."), error)
    }

    /// A failure that lasts until Glyvox opens again. What to do about it is decided whenever it
    /// is shown: a recording that waits for a retry is only in memory, so closing Glyvox would
    /// lose it (AD-262).
    struct UntilReopened {
        let what: String
        var cause: (any Error)?

        func text(keepsRecording: Bool) -> String {
            let next = keepsRecording
                ? String(localized: "Retry or discard the recording waiting on Home first. Then close Glyvox and open it again.")
                : String(localized: "Close Glyvox and open it again.")
            let text = FailureText.sentences(what, next)
            return cause.map { FailureText.because(text, $0) } ?? text
        }
    }

    /// History could not be opened at launch, so nothing is read or saved until the next one.
    static func historyClosed(_ error: any Error) -> UntilReopened {
        UntilReopened(what: String(localized: "History could not be opened, so new dictations aren’t saved."), cause: error)
    }

    /// Import and Record cannot do anything until History opens.
    static var transcribeClosed: UntilReopened {
        UntilReopened(what: String(localized: "Files and recordings can’t be transcribed because History could not be opened."))
    }

    /// The page offers Reload beside these, so neither asks to close Glyvox (AD-370). `again` once
    /// reading the file another time did not help, so the button visibly did something.
    static func profilesUnreadable(again: Bool) -> String {
        unreadable(String(localized: "Your profiles could not be read, so changes aren’t saved. The saved file is unchanged."), again: again)
    }

    static func vocabularyUnreadable(again: Bool) -> String {
        unreadable(String(localized: "Your vocabulary could not be read, so changes aren’t saved. The saved file is unchanged."), again: again)
    }

    private static func unreadable(_ what: String, again: Bool) -> String {
        again ? FailureText.sentences(String(localized: "The file still can’t be read."), what) : what
    }

    static func historyRead(_ error: any Error) -> String {
        FailureText.because(String(localized: "History could not be read."), error)
    }

    /// Reload stands beside it.
    static func transcripts(_ error: any Error) -> String {
        FailureText.because(String(localized: "Your transcripts could not be loaded."), error)
    }

    static func fileImport(_ error: any Error) -> String {
        FailureText.because(String(localized: "The file could not be imported. The original is unchanged, so you can import it again."), error)
    }

    /// Why a recording ended before the person stopped it, `then` what became of the audio (AD-317).
    static func recordingStopped(_ cause: any Error, then outcome: String = "") -> String {
        switch cause {
        case MediaError.tooLong:
            FailureText.sentences(String(localized: "Recording stopped at the two-hour limit."), outcome)
        case MeetingError.diskSpace:
            FailureText.sentences(String(localized: "Recording stopped because your iPhone is almost out of storage."), outcome)
        case AudioRecorderError.inputChanged:
            FailureText.sentences(String(localized: "Recording stopped because a call, Siri or another app took the microphone."), outcome)
        case is AudioRecorderError, MeetingError.invalidClock:
            FailureText.sentences(String(localized: "Recording stopped because no usable sound came from the microphone."), outcome)
        default:
            unwritten(cause, then: outcome)
        }
    }

    /// What a call, Siri or a failing microphone ended, on Home and, in less room, on the keyboard.
    /// Neither says what became of the words: that is another sentence, before this one.
    struct Interruption: Equatable {
        let notice: String
        let shortNotice: String

        static func recording(_ cause: AudioRecorderError) -> Interruption {
            Interruption(notice: recordingStopped(cause, then: String(localized: "Anything you said after that wasn’t recorded.")),
                         shortNotice: recordingStopped(cause))
        }

        static func session(_ cause: AudioRecorderError) -> Interruption {
            let why = switch cause {
            case .inputChanged: String(localized: "The keyboard session ended because a call, Siri or another app took the microphone.")
            default: String(localized: "The keyboard session ended because the microphone stopped working.")
            }
            return Interruption(notice: why, shortNotice: why)
        }
    }

    private static func unwritten(_ cause: any Error, then outcome: String) -> String {
        let what = FailureText.sentences(String(localized: "Recording stopped because the audio could not be written."), outcome)
        // Glyvox's own errors would say again that the recording stopped.
        return FailureText.isOwn(cause) ? what : FailureText.because(what, cause)
    }

    static var recordingKept: String { String(localized: "What you recorded until then is saved.") }
    static var nothingRecorded: String { String(localized: "Nothing was recorded.") }

    /// The audio is still in the app's folder, and `TranscribeController.recoverInterrupted` tries again.
    static func recordingSave(_ error: any Error, stoppedBy cause: (any Error)? = nil) -> String {
        let kept = FailureText.because(String(localized: "The recording isn’t saved yet. Glyvox still has it and will try again the next time you open the app."), error)
        // A full iPhone is the reason for both; once is enough.
        if case MeetingError.diskSpace? = cause, case MeetingError.diskSpace = error { return kept }
        return cause.map { FailureText.sentences(recordingStopped($0), kept) } ?? kept
    }

    static func recordingsRecovered(_ count: Int) -> String {
        count == 1 ? String(localized: "An interrupted recording was saved and is ready to transcribe. Its end may be missing.")
            : String(localized: "Interrupted recordings were saved and are ready to transcribe. Their ends may be missing.")
    }

    static var recordingUnreadable: String {
        String(localized: "An interrupted recording can’t be read, so Glyvox can’t recover it.")
    }

    static func nothingDeleted(_ error: any Error) -> String {
        FailureText.because(String(localized: "The transcript and its recording are still on this iPhone."), error)
    }

    static func audioCleanup(_ error: any Error) -> String {
        FailureText.because(String(localized: "Older recordings could not be deleted. Glyvox tries again the next time you open it."), error)
    }

    static var playbackWaits: String {
        String(localized: "The microphone is in use. End the recording, dictation or keyboard session, then play this.")
    }

    static func playback(_ error: any Error) -> String {
        // The recording opened, but iOS did not let it play.
        if case CocoaError.fileReadCorruptFile = error {
            return String(localized: "The recording can’t play now. End any call, then try again.")
        }
        return FailureText.because(String(localized: "The recording could not be played."), error)
    }

    static func speakerModel(_ error: any Error) -> String {
        FailureText.because(String(localized: "The speaker model could not be downloaded."), error)
    }

    /// Shown beside the key and model fields, so it names those and not their page.
    static func modelList(_ error: any Error, from config: LLMConfig) -> String {
        guard case RefinerError.http(let status, _) = error else {
            if let why = OwnServerConnection.explanation(error, for: config) {
                return FailureText.sentences(String(localized: "The models could not be loaded. You can type a model name instead."), why)
            }
            return FailureText.because(String(localized: "The models could not be loaded. You can type a model name instead."), error)
        }
        return [401, 403].contains(status)
            ? String(localized: "The provider rejected this API key. Check it, then load the models again.")
            : String(localized: "The provider couldn’t list its models (HTTP \(status)). You can type a model name instead.")
    }
}
