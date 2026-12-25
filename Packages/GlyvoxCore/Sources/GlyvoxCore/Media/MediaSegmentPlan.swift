import Foundation

/// Disjoint, frame-aligned coverage of a recording. Overlap is decoded once and
/// retained as ambiguous, while unlabelled audio remains available to ASR.
/// Segments may be long: `MediaJobRunner` cuts them into windows at pauses (AD-392).
public enum MediaSegmentPlan {
    public struct Segment: Sendable, Equatable {
        public let startFrame: Int
        public let endFrame: Int
        public let speaker: String?
        /// Frames where someone else speaks too.
        public let overlaps: [Range<Int>]
        public var overlapping: Bool { !overlaps.isEmpty }
        public var start: Double { Double(startFrame) / 16_000 }
        public var end: Double { Double(endFrame) / 16_000 }

        /// One interjection does not mark every window of a long monologue.
        public func overlaps(in window: Range<Int>) -> Bool { overlaps.contains { $0.overlaps(window) } }
    }

    public static func make(duration: Double, speakers: [SpeakerInterval]) -> [Segment] {
        partition(duration: duration, speakers: speakers, primarySpeaker: false)
    }

    /// ASR needs a speech turn, not a separate request for every overlap edge.
    /// Keep the longest active utterance as the estimated primary speaker, retain
    /// overlap warnings, and bridge only short pauses by that same speaker.
    /// Uncovered audio is excluded only when callers explicitly use diarization.
    public static func speechTurns(duration: Double, speakers: [SpeakerInterval]) -> [Segment] {
        var turns: [Segment] = []
        for piece in partition(duration: duration, speakers: speakers, primarySpeaker: true) where piece.speaker != nil {
            if let previous = turns.last, previous.speaker == piece.speaker,
               piece.startFrame - previous.endFrame <= 8_000 {
                turns[turns.count - 1] = Segment(startFrame: previous.startFrame, endFrame: piece.endFrame,
                    speaker: piece.speaker, overlaps: previous.overlaps + piece.overlaps)
            } else { turns.append(piece) }
        }
        return turns
    }

    private static func partition(duration: Double, speakers: [SpeakerInterval], primarySpeaker: Bool) -> [Segment] {
        guard duration.isFinite, duration > 0, duration <= MediaConfiguration.maximumDuration else { return [] }
        let total = Int((duration * 16_000).rounded())
        var events: [Int: [(Int, Int)]] = [0: [], total: []]
        for (index, interval) in speakers.enumerated() where interval.start.isFinite && interval.end.isFinite && !interval.speaker.isEmpty {
            let start = Int((min(duration, max(0, interval.start)) * 16_000).rounded())
            let end = Int((min(duration, max(0, interval.end)) * 16_000).rounded())
            guard end > start else { continue }
            events[start, default: []].append((index, 1))
            events[end, default: []].append((index, -1))
        }
        let boundaries = events.keys.sorted()
        var active: [Int: SpeakerInterval] = [:]
        var result: [Segment] = []
        for index in boundaries.indices.dropLast() {
            let start = boundaries[index], end = boundaries[index + 1]
            for (interval, change) in events[start] ?? [] {
                active[interval] = change > 0 ? speakers[interval] : nil
            }
            // Unassigned activity keeps the audio decodable but is not another
            // identity. It cannot win a tie or create an overlap with a known voice.
            var identities = Set(active.values.map(\.speaker))
            if identities.count > 1 { identities.remove(SpeakerInterval.unassigned) }
            let speaker: String?
            if primarySpeaker && identities.count > 1 {
                speaker = active.values
                    .filter { $0.speaker != SpeakerInterval.unassigned }
                    .sorted {
                        let lhs = $0.end - $0.start, rhs = $1.end - $1.start
                        return lhs == rhs ? $0.speaker < $1.speaker : lhs > rhs
                    }.first?.speaker
            } else { speaker = identities.count == 1 ? identities.first : nil }
            let overlapping = identities.count > 1
            if let last = result.last, last.endFrame == start, last.speaker == speaker,
               last.overlapping == overlapping {
                result[result.count - 1] = Segment(startFrame: last.startFrame, endFrame: end,
                                                   speaker: speaker, overlaps: overlapping ? [last.startFrame..<end] : [])
            } else { result.append(Segment(startFrame: start, endFrame: end, speaker: speaker, overlaps: overlapping ? [start..<end] : [])) }
        }
        return result
    }
}

/// Under Auto, Transcribe decodes each speaker segment on its own. A one-word reply
/// carries too little audio to identify its language, and Qwen wrote Japanese うん
/// as Chinese 嗯 (AD-117). Once longer segments show the recording's language,
/// shorter ones reuse it; an explicit language or an engine without language
/// control is left alone.
public struct MediaLanguageLock: Sendable {
    public static let shortSegmentSeconds = 4.0
    static let minimumEvidenceLetters = 30
    private var evidence = ""
    public private(set) var language: String?

    public init(words: [TranscriptWord] = []) {
        for word in words { observe(word.text, seconds: word.end - word.start) }
    }

    public mutating func observe(_ text: String, seconds: Double) {
        guard language == nil, seconds >= Self.shortSegmentSeconds else { return }
        evidence += text
        guard evidence.unicodeScalars.filter({ $0.properties.isAlphabetic }).count >= Self.minimumEvidenceLetters,
              let detected = RefinementFidelity.dominantLanguage(evidence) else { return }
        language = (try? SpeechLanguagePolicy.canonicalLanguage(detected)) ?? nil
    }

    public func config(for config: ASRConfig, seconds: Double) -> ASRConfig {
        guard seconds < Self.shortSegmentSeconds, let language,
              (try? SpeechLanguagePolicy.resolve(config))?.isAutomatic == true else { return config }
        var locked = config
        locked.language = language
        return (try? SpeechLanguagePolicy.resolve(locked)) == nil ? config : locked
    }
}
