#if os(macOS)
import Foundation

/// One immutable proposal. All ranges address this exact proposal, never a later edit.
public struct DictationReview: Sendable {
    public enum Decision: Sendable { case paste(String), draft(String) }
    public struct Item: Sendable {
        public let kind: DictationFlag.Kind
        public let original: String
        public let proposed: String
        public let context: String
        public let range: NSRange?
        public let samples: Range<Int>
        public let isApproximate: Bool
    }
    public let original: String
    public let proposed: String
    public let items: [Item]
    /// No partial checklist when the full set of changes cannot be shown.
    public let exceedsItemLimit: Bool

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

    private struct Token {
        let value: String
        let range: NSRange
    }

    private static func amounts(_ text: NSString) -> [Token] {
        HighRiskFlags.digitRun.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            .map { Token(value: text.substring(with: $0.range), range: $0.range) }
    }

    // ASR cues may be subword pieces. A replay time does not make "fri"
    // a safe range to replace in "Friday". Leave those changes to the full editor.
    private static let recognitionWord = try! NSRegularExpression(
        pattern: #"[\p{Latin}\p{M}\p{Nd}_]+(?:[’'._/:#+-][\p{Latin}\p{M}\p{Nd}_]+)*"#)

    private static func completeCue(_ span: NSRange, in text: NSString) -> Bool {
        guard span.length > 0, text.rangeOfComposedCharacterSequences(for: span) == span else { return false }
        let all = NSRange(location: 0, length: text.length)
        return !recognitionWord.matches(in: text as String, range: all).contains { match in
            let overlap = NSIntersectionRange(match.range, span)
            return overlap.length > 0 && overlap != match.range
        }
    }

    /// A changed amount or negation must cover a whole token. In a rephrased
    /// sentence, "5" inside "15" and "not" inside "notes" are not evidence.
    private static func locate(_ flag: DictationFlag, in text: NSString) -> (first: NSRange?, unique: NSRange?) {
        let options: NSString.CompareOptions = [.caseInsensitive, .widthInsensitive]
        let pattern: NSRegularExpression
        switch flag.kind {
        case .identifier, .newTerm: pattern = HighRiskFlags.latinWord
        case .number: pattern = HighRiskFlags.digitRun
        case .negation: pattern = HighRiskFlags.negativeToken
        case .recognition:
            let first = text.range(of: flag.text, options: options)
            guard first.location != NSNotFound, completeCue(first, in: text) else { return (nil, nil) }
            let last = text.range(of: flag.text, options: options.union(.backwards))
            return (first, first == last ? first : nil)
        }
        let all = NSRange(location: 0, length: text.length)
        var first: NSRange?
        for match in pattern.matches(in: text as String, range: all) {
            let token = text.substring(with: match.range).replacingOccurrences(of: "’", with: "'")
            guard token.compare(flag.text, options: options) == .orderedSame else { continue }
            if first != nil { return (first, nil) }
            first = match.range
        }
        return (first, first)
    }

    /// A substring inside a longer identifier is not a match. Offer the
    /// whole original only if a single token changed in the same sentence.
    private static func changedIdentifier(_ raw: NSString, _ output: NSString, at proposed: NSRange) -> NSRange? {
        func tokens(_ text: NSString) -> [Token] {
            HighRiskFlags.latinWord.matches(in: text as String, range: NSRange(location: 0, length: text.length))
                .map { Token(value: text.substring(with: $0.range), range: $0.range) }
        }
        let before = tokens(raw), after = tokens(output)
        guard before.count == after.count, let index = after.firstIndex(where: { $0.range == proposed }),
              HighRiskFlags.isIdentifier(before[index].value),
              context(of: raw, around: [before[index]]) == context(of: output, around: [after[index]]) else { return nil }
        return before[index].range
    }

    /// Numeric substitutions are safe only while the surrounding words stay in place.
    /// Keep currency, signs, and unit symbols. Ignore spacing and sentence punctuation.
    private static func context(of text: NSString, around tokens: [Token]) -> [String] {
        var offset = 0
        let ignored = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?。。，、！？"))
        return (tokens.map(\.range) + [NSRange(location: text.length, length: 0)]).map { range in
            let gap = text.substring(with: NSRange(location: offset, length: range.location - offset))
            offset = NSMaxRange(range)
            return gap.components(separatedBy: ignored).joined().lowercased()
        }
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

    init(transcript: Transcript, final: String, flags: [DictationFlag], sampleCount: Int,
         cueIndices: [Int: Int] = [:], overflow: Bool = false) {
        original = transcript.text
        proposed = final
        guard !overflow else {
            exceedsItemLimit = true
            items = []
            return
        }
        let raw = transcript.text as NSString, output = final as NSString
        let ranges = Self.align(transcript.cues, with: raw)
        let timed: [(NSRange, Transcript.Cue)] = transcript.cues.enumerated().compactMap { index, cue in
            guard let match = ranges[index], cue.start.isFinite, cue.end.isFinite, cue.start >= 0,
                  cue.end > cue.start, cue.end <= Double(sampleCount) / 16_000 else { return nil }
            return (match, cue)
        }
        let unsupportedEnding = Self.unsupportedEnding(in: transcript, sampleCount: sampleCount)
        var result: [Item] = []
        var truncated = false
        func add(_ kind: DictationFlag.Kind, _ before: String, _ after: String, _ source: NSRange?, _ range: NSRange?, _ context: String,
                 estimatedLocation: Int? = nil, replayEnd: Bool = false) {
            guard result.count < HighRiskFlags.maximumStored else {
                truncated = true
                return
            }
            let evidence = source.flatMap { span in timed.first { NSIntersectionRange($0.0, span).length > 0 } }
            // A new amount or term has no corresponding source cue. Estimate
            // from its location in the proposal rather than replaying the start.
            let position = source?.location ?? range?.location ?? estimatedLocation ?? 0
            let length = max(1, source == nil ? output.length : raw.length)
            var center = Double(position) / Double(length) * Double(sampleCount)
            var approximate = true
            if let (span, cue) = evidence, let source {
                let fraction = Double(source.location - span.location + source.length / 2) / Double(max(1, span.length))
                let duration = cue.end - cue.start
                approximate = cue.isApproximate || duration > 3 || NSMaxRange(source) > NSMaxRange(span)
                center = (cue.start + duration * (approximate ? min(1, max(0, fraction)) : 0.5)) * 16_000
            }
            // A cue outside the recording can only point back to its audible tail.
            if replayEnd {
                approximate = true
                center = Double(sampleCount)
            }
            let size = min(sampleCount, approximate ? 96_000 : 64_000)
            let start = min(sampleCount - size, max(0, Int(min(Double(sampleCount), center)) - size / 2))
            result.append(Item(kind: kind, original: before, proposed: after, context: context, range: range,
                               samples: start..<(start + size), isApproximate: approximate))
        }

        // Pair by ordinal only for equally long number sequences. In particular,
        // "3 then 3" → "3 then 5" must select the second occurrence.
        var amountsHandled = false
        if flags.contains(where: { $0.kind == .number }) {
            let old = Self.amounts(raw), new = Self.amounts(output)
            if old.count == new.count, Self.context(of: raw, around: old) == Self.context(of: output, around: new) {
                for (a, b) in zip(old, new) where a.value.compare(b.value, options: .widthInsensitive) != .orderedSame {
                    let start = max(0, b.range.location - 12)
                    let end = min(output.length, NSMaxRange(b.range) + 12)
                    let context = output.substring(with: output.rangeOfComposedCharacterSequences(
                        for: NSRange(location: start, length: end - start)))
                    add(.number, a.value, b.value, a.range, b.range, context)
                    if truncated { break }
                }
                amountsHandled = !result.isEmpty
            }
        }
        let unchanged = transcript.text.utf8.elementsEqual(final.utf8)
        for (flagIndex, flag) in flags.enumerated() where !(amountsHandled && flag.kind == .number) {
            if truncated { break }
            let old = Self.locate(flag, in: raw), new = Self.locate(flag, in: output)
            let cue = cueIndices[flagIndex]
            if flag.kind == .identifier, old.first == nil, let target = new.unique,
               let source = Self.changedIdentifier(raw, output, at: target),
               !result.contains(where: { $0.range.map { NSIntersectionRange($0, target).length > 0 } ?? false }) {
                add(.identifier, raw.substring(with: source), output.substring(with: target), source, target, flag.snippet)
                continue
            }
            let source = cue.flatMap { ranges[$0] } ?? old.unique
            // Only offer a one-click replacement when its correspondence is
            // known. A removed word or a moved "not" needs context, not a guess.
            var editable: NSRange?
            if flag.kind != .negation, flag.kind != .number, let source {
                if unchanged, cue != nil {
                    if flag.kind != .recognition || Self.completeCue(source, in: raw) { editable = source }
                } else if old.unique != nil { editable = new.unique }
            }
            if let editable, result.contains(where: { $0.range.map { NSIntersectionRange($0, editable).length > 0 } ?? false }) { continue }
            let before = (source ?? old.first).map { raw.substring(with: $0) } ?? ""
            let after = (editable ?? new.first).map { output.substring(with: $0) } ?? ""
            add(flag.kind, before, after, source, editable, flag.snippet, estimatedLocation: new.unique?.location,
                replayEnd: cue != nil && cue == unsupportedEnding)
        }
        exceedsItemLimit = truncated
        items = truncated ? [] : result.sorted { ($0.range?.location ?? Int.max) < ($1.range?.location ?? Int.max) }
    }
}
#endif
