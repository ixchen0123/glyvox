import Foundation

/// Word confidence from a speech engine's own token probabilities (AD-190).
///
/// Engines that expose a probability per token group their tokens into word
/// cues here, so Review before pasting can mark the words the engine was unsure
/// of. Each word's confidence is its least confident token. Probabilities are
/// not calibrated and differ between engines, so a word is marked `uncertain`
/// only against the threshold measured for that engine on real recordings
/// (eval/asr-confidence). An engine without a measured threshold reports its
/// confidences but marks nothing.
enum WordConfidence {
    /// A decoded token. `text` keeps its word-boundary marker ("▁" or a
    /// leading space); times are seconds from the start of the recording.
    struct Token: Sendable, Equatable {
        var text: String
        var start: Double
        var end: Double
        /// 0...1; nil when the engine reported no probability for this token.
        var probability: Double?
    }

    /// The thresholds measured in eval/asr-confidence/results (README there),
    /// keyed by engine ID. A word whose confidence is below its engine's value
    /// is uncertain. Chosen so that few correctly recognised words are marked.
    /// Each marks at most 2% of right words on eval/asr-confidence's real
    /// recordings: Parakeet catches 40-50% of the wrong ones on FLEURS
    /// English, WhisperKit 16% across English, Mandarin and code-switching.
    /// Other engines report confidence without a cut: they were not measured.
    static let thresholds: [String: Double] = [
        "fluidaudio:parakeet-v2": 0.8687,
        "fluidaudio:parakeet-v3": 0.7607,
        "sherpa-onnx:parakeet": 0.7052,
        "whisperkit:large-v3-v20240930_turbo": 0.2152,
        "qwen3-asr:aufklarer/Qwen3-ASR-1.7B-MLX-5bit": 0.6126,
    ]

    static func threshold(for engine: String) -> Double? { thresholds[engine] }

    /// Marks words below the engine's measured threshold.
    static func marked(_ cues: [Transcript.Cue], engine: String) -> [Transcript.Cue] {
        marked(cues, threshold: threshold(for: engine))
    }

    static func marked(_ cues: [Transcript.Cue], threshold: Double?) -> [Transcript.Cue] {
        guard let threshold else { return cues }
        return cues.map { cue in
            var cue = cue
            if let confidence = cue.confidence { cue.uncertain = confidence < threshold }
            return cue
        }
    }

    /// Groups sub-word tokens into words. A token beginning with "▁" or a space
    /// starts a word; Han, kana and the other unspaced scripts have no such
    /// marker, so each of their characters is a word. A punctuation-only token
    /// inside a word stays in it ("president's", "10:30") without counting
    /// toward its confidence; marks at a word's edges are trimmed.
    static func words(_ tokens: [Token]) -> [Transcript.Cue] {
        var words: [Transcript.Cue] = []
        var current: Transcript.Cue?
        var lowest: Double?
        func close() {
            guard var word = current else { return }
            // "Hello," marks the word, not its comma.
            word.text = word.text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            word.confidence = lowest
            if !word.text.isEmpty { words.append(word) }
            current = nil
            lowest = nil
        }
        func add(_ text: String, _ token: Token, startsWord: Bool, counts: Bool = true) {
            if startsWord { close() }
            if var word = current {
                word.text += text
                word.end = max(word.end, token.end)
                current = word
            } else {
                current = Transcript.Cue(text: text, start: token.start, end: token.end)
            }
            if counts, let probability = token.probability, probability.isFinite {
                lowest = min(lowest ?? 1, max(0, min(1, probability)))
            }
        }
        for token in tokens {
            var text = token.text
            var boundary = false
            while let first = text.first, first == "▁" || first == " " {
                boundary = true
                text.removeFirst()
            }
            if text.isEmpty {
                if boundary { close() }
                continue
            }
            if Self.isSpecial(text) {
                close()
                continue
            }
            if text.unicodeScalars.allSatisfy(Self.isPunctuation) {
                if boundary || current == nil { close() } else { add(text, token, startsWord: false, counts: false) }
                continue
            }
            if text.unicodeScalars.contains(where: AudioChunker.isUnspacedScript) {
                // Split mixed tokens ("你好" or "AI模型") into unspaced characters
                // and the spaced runs between them.
                var run = ""
                var runStartsWord = boundary
                for character in text {
                    let unspaced = character.unicodeScalars.contains(where: AudioChunker.isUnspacedScript)
                    if unspaced || character.unicodeScalars.allSatisfy(Self.isPunctuation) {
                        if !run.isEmpty { add(run, token, startsWord: runStartsWord) }
                        run = ""
                        runStartsWord = true
                        if unspaced, !character.unicodeScalars.allSatisfy(Self.isPunctuation) {
                            add(String(character), token, startsWord: true)
                        } else {
                            close()
                        }
                    } else {
                        run.append(character)
                    }
                }
                if !run.isEmpty { add(run, token, startsWord: runStartsWord) }
                if text.last.map({ $0.unicodeScalars.contains(where: AudioChunker.isUnspacedScript) }) == true { close() }
                continue
            }
            let previousUnspaced = current.map { $0.text.unicodeScalars.contains(where: AudioChunker.isUnspacedScript) } ?? false
            add(text, token, startsWord: boundary || current == nil || previousUnspaced)
        }
        close()
        return words
    }

    /// Cues for engines that report whole words, each with its own
    /// probability: every entry starts a word (unspaced scripts still split
    /// into characters, which keep the word's probability).
    static func spokenWords(_ entries: [Token]) -> [Transcript.Cue] {
        words(entries.map { entry in
            var entry = entry
            entry.text = " " + entry.text
            return entry
        })
    }

    /// Decoder control tokens such as `<|en|>`, `<unk>` or `<blank>`.
    static func isSpecial(_ text: String) -> Bool {
        (text.hasPrefix("<") && text.hasSuffix(">")) || (text.hasPrefix("[") && text.hasSuffix("]") && text.count > 2)
    }

    static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar)
            || CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// A provider's word list, decoded so that an entry or a list the app does
    /// not understand is skipped instead of failing the transcript it came with.
    struct Lenient<Element: Decodable>: Decodable {
        var items: [Element] = []

        init(from decoder: any Decoder) {
            guard var list = try? decoder.unkeyedContainer() else { return }
            while !list.isAtEnd {
                if let item = try? list.decode(Element.self) {
                    items.append(item)
                } else if (try? list.decode(Skipped.self)) == nil {
                    return
                }
            }
        }

        private struct Skipped: Decodable {
            init(from decoder: any Decoder) {}
        }
    }
}
