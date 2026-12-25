import Foundation
import os

/// How long Glyvox waits for Apple Speech, which may never answer and may ignore cancellation
/// (AD-407). The limits only end a wait that would otherwise never end, so they are many times
/// what any recording needs, and they grow with it. `OperationDeadline` lets go at once; a late
/// answer is dropped.
enum AppleSpeechDeadline {
    static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "apple-speech")

    /// Finishing live text after release. Missing it only costs a second transcription.
    static func finishing(recordedSeconds: Double) -> TimeInterval { 10 + 0.1 * max(0, recordedSeconds) }

    /// A whole transcription: room for a Mac that needs as long as the recording itself. It stays
    /// below the limits Transcribe sets for a section and a window (`MediaJobRunner`).
    static func transcribing(recordedSeconds: Double) -> TimeInterval { 60 + max(0, recordedSeconds) }

    /// Asking whether the language is installed.
    static let readiness: TimeInterval = 10

    /// Time asleep does not count: a Mac that slept during a transcription goes on with it.
    static let sleep: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0), clock: .suspending)
    }
}
