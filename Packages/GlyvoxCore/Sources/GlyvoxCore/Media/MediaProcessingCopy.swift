import Foundation

public enum MediaProcessingCopy {
    public static var plain: String { String(localized: "Text only", bundle: .module) }
    public static var timed: String { String(localized: "With timestamps", bundle: .module) }
    public static var changed: String { String(localized: "Restore the original dictation profile, model and language to resume, or start a new transcription.", bundle: .module) }
    public static var plainHint: String { String(localized: "Uses your dictation settings without timestamps or speaker labels. A cold model takes longer to load.", bundle: .module) }
    public static var nanoTime: String { String(localized: "On an M4 Pro, 10 minutes of test audio took about 4 seconds with Nano loaded. Your time may vary.", bundle: .module) }
    public static func timedHint(speakers: Bool) -> String {
        speakers ? String(localized: "Timestamps and speaker labels take extra time. Speaker labels may be wrong.", bundle: .module)
            : String(localized: "Timestamps take extra time.", bundle: .module)
    }
    public static var whisperTime: String { String(localized: "Whisper Turbo may take tens of seconds for two minutes of audio.", bundle: .module) }
    public static var localRefine: String { String(localized: "Refining the text on this Mac takes extra time.", bundle: .module) }
    public static var refineHint: String { String(localized: "Refinement takes extra time and may send text to your provider. Charges may apply.", bundle: .module) }
    public static var remote: String { String(localized: "Audio will be sent to the selected speech provider. Network speed affects the wait and charges may apply.", bundle: .module) }
    public static var resumeTitle: String { String(localized: "Resume with your dictation settings?", bundle: .module) }
    public static var longFile: String { String(localized: "Long recordings are processed in sections of up to 10 minutes.", bundle: .module) }
}
