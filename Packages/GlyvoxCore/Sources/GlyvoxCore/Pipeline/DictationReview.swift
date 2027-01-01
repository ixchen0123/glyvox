#if os(macOS)
import Foundation

/// The places to check before pasting (AD-190), each with its answers. All
/// ranges address this exact proposal, never a later edit.
public struct DictationReview: Sendable {
    public enum Decision: Sendable { case paste(String), draft(String) }
    public struct Item: Sendable, Equatable {
        /// What the panel offers: the proposal's words or the dictated ones, or,
        /// where both are the same, a field to type the right word.
        public enum Answer: Sendable, Equatable { case choose, type }
        public let reasons: Set<ReviewMark.Reason>
        /// The dictated words, "" where refinement added the text.
        public let original: String
        /// The proposal's words, "" where refinement removed them.
        public let proposed: String
        /// Where the item sits in the proposal; empty where words were removed.
        public let range: NSRange
        public let samples: Range<Int>
        public let isApproximate: Bool

        public var answer: Answer { original == proposed ? .type : .choose }
        /// The speech model was unsure, or a speech guard changed the text here.
        public var mayBeMisheard: Bool { !reasons.isDisjoint(with: [.uncertain, .recognition]) }

        public init(reasons: Set<ReviewMark.Reason>, original: String, proposed: String,
                    range: NSRange, samples: Range<Int> = 0..<0, isApproximate: Bool = false) {
            self.reasons = reasons
            self.original = original
            self.proposed = proposed
            self.range = range
            self.samples = samples
            self.isApproximate = isApproximate
        }
    }
    public let original: String
    public let proposed: String
    /// Check marks only, in text order, at most `ReviewMarks.maximumListed`.
    /// Rewording never opens the panel and is never listed.
    public let items: [Item]
    /// Check marks beyond `ReviewMarks.maximumListed`.
    public let unlisted: Int

    public init(original: String, proposed: String, items: [Item], unlisted: Int = 0) {
        self.original = original
        self.proposed = proposed
        self.items = items
        self.unlisted = unlisted
    }

    /// WhisperKit can decode a caption from padding after the recording.
    /// Allow one 20 ms timestamp step of rounding at the boundary. A normal
    /// segment that merely runs past the end is not enough to flag speech.
    static func unsupportedEnding(in transcript: Transcript, sampleCount: Int) -> Int? {
        guard sampleCount > 0, transcript.engine.hasPrefix("whisperkit:"),
              transcript.cues.count > 1, let cue = transcript.cues.last,
              cue.start.isFinite, cue.end.isFinite, cue.end > cue.start else { return nil }
        let duration = Double(sampleCount) / 16_000
        guard cue.start >= duration - 0.02, cue.end > duration + 0.25,
              KnownHallucination.matches(cue.text),
              KnownHallucination.normalized(transcript.text).hasSuffix(KnownHallucination.normalized(cue.text))
        else { return nil }
        return transcript.cues.count - 1
    }

    /// Match from both ends. If the recognizer dropped a repeated word, a greedy
    /// one-way search alone could replay the wrong occurrence as exact evidence.
    private static func align(_ cues: [Transcript.Cue], with raw: NSString) -> [Int: NSRange] {
        var ranges: [Int: NSRange] = [:]
        let options: NSString.CompareOptions = [.caseInsensitive, .widthInsensitive]
        var left = 0
        for (index, cue) in cues.enumerated() {
            let needle = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty, left < raw.length else { continue }
            let match = raw.range(of: needle, options: options, range: NSRange(location: left, length: raw.length - left))
            guard match.location != NSNotFound else { continue }
            ranges[index] = match
            left = NSMaxRange(match)
        }
        var right = raw.length
        for index in cues.indices.reversed() {
            let needle = cues[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }
            let match = raw.range(of: needle, options: options.union(.backwards), range: NSRange(location: 0, length: right))
            if ranges[index] != match { ranges[index] = nil }
            if match.location != NSNotFound { right = match.location }
        }
        return ranges
    }

    private static func occurrences(of text: String, in raw: NSString) -> [NSRange] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var found: [NSRange] = [], start = 0
        while start < raw.length {
            let match = raw.range(of: needle, options: [.caseInsensitive, .widthInsensitive],
                                  range: NSRange(location: start, length: raw.length - start))
            guard match.location != NSNotFound else { break }
            found.append(match)
            start = NSMaxRange(match)
        }
        return found
    }

    /// Joins unsure ranges separated only by whitespace, so a run of unsure
    /// words (engines report them word by word) is one place to check.
    static func joined(_ ranges: [NSRange], in text: NSString) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { ($0.location, $0.length) < ($1.location, $1.length) }) {
            guard let last = result.last else { result.append(range); continue }
            let gapStart = NSMaxRange(last)
            let between = range.location > gapStart
                ? text.substring(with: NSRange(location: gapStart, length: range.location - gapStart)) : ""
            if between.allSatisfy(\.isWhitespace) {
                result[result.count - 1] = NSUnionRange(last, range)
            } else {
                result.append(range)
            }
        }
        return result
    }

    public init(transcript: Transcript, final: String, flags: [DictationFlag] = [], sampleCount: Int,
                cueIndices: [Int: Int] = [:], dictionary: [DictionaryEntry] = [], recentTerms: [String] = [], speechLanguages: [String] = []) {
        original = transcript.text
        proposed = final
        let raw = transcript.text as NSString, output = final as NSString
        let ranges = Self.align(transcript.cues, with: raw)
        let ending = Self.unsupportedEnding(in: transcript, sampleCount: sampleCount)
        let uncertain = Self.joined(transcript.cues.indices.flatMap { index -> [NSRange] in
            guard transcript.cues[index].uncertain || index == ending else { return [] }
            if let range = ranges[index] { return [range] }
            // Unsure which occurrence the cue was: mark every one rather than none.
            return Self.occurrences(of: transcript.cues[index].text, in: raw)
        }, in: raw)
        let cueFlags = Set(cueIndices.keys)
        let result = ReviewMarks.compare(
            raw: transcript.text, final: final, uncertain: uncertain,
            identifiers: flags.filter { $0.kind == .identifier }.map(\.text),
            recognition: flags.indices.contains { flags[$0].kind == .recognition && !cueFlags.contains($0) },
            dictionary: dictionary, recentTerms: recentTerms, speechLanguages: speechLanguages)
        unlisted = result.hiddenChecks

        let timed: [(NSRange, Transcript.Cue)] = transcript.cues.enumerated().compactMap { index, cue in
            guard let match = ranges[index], cue.start.isFinite, cue.end.isFinite, cue.start >= 0,
                  cue.end > cue.start, cue.end <= Double(sampleCount) / 16_000 else { return nil }
            return (match, cue)
        }
        let endingRange = ending.flatMap { ranges[$0] }
        items = result.marks.filter { $0.level == .check }.map { mark in
            let source = mark.source
            // Every cue the place covers: a run of unsure words plays as one clip.
            let evidence = source.flatMap { span -> (span: NSRange, start: Double, end: Double, approximate: Bool)? in
                let covering = timed.filter { NSIntersectionRange($0.0, span).length > 0 }
                guard let first = covering.first, let last = covering.last else { return nil }
                return (NSUnionRange(first.0, last.0), first.1.start, max(first.1.end, last.1.end),
                        covering.contains { $0.1.isApproximate })
            }
            // Added words have no source cue. Estimate from their place in the proposal.
            let position = source?.location ?? mark.range.location
            let length = max(1, source == nil ? output.length : raw.length)
            var center = Double(position) / Double(length) * Double(sampleCount)
            var approximate = true
            if let evidence, let source {
                let span = evidence.span
                let fraction = Double(source.location - span.location + source.length / 2) / Double(max(1, span.length))
                let duration = evidence.end - evidence.start
                approximate = evidence.approximate || duration > 3 || NSMaxRange(source) > NSMaxRange(span)
                center = (evidence.start + duration * (approximate ? min(1, max(0, fraction)) : 0.5)) * 16_000
            }
            // A cue outside the recording can only point back to its audible tail.
            if let endingRange, let source, NSIntersectionRange(endingRange, source).length > 0 {
                approximate = true
                center = Double(sampleCount)
            }
            let size = min(sampleCount, approximate ? 96_000 : 64_000)
            let start = min(sampleCount - size, max(0, Int(min(Double(sampleCount), center)) - size / 2))
            return Item(reasons: mark.reasons, original: mark.original, proposed: mark.proposed,
                        range: mark.range, samples: start..<(start + size), isApproximate: approximate)
        }
    }
}
#endif
