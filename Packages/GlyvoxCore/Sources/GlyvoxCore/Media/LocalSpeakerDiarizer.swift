import Foundation
import Darwin
import SpeakerKit
import CoreML

public enum LocalSpeakerDiarizer {
    public static var folder: URL { LocalModels.root.appendingPathComponent("speakerkit-coreml", isDirectory: true) }
    public static let modelPaths = [
        "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc",
        "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc",
        "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc",
        "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc"
    ]
    /// What downloading it takes, to say before it starts.
    public static var downloadBytes: Int64 { PinnedHubArtifact.speakerKit.bytes }
    public static var isInstalled: Bool {
        !FileManager.default.fileExists(atPath: folder.appendingPathComponent(LocalModels.incompleteMarker).path) &&
        modelPaths.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }
    private static var availableMemory: UInt64 {
        var statistics = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        // host_statistics64 counts host pages; vm_kernel_page_size is a mutable C global.
        var pageSize: vm_size_t = 0
        guard result == KERN_SUCCESS, host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { return 0 }
        return UInt64(statistics.free_count + statistics.inactive_count) * UInt64(pageSize)
    }
    // Padded model windows must not create a speaker after the recording ends.
    static func validIntervals(_ intervals: [SpeakerInterval], duration: Double) -> [SpeakerInterval] {
        intervals.compactMap { span in
            guard span.start.isFinite, span.end.isFinite, !span.speaker.isEmpty else { return nil }
            let start = max(0, span.start), end = min(duration, span.end)
            guard end > start else { return nil }
            return SpeakerInterval(start: start, end: end, speaker: span.speaker)
        }
    }

    public static func identify(url: URL, duration: Double, expectedCount: Int? = nil,
                                progress: @escaping @Sendable (Double) -> Void) async throws -> [SpeakerInterval] {
        guard isInstalled else { throw MediaError.missingSpeakerModel }
        guard duration.isFinite, duration > 0 else { throw MediaError.invalidAudio }
        guard duration <= MediaConfiguration.maximumDuration else { throw MediaError.tooLong }
        // Whole-session clustering preserves identities. Bound concurrency and fail before allocating
        // when the conservative audio + model working-set allowance cannot fit.
        let required = UInt64(duration * 16_000 * 4 * 4) + 1_500_000_000
        guard availableMemory > required else { throw MediaError.insufficientMemory }
        try Task.checkCancellation()
        let config = PyannoteConfig(modelFolder: folder.path, download: false, verbose: false,
                                    concurrentSegmenterWorkers: 1, concurrentEmbedderWorkers: 2)
        let kit = try await SpeakerKit(config)
        do {
            let samples = try MediaAudioWindow.read(url, from: 0, maximumSeconds: duration)
            try Task.checkCancellation()
            let count = expectedCount.flatMap { MediaConfiguration.speakerCountRange.contains($0) ? $0 : nil }
            let result = try await kit.diarize(audioArray: samples,
                options: PyannoteDiarizationOptions(numberOfSpeakers: count, useExclusiveReconciliation: false),
                progressCallback: { progress($0.fractionCompleted * 0.9) })
            try Task.checkCancellation()
            var intervals = validIntervals(result, duration: duration)
            if count == nil, (30...300).contains(duration), !samples.isEmpty,
               let manager = kit.diarizer as? SpeakerKitDiarizer,
               let loader = manager.loader as? PyannoteModelLoader,
               let segmenter = loader.models?.segmenter {
                do {
                    var candidate = SpeakerBoundary.returning(in: intervals, duration: duration)
                    if candidate == nil, let join = SpeakerBoundary.candidate(in: intervals, duration: duration),
                       samples.count / 16_000 >= join.second + 2 {
                        // Center the join inside a single input. A local match
                        // cannot establish that distant turns are the same person.
                        let frame = join.second * 16_000
                        var clip = Array(samples[(frame - 12 * 16_000)..<min(samples.count, frame + 12 * 16_000)])
                        clip.append(contentsOf: repeatElement(0, count: 24 * 16_000 - clip.count))
                        let check = try await inspect(clip, segmenter: segmenter, boundary: 12)
                        if check?.isContinuous == true { candidate = join }
                    }
                    if let join = candidate {
                        try Task.checkCancellation()
                        // Shift by half a chunk stride to move the suspect
                        // speech away from the overlap. Compare anonymous
                        // assignments by time, never by numeric ID.
                        let shifted = try await kit.diarize(audioArray: [Float](repeating: 0, count: 160_000) + samples,
                            options: PyannoteDiarizationOptions(useExclusiveReconciliation: false),
                            progressCallback: { progress(0.9 + $0.fractionCompleted * 0.08) })
                        let padded = validIntervals(shifted, duration: duration + 10)
                        let verification = SpeakerBoundary.removingPadding(10, from: padded)
                        if join.corroborated(intervals, by: verification) {
                            intervals = join.merging(intervals)
                        } else if let other = join.movingDuplicate(in: padded, duration: duration) {
                            // The suspected change moved with the model window.
                            // Require one more independent pass to explain both
                            // splits as the same continuous voice.
                            try Task.checkCancellation()
                            let deciding = try await kit.diarize(audioArray: [Float](repeating: 0, count: 80_000) + samples,
                                options: PyannoteDiarizationOptions(useExclusiveReconciliation: false),
                                progressCallback: { progress(0.98 + $0.fractionCompleted * 0.02) })
                            let reference = SpeakerBoundary.removingPadding(5, from: validIntervals(deciding, duration: duration + 5))
                            if join.corroborated(intervals, by: reference, preservingOthers: true),
                               other.corroborated(verification, by: reference, preservingOthers: true) {
                                intervals = join.merging(intervals)
                            }
                        }
                    } else if let groups = eligibleClusters(intervals),
                              let evidence = try await inspect(samples, segmenter: segmenter) {
                        let joins = groups >= 2 ? evidence.handoffs(in: intervals) : []
                        if groups == 1, let change = evidence.briefChange(duration: duration) {
                            // A level change can sound like a new voice. Look for
                            // the same local vote after reducing level variation.
                            let check = try await inspect(balanced(samples), segmenter: segmenter)
                            if let verified = check?.briefChange(duration: duration), change.agrees(with: verified) {
                                intervals = change.assign(in: intervals)
                            }
                        } else if groups == 1, evidence.warrantsRecheck {
                            if evidence.supportsForcedPair {
                                try Task.checkCancellation()
                                let retry = try await kit.diarize(audioArray: samples,
                                    options: PyannoteDiarizationOptions(numberOfSpeakers: 2, useExclusiveReconciliation: false),
                                    progressCallback: { progress(0.9 + $0.fractionCompleted * 0.1) })
                                let alternative = validIntervals(retry, duration: duration)
                                if hasTwoSustainedSpeakers(alternative), evidence.supportsPair(alternative) {
                                    intervals = alternative
                                }
                            }
                        } else if !joins.isEmpty {
                            // A higher speaker count alone is not evidence. Both sides
                            // must be sustained and distinct in the alternative pass.
                            try Task.checkCancellation()
                            let retry = try await kit.diarize(audioArray: samples,
                                options: PyannoteDiarizationOptions(numberOfSpeakers: groups + 1, useExclusiveReconciliation: false),
                                progressCallback: { progress(0.9 + $0.fractionCompleted * 0.1) })
                            let alternative = validIntervals(retry, duration: duration)
                            if joins.contains(where: { join in
                                join.corroborated(intervals, by: alternative) { left, right in
                                    guard let a = Int(left), let b = Int(right),
                                          let distance = retry.centroidCosineDistance(between: a - 1, and: b - 1) else { return false }
                                    return distance.isFinite && distance >= 0.35
                                }
                            }) { intervals = alternative }
                        } else if evidence.canCheckLevels(groups: groups) {
                            // Sparse local evidence is not a reason to force a count.
                            // Retry Auto once, requiring corroboration of the extra voice.
                            let retry = try await kit.diarize(audioArray: balanced(samples),
                                options: PyannoteDiarizationOptions(useExclusiveReconciliation: false),
                                progressCallback: { progress(0.9 + $0.fractionCompleted * 0.1) })
                            let alternative = validIntervals(retry, duration: duration)
                            if evidence.corresponds(intervals, to: alternative) { intervals = alternative }
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A check is optional. Preserve the successful original transcription.
                }
            }
            try Task.checkCancellation()
            await kit.unloadModels()
            #if arch(arm64)
            if count == nil, result.speakerCount == 1, (30...90).contains(duration),
               let change = try? await ShortSpeakerVerification.verify(samples, speech: intervals) {
                intervals = change.assign(in: intervals)
            }
            #endif
            try Task.checkCancellation()
            progress(1)
            return intervals
        } catch {
            await kit.unloadModels()
            throw error
        }
    }

    private static func validIntervals(_ result: DiarizationResult, duration: Double) -> [SpeakerInterval] {
        validIntervals(result.segments.map { segment in
            SpeakerInterval(start: Double(segment.startTime), end: Double(segment.endTime),
                speaker: segment.speaker.speakerId.map { String($0 + 1) } ?? SpeakerInterval.unassigned)
        }, duration: duration)
    }

    static func hasTwoSustainedSpeakers(_ intervals: [SpeakerInterval]) -> Bool {
        var totals = [String: Double]()
        for span in intervals where span.speaker != SpeakerInterval.unassigned {
            totals[span.speaker, default: 0] += span.end - span.start
        }
        return totals.count == 2 && totals.values.allSatisfy { $0 >= 2 }
    }

    /// With 30 s inputs and 9 s of redundant context, the last chunk
    /// sometimes assigns a new ID to exactly the same speech. Look only for
    /// a one-second handoff on the prediction grid, never arbitrary overlap.
    struct SpeakerBoundary: Equatable {
        let earlier: String
        let later: String
        let second: Int
        var intervening: String?

        /// A speaker can return after another person spoke. The two overlapping
        /// chunks may agree on the onset but disagree on the label, leaving an
        /// echo of the earlier ID that ends exactly on the prediction grid.
        /// In this case a *change* before the onset is expected.
        static func returning(in intervals: [SpeakerInterval], duration: Double) -> Self? {
            guard duration.isFinite, duration > 30, duration <= 300 else { return nil }
            let chunk = ceil((duration - 30) / 21) * 21
            let known = intervals.filter { $0.speaker != SpeakerInterval.unassigned }
            let grouped = Dictionary(grouping: known, by: \.speaker)
            guard grouped.count >= 3,
                  let tail = grouped.values.compactMap({ $0.min { $0.start < $1.start } }).max(by: { $0.start < $1.start }),
                  tail.start >= chunk, tail.start < chunk + 9, duration - tail.start >= 3 else { return nil }
            let echoes = known.filter {
                $0.speaker != tail.speaker && abs($0.start - tail.start) <= 0.25 &&
                $0.end - tail.start >= 0.18 && $0.end - tail.start <= 1.05 &&
                abs($0.end.rounded() - $0.end) < 0.04
            }
            guard echoes.count == 1, let echo = echoes.first,
                  let prior = grouped[echo.speaker]?.filter({ $0 != echo }),
                  let previous = prior.map(\.end).max(), previous <= tail.start - 3,
                  let middle = known.filter({ $0.speaker != tail.speaker && $0.speaker != echo.speaker })
                    .max(by: { $0.end < $1.end }),
                  middle.end <= tail.start + 0.2, middle.end > tail.start - 3,
                  let speech = grouped[middle.speaker],
                  speech.reduce(0.0, { $0 + max(0, $1.end - max(previous, $1.start)) }) >= 2 else { return nil }
            return .init(earlier: echo.speaker, later: tail.speaker, second: Int(tail.start), intervening: middle.speaker)
        }

        static func candidate(in intervals: [SpeakerInterval], duration: Double) -> Self? {
            guard duration.isFinite, duration > 30, duration <= MediaConfiguration.maximumDuration else { return nil }
            let lastChunk = Int(ceil((duration - 30) / 21)) * 21
            var first: [String: Double] = [:], last = first
            for span in intervals where span.speaker != SpeakerInterval.unassigned {
                first[span.speaker] = min(first[span.speaker] ?? .infinity, span.start)
                last[span.speaker] = max(last[span.speaker] ?? 0, span.end)
            }
            guard let (later, start) = first.max(by: { $0.value < $1.value }),
                  start >= Double(lastChunk), start < Double(lastChunk + 9),
                  abs(start.rounded() - start) < 0.04, duration - start >= 2 else { return nil }
            let prior = last.keys.filter { $0 != later && abs((last[$0] ?? 0) - start - 1) < 0.04 }
            guard prior.count == 1, let earlier = prior.first,
                  let begin = first[earlier], start - begin >= 2,
                  last.allSatisfy({ $0.key == earlier || $0.key == later || $0.value < start - 2 }) else { return nil }
            return Self(earlier: earlier, later: later, second: Int(start.rounded()))
        }

        static func removingPadding(_ seconds: Double, from spans: [SpeakerInterval]) -> [SpeakerInterval] {
            spans.compactMap { span in
                guard span.end > seconds else { return nil }
                return SpeakerInterval(start: max(0, span.start - seconds), end: span.end - seconds, speaker: span.speaker)
            }
        }

        /// Only retry if the exact one-second duplicate is at the same
        /// position in a model chunk after shifting the input by ten seconds.
        /// A real change fixed in recording time does not meet this criterion.
        func movingDuplicate(in padded: [SpeakerInterval], duration: Double) -> Self? {
            guard intervening == nil,
                  let shifted = Self.candidate(in: padded, duration: duration + 10),
                  shifted.second == second || shifted.second == second + 21 else { return nil }
            return .init(earlier: shifted.earlier, later: shifted.later, second: shifted.second - 10)
        }

        /// Require the shifted pass to agree across both IDs, including
        /// earlier appearances far from the join. Veto another substantial
        /// voice, gaps in evidence, and any change of speaker within the tail.
        func corroborated(_ original: [SpeakerInterval], by shifted: [SpeakerInterval],
                          preservingOthers: Bool = false) -> Bool {
            var labels: [String: String] = [:]
            var support: [String: Double] = [:]
            for span in original where preservingOthers || span.speaker == earlier || span.speaker == later || span.speaker == intervening {
                let duration = span.end - span.start
                guard duration >= 0.3 else { continue }
                var weights: [String: Double] = [:]
                for candidate in shifted where candidate.speaker != SpeakerInterval.unassigned {
                    let overlap = min(span.end, candidate.end) - max(span.start, candidate.start)
                    if overlap > 0 { weights[candidate.speaker, default: 0] += overlap }
                }
                guard let best = weights.max(by: { $0.value < $1.value }),
                      best.value >= 0.7 * duration,
                      weights.allSatisfy({ $0.key == best.key || $0.value < 0.25 }),
                      labels[span.speaker, default: best.key] == best.key else { return false }
                labels[span.speaker] = best.key
                support[span.speaker, default: 0] += best.value
            }
            guard let identity = labels[earlier], identity == labels[later] else { return false }
            if preservingOthers {
                // The deciding pass must preserve every other voice. Reject
                // missing evidence, additional speakers or any further collapse.
                let input = Set(original.map(\.speaker)), output = Set(shifted.map(\.speaker))
                guard !input.contains(SpeakerInterval.unassigned), Set(labels.keys) == input,
                      Set(labels.values) == output, output.count == input.count - 1 else { return false }
            }
            if let intervening {
                // Collapsing all three turns is not evidence of a return.
                guard let other = labels[intervening], other != identity else { return false }
                return support[earlier, default: 0] >= 3 && support[later, default: 0] >= 3 &&
                    support[intervening, default: 0] >= 2
            }
            return support[earlier, default: 0] >= 1 && support[later, default: 0] >= 1
        }

        func merging(_ intervals: [SpeakerInterval]) -> [SpeakerInterval] {
            var joined: [SpeakerInterval] = []
            var rest: [SpeakerInterval] = []
            for var span in intervals.sorted(by: { $0.start < $1.start }) {
                guard span.speaker == earlier || span.speaker == later else { rest.append(span); continue }
                span.speaker = earlier
                if let previous = joined.last, span.start <= previous.end {
                    joined[joined.count - 1].end = max(previous.end, span.end)
                } else { joined.append(span) }
            }
            return (rest + joined).sorted { $0.start < $1.start }
        }
    }

    struct WindowEvidence {
        private(set) var voiced = 0
        private(set) var multiple = [Int]()
        private(set) var triples = [Int]()
        private(set) var overlapVotes = 0

        // A microphone gain step and its reversal produce two sets of local
        // changes. Do not force a second cluster on that evidence alone.
        var supportsForcedPair: Bool {
            guard let first = multiple.min(), let last = multiple.max() else { return false }
            return overlapVotes >= 2 || last - first >= 20
        }
        private(set) var changes: [BriefChange] = []

        mutating func observeChange(second: Int, frames: [Int]) {
            if let change = BriefChange.detect(second: second, frames: frames) { changes.append(change) }
        }

        func briefChange(duration: Double) -> BriefChange? {
            guard multiple.count >= 3, let first = multiple.min(), let last = multiple.max(),
                  last - first <= 10 || !warrantsRecheck else { return nil }
            // A returning speaker has to be observed within the same window.
            // Otherwise only resolve a single switch at a recording edge.
            let candidates = changes.filter { $0.end != nil || $0.start < 7 || duration - $0.start < 7 }
            for change in candidates.sorted(by: { $0.start < $1.start }) {
                let matches = candidates.filter { $0.agrees(with: change) }
                guard matches.count >= 3, matches.count * 2 > candidates.count, matches.count * 2 >= multiple.count else { continue }
                let starts = matches.map(\.start).sorted()
                let ends = matches.compactMap(\.end).sorted()
                return .init(start: starts[starts.count / 2], end: ends.isEmpty ? nil : ends[ends.count / 2])
            }
            return nil
        }
        private(set) var continuousWindows = 0
        private(set) var conflictingWindows = 0
        var isContinuous: Bool { continuousWindows >= 3 && conflictingWindows == 0 }

        mutating func observeBoundary(before: [Int], after: [Int], active: [Int]) {
            // Evidence must span the join within the same window. IDs do
            // not carry over between predictions. Veto an audible second voice.
            if active.filter({ $0 >= 18 }).count > 1 { conflictingWindows += 1 }
            if before.indices.contains(where: { before[$0] >= 30 && after[$0] >= 30 }) {
                continuousWindows += 1
            }
        }

        mutating func add(second: Int, framesPerWindow: Int, active: [Int], solo: [Int]) {
            guard framesPerWindow > 0, active.count == solo.count else { return }
            // The bundled segmenter uses 10-second windows, one second apart.
            let substantial = active.indices.filter {
                active[$0] * 100 >= framesPerWindow * 7 && solo[$0] * 100 >= framesPerWindow * 3
            }
            guard !substantial.isEmpty else { return }
            voiced += 1
            if substantial.filter({ active[$0] - solo[$0] >= 18 }).count >= 2 { overlapVotes += 1 }
            if substantial.count == 3 { triples.append(second) }
            if substantial.count >= 2 { multiple.append(second) }
        }

        var warrantsRecheck: Bool {
            guard let first = multiple.min(), let last = multiple.max() else { return false }
            return last - first >= 10 && multiple.count >= 4 && multiple.count * 4 >= voiced
        }
    }

    /// Reuse the already loaded local model. Each output is discarded after
    /// counting active frames. Speaker IDs in different windows are unrelated.
    private static func inspect(_ samples: [Float], segmenter: SpeakerSegmenterModel,
                                boundary: Int? = nil) async throws -> WindowEvidence? {
        let (outputs, continuation) = AsyncStream<SpeakerSegmenterOutput>.makeStream()
        async let prediction: Void = segmenter.predict(audioArray: samples, outputContinuation: continuation)
        var evidence = WindowEvidence()
        var valid = true
        for await output in outputs {
            try Task.checkCancellation()
            guard let ids = output.featureValue(for: "speaker_ids")?.multiArrayValue,
                  ids.shape.map(\.intValue) == [21, 589, 3] else {
                valid = false
                continue
            }
            for window in 0..<21 where Float(window + 10) <= output.waveformLength {
                if let boundary, !(window + 2...window + 7).contains(boundary) { continue }
                var active = [0, 0, 0], solo = active, before = active, after = active
                var labels: [Int] = []
                labels.reserveCapacity(589)
                for frame in 0..<589 {
                    var speaking = 0, current = 0
                    for voice in 0..<3 where ids[(window * 589 + frame) * 3 + voice].floatValue > 0.5 {
                        if let boundary {
                            let offset = Double(window - boundary) + Double(frame) * 10 / 589
                            guard (-2..<3).contains(offset) else { continue }
                            if offset < 0 { before[voice] += 1 }
                            if offset >= 1 { after[voice] += 1 }
                        }
                        active[voice] += 1
                        speaking += 1
                        current = voice
                    }
                    if speaking == 1 { solo[current] += 1 }
                    if boundary == nil { labels.append(speaking == 1 ? current : speaking == 0 ? -1 : -2) }
                }
                if boundary != nil { evidence.observeBoundary(before: before, after: after, active: active) }
                let second = output.chunkIndex * output.chunkStride + window
                if boundary == nil, solo.filter({ $0 >= 35 }).count == 2 {
                    evidence.observeChange(second: second, frames: labels)
                }
                evidence.add(second: second, framesPerWindow: 589,
                             active: active, solo: solo)
            }
        }
        try await prediction
        try Task.checkCancellation()
        return valid ? evidence : nil
    }
}
