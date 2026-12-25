import Foundation

/// Deterministic last-pass replacement. Runs after the LLM so the dictionary
/// always wins. Every entry is matched in one pass: the longest spelling claims
/// its place first, preferred spellings hold theirs, and replaced text is never
/// matched again, so one entry cannot change another's words (AD-393).
///
/// Scripts written with spaces match whole words in any case, unless the entry
/// says otherwise. Korean attaches particles, so only the start of its words
/// counts. Scripts written without spaces match literally, and a name in another
/// script needs no space beside them: "打開glivox看看", "glivox를".
public enum DictionaryPostProcessor {

    public static func apply(_ text: String, entries: [DictionaryEntry]) -> String {
        let spellings = Spellings(entries)
        guard !spellings.isEmpty, !text.isEmpty else { return text }
        let characters = Array(text), folded = characters.map(fold), neighbors = characters.map(Neighbor.init)

        var found: [Match] = []
        for start in characters.indices {
            for spelling in spellings.starting(with: folded[start])
            where spelling.matches(characters, folded: folded, neighbors: neighbors, at: start) {
                found.append(Match(range: start..<start + spelling.characters.count, spelling: spelling))
            }
        }
        guard !found.isEmpty else { return text }
        found.sort { $0.precedes($1) }

        var isClaimed = [Bool](repeating: false, count: characters.count), claimed: [Match] = []
        for match in found where !match.range.contains(where: { isClaimed[$0] }) {
            for index in match.range { isClaimed[index] = true }
            claimed.append(match)
        }
        claimed.sort { $0.range.lowerBound < $1.range.lowerBound }

        var output = "", end = 0
        for match in claimed {
            output += String(characters[end..<match.range.lowerBound]) + match.spelling.term
            end = match.range.upperBound
        }
        return output + String(characters[end...])
    }

    /// Preferred spellings for ASR biasing and the LLM prompt. Misheard aliases
    /// stay out of the prompt: `apply` replaces them after refinement.
    public static func vocabulary(_ entries: [DictionaryEntry]) -> [String] {
        entries.map { $0.term.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// One Chinese, Japanese, Thai or Korean character is part of too many words to be replaced.
    public static func isTooShort(_ alias: String) -> Bool {
        let alias = alias.trimmingCharacters(in: .whitespaces)
        return alias.count == 1 && Script(alias) != .spaced
    }

    // MARK: - Internals

    private enum Script {
        case spaced, korean, unspaced

        init(_ spelling: String) {
            let scalars = spelling.unicodeScalars
            self = if scalars.contains(where: AudioChunker.isUnspacedScript) { .unspaced }
            else if scalars.contains(where: DictionaryPostProcessor.isHangul) { .korean }
            else { .spaced }
        }
    }

    /// What a character beside a spelling says about where the word ends.
    private enum Neighbor {
        case letter, hangul, other

        init(_ character: Character) {
            guard isWordPart(character), let scalar = character.unicodeScalars.first,
                  !AudioChunker.isUnspacedScript(scalar) else { self = .other; return }
            self = isHangul(scalar) ? .hangul : .letter
        }
    }

    /// A preferred spelling or an alias, and what takes its place.
    private struct Spelling {
        let characters: [Character]
        let folded: [String]
        let term: String
        let isPreferred: Bool
        /// The place in the list, which decides between entries with the same alias.
        let order: Int
        let caseSensitive: Bool
        private let matchesCase: Bool, checksStart: Bool, checksEnd: Bool, startsKorean: Bool

        init(_ text: String, for term: String, isPreferred: Bool, order: Int, caseSensitive: Bool) {
            let script = Script(text)
            (characters, self.term, self.isPreferred, self.order) = (Array(text), term, isPreferred, order)
            folded = characters.map(fold)
            self.caseSensitive = caseSensitive
            matchesCase = caseSensitive || script == .unspaced
            checksStart = script != .unspaced && isWordEdge(characters[0])
            startsKorean = Neighbor(characters[0]) == .hangul
            checksEnd = script == .spaced && isWordEdge(characters[characters.count - 1])
        }

        func matches(_ text: [Character], folded other: [String], neighbors: [Neighbor], at start: Int) -> Bool {
            let end = start + characters.count
            guard end <= text.count else { return false }
            if checksStart, start > 0, neighbors[start - 1] == .letter || startsKorean && neighbors[start - 1] == .hangul { return false }
            if checksEnd, end < text.count, neighbors[end] == .letter { return false }
            return matchesCase ? text[start..<end].elementsEqual(characters) : other[start..<end].elementsEqual(folded)
        }
    }

    /// Every spelling by its first character, so that long vocabularies stay fast on long transcripts.
    private struct Spellings {
        private var byStart: [String: [Spelling]] = [:]
        var isEmpty: Bool { byStart.isEmpty }

        init(_ entries: [DictionaryEntry]) {
            for (order, entry) in entries.enumerated() {
                let term = entry.term.trimmingCharacters(in: .whitespaces)
                guard !term.isEmpty else { continue }
                func add(_ text: String, isPreferred: Bool) {
                    let spelling = Spelling(text, for: term, isPreferred: isPreferred, order: order, caseSensitive: entry.caseSensitive)
                    byStart[spelling.folded[0], default: []].append(spelling)
                }
                // Matching the preferred spelling also fixes its case.
                add(term, isPreferred: true)
                for alias in entry.aliases.map({ $0.trimmingCharacters(in: .whitespaces) })
                where !alias.isEmpty && alias != term && !isTooShort(alias) {
                    add(alias, isPreferred: false)
                }
            }
        }

        func starting(with character: String) -> [Spelling] { byStart[character] ?? [] }
    }

    private struct Match {
        let range: Range<Int>
        let spelling: Spelling

        /// The longest first. Of those that claim the same words: a preferred spelling, then one that
        /// matched its case, then the earlier entry.
        func precedes(_ other: Match) -> Bool {
            if range.count != other.range.count { return range.count > other.range.count }
            if range.lowerBound != other.range.lowerBound { return range.lowerBound < other.range.lowerBound }
            if spelling.isPreferred != other.spelling.isPreferred { return spelling.isPreferred }
            if spelling.caseSensitive != other.spelling.caseSensitive { return spelling.caseSensitive }
            return spelling.order < other.spelling.order
        }
    }

    private static func fold(_ character: Character) -> String {
        // Greek writes the same letter differently at the end of a word.
        character == "ς" ? "σ" : character.lowercased()
    }

    private static func isWordPart(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// Whether a spelling's first or last character belongs to the word around it. ".NET" is no part
    /// of "ASP.NET"; a sign such as the "+" in "C++" ends the word by itself.
    private static func isWordEdge(_ character: Character) -> Bool {
        isWordPart(character) || "-_.'’".contains(character)
    }

    private static func isHangul(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7FF: true
        default: false
        }
    }
}
