import Foundation

/// Part of a recording in which one source delivered no buffers although it was being recorded (AD-377).
/// Silence is not a loss: a muted microphone still delivers zeros. Whether apps that play nothing do has not
/// been measured, so what they miss is only written in the details and never told.
public struct MeetingLoss: Codable, Sendable, Equatable {
    public var track: MeetingTrack
    /// Seconds into the recording at which it began, or first began.
    public var start: Double
    /// All of it together, when the source came and went.
    public var seconds: Double
    /// The source did not come back before the recording stopped.
    public var isUntilEnd: Bool

    /// Less than this is written in the details but not told, such as a source that ended just before the stop.
    static let shortestTold = 3.0
    /// Shorter breaks are not added up: they are the buffers' own timing.
    static let shortestBreak = 1.0
    /// How long a source may take to deliver its first buffer, as Bluetooth microphones do.
    static let opening = 5.0

    public var message: String {
        let at = Duration.seconds(start.rounded(.down)).formatted(.time(pattern: start >= 3_600 ? .hourMinuteSecond : .minuteSecond))
        let length = Int(seconds.rounded())
        return switch (track, isUntilEnd) {
        case (.microphone, true) where start == 0: MeetingAudioStore.noMicrophoneAudio
        case (.microphone, true): String(localized: "No microphone audio was received after \(at) in the recording.", bundle: .module)
        case (.system, _): String(localized: "No app audio was received after \(at) in the recording.", bundle: .module)
        case (.microphone, false): String(localized: "The microphone cut out for about \(length) seconds in total, starting \(at) into the recording.", bundle: .module)
        }
    }

    /// `end` is where the source's audio ends and `stop` where the recording does. App audio that never came has a sentence of its own.
    static func untilEnd(_ track: MeetingTrack, end: Double, stop: Double) -> MeetingLoss? {
        stop - end >= shortestTold && (track == .microphone || end > 0) ? MeetingLoss(track: track, start: end, seconds: stop - end, isUntilEnd: true) : nil
    }
}
