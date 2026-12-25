/// Vocabulary as one run of a timed transcription reads it (AD-394). Every window rebuilds all
/// turns, so the answer for a turn that did not change is kept.
struct TranscriptVocabulary {
    private let entries: [DictionaryEntry]
    private var known: [String: String] = [:]

    init(_ entries: [DictionaryEntry] = []) { self.entries = entries }

    mutating func apply(to text: String) -> String {
        guard !entries.isEmpty else { return text }
        if let result = known[text] { return result }
        let result = DictionaryPostProcessor.apply(text, entries: entries)
        known[text] = result
        return result
    }
}
