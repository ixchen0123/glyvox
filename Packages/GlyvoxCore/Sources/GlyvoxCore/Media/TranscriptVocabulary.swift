/// Vocabulary as one run of a timed transcription reads it (AD-394). Every window rebuilds all
/// turns, so the answer for a turn that did not change is kept. The new ones go through Vocabulary
/// together: preparing a long one takes longer than a turn does (AD-482).
struct TranscriptVocabulary {
    private struct Turn: Hashable {
        var text: String
        var script: ChineseScript?
    }

    /// Between turns. It is no part of a word and ends every character, so nothing matches across it.
    private static let mark: Character = "\0"

    private let entries: [DictionaryEntry]
    /// Spellings that can keep their characters in the other Chinese script, by their first two characters.
    private let terms: [String: [String]]
    private let hasMark: Bool
    private var known: [Turn: String] = [:]

    init(_ entries: [DictionaryEntry] = []) {
        self.entries = entries
        terms = Dictionary(grouping: DictionaryPostProcessor.vocabulary(entries).filter { $0.count > 1 && ChineseScriptConverter.containsHan($0) }) {
            $0.prefix(2).map { $0.lowercased() }.joined()
        }
        hasMark = entries.contains { entry in ([entry.term] + entry.aliases).contains { $0.contains(Self.mark) } }
    }

    /// The turns in `script`, nil leaving them as recognized, and then Vocabulary, as dictation does.
    mutating func apply(to texts: [String], script: ChineseScript?) -> [String] {
        let turns = texts.map { Turn(text: $0, script: script) }
        var seen = Set<Turn>()
        let new = turns.filter { known[$0] == nil && seen.insert($0).inserted }
        if !new.isEmpty {
            let written = new.map { turn in
                script.map { ChineseScriptConverter.written(turn.text, in: $0, keeping: terms(in: turn.text)) } ?? turn.text
            }
            for (turn, result) in zip(new, replaced(in: written)) { known[turn] = result }
        }
        return turns.map { known[$0] ?? $0.text }
    }

    private func replaced(in texts: [String]) -> [String] {
        guard !entries.isEmpty else { return texts }
        guard !hasMark, !texts.contains(where: { $0.contains(Self.mark) }) else {
            return texts.map { DictionaryPostProcessor.apply($0, entries: entries) }
        }
        return DictionaryPostProcessor.apply(texts.joined(separator: String(Self.mark)), entries: entries)
            .split(separator: Self.mark, omittingEmptySubsequences: false).map(String.init)
    }

    /// The terms that may be in the text, which is still searched for them.
    private func terms(in text: String) -> [String] {
        guard !terms.isEmpty else { return [] }
        let characters = text.map { $0.lowercased() }
        return Set(zip(characters, characters.dropFirst()).map { $0 + $1 }).flatMap { terms[$0] ?? [] }
    }
}
