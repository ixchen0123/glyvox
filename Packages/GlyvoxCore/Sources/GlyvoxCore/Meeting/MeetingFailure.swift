#if os(macOS)
import Foundation
import ScreenCaptureKit

/// What a failure means at each step of a recording (AD-310). The same error can come from
/// macOS, the file reader or a full disk, and only the step knows whether audio exists.
public extension MeetingError {
    static var didNotStart: String { String(localized: "Recording couldn’t start. Try again.", bundle: .module) }

    /// Nothing was recorded.
    static func notStarted(_ error: any Error) -> String {
        if isDeclined(error) { return MeetingError.permission.localizedDescription }
        switch error {
        // These say how to recover the audio of a recording that ran (AD-358).
        case MeetingError.storage, MeetingError.invalidClock, MeetingError.diskSpace: return didNotStart
        default: return told(error, as: didNotStart)
        }
    }

    /// The captured audio stays in Transcribe until it is recovered.
    static func notSaved(_ error: any Error) -> String {
        told(error, as: MeetingError.storage.localizedDescription)
    }

    /// The apps whose audio can be recorded.
    static func notListed(_ error: any Error) -> String {
        FailureText.adding(isDeclined(error) || error is MeetingError ? nil : FailureText.detail(error),
                           to: String(localized: "The app list could not be loaded. Allow Screen & System Audio Recording in System Settings, then click Refresh.", bundle: .module))
    }

    /// The captured sound could not be used; everything before it is kept.
    internal static func notProcessed(_ error: any Error) -> String {
        if case MediaError.tooLong = error { return String(localized: "Recording stopped at the two-hour limit.", bundle: .module) }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return MeetingError.diskSpace.localizedDescription }
        return told(error, as: kept(String(localized: "Recording stopped because the audio couldn’t be processed.", bundle: .module)))
    }

    /// macOS ended the capture, or the person did from its menu-bar control.
    internal static func ended(_ error: any Error) -> String {
        if (error as? SCStreamError)?.code == .userStopped {
            return String(localized: "Recording was stopped from the macOS menu bar.", bundle: .module)
        }
        return told(error, as: kept(String(localized: "Recording stopped because macOS ended the audio capture.", bundle: .module)))
    }

    /// Says where the audio is before the system's own words, which come last.
    private static func kept(_ sentence: String) -> String {
        FailureText.sentences(sentence, String(localized: "What was recorded is saved in Transcribe.", bundle: .module))
    }

    /// `MediaError` speaks about a chosen file, which a recording does not have.
    private static func told(_ error: any Error, as sentence: String) -> String {
        error is MediaError ? sentence : FailureText.system(error, as: sentence)
    }

    private static func isDeclined(_ error: any Error) -> Bool {
        (error as? SCStreamError)?.code == .userDeclined
    }
}
#endif
