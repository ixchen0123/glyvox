import Foundation

/// Speech the model could not finish, in seconds of the recording. Transcribe marks it and
/// goes on, so one bad passage does not stop a long file; dictation fails there instead.
public struct TranscriptGap: Codable, Sendable, Equatable, Hashable {
    public var start: Double
    public var end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }

    func shifted(by offset: Double) -> Self { .init(start: start + offset, end: end + offset) }

    /// In order, joining a gap that starts where the last one ends.
    static func append(_ gap: Self, to gaps: inout [Self]) {
        if let last = gaps.last, gap.start - last.end < 0.001 { gaps[gaps.count - 1].end = max(last.end, gap.end) }
        else { gaps.append(gap) }
    }

    /// "3:12–3:16", in whole seconds that cover the gap.
    public var timeRange: String {
        func clock(_ value: Double, _ rule: FloatingPointRoundingRule) -> String {
            let seconds = value.isFinite ? Int(max(0, min(value, 359_999)).rounded(rule)) : 0
            return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                : String(format: "%d:%02d", seconds / 60, seconds % 60)
        }
        return clock(start, .down) + "–" + clock(end, .up)
    }

    /// Stands in for the missing speech in copied and exported text.
    public var mark: String { String(localized: "[Couldn’t transcribe \(timeRange)]", bundle: .module) }
}

extension TranscriptDocument {
    /// What a reader sees in order: the turns, and the gaps between them.
    public enum Passage: Hashable, Sendable {
        /// An index into `turns`.
        case turn(Int)
        case gap(TranscriptGap)
    }

    public var passages: [Passage] {
        guard var waiting = gaps?[...], !waiting.isEmpty else { return turns.indices.map(Passage.turn) }
        var result: [Passage] = []
        for (index, turn) in turns.enumerated() {
            while let gap = waiting.first, gap.start <= turn.start {
                result.append(.gap(gap))
                waiting.removeFirst()
            }
            result.append(.turn(index))
        }
        return result + waiting.map(Passage.gap)
    }

    mutating func addGaps(_ new: [TranscriptGap]) {
        guard !new.isEmpty else { return }
        var all = gaps ?? []
        for gap in new { TranscriptGap.append(gap, to: &all) }
        gaps = all
    }

    public var hasGaps: Bool { gaps?.isEmpty == false }

    /// For a finished transcript that misses something.
    public var gapNotice: String? {
        guard hasGaps, stage == .completed else { return nil }
        return String(localized: "Some parts couldn’t be transcribed. The transcript shows where.", bundle: .module)
    }

    /// `text` or `originalText` with a mark where speech is missing. Those two stay the
    /// words alone: search, previews and later work read them.
    public func readableText(original: Bool) -> String {
        guard hasGaps else { return original ? originalText : text }
        return passages.map { passage in
            switch passage {
            case .turn(let index): (original ? turns[index].originalText : turns[index].text).trimmingCharacters(in: .whitespacesAndNewlines)
            case .gap(let gap): gap.mark
            }
        }.joined(separator: "\n")
    }
}

/// One decoded window of a timed transcription, in recording time.
public struct MediaWindow: Sendable, Equatable, ExpressibleByArrayLiteral {
    public var words: [TranscriptWord]
    public var gaps: [TranscriptGap]
    public init(words: [TranscriptWord] = [], gaps: [TranscriptGap] = []) { self.words = words; self.gaps = gaps }
    public init(arrayLiteral elements: TranscriptWord...) { self.init(words: elements) }
}
