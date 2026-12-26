import Foundation
import Synchronization

/// How long a cloud service gets for a recording (AD-415). A limit that ignores the length ends
/// the transcription of a long recording that is only slow to upload. The provider may charge for
/// it all the same, and trying again uploads everything a second time.
enum CloudSpeechTime {
    /// Seconds allowed for each recorded second. 16 kHz PCM16 is 256 kbit a second, so a
    /// connection that uploads 1 Mbit/s needs 0.26 (0.34 as OpenRouter's base64). The rest leaves
    /// the provider time to transcribe several times faster than speech.
    ///
    /// Ten minutes, the longest dictation and the longest section of a transcript, get 270
    /// seconds. With the longest wait for live text (`CloudLiveTranscript.longestExtraSeconds`)
    /// that stays within the 300 seconds other work allows for processing a dictation, and far
    /// within `MediaJobRunner.sectionTimeout`.
    static let secondsPerRecordedSecond = 0.45

    /// The limit for one transcription, from upload to text. `minimum` is the provider's own
    /// limit, which short recordings keep.
    static func limit(atLeast minimum: TimeInterval, sampleCount: Int) -> TimeInterval {
        max(minimum, allowance(sampleCount: sampleCount))
    }

    static func allowance(sampleCount: Int) -> TimeInterval {
        Double(max(0, sampleCount)) / 16_000 * secondsPerRecordedSecond
    }
}

/// Notes when the whole body of a request has been handed to the network. Redirects still reach
/// the session's own delegate, since a task's delegate only takes the calls it implements.
final class UploadWatch: NSObject, URLSessionTaskDelegate, Sendable {
    private let state = Mutex(false)
    private let onComplete: @Sendable () -> Void
    var isComplete: Bool { state.withLock { $0 } }

    init(onComplete: @escaping @Sendable () -> Void = {}) { self.onComplete = onComplete }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0, totalBytesSent >= totalBytesExpectedToSend else { return }
        state.withLock { $0 = true }
        onComplete()
    }
}
