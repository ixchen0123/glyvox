import Foundation

/// When each character of one transcript turn is spoken.
///
/// Native word times are kept and shared out inside each word. A `.segment` window
/// only has its bounds, so its text is spread over the parts that are not a pause,
/// and its punctuation is matched to the pauses where the order and the speaking
/// rate allow. Those times are estimates.
struct SubtitleTimeline {
    private(set) var characters: [Character]
    private(set) var starts: [Double]
    private(set) var ends: [Double]
    private var weights: [Double]

    init(words: [TranscriptWord]) {
        var scalarStarts: [Double] = [], scalarEnds: [Double] = [], scalarWeights: [Double] = []
        for word in words {
            var weights = SubtitleText.speakingWeights(word.text)
            if !weights.contains(where: { $0 > 0 }) { weights = weights.map { _ in 1 } }
            let clock = word.timing == .segment ? VoicedClock(word: word, weights: weights)
                : VoicedClock(start: word.start, end: word.end, weight: weights.reduce(0, +))
            var position = 0.0
            for weight in weights {
                scalarStarts.append(clock.time(atWeight: position, opening: true))
                position += weight
                scalarEnds.append(clock.time(atWeight: position, opening: false))
            }
            scalarWeights += weights
        }
        characters = Array(words.map(\.text).joined())
        starts = []; ends = []; weights = []
        var cursor = 0
        // Characters can join scalars of two words, such as a combining mark sent on its own.
        for character in characters {
            let range = cursor..<min(cursor + character.unicodeScalars.count, scalarStarts.count)
            cursor = range.upperBound
            let spoken = range.filter { scalarWeights[$0] > 0 }
            starts.append(scalarStarts[spoken.first ?? range.lowerBound])
            ends.append(scalarEnds[spoken.last ?? range.upperBound - 1])
            weights.append(spoken.reduce(0) { $0 + scalarWeights[$1] })
        }
        settleSilentCharacters()
    }

    /// Times for edited or converted text: what is unchanged at both ends keeps its
    /// times and the rest takes the replaced text's time in proportion.
    func mapped(to text: [Character]) -> SubtitleTimeline {
        guard text != characters, !characters.isEmpty, !text.isEmpty else { return self }
        var result = self
        result.characters = text
        // Script conversion replaces characters one for one.
        if text.count == characters.count { return result }
        var new = SubtitleText.characterWeights(text)
        if !new.contains(where: { $0 > 0 }) { new = new.map { _ in 1 } }
        var prefix = 0, suffix = 0
        let shortest = min(text.count, characters.count)
        while prefix < shortest, text[prefix] == characters[prefix] { prefix += 1 }
        while suffix < shortest - prefix, text[text.count - 1 - suffix] == characters[characters.count - 1 - suffix] { suffix += 1 }
        // Inserted words need time from the text around them.
        func room() -> Double { weights[prefix..<(characters.count - suffix)].reduce(0, +) }
        func need() -> Double { new[prefix..<(text.count - suffix)].reduce(0, +) }
        while prefix > 0 || suffix > 0, room() <= 0 || room() < need() / 2 {
            prefix = max(0, prefix - 1); suffix = max(0, suffix - 1)
        }
        let old = prefix..<(characters.count - suffix)
        let available = room(), wanted = need()
        func time(_ share: Double, opening: Bool) -> Double {
            let target = share * available
            var passed = 0.0, time = opening ? starts[old.lowerBound] : ends[old.lowerBound]
            for index in old where weights[index] > 0 {
                let inside = opening ? target < passed + weights[index] - 1e-9 : target <= passed + weights[index] + 1e-9
                time = inside ? starts[index] + (ends[index] - starts[index]) * max(0, target - passed) / weights[index] : ends[index]
                if inside { break }
                passed += weights[index]
            }
            return time
        }
        var middleStarts: [Double] = [], middleEnds: [Double] = [], position = 0.0
        for index in prefix..<(text.count - suffix) {
            middleStarts.append(time(wanted > 0 ? position / wanted : 0, opening: true))
            position += new[index]
            middleEnds.append(time(wanted > 0 ? position / wanted : 1, opening: false))
        }
        result.starts.replaceSubrange(old, with: middleStarts)
        result.ends.replaceSubrange(old, with: middleEnds)
        result.weights.replaceSubrange(old, with: new[prefix..<(text.count - suffix)])
        result.settleSilentCharacters()
        return result
    }

    /// Punctuation and spaces start with the text after them and end with the text
    /// before them, so a cue's first and last characters give its times.
    private mutating func settleSilentCharacters() {
        guard weights.contains(where: { $0 > 0 }) else { return }
        var end: Double?
        for index in characters.indices {
            if weights[index] > 0 { end = ends[index] } else if let end { ends[index] = end }
        }
        var start: Double?
        for index in characters.indices.reversed() {
            if weights[index] > 0 { start = starts[index] } else if let start { starts[index] = start }
        }
    }
}

/// Scores for matching text to pauses. Cut times barely change between about half and
/// double these values (measured on synthesized speech with known word times).
private enum Matching {
    static let sentence = 1.5, clause = 0.8
    /// Signs of a new sentence in text without punctuation.
    static let space = 0.8, capital = 0.6
    /// Per second of pause, up to one: at punctuation, and between any other words.
    static let pause = 3.0, wordPause = 2.0
    /// How freely the speaking rate may change.
    static let spread = 0.09
}

/// Turns a share of a word's text into a time, skipping the pauses inside it.
private struct VoicedClock {
    /// Stretches of speech: the text weight and the time each one covers.
    private var spans: [(weights: ClosedRange<Double>, times: ClosedRange<Double>)] = []

    init(start: Double, end: Double, weight: Double) {
        spans = [(0...max(0, weight), max(0, start)...max(0, start, end))]
    }

    init(word: TranscriptWord, weights: [Double]) {
        let total = weights.reduce(0, +)
        self.init(start: word.start, end: word.end, weight: total)
        let bounds = spans[0].times
        var voiced: [ClosedRange<Double>] = [], position = bounds.lowerBound
        for pause in (word.pauses ?? []).sorted(by: { $0.start < $1.start }) where pause.end > position && pause.start < bounds.upperBound {
            if pause.start > position { voiced.append(position...pause.start) }
            position = pause.end
        }
        if position < bounds.upperBound { voiced.append(position...bounds.upperBound) }
        let duration = voiced.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        guard duration > 0, total > 0 else { return }

        // The text position reached at each pause between two voiced stretches.
        var gaps: [Gap] = [], spoken = 0.0
        for (previous, next) in zip(voiced, voiced.dropFirst()) {
            spoken += previous.upperBound - previous.lowerBound
            gaps.append(.init(position: spoken, seconds: next.lowerBound - previous.upperBound))
        }
        let anchors = Self.anchors(gaps, text: Array(word.text), weights: weights, rate: duration / total, duration: duration)
        var points: [(spoken: Double, weight: Double)] = [(0, 0)]
        for (gap, weight) in zip(gaps, anchors) { if let weight { points.append((gap.position, weight)) } }
        points.append((duration, total))
        func weight(at spoken: Double) -> Double {
            let next = points.dropFirst().firstIndex { spoken <= $0.spoken } ?? points.count - 1
            let from = points[next - 1], to = points[next]
            guard to.spoken > from.spoken else { return to.weight }
            return from.weight + (to.weight - from.weight) * min(1, max(0, (spoken - from.spoken) / (to.spoken - from.spoken)))
        }
        spans = []
        spoken = 0
        // Anchored pauses change the rate, so each stretch is linear on its own.
        for piece in voiced {
            let start = spoken
            spoken += piece.upperBound - piece.lowerBound
            spans.append((weight(at: start)...max(weight(at: start), weight(at: spoken)), piece))
        }
    }

    /// `opening` picks the side after a pause when the position falls on one.
    func time(atWeight position: Double, opening: Bool) -> Double {
        let index = opening ? spans.lastIndex { $0.weights.lowerBound <= position + 1e-6 } ?? 0
            : spans.firstIndex { position <= $0.weights.upperBound + 1e-6 } ?? spans.count - 1
        let span = spans[index]
        let length = span.weights.upperBound - span.weights.lowerBound
        guard length > 0 else { return opening ? span.times.lowerBound : span.times.upperBound }
        let share = min(1, max(0, (position - span.weights.lowerBound) / length))
        return span.times.lowerBound + (span.times.upperBound - span.times.lowerBound) * share
    }

    private struct Gap { var position, seconds: Double }

    /// The text position that belongs to each pause, or nil. Chooses the ordered
    /// pairing of word boundaries and pauses that changes the speaking rate least,
    /// preferring punctuation and other signs of a new sentence.
    private static func anchors(_ gaps: [Gap], text: [Character], weights: [Double], rate: Double, duration: Double) -> [Double?] {
        struct Mark { var weight, position, reward, pause: Double }
        var result = [Double?](repeating: nil, count: gaps.count)
        guard !gaps.isEmpty else { return result }
        let breaks = SubtitleText.breaks(in: text)
        var marks: [Mark] = [], passed = 0.0, cursor = 0
        for (index, character) in text.enumerated() {
            if let kind = breaks[index], kind != .character {
                let (reward, pause) = switch kind {
                case .sentence: (Matching.sentence, Matching.pause)
                case .clause: (Matching.clause, Matching.pause)
                default: switch SubtitleText.newSentenceSign(at: index, in: text) {
                    case .space: (Matching.space, Matching.pause)
                    case .capital: (Matching.capital, Matching.wordPause)
                    case nil: (0, Matching.wordPause)
                    }
                }
                marks.append(.init(weight: passed, position: passed * rate, reward: reward, pause: pause))
            }
            for _ in character.unicodeScalars { passed += weights[cursor]; cursor += 1 }
        }

        func change(_ text: Double, _ audio: Double) -> Double {
            let difference = text - audio
            return difference * difference / (2 * Matching.spread * (min(text, audio) + 0.3))
        }
        // best[m][g]: the best pairing that ends with mark m on gap g.
        var best = [[Double]](repeating: .init(repeating: -.infinity, count: gaps.count), count: marks.count)
        var before = [[(Int, Int)?]](repeating: .init(repeating: nil, count: gaps.count), count: marks.count)
        var chosen: (Int, Int)?, top = 0.0
        for m in marks.indices {
            for g in gaps.indices where abs(marks[m].position - gaps[g].position) <= 4 {
                let reward = marks[m].reward + marks[m].pause * min(1, gaps[g].seconds)
                best[m][g] = reward - change(marks[m].position, gaps[g].position)
                for pg in max(0, g - 3)..<g {
                    for pm in (0..<m).reversed() {
                        if marks[pm].position < gaps[pg].position - 4 { break }
                        guard best[pm][pg] > -.infinity else { continue }
                        let score = best[pm][pg] + reward
                            - change(marks[m].position - marks[pm].position, gaps[g].position - gaps[pg].position)
                        if score > best[m][g] { best[m][g] = score; before[m][g] = (pm, pg) }
                    }
                }
                let score = best[m][g] - change(duration - marks[m].position, duration - gaps[g].position)
                if score > top { top = score; chosen = (m, g) }
            }
        }
        while let (m, g) = chosen { result[g] = marks[m].weight; chosen = before[m][g] }
        return result
    }
}

extension SubtitleText {
    static func characterWeights(_ text: [Character]) -> [Double] {
        let scalars = speakingWeights(String(text))
        var cursor = 0
        return text.map { character in
            let end = min(cursor + character.unicodeScalars.count, scalars.count)
            defer { cursor = end }
            return scalars[cursor..<end].reduce(0, +)
        }
    }
}
