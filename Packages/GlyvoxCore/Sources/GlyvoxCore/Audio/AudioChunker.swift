import Foundation

/// Splits long recordings at silences so engines with a short context window
/// (Qwen3-ASR) never see more than `maxSeconds` at once. Cuts are placed at
/// the quietest point inside the last few seconds of a window so words are
/// not split in the middle (`quietestPoint`).
public enum AudioChunker {
    /// The shortest last window `split` leaves by default.
    public static let minimumTailSeconds: Double = 3

    public struct Chunk: Sendable {
        public let samples: [Float]
        public let startSeconds: Double
    }

    /// Windows never exceed `maxSeconds`. When the audio after a full window
    /// would be shorter than `minTailSeconds`, the cut moves earlier instead, so
    /// the last window keeps at least that much audio: a lone ~0.06 s tail made
    /// Parakeet Japanese decode noise (AD-083 ja-2000, 15.06 s at a 15 s cap).
    /// Every sample is kept exactly once, in order.
    public static func split(
        _ samples: [Float],
        sampleRate: Int = 16_000,
        maxSeconds: Double = 25,
        searchWindowSeconds: Double = 6,
        minTailSeconds: Double = minimumTailSeconds
    ) -> [Chunk] {
        let maxLen = Int(maxSeconds * Double(sampleRate))
        guard samples.count > maxLen else { return [Chunk(samples: samples, startSeconds: 0)] }

        let frame = sampleRate / 50
        let searchLen = Int(searchWindowSeconds * Double(sampleRate))
        // A minimum longer than half a window could not be honoured on both sides.
        let minTail = min(Int(max(0, minTailSeconds) * Double(sampleRate)), maxLen / 2)
        var chunks: [Chunk] = []
        var start = 0
        while start < samples.count {
            let remaining = samples.count - start
            if remaining <= maxLen {
                chunks.append(Chunk(samples: Array(samples[start...]), startSeconds: Double(start) / Double(sampleRate)))
                break
            }
            // Latest allowed cut: a full window, or earlier so the rest keeps minTail.
            let windowEnd = start + min(maxLen, remaining - minTail)
            let searchStart = min(windowEnd, max(start + frame, windowEnd - searchLen))
            let bestCut = quietestPoint(samples, in: searchStart..<windowEnd, frame: frame) ?? windowEnd
            chunks.append(Chunk(samples: Array(samples[start..<bestCut]), startSeconds: Double(start) / Double(sampleRate)))
            start = bestCut
        }
        return chunks
    }

    /// Decodes each chunk in order and joins the non-empty texts. For engines
    /// that only take whole utterances of limited length.
    public static func transcribe(_ samples: [Float], maxSeconds: Double, decode: ([Float]) throws -> String) throws -> String {
        try Task.checkCancellation()
        var parts: [String] = []
        var decoded = 0
        DecodeProgress.report?(0)
        for chunk in split(samples, maxSeconds: maxSeconds) {
            try Task.checkCancellation()
            let text = try decode(chunk.samples).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            if !text.isEmpty { parts.append(text) }
            decoded += chunk.samples.count
            DecodeProgress.report?(Double(decoded) / Double(max(1, samples.count)))
        }
        return TranscriptJoin.join(parts)
    }

    /// Async engines decode bounded windows sequentially. A failed or cancelled
    /// window must not return the successfully decoded prefix as a full transcript.
    /// Runs on the caller's actor, so an engine actor can decode with its own
    /// non-Sendable model state without sending the closure elsewhere.
    nonisolated(nonsending) public static func transcribeAsync(
        _ samples: [Float], maxSeconds: Double,
        decode: ([Float]) async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        let chunks = split(samples, maxSeconds: maxSeconds)
        var parts: [String] = []
        var decoded = 0
        DecodeProgress.report?(0)
        for chunk in chunks {
            try Task.checkCancellation()
            let text = try await decode(chunk.samples).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            if !text.isEmpty { parts.append(text) }
            decoded += chunk.samples.count
            DecodeProgress.report?(Double(decoded) / Double(max(1, samples.count)))
        }
        return TranscriptJoin.join(parts)
    }

    /// The middle of the 20 ms frame with the quietest surroundings. Frames up to 0.1 s away
    /// count too, less the farther they are: a single frame is just as silent inside a word (the
    /// stop in 三つ, the t in "better") as between two sentences, and cutting there lost the word
    /// (AD-307, `eval/chunk-joins`). The surroundings stay inside the range: a pause just outside
    /// it would draw the cut to the edge, into the word beside that pause.
    static func quietestPoint(_ samples: [Float], in range: Range<Int>, frame: Int = 320) -> Int? {
        let energies = stride(from: range.lowerBound, through: range.upperBound - frame, by: frame).map { start in
            samples[start..<(start + frame)].reduce(Float(0)) { $0 + $1 * $1 }
        }
        guard !energies.isEmpty else { return nil }
        let reach = min(5, (energies.count - 1) / 2)
        var best = reach
        var least = Float.greatestFiniteMagnitude
        for index in reach..<(energies.count - reach) {
            let sum = (-reach...reach).reduce(Float(0)) { $0 + energies[index + $1] * Float(reach + 1 - abs($1)) }
            if sum < least { least = sum; best = index }
        }
        return range.lowerBound + best * frame + frame / 2
    }

    /// Han ideographs, kana and the CJK punctuation and full-width forms written
    /// with them, and Thai, Lao, Khmer and Myanmar, which also use no spaces.
    static func isUnspacedScript(_ scalar: Unicode.Scalar) -> Bool {
        if WritingScript.isUnspacedSoutheastAsian(scalar) { return true }
        switch scalar.value {
        case 0x3000...0x303F,   // CJK symbols and punctuation (。、「」)
             0x3040...0x30FF,   // Hiragana, Katakana
             0x31F0...0x31FF,   // Katakana phonetic extensions
             0x3400...0x4DBF,   // CJK extension A
             0x4E00...0x9FFF,   // CJK unified ideographs
             0xF900...0xFAFF,   // CJK compatibility ideographs
             0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF5B...0xFF65, // full-width punctuation, half-width katakana marks
             0xFF66...0xFF9F,   // half-width katakana
             0x20000...0x3134F: // CJK extensions B–H
            return true
        default:
            return false
        }
    }
}
