import Foundation

extension TranscriptWord {
    /// Whisper now and then gives a word or two, mostly the first of a window, a time far behind the
    /// words that follow, as late as the end of the 30 seconds it pads a window to (AD-439). A passage
    /// starts where its first word does, so its subtitle came up to half a minute late.
    ///
    /// The words that are in order with most of the others keep their measured times. The rest get the
    /// room between those. `words` are those of one window, from `start` to `end`.
    static func inOrder(_ words: [Self], from start: Double, to end: Double) -> [Self] {
        guard !words.contains(where: { $0.timing != nil }) else { return words }
        let kept = longestInOrder(words, to: end)
        guard kept.count < words.count else { return words }
        var words = words, next = 0
        for index in kept + [words.count] {
            if next < index {
                let lower = next > 0 ? words[next - 1].end : start
                let upper = index < words.count ? words[index].start : end
                place(&words[next..<index], after: min(lower, upper), before: upper)
            }
            next = index + 1
        }
        return words
    }

    /// The most words whose times never go back, and of two such choices the earlier times: a wrong
    /// one is late.
    private static func longestInOrder(_ words: [Self], to end: Double) -> [Int] {
        var last: [Int] = [], before = [Int?](repeating: nil, count: words.count)
        for index in words.indices where words[index].start <= end {
            let length = last.firstIndex { words[$0].start > words[index].start } ?? last.count
            before[index] = length > 0 ? last[length - 1] : nil
            if length < last.count { last[length] = index } else { last.append(index) }
        }
        var kept: [Int] = [], next = last.last
        while let index = next { kept.append(index); next = before[index] }
        return kept.reversed()
    }

    /// Words too early for their place follow the one in front; words too late lead up to the next.
    private static func place(_ words: inout ArraySlice<Self>, after lower: Double, before upper: Double) {
        let length = min(longestEstimate, (upper - lower) / Double(words.count))
        let isEarly = words[words.startIndex].start < lower
        let first = isEarly || length < longestEstimate ? lower : upper - length * Double(words.count)
        for (offset, index) in words.indices.enumerated() {
            words[index].start = first + length * Double(offset)
            words[index].end = offset + 1 < words.count || isEarly ? first + length * Double(offset + 1) : upper
        }
    }

    /// About the length of a short spoken word.
    private static let longestEstimate = 0.5
}
