import Foundation

/// A cleanup that lost most of the speech (AD-385): the model wrote a sentence about it, stopped
/// after the first one, or did what the speaker asked for instead of writing it down.
///
/// Cleanup may also shorten a lot and be right, so whatever could be right passes: repeated
/// sentences and numbers do not count as lost, and neither does anything before words that end
/// the dictation and are still there, since "forget all that, just write…" takes back the rest.
extension RefinementFidelity {
    /// Shorter speech can be nothing but a correction and its replacement.
    static let shortestOmission = 15
    static let keptShare = 0.4
    /// How much of the end is compared, in words or Chinese and Japanese characters.
    static let endingLength = 12

    static func omitsMost(of transcript: String, in output: String) -> Bool {
        let heard = pieces(transcript)
        guard heard.count >= shortestOmission,
              Double(pairs(pieces(output)).count) < keptShare * Double(pairs(heard).count) else { return false }
        // The recogniser and the refinement may write different Chinese scripts.
        let kept = Set(pieces(simplified(output))), ending = Set(pieces(simplified(transcript)).suffix(endingLength))
        return Double(kept.intersection(ending).count) < keptShare * Double(max(1, min(kept.count, ending.count)))
    }

    /// Words the speech does not hold that often, as a share of the speech. In 6,002 answers the right ones
    /// reached 19 percent from 30 words on, and the list that started this 85.
    static let repeatedShare = 0.25
    /// Phrases of four words that stand in the answer more often than in the speech, each counted once. The right
    /// answers reached 3, that list 409.
    static let repeatedPhrases = 30

    /// The opposite (AD-448): the speech, and under it a list that says much of it again. Either sign alone may be
    /// right: what was said twice loses its fillers in both places, which makes new phrases but no more words, and
    /// a list may open every line with the same words, which makes more words but few different phrases.
    static func repeatsSpeech(_ transcript: String, in output: String) -> Bool {
        let heard = pieces(simplified(transcript)), written = pieces(simplified(output))
        let said = counts(heard)
        let more = counts(written).reduce(0) { $0 + max(0, $1.value - said[$1.key, default: 0]) }
        guard Double(more) >= repeatedShare * Double(heard.count) else { return false }
        let saidPhrases = counts(phrases(of: heard))
        return counts(phrases(of: written)).filter { $0.value > max(1, saidPhrases[$0.key, default: 0]) }.count >= repeatedPhrases
    }

    /// How much of the speech still stands in the answer, in words or Chinese and Japanese characters.
    static func shareKept(of transcript: String, in output: String) -> Double {
        let said = counts(pieces(simplified(transcript))), written = counts(pieces(simplified(output)))
        let kept = said.reduce(0) { $0 + min($1.value, written[$1.key, default: 0]) }
        return Double(kept) / Double(max(1, said.values.reduce(0, +)))
    }

    private static func counts(_ words: [String]) -> [String: Int] { words.reduce(into: [:]) { $0[$1, default: 0] += 1 } }

    private static func phrases(of pieces: [String]) -> [String] {
        pieces.count < 4 ? [] : (0...(pieces.count - 4)).map { pieces[$0..<($0 + 4)].joined(separator: "\u{1F}") }
    }

    private static func simplified(_ text: String) -> String { ChineseScriptConverter.convert(text, to: .simplified) }

    /// Each piece with the one before it, each pair once: a sentence said three times is as long as
    /// one said once, and text that repeats nothing is as long as its pieces.
    private static func pairs(_ pieces: [String]) -> Set<String> {
        Set(zip([""] + pieces, pieces).map { $0 + "\u{1F}" + $1 })
    }

    /// `tokens` for measuring length. Digits count one each, as "zero nine one two" becomes 0912;
    /// letters spelled one by one are one word; and scripts without spaces count letters, since a
    /// recogniser may put spaces between their words.
    static func pieces(_ text: String) -> [String] {
        var result: [String] = [], spells = false
        for token in tokens(text) {
            let scalars = token.unicodeScalars
            if scalars.contains(where: { $0.properties.numericType != nil || WritingScript.isUnspacedSoutheastAsian($0) }) {
                result += scalars.map(String.init)
                spells = false
            } else if scalars.count == 1, !scalars.contains(where: isCJK) {
                if spells, let word = result.popLast() { result.append(word + token) } else { result.append(token) }
                spells = true
            } else {
                result.append(token)
                spells = false
            }
        }
        return result
    }
}

extension RefineRequest {
    /// Clean's instructions, then what it said before 0.3.0. A saved profile keeps the text it was
    /// saved with, so an unedited Clean may still have the older one.
    private static let cleanInstructions = RefinementProfile.defaults.filter { $0.id == RefinementProfile.cleanID }.map(\.instructions) + [
        "Keep the speaker's wording and length. Do not condense or rephrase beyond what the cleanup rules require.",
    ]

    /// Nothing the person wrote asks for anything but cleanup, so most of the speech must come back.
    /// Concise, Summary and every edited instruction, rule or language note may ask for less.
    var keepsLength: Bool {
        func same(_ text: String, _ other: String) -> Bool {
            text.trimmingCharacters(in: .whitespacesAndNewlines) == other.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return same(profile.task, "") && !context.hasSelection
            && Self.cleanInstructions.contains { same(profile.instructions, $0) }
            && (same(baseRules, "") || same(baseRules, PromptBuilder.defaultBaseRules))
            && PromptBuilder.languageNotes(for: speechLanguages, overrides: languageNoteOverrides)
                == PromptBuilder.languageNotes(for: speechLanguages)
    }
}
