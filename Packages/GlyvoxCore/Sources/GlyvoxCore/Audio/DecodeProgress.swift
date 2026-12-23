import Foundation

/// How far one transcription has come, for a caller that shows it (Transcribe).
/// The caller binds `report` around the transcription; engines decode inside its
/// tasks, so none of them passes anything on. Unbound, as in dictation, nothing happens.
enum DecodeProgress {
    /// Gets the share of the samples already decoded, 0...1: 0 as decoding starts,
    /// after the model has loaded, then once after each finished window. A second
    /// decode of the same samples (`LocalASROutputGuard`) starts over at 0.
    @TaskLocal static var report: (@Sendable (Double) -> Void)?
}
