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
    /// Revisit single clusters and pairs dominated by one voice. No assumptions
    /// about the identities assigned by a different pass.
    static func eligibleClusters(_ intervals: [SpeakerInterval]) -> Int? {
        guard !intervals.contains(where: { $0.speaker == SpeakerInterval.unassigned }) else { return nil }
        let groups = Dictionary(grouping: intervals, by: \.speaker)
        if groups.count == 1 { return 1 }
        guard groups.count == 2 else { return nil }
        let lengths = groups.values.map { spans in spans.reduce(0.0) { $0 + $1.end - $1.start } }
        return (lengths.max() ?? 0) >= 0.8 * lengths.reduce(0, +) ? 2 : nil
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
