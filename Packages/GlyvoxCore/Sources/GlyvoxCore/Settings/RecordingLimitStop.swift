#if os(macOS)
import Foundation

/// Why a Mac recording stopped by itself at its limit (AD-265). Kept recordings that
/// use up the memory limit have their own sentence, `keptBudgetStopNotice`.
public enum RecordingLimitStop: Equatable, Sendable {
    /// Maximum recording in Settings.
    case setting(seconds: Double)
    /// The speech service takes less than Settings allows.
    case service(name: String, seconds: Double)

    /// One complete sentence pair for the recording window, History and VoiceOver.
    /// Another notice that follows starts on a new line.
    public var notice: String {
        switch self {
        case .setting(let seconds):
            String(localized: "Recording stopped after \(Self.time(seconds)), the maximum in Settings. Anything you said after that wasn’t recorded.", bundle: .module)
        case .service(let name, let seconds):
            String(localized: "Recording stopped after \(Self.time(seconds)), the longest \(name) can transcribe at once. Anything you said after that wasn’t recorded.", bundle: .module)
        }
    }

    private static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }
}
#endif
