import Foundation
import os

/// GPT-4o Transcribe and GPT-4o Mini Transcribe write at most 2,000 tokens per
/// request and return a cut-off transcript as if it were complete (AD-267).
/// Longer recordings go out in parts, and an answer close to the limit is never
/// taken as the whole text. Other models keep one request; their token use is
/// logged, as numbers only, to show whether they have a limit too.
enum CloudOutputCap {
    /// Fast Mandarin (400 characters a minute, about 1.1 tokens each) needs
    /// 1,760 tokens for four minutes; five minutes would pass the limit.
    static let maxPartSeconds: Double = 240
    /// Below the documented 2,000, so an answer that ends just short is caught.
    static let incompleteTokens = 1_900
    /// Parts shorter than this are not halved again. Four minutes becomes two
    /// parts, then four of about a minute, which no speech fills with 1,900 tokens.
    static let shortestDivisibleSeconds: Double = 90
    /// Each cut falls at the quietest point within this distance of an even division.
    private static let cutToleranceSeconds: Double = 3

    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "cloud-speech")

    /// The provider answered at its output limit even for a short part.
    struct IncompleteTranscript: LocalizedError {
        var errorDescription: String? {
            String(localized: "The speech provider returned only part of the text. Try again or choose another model in Models.",
                   bundle: .module)
        }
    }

    /// Token use from a transcription reply. Never fails to decode: usage is
    /// extra information, and the transcript it came with must survive.
    struct Usage: Decodable, Sendable {
        let outputTokens: Int?

        private enum CodingKeys: String, CodingKey { case outputTokens = "output_tokens" }

        init(from decoder: any Decoder) {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            outputTokens = try? container?.decodeIfPresent(Int.self, forKey: .outputTokens)
        }
    }

    /// One request's answer, with word times relative to its own audio.
    struct Part: Sendable {
        var text: String
        var language: String?
        var cues: [Transcript.Cue] = []
        var usage: Usage?
    }

    /// OpenAI's own ID, OpenRouter's `openai/` ID, or a dated snapshot of either.
    static func applies(to model: String) -> Bool {
        let name = model.hasPrefix("openai/") ? String(model.dropFirst("openai/".count)) : model
        return ["gpt-4o-transcribe", "gpt-4o-mini-transcribe"].contains { name == $0 || name.hasPrefix($0 + "-20") }
    }

    /// Parts are sent at the same time and joined in the recording's order. A
    /// failed, incomplete or cancelled part fails the whole recording. A
    /// cancelled request always ends as `CancellationError`, not URLSession's own error.
    static func transcribe(_ samples: [Float], model: String,
                           send: @escaping @Sendable ([Float]) async throws -> Part) async throws -> Part {
        do {
            guard applies(to: model) else {
                let part = try await send(samples)
                record(part, samples: samples, model: model)
                return part
            }
            return try await joined(divide(samples, into: partCount(samples)), model: model, send: send)
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    private static func partCount(_ samples: [Float]) -> Int {
        let length = seconds(samples)
        // Leaves room for the cut tolerance, so no part exceeds the maximum.
        return length <= maxPartSeconds ? 1
            : Int((length / (maxPartSeconds - 2 * cutToleranceSeconds)).rounded(.up))
    }

    private static func joined(_ pieces: [[Float]], model: String,
                               send: @escaping @Sendable ([Float]) async throws -> Part) async throws -> Part {
        if pieces.count == 1 { return try await complete(pieces[0], model: model, send: send) }
        let parts = try await withThrowingTaskGroup(of: (Int, Part).self) { group in
            // Callers send at most ten minutes, so this is a handful of requests.
            for (index, piece) in pieces.enumerated() {
                group.addTask {
                    // On its own, a part nobody spoke in invites invented
                    // subtitle lines (AD-143). Dictation checks whole recordings.
                    if AudioActivity.isSilent(piece) { return (index, Part(text: "")) }
                    return (index, try await complete(piece, model: model, send: send))
                }
            }
            var parts: [Int: Part] = [:]
            // The first error leaves the group, which cancels the other parts.
            do {
                for try await (index, part) in group { parts[index] = part }
            } catch {
                // The provider answered for the other parts, so they were uploaded.
                throw parts.values.contains { !$0.text.isEmpty } ? TranscriberError.afterUpload(error) : error
            }
            return parts
        }
        try Task.checkCancellation()

        var result = Part(text: "")
        var texts: [String] = []
        var offset = 0.0
        for (index, piece) in pieces.enumerated() {
            guard let part = parts[index] else { throw TranscriberError.invalidResponse }
            if !part.text.isEmpty { texts.append(part.text) }
            result.language = result.language ?? part.language
            result.cues += part.cues.map { cue in
                var cue = cue
                cue.start += offset
                cue.end += offset
                return cue
            }
            offset += seconds(piece)
        }
        result.text = TranscriptJoin.join(texts)
        return result
    }

    private static func complete(_ samples: [Float], model: String,
                                 send: @escaping @Sendable ([Float]) async throws -> Part) async throws -> Part {
        let part = try await send(samples)
        record(part, samples: samples, model: model)
        // Without a token count there is nothing to judge; the part length alone protects it.
        guard let tokens = part.usage?.outputTokens, tokens >= incompleteTokens else { return part }
        guard seconds(samples) >= shortestDivisibleSeconds else { throw IncompleteTranscript() }
        do {
            return try await joined(divide(samples, into: 2), model: model, send: send)
        } catch {
            // The provider already answered for this audio once.
            throw TranscriberError.afterUpload(error)
        }
    }

    /// Even parts rather than full windows and a remainder: a few seconds left
    /// over at the end transcribe badly on their own.
    private static func divide(_ samples: [Float], into count: Int) -> [[Float]] {
        guard count > 1 else { return [samples] }
        let first = AudioChunker.split(samples, maxSeconds: seconds(samples) / Double(count) + cutToleranceSeconds,
                                       searchWindowSeconds: 2 * cutToleranceSeconds)[0].samples
        return [first] + divide(Array(samples[first.count...]), into: count - 1)
    }

    private static func seconds(_ samples: [Float]) -> Double { Double(samples.count) / 16_000 }

    private static func record(_ part: Part, samples: [Float], model: String) {
        guard let tokens = part.usage?.outputTokens else { return }
        let length = Int(seconds(samples))
        log.info("speech usage model=\(model, privacy: .public) seconds=\(length, privacy: .public) outputTokens=\(tokens, privacy: .public)")
    }
}
