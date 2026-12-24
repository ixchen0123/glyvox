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

        /// What opened the microphone, when it was not the Glyvox keyboard.
        enum Source: String, Codable, Hashable {
            /// A dictation in Glyvox itself: its text goes to no other app's field.
            case app
            /// A long recording on the Transcribe page.
            case transcribe
        }

        /// What the activity may say. Glyvox renews it while it runs, so one that is out of
        /// date belongs to an app that was closed, and nothing in it may look open (AD-352).
        enum Situation: Hashable {
            case ready, keptRecording
            case listening, listeningInApp, listeningUntilLimit
            case writing, writingInApp
            case recording
            /// Glyvox was closed: nothing is listening any more.
            case closed
            /// Glyvox was closed during a long recording, which its next launch saves.
            case interrupted

            /// Whether the running time or the time left is still true.
            var showsTime: Bool { self != .closed && self != .interrupted }
            var needsAttention: Bool { self == .keptRecording || self == .interrupted }
            var isListening: Bool {
                switch self {
                case .listening, .listeningInApp, .listeningUntilLimit, .recording: true
                default: false
                }
            }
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
        /// nil is the Glyvox keyboard, as in an activity from before AD-352.
        var source: Source?

        /// Standby is the only phase that mentions the kept recording: recording
        /// and processing show the dictation in progress.
        var showsKeptRecording: Bool { phase == .ready && keepsRecording == true }

        func situation(isStale: Bool) -> Situation {
            guard !isStale else { return source == .transcribe ? .interrupted : .closed }
            switch phase {
            case .ready: return showsKeptRecording ? .keptRecording : .ready
            case .recording:
                if source == .transcribe { return .recording }
                if stopsAt != nil { return .listeningUntilLimit }
                return source == .app ? .listeningInApp : .listening
            case .processing: return source == .app ? .writingInApp : .writing
            }
        }
    }
}
