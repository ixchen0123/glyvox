import ActivityKit
import Foundation

/// The Live Activity that shows, on the Lock Screen and in the Dynamic Island,
/// that Glyvox's microphone session is open.
struct DictationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            /// The input waits in standby for the keyboard.
            case ready
            case recording
            case processing
        }

        var phase: Phase
        var endsAt: Date?
        var recordingStartedAt: Date?
        /// True while a recording that gave no text waits in the app (AD-262).
        /// Optional, so an activity started by an earlier version still reads.
        var keepsRecording: Bool?
        /// When the recording stops by itself, set once its countdown runs (AD-265).
        /// Optional for the same reason.
        var stopsAt: Date?

        /// Standby is the only phase that mentions the kept recording: recording
        /// and processing show the dictation in progress.
        var showsKeptRecording: Bool { phase == .ready && keepsRecording == true }
    }
}
