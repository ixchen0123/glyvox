import Foundation

/// Why a recording stopped by itself at its limit (AD-265), on the Mac and on iPhone. Kept
/// Mac recordings that use up the memory limit have their own sentence, `keptBudgetStopNotice`.
public enum RecordingLimitStop: Equatable, Sendable {
    /// Maximum recording in Settings.
    case setting(seconds: Double)
    /// Recording limit in the iPhone app's Settings, which has its own name there.
    case phoneSetting(seconds: Double)
    /// The speech service takes less than Settings allows.
    case service(name: String, seconds: Double)

    /// What ended a recording after `seconds`: the speech service when it takes less than
    /// the `requested` seconds in Settings, otherwise Settings.
    public init(seconds: Double, requested: Int, asr: ASRConfig, onPhone: Bool = false) {
        if seconds < Double(SpeechInputLimits.clampedRecordingSeconds(requested)) {
            self = .service(name: asr.kind.preset?.name ?? asr.displayName, seconds: seconds)
        } else {
            self = onPhone ? .phoneSetting(seconds: seconds) : .setting(seconds: seconds)
        }
    }

    /// One complete sentence pair for the recording window, History and VoiceOver.
    /// Another notice that follows starts on a new line.
    public var notice: String {
        switch self {
        case .setting(let seconds):
            String(localized: "Recording stopped after \(Self.time(seconds)), the maximum in Settings. Anything you said after that wasn’t recorded.", bundle: .module)
        case .phoneSetting(let seconds):
            String(localized: "Recording stopped after \(Self.time(seconds)), the recording limit in Glyvox Settings. Anything you said after that wasn’t recorded.", bundle: .module)
        case .service(let name, let seconds):
            String(localized: "Recording stopped after \(Self.time(seconds)), the longest \(name) can transcribe at once. Anything you said after that wasn’t recorded.", bundle: .module)
        }
    }

    /// The same in one line, for the iPhone keyboard once the text is on its way: it has little
    /// room, and `notice` was there while the text was made.
    public var shortNotice: String {
        String(localized: "Recording stopped at the \(Self.time(seconds)) limit.", bundle: .module)
    }

    private var seconds: Double {
        switch self {
        case .setting(let seconds), .phoneSetting(let seconds), .service(_, let seconds): seconds
        }
    }

    private static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }
}
