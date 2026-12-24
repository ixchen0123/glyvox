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

    /// History could not be opened at launch, so nothing is read or saved until the next one.
    static func historyClosed(_ error: any Error) -> String {
        FailureText.because(String(localized: "History could not be opened, so new dictations aren’t saved. Close Glyvox and open it again."), error)
    }

    static func historyRead(_ error: any Error) -> String {
        FailureText.because(String(localized: "History could not be read."), error)
    }

    static func transcripts(_ error: any Error) -> String {
        FailureText.because(String(localized: "Your transcripts could not be loaded. Close Glyvox and open it again."), error)
    }

    static func fileImport(_ error: any Error) -> String {
        FailureText.because(String(localized: "The file could not be imported. The original is unchanged, so you can import it again."), error)
    }

    /// The unfinished audio stays in the app's folder, but nothing on iPhone reopens it yet.
    static func recordingSave(_ error: any Error) -> String {
        if case MeetingError.noAudio = error { return FailureText.reason(error) }
        return FailureText.because(String(localized: "This recording could not be saved, and Glyvox can’t recover it."), error)
    }

    static func speakerModel(_ error: any Error) -> String {
        FailureText.because(String(localized: "The speaker model could not be downloaded."), error)
    }

    /// Shown beside the key and model fields, so it names those and not their page.
    static func modelList(_ error: any Error) -> String {
        guard case RefinerError.http(let status, _) = error else {
            return FailureText.because(String(localized: "The models could not be loaded. You can type a model name instead."), error)
        }
        return [401, 403].contains(status)
            ? String(localized: "The provider rejected this API key. Check it, then load the models again.")
            : String(localized: "The provider couldn’t list its models (HTTP \(status)). You can type a model name instead.")
    }
}
