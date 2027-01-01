import Foundation
import NaturalLanguage

/// What is refined of a turn so far, so that Resume goes on after it (AD-440).
public struct RefinedPart: Codable, Equatable, Sendable {
    public let turn: Int
    /// How much of the turn's recognized words this stands for, in UTF-16 units.
    public let end: Int
    public let text: String
    public var outcome = RefinementOutcome()
}

/// What refinement made of the parts of a section, or of the sections of a recording (AD-440).
public struct RefinementOutcome: Codable, Equatable, Sendable {
    /// Some of the words are refined.
    public var refined = false
    /// Why others are as recognized: the first reason.
    public var failure: String?

    mutating func add(_ other: Self) {
        refined = refined || other.refined
        failure = failure ?? other.failure
    }

    /// For a text that is shown, not delivered. Nil when nothing failed.
    var notice: String? {
        failure.map {
            FailureText.sentences(refined
                ? String(localized: "Part of the text couldn’t be refined; that part is shown as raw text.", bundle: .module)
                : String(localized: "Refinement failed; the raw text is shown.", bundle: .module), $0)
        }
    }
}

/// How a text nobody waits to paste is refined: a section in Transcribe, a dictation that History
/// transcribes again, or the text of a command (AD-440). Dictation keeps the limit the person set.
public enum RefinementParts {
    static let longest: TimeInterval = 300

    /// A dictation's limit is for someone who waits. These texts can hold ten minutes of speech, so
    /// their model also gets a second for every 15 tokens to write.
    public static func timeLimit(for text: String, dictation limit: TimeInterval) -> TimeInterval {
        max(limit, min(limit + Double(MeetingSummaryPrompt.tokenThirds(text)) / 45, longest))
    }

    /// How much one request refines, in thirds of a token; nil sends all the words at once. The system
    /// model is slow and holds little. Only for plain cleanup: a summary or the person's own
    /// instructions need all of the words. The size is measured: a third of it turned part of an
    /// English meeting into a list without its reasons, and much more leaves no room for the answer
    /// on macOS 26.
    static func size(for request: RefineRequest, by kind: LLMProviderKind) -> Int? {
        kind == .appleIntelligence && request.keepsLength ? 2_500 : nil
    }

    /// The requests that refine all of `request`, in order.
    public static func requests(for request: RefineRequest, by kind: LLMProviderKind) -> [RefineRequest] {
        guard let size = size(for: request, by: kind) else { return [request] }
        return split(request.transcript, limit: size).compactMap { part in
            var request = request
            request.transcript = part.trimmingCharacters(in: .whitespacesAndNewlines)
            return request.transcript.isEmpty ? nil : request
        }
    }

    /// Equal shares of at most about `limit`, cut where a sentence ends, so that none is left short.
    /// Nothing is left out: the shares put together are `text`.
    static func split(_ text: String, limit: Int) -> [Substring] {
        let characters = Array(text.indices)
        var costs = [0]
        for character in text { costs.append(costs[costs.count - 1] + MeetingSummaryPrompt.tokenThirds(character)) }
        let total = costs[characters.count], count = (total + limit - 1) / limit
        guard count > 1 else { return [text[...]] }
        let share = total / count
        func lastOfWord(before end: Int) -> Character? { text[..<characters[end]].last { !$0.isWhitespace } }
        let sentences = ends(of: .sentence, in: text)
        // Marks and spaces stay with the word before them, or a part would begin with a comma.
        let words = ends(of: .word, in: text).map { end in
            var end = end
            while end > 0, end < characters.count, trails(text[characters[end]], after: text[characters[end - 1]]) { end += 1 }
            return end
        }.filter { end in
            guard end > 0, end < characters.count else { return false }
            // Not in the middle of 10:30, e-mail, 1 250 or 二十五.
            let last = text[characters[end - 1]], next = text[characters[end]]
            if isNumeral(next), let word = lastOfWord(before: end), isNumeral(word) { return false }
            return last.isWhitespace || !last.isASCII || next.unicodeScalars.contains(where: RefinementFidelity.isCJK)
        }
        let pauses = words.filter { lastOfWord(before: $0)?.isPunctuation == true }
        var cuts = [0]
        for index in 1..<count {
            func nearest(_ ends: [Int], within reach: Int = .max) -> Int? {
                ends.filter { $0 > cuts[cuts.count - 1] && $0 < characters.count && abs(costs[$0] - share * index) <= reach }
                    .min { abs(costs[$0] - share * index) < abs(costs[$1] - share * index) }
            }
            // Some models write only commas, or no marks at all, and then the whole text is one sentence.
            if let cut = nearest(sentences, within: share / 2) ?? nearest(pauses, within: share / 2) ?? nearest(words) { cuts.append(cut) }
        }
        return zip(cuts, cuts.dropFirst() + [characters.count]).map { start, end in
            text[characters[start]..<(end < characters.count ? characters[end] : text.endIndex)]
        }
    }

    /// Whether this belongs to the word before it: a space, and a mark that is not about to open something.
    /// After a space, as in "quoi ?", only a mark that always ends something does, never a dash or a quote.
    private static func trails(_ character: Character, after previous: Character) -> Bool {
        guard !character.isWhitespace else { return true }
        if ",.;:!?…»，、；：。！？".contains(character) { return true }
        guard !previous.isWhitespace, character.isPunctuation, let scalar = character.unicodeScalars.first else { return false }
        return ![.openPunctuation, .initialPunctuation].contains(scalar.properties.generalCategory) && !"¿¡".contains(character)
    }

    /// A digit, a Chinese numeral, or the 點 and 半 of 三點半.
    private static func isNumeral(_ character: Character) -> Bool {
        "點点半".contains(character) || character.unicodeScalars.first?.properties.numericType != nil
    }

    /// Where each sentence or word ends, counted in characters.
    private static func ends(of unit: NLTokenUnit, in text: String) -> [Int] {
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.string = text
        var last = text.startIndex, offset = 0
        return tokenizer.tokens(for: last..<text.endIndex).map { range in
            offset += text.distance(from: last, to: range.upperBound)
            last = range.upperBound
            return offset
        }
    }

    /// A list keeps its own lines; everything else goes on as one text.
    public static func join(_ head: String, _ tail: String) -> String {
        let isList = [head.split(separator: "\n").last, tail.split(separator: "\n").first].contains {
            $0?.prefixMatch(of: /\s*(?:[-*•]\s|\d+[.)]\s|\d+[、．])/) != nil
        }
        return isList && !head.isEmpty ? head + "\n" + tail : TranscriptJoin.join(head, tail)
    }
}
