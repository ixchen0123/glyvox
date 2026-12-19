import Foundation

extension LocalSpeakerDiarizer {
    /// Solo frames from one 10-second segmenter window. Labels are never
    /// compared between windows: only boundaries and the A-B-A relationship are.
    struct BriefChange {
        let start: Double
        let end: Double?

        static func detect(second: Int, frames: [Int]) -> Self? {
            guard frames.count == 589, frames.filter({ $0 == -2 }).count <= 12 else { return nil }
            var runs: [(voice: Int, first: Int, last: Int, count: Int)] = []
            for (index, voice) in frames.enumerated() where voice >= 0 {
                if runs.last?.voice == voice {
                    runs[runs.count - 1].last = index
                    runs[runs.count - 1].count += 1
                } else {
                    runs.append((voice, index, index, 1))
                }
            }
            runs.removeAll { $0.count < 6 }
            guard (2...3).contains(runs.count), runs.allSatisfy({ $0.count >= 35 }),
                  runs[0].voice != runs[1].voice, runs.count == 2 || runs[0].voice == runs[2].voice else { return nil }
            var bounds: [Double] = []
            for (left, right) in zip(runs, runs.dropFirst()) {
                guard right.first - left.last <= 80 else { return nil }
                bounds.append(Double(second) + Double(right.first + left.last + 1) * 5 / 589)
            }
            return .init(start: bounds[0], end: bounds.count == 2 ? bounds[1] : nil)
        }

        func agrees(with other: Self) -> Bool {
            guard abs(start - other.start) <= 0.35 else { return false }
            if let end, let last = other.end { return abs(end - last) <= 0.35 }
            return end == nil && other.end == nil
        }

        func assign(in intervals: [SpeakerInterval]) -> [SpeakerInterval] {
            guard let original = intervals.first?.speaker, original != SpeakerInterval.unassigned,
                  intervals.allSatisfy({ $0.speaker == original }) else { return intervals }
            let alternate = original == "1" ? "2" : "1"
            var result: [SpeakerInterval] = []
            for span in intervals {
                let cuts = [start, end ?? .infinity].filter { $0 > span.start && $0 < span.end }
                for (a, b) in zip([span.start] + cuts, cuts + [span.end]) {
                    let changed = a >= start && a < (end ?? .infinity)
                    result.append(.init(start: a, end: b, speaker: changed ? alternate : original))
                }
            }
            return result
        }
    }

    /// Match levels only for a corroborating speaker pass. Never modify the
    /// recording, ASR samples or time base. Interpolate between one-second RMS
    /// estimates and cap gain so quiet rooms are not amplified without bound.
    static func balanced(_ samples: [Float]) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        let step = 16_000
        var gains: [Float] = []
        for i in stride(from: 0, to: samples.count, by: step) {
            try Task.checkCancellation()
            let chunk = samples[i..<min(i + step, samples.count)]
            var energy = 0.0, peak: Float = 0
            for x in chunk {
                energy += Double(x) * Double(x)
                peak = max(peak, abs(x))
            }
            let rms = Float(sqrt(energy / Double(step)))
            gains.append(min(6, 0.93 / max(peak, 0.01), max(0.25, 0.07 / max(0.01, rms))))
        }
        var result = samples
        for i in 0...gains.count {
            try Task.checkCancellation()
            let first = i * step - step / 2
            let left = gains[max(0, i - 1)], right = gains[min(i, gains.count - 1)]
            guard first < samples.count else { break }
            for j in max(0, first)..<min(first + step, samples.count) {
                let gain = left + (right - left) * Float(j - first) / Float(step)
                result[j] = min(1, max(-1, samples[j] * gain))
            }
        }
        return result
    }
}

extension LocalSpeakerDiarizer {
    /// Revisit a single cluster or a session dominated by one voice. No assumptions
    /// about the identities assigned by a different pass.
    static func eligibleClusters(_ intervals: [SpeakerInterval]) -> Int? {
        guard !intervals.contains(where: { $0.speaker == SpeakerInterval.unassigned }) else { return nil }
        let groups = Dictionary(grouping: intervals, by: \.speaker)
        if groups.count == 1 { return 1 }
        guard (2..<MediaConfiguration.speakerCountRange.upperBound).contains(groups.count) else { return nil }
        let lengths = groups.values.map { spans in spans.reduce(0.0) { $0 + $1.end - $1.start } }
        let dominantShare = groups.count == 2 ? 0.8 : 0.5
        return (lengths.max() ?? 0) >= dominantShare * lengths.reduce(0, +) ? groups.count : nil
    }
}

extension LocalSpeakerDiarizer.WindowEvidence {
    /// A single switch mid-recording is a common artifact when forcing two
    /// clusters on a speaker who changes volume. Both labels must recur together
    /// in windows separated by two seconds. Adjacent windows can be
    /// explained by a single short interruption straddling their boundary.
    func supportsPair(_ intervals: [SpeakerInterval]) -> Bool {
        var first: Int?
        for second in multiple.sorted() {
            if let first, second - first < 12 { continue }
            var times: [String: Double] = [:]
            for span in intervals where span.speaker != SpeakerInterval.unassigned {
                let duration = min(span.end, Double(second + 10)) - max(span.start, Double(second))
                if duration > 0 { times[span.speaker, default: 0] += duration }
            }
            if times.values.filter({ $0 >= 0.7 }).count == 2 {
                if first != nil { return true }
                first = second
            }
        }
        return false
    }

    func canCheckLevels(groups: Int) -> Bool {
        guard let first = multiple.min(), let last = multiple.max(), last - first >= 10,
              multiple.count >= 4 else { return false }
        return groups == 1 || (groups == 2 && !triples.isEmpty)
    }

    /// Every original label must still have a distinct majority match. The
    /// extra label must explain existing speech and have independent solo time.
    func corresponds(_ original: [SpeakerInterval], to alternative: [SpeakerInterval]) -> Bool {
        let old = Dictionary(grouping: original, by: \.speaker)
        let new = Dictionary(grouping: alternative, by: \.speaker)
        guard canCheckLevels(groups: old.count), new.count == old.count + 1,
              new[SpeakerInterval.unassigned] == nil else { return false }
        func length(_ spans: [SpeakerInterval]) -> Double {
            spans.reduce(0) { $0 + $1.end - $1.start }
        }
        func shared(_ spans: [SpeakerInterval], with others: [SpeakerInterval]) -> Double {
            spans.reduce(0) { total, span in
                total + others.reduce(0) { sum, other in
                    sum + max(0, min(span.end, other.end) - max(span.start, other.start))
                }
            }
        }
        var matches = Set<String>()
        for spans in old.values {
            let strong = new.filter { shared(spans, with: $0.value) >= 0.7 * length(spans) }
            guard strong.count == 1, let id = strong.keys.first, matches.insert(id).inserted else { return false }
        }
        guard let extra = new.first(where: { !matches.contains($0.key) })?.value else { return false }
        let duration = length(extra)
        guard duration - shared(extra, with: alternative.filter { matches.contains($0.speaker) }) >= 2,
              shared(extra, with: original) >= 0.8 * duration else { return false }
        let support = multiple.filter { second in
            extra.contains { min($0.end, Double(second + 10)) - max($0.start, Double(second)) >= 0.5 }
        }
        return support.count >= 2
    }
}

/// Local speaker labels may change while session clustering treats a long
/// stretch as one voice. A split must preserve every other speaker, match
/// the local transition and explain both sides in the new clustering.
extension LocalSpeakerDiarizer.WindowEvidence {
    struct Handoff {
        let label: String
        let time: Double

        static func sides(in speech: [SpeakerInterval], at time: Double) -> (String, String)? {
            func dominant(_ start: Double) -> String? {
                var totals: [String: Double] = [:]
                for span in speech {
                    let overlap = min(start + 12, span.end) - max(start, span.start)
                    if overlap > 0 { totals[span.speaker, default: 0] += overlap }
                }
                guard let first = totals.max(by: { $0.value < $1.value }), first.value >= 8,
                      totals.values.reduce(0, +) - first.value <= 1 else { return nil }
                return first.key
            }
            guard let before = dominant(time - 12), let after = dominant(time) else { return nil }
            return (before, after)
        }

        func corroborated(_ original: [SpeakerInterval], by retry: [SpeakerInterval],
                          distinct: (String, String) -> Bool) -> Bool {
            let labels = Set(retry.map(\.speaker))
            guard labels.count == Set(original.map(\.speaker)).count + 1,
                  !labels.contains(SpeakerInterval.unassigned),
                  let (left, right) = Self.sides(in: retry, at: time), left != right, distinct(left, right),
                  retry.contains(where: { $0.speaker == left && abs($0.end - time) <= 0.75 }),
                  retry.contains(where: { $0.speaker == right && abs($0.start - time) <= 0.75 }) else { return false }
            var matches: Set<String> = [left, right]
            for (id, spans) in Dictionary(grouping: original, by: \.speaker) {
                var overlap: [String: Double] = [:]
                for source in spans {
                    for span in retry {
                        let seconds = min(source.end, span.end) - max(source.start, span.start)
                        if seconds > 0 { overlap[span.speaker, default: 0] += seconds }
                    }
                }
                let duration = spans.reduce(0.0) { $0 + $1.end - $1.start }
                if id == label {
                    guard overlap[left, default: 0] + overlap[right, default: 0] >= 0.9 * duration else { return false }
                } else {
                    guard let best = overlap.max(by: { $0.value < $1.value }),
                          best.value >= 0.9 * duration, matches.insert(best.key).inserted else { return false }
                }
            }
            return matches == labels
        }
    }

    func handoffs(in intervals: [SpeakerInterval]) -> [Handoff] {
        let single = changes.filter { $0.end == nil }
        var result: [Handoff] = []
        for vote in single {
            let times = single.filter { vote.agrees(with: $0) }.map(\.start).sorted()
            guard times.count >= 2 else { continue }
            let time = times[times.count / 2]
            guard !result.contains(where: { abs($0.time - time) < 1 }),
                  let (left, right) = Handoff.sides(in: intervals, at: time),
                  left == right else { continue }
            result.append(Handoff(label: left, time: time))
        }
        return result
    }
}
