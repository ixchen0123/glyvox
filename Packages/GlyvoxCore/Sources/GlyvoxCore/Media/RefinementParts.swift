import Foundation
import NaturalLanguage

/// What is refined of a turn so far, so that Resume goes on after it (AD-440).
public struct RefinedPart: Codable, Equatable, Sendable {
    public let turn: Int
    /// How much of the turn's recognized words this stands for, in UTF-16 units.
    public let end: Int
    public let text: String
    /// Why some of these words are as recognized.
    public var notice: String?
}

/// Divides what a long recording says into requests the system model finishes (AD-440).
enum RefinementParts {
    /// Equal shares of at most about `limit`, cut where a sentence ends, so that none is left short.
    /// Nothing is left out: the shares put together are `text`.
    static func split(_ text: String, limit: Int) -> [Substring] {
        let characters = Array(text.indices)
        var costs = [0]
        for character in text { costs.append(costs[costs.count - 1] + MeetingSummaryPrompt.tokenThirds(character)) }
        let total = costs[characters.count], count = (total + limit - 1) / limit
        guard count > 1 else { return [text[...]] }
        let share = total / count
        let sentences = ends(of: .sentence, in: text), words = ends(of: .word, in: text)
        var cuts = [0]
        for index in 1..<count {
            func nearest(_ ends: [Int]) -> Int? {
                ends.filter { $0 > cuts[cuts.count - 1] && $0 < characters.count }
                    .min { abs(costs[$0] - share * index) < abs(costs[$1] - share * index) }
            }
            // Some models write no marks at all, and then the whole text is one sentence.
            let sentence = nearest(sentences).flatMap { abs(costs[$0] - share * index) <= share / 2 ? $0 : nil }
            if let cut = sentence ?? nearest(words) { cuts.append(cut) }
        }
        return zip(cuts, cuts.dropFirst() + [characters.count]).map { start, end in
            text[characters[start]..<(end < characters.count ? characters[end] : text.endIndex)]
        }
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
    static func join(_ head: String, _ tail: String) -> String {
        let isList = [head.split(separator: "\n").last, tail.split(separator: "\n").first].contains {
            $0?.prefixMatch(of: /\s*(?:[-*•]\s|\d+[.)]\s|\d+[、．])/) != nil
        }
        return isList && !head.isEmpty ? head + "\n" + tail : TranscriptJoin.join(head, tail)
    }
}
