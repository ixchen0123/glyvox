import Foundation

/// One native decode, copied out of its session.
struct GGUFDecode: Sendable {
    /// Why the decoder stopped. Both early ends leave speech after the stop undecoded.
    enum End: Sendable, Equatable {
        case complete
        /// The output cap ran out, in practice while repeating one phrase.
        case truncated
        /// The engine noticed the loop itself and already kept one copy.
        case repetition
    }

    var text: String
    var language: String?
    var tokens: [WordConfidence.Token] = []
    var end = End.complete
}

/// Decodes a recording window by window and recovers a window whose decoder
/// got stuck repeating itself (AD-254). Decoding the same audio again gives the
/// same loop, so the window is halved at a quiet point until each part ends
/// normally. Runs inside one transcription, with the same model and language,
/// so dictation, Transcribe and retries behave alike.
enum GGUFRecovery {
    /// Parts at least this long are halved. The cut falls in the middle third,
    /// so no part gets shorter than a third of this.
    static let splitSeconds = 6.0
    /// The most extra decoding one transcription may spend on recovery. One
    /// 25-second window of a single repeated phrase took up to 9 s on an M4 Pro.
    static let extraSeconds = 30.0

    struct Output: Sendable {
        var text = ""
        var language: String?
        var tokens: [WordConfidence.Token] = []
        /// Decodes beyond one per window, and the time they took.
        var extraDecodes = 0
        var spentSeconds = 0.0
        /// A short part kept one copy of a phrase the decoder never stopped repeating.
        var trimmedLoop = false
    }

    static var incomplete: TranscriberError {
        .providerFailure(String(localized: "Local speech model", bundle: .module),
                         String(localized: "The model didn’t finish transcribing this recording. Choose another model in Models, then retry.", bundle: .module))
    }

    nonisolated(nonsending) static func transcribe(
        _ samples: [Float], windowSeconds: Double, extraSeconds: Double = Self.extraSeconds,
        now: () -> Double = { ProcessInfo.processInfo.systemUptime },
        decode: ([Float]) async throws -> GGUFDecode
    ) async throws -> Output {
        var output = Output()
        var offset = 0
        let text = try await AudioChunker.transcribeAsync(samples, maxSeconds: windowSeconds) { window in
            var parts: [String] = []
            // Last in, first out: the earlier half is always decoded first.
            var pending = [(samples: window, start: offset, isExtra: false)]
            offset += window.count
            while let part = pending.popLast() {
                try Task.checkCancellation()
                // Exact digital silence has no speech. Do not invent text on it.
                guard part.samples.contains(where: { $0 != 0 }) else { continue }
                // Half a transcript must not pass for a whole one: out of time is a
                // failure that keeps the recording, not a shorter result.
                if part.isExtra, output.spentSeconds >= extraSeconds { throw incomplete }
                let began = now()
                var result = try await decode(part.samples)
                try Task.checkCancellation()
                if part.isExtra {
                    output.extraDecodes += 1
                    output.spentSeconds += now() - began
                }
                if result.end != .complete {
                    if Double(part.samples.count) >= splitSeconds * 16_000 {
                        let cut = quietestMiddle(part.samples)
                        pending.append((Array(part.samples[cut...]), part.start + cut, true))
                        pending.append((Array(part.samples[..<cut]), part.start, true))
                        continue
                    }
                    guard let kept = textBeforeLoop(result) else { throw incomplete }
                    result.text = kept
                    // Their times and confidence describe the repeats as well.
                    result.tokens = []
                    output.trimmedLoop = true
                }
                if output.language == nil { output.language = result.language }
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                parts.append(text)
                let start = Double(part.start) / 16_000
                output.tokens += result.tokens.map { token in
                    var token = token
                    token.start += start
                    token.end += start
                    return token
                }
            }
            return AudioChunker.join(parts)
        }
        output.text = text
        return output
    }

    /// The middle of the quietest 20 ms frame in the middle third.
    static func quietestMiddle(_ samples: [Float]) -> Int {
        let frame = 320
        var best = samples.count / 2
        var bestEnergy = Float.greatestFiniteMagnitude
        var start = samples.count / 3
        while start + frame <= samples.count * 2 / 3 {
            var energy: Float = 0
            for index in start..<(start + frame) { energy += samples[index] * samples[index] }
            if energy < bestEnergy { bestEnergy = energy; best = start + frame / 2 }
            start += frame
        }
        return best
    }

    /// What a part too short to halve said, with its loop cut to one copy.
    /// Nil unless the decoder was still repeating itself when it ran out:
    /// other runaway text is not something the speaker said.
    static func textBeforeLoop(_ result: GGUFDecode) -> String? {
        if result.end == .repetition {
            let text = TranscriptRepetition.trimmed(result.text) ?? result.text
            return TranscriptRepetition.units(text).isEmpty ? nil : text
        }
        let units = TranscriptRepetition.units(result.text)
        guard let loop = TranscriptRepetition.loop(in: units) else { return nil }
        // Only the last copy, cut short by the cap, or a further loop may follow.
        // Anything longer is speech that dropping would lose.
        let rest = String(result.text[units[loop.remove.upperBound - 1].range.upperBound...])
        guard TranscriptRepetition.units(TranscriptRepetition.trimmed(rest) ?? rest).count <= loop.period else { return nil }
        let text = String(result.text[..<units[loop.remove.lowerBound - 1].range.upperBound])
        return TranscriptRepetition.trimmed(text) ?? text
    }
}
