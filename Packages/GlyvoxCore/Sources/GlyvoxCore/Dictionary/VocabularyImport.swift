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
        /// What is misheard is itself a correct spelling, in Vocabulary or in this list, and never replaced.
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

    /// Throws only when its task is cancelled.
    public init(_ lines: [VocabularyList.Line], into entries: [DictionaryEntry], existing: Existing = .merge) throws {
        var draft = try Draft(lines, into: entries, existing: existing, without: [:])
        // Whether something would really be replaced is known only once every word is in place.
        while case let refused = try draft.neverReplaced(), !refused.isEmpty {
            draft = try Draft(lines, into: entries, existing: existing, without: draft.refused.merging(refused) { first, _ in first })
        }
        added = draft.rows.filter { $0.reason == nil }
        skipped = draft.rows.filter { $0.reason != nil }
        (before, after) = (entries, draft.entries)
    }

    /// False once Vocabulary has changed, and then it cannot be added.
    public func fits(_ entries: [DictionaryEntry]) -> Bool { entries == before }

    /// Every line of the list, in its order.
    public var rows: [Row] { (added + skipped).sorted { $0.id < $1.id } }

    private struct Pair: Hashable { let heard: String, word: String }

    private struct Draft {
        private(set) var entries: [DictionaryEntry]
        private(set) var rows: [Row] = []
        let refused: [Pair: Reason]
        /// The place of each word.
        private var places: [String: Int] = [:]

        init(_ lines: [VocabularyList.Line], into entries: [DictionaryEntry], existing: Existing, without refused: [Pair: Reason]) throws {
            self.entries = entries
            self.refused = refused
            for (index, entry) in entries.enumerated() where places[DictionaryStore.spellingKey(entry.term)] == nil {
                places[DictionaryStore.spellingKey(entry.term)] = index
            }
            // What each word has: one word can gain thousands.
            let known = entries.map { Set($0.aliases) }
            var forms = known, replaced: Set<Int> = []
            for (id, line) in lines.enumerated() {
                try Task.checkCancellation()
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
                    self.entries.append(DictionaryEntry(term: word, imported: true))
                    forms.append([])
                    change = .created
                } else if isOld, existing == .replace, replaced.insert(place).inserted {
                    self.entries[place].term = word
                    self.entries[place].aliases = []
                    forms[place] = []
                    change = .replaced
                } else {
                    func isIn(_ forms: Set<String>, of term: String) -> Bool { heard.isEmpty || heard == term || forms.contains(heard) }
                    if isOld, existing == .skip || existing == .merge && isIn(known[place], of: entries[place].term) { skip(.known(entries[place].term)); continue }
                    if isIn(forms[place], of: self.entries[place].term) { skip(.repeated); continue }
                    change = .merged
                }
                if heard == self.entries[place].term { heard = "" }
                if !heard.isEmpty {
                    self.entries[place].aliases.append(heard)
                    forms[place].insert(heard)
                }
                rows.append(Row(id: id, heard: heard, word: self.entries[place].term, change: change, reason: nil, entryID: self.entries[place].id))
            }
        }

        /// Asks the replacement itself (AD-393) what becomes of everything misheard.
        func neverReplaced() throws -> [Pair: Reason] {
            let asked = rows.filter { $0.reason == nil && !$0.heard.isEmpty }
            guard !asked.isEmpty else { return [:] }
            let spellings = try SpellingIndex(entries)
            var refused: [Pair: Reason] = [:]
            for row in asked {
                try Task.checkCancellation()
                let result = DictionaryPostProcessor.apply(row.heard, entries: spellings.entries(in: row.heard))
                guard result != DictionaryStore.line(row.word) else { continue }
                let preferred = places[DictionaryStore.spellingKey(row.heard)].map { entries[$0].term }
                refused[Pair(heard: row.heard, word: DictionaryStore.spellingKey(row.word))] = preferred.map(Reason.preferred) ?? .replaced(result)
            }
            return refused
        }
    }
}

/// Finds the few entries that can change a text. The replacement compares every spelling that begins
/// with the same letter, which for thousands of lines and thousands of words takes minutes.
struct SpellingIndex {
    private struct Spelling {
        let entry: Int
        /// Nil for the preferred spelling.
        let alias: String?
    }

    /// A step from one letter to the next on the way through a spelling.
    private struct Step: Hashable { let place: Int, letter: Int }

    private let entries: [DictionaryEntry]
    private var letters: [String: Int] = [:]
    private var steps: [Step: Int] = [:]
    /// What is spelled out at each place. Spellings in any case begin at the first place, those that
    /// must match their case at the second.
    private var spellings: [[Spelling]] = [[], []]

    init(_ entries: [DictionaryEntry]) throws {
        self.entries = entries.map { DictionaryEntry(id: $0.id, term: DictionaryStore.line($0.term), aliases: $0.aliases, caseSensitive: $0.caseSensitive) }
        // An entry without a correct spelling replaces nothing.
        for (index, entry) in self.entries.enumerated() where !entry.term.isEmpty {
            try Task.checkCancellation()
            add(entry.term, Spelling(entry: index, alias: nil))
            for alias in entry.aliases {
                try Task.checkCancellation()
                add(alias, Spelling(entry: index, alias: alias))
            }
        }
    }

    private mutating func add(_ text: String, _ spelling: Spelling) {
        let caseSensitive = entries[spelling.entry].caseSensitive
        let matchesCase = caseSensitive || text.unicodeScalars.contains(where: AudioChunker.isUnspacedScript)
        var place = matchesCase ? 1 : 0
        for character in text.trimmingCharacters(in: .whitespaces) {
            let letter = matchesCase ? String(character) : Self.fold(character)
            let step = Step(place: place, letter: letters[letter, default: letters.count])
            letters[letter] = step.letter
            if let next = steps[step] { place = next; continue }
            steps[step] = spellings.count
            place = spellings.count
            spellings.append([])
        }
        // Of entries that claim the same words in the same way, the first wins.
        if place > 1, !spellings[place].contains(where: { ($0.alias == nil) == (spelling.alias == nil) && entries[$0.entry].caseSensitive == caseSensitive }) {
            spellings[place].append(spelling)
        }
    }

    /// Every entry with a spelling somewhere in the text, in their order and with only those spellings.
    func entries(in text: String) -> [DictionaryEntry] {
        var found: [Int: Set<String>] = [:]
        for (root, letters) in [text.map { letters[Self.fold($0)] }, text.map { letters[String($0)] }].enumerated() {
            for start in letters.indices {
                var place = root
                for letter in letters[start...] {
                    guard let letter, let next = steps[Step(place: place, letter: letter)] else { break }
                    place = next
                    for spelling in spellings[place] { found[spelling.entry, default: []].formUnion(spelling.alias.map { [$0] } ?? []) }
                }
            }
        }
        return found.keys.sorted().map { index in
            DictionaryEntry(id: entries[index].id, term: entries[index].term, aliases: Array(found[index]!), caseSensitive: entries[index].caseSensitive)
        }
    }

    /// As the replacement compares letters.
    private static func fold(_ character: Character) -> String { character == "ς" ? "σ" : character.lowercased() }
}
