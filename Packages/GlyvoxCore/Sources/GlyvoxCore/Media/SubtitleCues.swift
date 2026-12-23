import Foundation

/// One subtitle: whole milliseconds, so rounding cannot make two of them overlap.
struct SubtitleCue: Equatable {
    var start: Int
    var end: Int
    var speaker: String?
    var text: String
}

/// Cuts transcript turns into subtitles of about 1 to 7 seconds and at most about
/// 84 Latin or 32 wide characters. Turns stay as they are everywhere else.
enum SubtitleCues {
    static func make(_ document: TranscriptDocument) -> [SubtitleCue] {
        let groups = TranscriptTurn.groupedWords(document.words, gaps: document.gaps ?? [])
        var cues: [(cue: SubtitleCue, limit: Int)] = []
        for (index, turn) in document.turns.enumerated() {
            let text = turn.text.map { $0.isNewline ? " " : $0 }
            // A lone mark from the recognizer is not worth a subtitle.
            guard text.contains(where: { !$0.isWhitespace && !$0.isPunctuation }) else { continue }
            var words = groups.indices.contains(index) ? groups[index].words : []
            if words.isEmpty || groups[index].turn.originalText != turn.originalText || groups[index].turn.start != turn.start {
                words = [.init(start: turn.start, end: max(turn.start, turn.end),
                               text: turn.originalText.isEmpty ? turn.text : turn.originalText, timing: .segment)]
            }
            let timeline = SubtitleTimeline(words: words).mapped(to: text)
            let bounds = milliseconds(turn.start)...max(milliseconds(turn.start) + 1, milliseconds(turn.end))
            for range in cut(text, timeline) {
                let start = min(max(milliseconds(timeline.starts[range.lowerBound]), bounds.lowerBound), bounds.upperBound - 1)
                let end = min(max(milliseconds(timeline.ends[range.upperBound - 1]), start + 1), bounds.upperBound)
                cues.append((.init(start: start, end: end, speaker: turn.speaker, text: String(text[range])), bounds.upperBound))
            }
        }
        return separate(cues)
    }

    /// Ranges without surrounding spaces, chosen together so that the cuts fall at
    /// the best punctuation the length limits allow.
    private static func cut(_ text: [Character], _ timeline: SubtitleTimeline) -> [Range<Int>] {
        let breaks = SubtitleText.breaks(in: text)
        let first = text.firstIndex { !$0.isWhitespace }!, end = text.lastIndex { !$0.isWhitespace }! + 1
        let edges = [first] + breaks.indices.filter { breaks[$0] != nil && $0 > first && $0 < end } + [end]
        // The last visible character before each edge.
        let lasts = edges.map { edge -> Int in
            var index = edge - 1
            while index > first, text[index].isWhitespace { index -= 1 }
            return max(first, index)
        }
        var widths = [0.0]
        for character in text { widths.append(widths.last! + SubtitleText.width(character)) }
        let pauses = edges.indices.map { $0 == 0 || edges[$0] == end ? 0 : max(0, timeline.starts[edges[$0]] - timeline.ends[lasts[$0]]) }
        // What keeping an edge inside a cue costs: sentences and pauses should separate cues.
        let kept = edges.indices.map { edge in
            (edges[edge] < end && breaks[edges[edge]] == .sentence ? 1.5 : 0) + (pauses[edge] >= 0.6 ? 2 * min(3, pauses[edge]) : 0)
        }
        func cost(_ kind: SubtitleText.Break?, pause: Double) -> Double {
            let base: Double = switch kind {
            case .sentence, nil: 0
            case .clause: 1
            case .space: 3
            case .word: 3.5
            case .character: 8
            }
            return max(min(base, 0.3), base - 4 * min(0.5, pause))
        }
        var best = [Double](repeating: .infinity, count: edges.count), from = [Int](repeating: 0, count: edges.count)
        best[0] = 0
        for edge in edges.indices.dropFirst() {
            let closing = edges[edge] < end ? cost(breaks[edges[edge]], pause: pauses[edge]) : 0
            var inside = 0.0
            for start in (0..<edge).reversed() {
                let width = (widths[lasts[edge] + 1] - widths[edges[start]]) / SubtitleText.maximumWidth
                // Text that has no cut inside the limit stays whole.
                if width > 1, start < edge - 1 { break }
                let seconds = max(0, timeline.ends[lasts[edge]] - timeline.starts[edges[start]])
                var total = best[start] + closing + inside + 1 + 0.6 * width * width
                if seconds > 7 { total += 6 + 4 * (seconds - 7) }
                if seconds < 1 { total += 4 * (1 - seconds) }
                if total < best[edge] { best[edge] = total; from[edge] = start }
                inside += kept[start]
            }
        }
        var result: [Range<Int>] = [], edge = edges.count - 1
        while edge > 0 { result.append(edges[from[edge]]..<(lasts[edge] + 1)); edge = from[edge] }
        return result.reversed()
    }

    /// Increasing, separate cues. Turns of different speakers can overlap; the
    /// earlier cue then ends where the next one starts.
    private static func separate(_ source: [(cue: SubtitleCue, limit: Int)]) -> [SubtitleCue] {
        let sorted = source.enumerated().sorted { ($0.element.cue.start, $0.offset) < ($1.element.cue.start, $1.offset) }.map(\.element)
        var cues: [SubtitleCue] = []
        for (index, item) in sorted.enumerated() {
            var cue = item.cue
            if let last = cues.last, cue.start < last.end {
                if cue.start - last.start < 300 {
                    // Too close to show one after the other: share the time.
                    cue.start = min(max(last.start + 1, (last.start + max(last.end, cue.end)) / 2), max(last.start + 1, cue.end - 1))
                }
                cues[cues.count - 1].end = min(last.end, cue.start)
            }
            cue.end = max(cue.end, cue.start + 1)
            // A short cue stays on screen for a second when nothing follows it.
            let next = index + 1 < sorted.count ? sorted[index + 1].cue.start : .max
            cue.end = max(cue.end, min(cue.start + 1000, item.limit, next))
            cues.append(cue)
        }
        return cues
    }

    private static func milliseconds(_ seconds: Double) -> Int { Int((max(0, seconds.isFinite ? seconds : 0) * 1000).rounded()) }
}
