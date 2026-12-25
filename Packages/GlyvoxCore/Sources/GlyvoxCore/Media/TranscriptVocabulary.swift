/// Vocabulary as one run of a timed transcription reads it (AD-394). Every window rebuilds all
/// turns, so the answer for a turn that did not change is kept.
struct TranscriptVocabulary {
    private struct Turn: Hashable {
        var text: String
        var script: ChineseScript?
    }

    private let entries: [DictionaryEntry]
    private let terms: [String]
    private var known: [Turn: String] = [:]

    init(_ entries: [DictionaryEntry] = []) {
        self.entries = entries
        terms = DictionaryPostProcessor.vocabulary(entries)
    }

    /// The turn in `script`, nil leaving it as recognized, and then Vocabulary, as dictation does.
    mutating func apply(to text: String, script: ChineseScript?) -> String {
        let turn = Turn(text: text, script: script)
        if let result = known[turn] { return result }
        let written = script.map { ChineseScriptConverter.written(text, in: $0, keeping: terms) } ?? text
        let result = entries.isEmpty ? written : DictionaryPostProcessor.apply(written, entries: entries)
        known[turn] = result
        return result
    }
}
