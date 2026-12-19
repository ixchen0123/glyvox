#if os(macOS)
import Foundation

/// One immutable proposal. All ranges address this exact proposal, never a later edit.
public struct DictationReview: Sendable {
    public enum Decision: Sendable { case paste(String), draft(String) }
    public struct Item: Sendable {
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

    private struct Token {
        let value: String
        let range: NSRange
    }

    private static func amounts(_ text: NSString) -> [Token] {
        HighRiskFlags.digitRun.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            .map { Token(value: text.substring(with: $0.range), range: $0.range) }
    }

    /// Cues must match in order. A decoder can remove repetitions or change
    /// spelling, so an unmapped cue must never become an exact seek position.
    init(transcript: Transcript, final: String, flags: [DictationFlag], sampleCount: Int) {
        original = transcript.text
        proposed = final
        let raw = transcript.text as NSString, output = final as NSString
        var timed: [(NSRange, Transcript.Cue)] = []
        var offset = 0
        for cue in transcript.cues {
            let needle = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty, offset < raw.length, cue.start.isFinite, cue.end.isFinite,
                  cue.start >= 0, cue.end > cue.start, cue.start < Double(sampleCount) / 16_000 else { continue }
            let match = raw.range(of: needle, options: [.caseInsensitive, .widthInsensitive],
                                  range: NSRange(location: offset, length: raw.length - offset))
            guard match.location != NSNotFound else { continue }
            timed.append((match, cue))
            offset = NSMaxRange(match)
        }
        var result: [Item] = []
        func add(_ before: String, _ after: String, _ source: NSRange?, _ range: NSRange?, _ context: String) {
            guard result.count < HighRiskFlags.maximumStored else { return }
            let evidence = source.flatMap { span in timed.first { NSIntersectionRange($0.0, span).length > 0 } }
            let position = source?.location ?? range?.location ?? 0
            let length = max(1, source == nil ? output.length : raw.length)
            var center = Double(position) / Double(length) * Double(sampleCount)
            var approximate = true
            if let (span, cue) = evidence, let source {
                let fraction = Double(source.location - span.location + source.length / 2) / Double(max(1, span.length))
                let duration = cue.end - cue.start
                approximate = duration > 3 || NSMaxRange(source) > NSMaxRange(span)
                center = (cue.start + duration * (approximate ? min(1, max(0, fraction)) : 0.5)) * 16_000
            }
            let size = min(sampleCount, approximate ? 96_000 : 64_000)
            let start = min(sampleCount - size, max(0, Int(min(Double(sampleCount), center)) - size / 2))
            result.append(Item(original: before, proposed: after, context: context, range: range,
                               samples: start..<(start + size), isApproximate: approximate))
        }

        // Pair by ordinal only for equally long number sequences. In particular,
        // "3 then 3" → "3 then 5" must select the second occurrence.
        var amountsHandled = false
        if flags.contains(where: { $0.kind == .number }) {
            let old = Self.amounts(raw), new = Self.amounts(output)
            if old.count == new.count {
                for (a, b) in zip(old, new) where a.value.compare(b.value, options: .widthInsensitive) != .orderedSame {
                    let start = max(0, b.range.location - 12)
                    let end = min(output.length, NSMaxRange(b.range) + 12)
                    let context = output.substring(with: output.rangeOfComposedCharacterSequences(
                        for: NSRange(location: start, length: end - start)))
                    add(a.value, b.value, a.range, b.range, context)
                }
                amountsHandled = !result.isEmpty
            }
        }
        for flag in flags where !(amountsHandled && flag.kind == .number) {
            let old = raw.range(of: flag.text, options: [.caseInsensitive, .widthInsensitive])
            let new = output.range(of: flag.text, options: [.caseInsensitive, .widthInsensitive])
            let source = old.location == NSNotFound ? nil : old
            let present = new.location != NSNotFound
            let unique = present && output.range(of: flag.text, options: [.caseInsensitive, .widthInsensitive, .backwards]) == new
            // Only offer a one-click replacement when its correspondence is
            // known. A removed word or a moved "not" needs context, not a guess.
            let editable = unique && flag.kind != .negation && flag.kind != .number
            if editable, result.contains(where: { $0.range.map { NSIntersectionRange($0, new).length > 0 } ?? false }) { continue }
            let before = source.map { raw.substring(with: $0) } ?? ""
            let after = present ? output.substring(with: new) : ""
            add(before, after, source, editable && source != nil ? new : nil, flag.snippet)
        }
        items = result.sorted { ($0.range?.location ?? Int.max) < ($1.range?.location ?? Int.max) }
    }
}
#endif
