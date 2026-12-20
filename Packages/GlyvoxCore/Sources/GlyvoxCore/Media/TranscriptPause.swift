import Accelerate
import Foundation

/// A quiet stretch in recorded speech, in recording time.
public struct TranscriptPause: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }

    static let minimumSeconds = 0.2

    /// Pauses of at least 0.2 s in one decoded window. The level that counts as
    /// quiet follows the window's own noise floor and speech level, so a fan or a
    /// distant voice does not hide them. A window that is equally loud throughout
    /// has none.
    static func find(in samples: [Float], offset: Double, sampleRate: Int = 16_000) -> [TranscriptPause] {
        let hop = sampleRate / 100
        let count = hop > 0 ? samples.count / hop : 0
        guard Double(count) / 100 >= minimumSeconds else { return [] }
        let levels: [Float] = samples.withUnsafeBufferPointer { buffer in
            (0..<count).map { frame in
                // 20 ms around every 10 ms step.
                let start = frame * hop, length = min(hop * 2, samples.count - start)
                var rms: Float = 0
                vDSP_rmsqv(buffer.baseAddress! + start, 1, &rms, vDSP_Length(length))
                return 20 * log10(max(rms, 0.00001))
            }
        }
        let sorted = levels.sorted()
        let floor = sorted[count / 20], speech = sorted[min(count - 1, count * 9 / 10)]
        // The quiet-room level the recognizers use, about -50 dBFS.
        let room = 20 * log10(SpeechVocabulary.silenceRMS)
        let threshold = min(speech - 15, max(room, floor + (speech - floor) * 0.25))

        var pauses: [(start: Int, end: Int)] = []
        var quiet: Int?
        for frame in 0...count {
            if frame < count, levels[frame] < threshold { quiet = quiet ?? frame; continue }
            guard let start = quiet else { continue }
            quiet = nil
            // A click of up to 30 ms does not end a pause.
            if let last = pauses.last, start - last.end <= 3, last.end - last.start >= 8 { pauses[pauses.count - 1].end = frame }
            else { pauses.append((start, frame)) }
        }
        let end = Double(samples.count) / Double(sampleRate)
        return pauses.compactMap { pause in
            let start = Double(pause.start) / 100
            let stop = pause.end == count ? end : Double(pause.end) / 100
            return stop - start >= minimumSeconds - 0.001 ? .init(start: offset + start, end: offset + stop) : nil
        }
    }
}
