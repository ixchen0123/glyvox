import Foundation

/// Which words of Vocabulary a refinement request names (AD-466). More is not better: with 100 words
/// beside the right ones Apple Intelligence corrected half as many Chinese names as with 46, and with
/// 1,000 it declined a third of the dictations. Only the request is shortened: replacements, the
/// fidelity check, flags and review use the whole list.
public enum PromptVocabulary {
    /// The most words one request names. Only Apple's 50 is measured; 300 keeps a long list from filling
    /// the context of a model on this Mac and from being paid for in every dictation online.
    public static func limit(for kind: LLMProviderKind) -> Int? {
        switch kind {
        case .none: nil
        case .appleIntelligence: 50
        default: 300
        }
    }

    /// The limit that these entries go beyond, for the sentence that explains it; nil while all of them are named.
    public static func exceededLimit(_ entries: [DictionaryEntry], for kind: LLMProviderKind) -> Int? {
        limit(for: kind).flatMap { DictionaryPostProcessor.vocabulary(entries).count > $0 ? $0 : nil }
    }

    /// The request as `kind` gets it. Up to the limit that is the request itself, word for word.
    static func chosen(for request: RefineRequest, by kind: LLMProviderKind) async throws -> RefineRequest {
        guard let limit = exceededLimit(request.dictionary, for: kind) else { return request }
        // Apple's model is known to write a listed word that is only the closest there is, so it gets none of those.
        return try await closest(limit, in: request, onlyIfClose: kind == .appleIntelligence)
    }

    /// A request shown before anything is said, when nobody can tell which words it will name.
    public static func preview(_ request: RefineRequest, by kind: LLMProviderKind) -> RefineRequest {
        guard let limit = exceededLimit(request.dictionary, for: kind) else { return request }
        var request = request
        request.dictionary = [DictionaryEntry(term: "<up to \(limit) words of Vocabulary that sound closest to the transcription>")]
        return request
    }

    /// The same request with at most `count` words: those that sound most like something in the speech, or
    /// in the text it edits, closest first. The same words and speech always give the same list. 2,000
    /// words against ten minutes of speech take about 0.4 seconds, so this never runs on the main actor.
    @concurrent static func closest(_ count: Int, in request: RefineRequest, onlyIfClose: Bool = true) async throws -> RefineRequest {
        let spoken = Sound([request.transcript, request.context.selectedText ?? ""].joined(separator: "\n"))
        var found: [Match] = []
        for (index, entry) in request.dictionary.enumerated() {
            try Task.checkCancellation()
            if let match = spoken.match(Sound(entry.term), index: index) { found.append(match) }
        }
        found.sort { ($0.score, $0.weight, $1.index) > ($1.score, $1.weight, $0.index) }
        if onlyIfClose {
            var kept: [Match] = []
            for match in found.prefix(while: { $0.score >= leastScore }) where kept.count < count {
                if !kept.contains(where: { $0.score - match.score > closeToBest && $0.isInPlace(of: match) }) { kept.append(match) }
            }
            found = kept
        }
        var request = request
        request.dictionary = found.prefix(count).map { request.dictionary[$0.index] }
        return request
    }

    /// Chosen on 32 sentences and checked on 32 others: nothing plain was changed to a listed word, and
    /// names heard wrong were corrected as often as with only the right words in the list.
    private static let leastScore = 0.65

    /// How far behind the best word for the same place another may be, from the same sentences: 林雅涵 is no
    /// reason to name 林雅婷 where the list has 林雅涵 itself. Exactly 0.1 is too far, and 0.75 - 0.65 is a little less.
    private static let closeToBest = 0.1 - 1e-9

    /// Where a word sounds most like the speech. `score` is 1 for the same sounds.
    private struct Match {
        let index: Int, score: Double, weight: Int, place: Range<Int>

        /// At least half of the shorter of the two is the same part of the speech.
        func isInPlace(of other: Match) -> Bool {
            let shared = min(place.upperBound, other.place.upperBound) - max(place.lowerBound, other.place.lowerBound)
            return shared > 0 && 2 * shared >= min(place.count, other.place.count)
        }
    }

    /// A text by its sound, in Latin letters, with letters that sound alike written the same way.
    private struct Sound {
        private var letters: [UInt8] = []
        /// Where a word, or a syllable of Chinese, begins and ends. Any letter can where the script does not show it.
        private var starts: [Bool] = [], ends: [Bool] = []

        init(_ text: String) {
            var run = "", showsWords = true
            for character in text {
                let shows = !Self.hidesWords(character)
                if shows != showsWords { add(run, showsWords: showsWords); run = ""; showsWords = shows }
                run.append(character)
            }
            add(run, showsWords: showsWords)
        }

        private mutating func add(_ text: String, showsWords: Bool) {
            guard !text.isEmpty else { return }
            let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
            let plain = (latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin).lowercased()
            for word in plain.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }) {
                let sound = Self.alike.reduce(String(word)) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
                let first = letters.count
                for letter in sound.utf8 where letters.count == first || letters.last != letter {
                    letters.append(letter)
                    starts.append(!showsWords)
                    ends.append(!showsWords)
                }
                guard letters.count > first else { continue }
                starts[first] = true
                ends[letters.count - 1] = true
            }
        }

        /// Kana, Hangul, Thai, Lao, Burmese and Khmer.
        private static func hidesWords(_ character: Character) -> Bool {
            guard let scalar = character.unicodeScalars.first?.value else { return false }
            return [0x3040...0x30FF, 0xAC00...0xD7A3, 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF].contains { $0.contains(scalar) }
        }

        /// In this order: each one reads what those before it wrote.
        private static let alike = [("zh", "z"), ("ch", "c"), ("sh", "s"), ("ph", "f"), ("ck", "k"), ("ng", "n"), ("qu", "kw"),
                                    ("x", "s"), ("q", "k"), ("c", "k"), ("y", "i"), ("w", "u"), ("v", "b"), ("z", "s"), ("g", "k"),
                                    ("d", "t"), ("p", "b"), ("r", "l")]

        /// Speech recognition mistakes vowels more often than consonants.
        private static func weight(_ letter: UInt8) -> Int { "aeiou".utf8.contains(letter) ? 1 : 2 }

        /// The least changes that turn `word` into a part of this text, from a beginning to an end.
        func match(_ word: Sound, index: Int) -> Match? {
            let whole = word.letters.reduce(0) { $0 + Self.weight($1) }, far = 1_000_000
            guard whole > 0 else { return nil }
            let weights = letters.map(Self.weight)
            var costs = starts.map { $0 ? 0 : far } + [far], from = Array(0...letters.count)
            for end in letters.indices where costs[end] + weights[end] < costs[end + 1] {
                costs[end + 1] = costs[end] + weights[end]
                from[end + 1] = from[end]
            }
            for letter in word.letters {
                let weight = Self.weight(letter)
                var (before, begin) = (costs[0], from[0])
                costs[0] += weight
                for end in letters.indices {
                    let change = before + (letter == letters[end] ? 0 : max(weight, weights[end]))
                    let missing = costs[end + 1] + weight, added = costs[end] + weights[end], least = min(change, missing, added)
                    let start = least == change ? begin : least == missing ? from[end + 1] : from[end]
                    (before, begin) = (costs[end + 1], from[end + 1])
                    (costs[end + 1], from[end + 1]) = (least, start)
                }
            }
            guard let end = letters.indices.filter({ ends[$0] && from[$0 + 1] <= $0 }).min(by: { costs[$0 + 1] < costs[$1 + 1] }) else { return nil }
            return Match(index: index, score: 1 - Double(costs[end + 1]) / Double(whole), weight: whole, place: from[end + 1]..<end + 1)
        }
    }
}
