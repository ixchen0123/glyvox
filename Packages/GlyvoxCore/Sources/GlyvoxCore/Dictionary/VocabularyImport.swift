import Foundation

/// What adding a list of words would do to Vocabulary, worked out before anything changes (AD-458).
/// It can take a moment for thousands of words, so it runs apart from the main thread.
public struct VocabularyImport: Equatable, Sendable {
    /// A longer line is a sentence that came along with the list.
    public static let maximumLength = 100

    /// What to do with a word that Vocabulary already has.
    public enum Existing: Sendable {
        /// Adds what is misheard to it.
        case merge
        case skip
        /// Takes the list's spelling and what the list says is misheard, and nothing else.
        case replace
    }

    public enum Change: String, Sendable { case created, merged, replaced }

    /// Why a line is left out.
    public enum Reason: Equatable, Sendable {
        /// The first row names the columns.
        case header
        /// Nothing follows the arrow.
        case incomplete
        case tooLong
        /// One Chinese, Japanese or Korean character is never replaced.
        case tooShort
        /// Vocabulary already has it, written like this.
        case known(String)
        /// An earlier line says the same.
        case repeated
        /// What is misheard is itself a word in Vocabulary, which is never replaced.
        case preferred(String)
        /// What is misheard already becomes this other word.
        case replaced(String)
    }

    public struct Row: Equatable, Sendable, Identifiable {
        /// Its place in the list.
        public let id: Int
        /// Empty when the line holds only a word.
        public let heard: String
        /// Written as Vocabulary has it, unless the line is left out.
        public let word: String
        /// Nil when the line is left out.
        public let change: Change?
        public let reason: Reason?
        /// The entry it is part of, also when that entry was there before.
        public let entryID: UUID?
    }

    public let added: [Row]
    public let skipped: [Row]
    /// Vocabulary before and after. An import that no longer begins where it was worked out is made again.
    let before: [DictionaryEntry]
    let after: [DictionaryEntry]

    public init(_ lines: [VocabularyList.Line], into entries: [DictionaryEntry], existing: Existing = .merge) {
        var draft = Draft(lines, into: entries, existing: existing, without: [:])
        // Whether something would really be replaced is known only once every word is in place.
        while case let refused = draft.neverReplaced(), !refused.isEmpty {
            draft = Draft(lines, into: entries, existing: existing, without: draft.refused.merging(refused) { first, _ in first })
        }
        added = draft.rows.filter { $0.reason == nil }
        skipped = draft.rows.filter { $0.reason != nil }
        (before, after) = (entries, draft.entries)
    }

    /// Every line of the list, in its order.
    public var rows: [Row] { (added + skipped).sorted { $0.id < $1.id } }

    private struct Pair: Hashable { let heard: String, word: String }

    private struct Draft {
        private(set) var entries: [DictionaryEntry]
        private(set) var rows: [Row] = []
        let refused: [Pair: Reason]
        /// The place of each word.
        private var places: [String: Int] = [:]

        init(_ lines: [VocabularyList.Line], into entries: [DictionaryEntry], existing: Existing, without refused: [Pair: Reason]) {
            self.entries = entries
            self.refused = refused
            for (index, entry) in entries.enumerated() where places[DictionaryStore.spellingKey(entry.term)] == nil {
                places[DictionaryStore.spellingKey(entry.term)] = index
            }
            var replaced: Set<Int> = []
            for (id, line) in lines.enumerated() {
                let word = DictionaryStore.line(line.word), key = DictionaryStore.spellingKey(word)
                var heard = DictionaryStore.line(line.heard)
                func skip(_ reason: Reason) {
                    rows.append(Row(id: id, heard: heard, word: word, change: nil, reason: reason, entryID: places[key].map { self.entries[$0].id }))
                }
                if line.isHeader { skip(.header); continue }
                if word.isEmpty { skip(.incomplete); continue }
                if max(heard.count, word.count) > VocabularyImport.maximumLength { skip(.tooLong); continue }
                if DictionaryPostProcessor.isTooShort(heard) { skip(.tooShort); continue }
                if let reason = refused[Pair(heard: heard, word: key)] { skip(reason); continue }

                let change: Change
                let place = places[key] ?? self.entries.count
                let isOld = place < entries.count
                if place == self.entries.count {
                    places[key] = place
                    self.entries.append(DictionaryEntry(term: word))
                    change = .created
                } else if isOld, existing == .replace, replaced.insert(place).inserted {
                    self.entries[place].term = word
                    self.entries[place].aliases = []
                    change = .replaced
                } else {
                    func has(_ entry: DictionaryEntry) -> Bool { heard.isEmpty || heard == entry.term || entry.aliases.contains(heard) }
                    if isOld, existing == .skip || existing == .merge && has(entries[place]) { skip(.known(entries[place].term)); continue }
                    if has(self.entries[place]) { skip(.repeated); continue }
                    change = .merged
                }
                if heard == self.entries[place].term { heard = "" }
                if !heard.isEmpty { self.entries[place].aliases.append(heard) }
                rows.append(Row(id: id, heard: heard, word: self.entries[place].term, change: change, reason: nil, entryID: self.entries[place].id))
            }
        }

        /// Asks the replacement itself (AD-393) what becomes of everything misheard, each on a line of its own.
        func neverReplaced() -> [Pair: Reason] {
            let asked = rows.filter { $0.reason == nil && !$0.heard.isEmpty }
            guard !asked.isEmpty else { return [:] }
            let entries = entries.map { DictionaryEntry(id: $0.id, term: DictionaryStore.line($0.term), aliases: $0.aliases, caseSensitive: $0.caseSensitive) }
            let written = DictionaryPostProcessor.apply(asked.map(\.heard).joined(separator: "\n"), entries: entries)
                .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard written.count == asked.count else { return [:] }
            var refused: [Pair: Reason] = [:]
            for (row, result) in zip(asked, written) where result != DictionaryStore.line(row.word) {
                let preferred = places[DictionaryStore.spellingKey(row.heard)].map { entries[$0].term }
                refused[Pair(heard: row.heard, word: DictionaryStore.spellingKey(row.word))] = preferred.map(Reason.preferred) ?? .replaced(result)
            }
            return refused
        }
    }
}
