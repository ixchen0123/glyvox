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
            // Only reconsider a collapsed cluster when multiple independent windows
            // disagree with it. A brief interjection or overlap alone is insufficient.
            if count == nil, (30...300).contains(duration),
               Set(intervals.map(\.speaker)).subtracting([SpeakerInterval.unassigned]).count == 1,
               let manager = kit.diarizer as? SpeakerKitDiarizer,
               let loader = manager.loader as? PyannoteModelLoader,
               let segmenter = loader.models?.segmenter {
                do {
                    if try await shouldRecheck(samples, segmenter: segmenter) {
                        try Task.checkCancellation()
                        let retry = try await kit.diarize(audioArray: samples,
                            options: PyannoteDiarizationOptions(numberOfSpeakers: 2, useExclusiveReconciliation: false),
                            progressCallback: { progress(0.9 + $0.fractionCompleted * 0.1) })
                        let alternative = validIntervals(retry, duration: duration)
                        if hasTwoSustainedSpeakers(alternative) { intervals = alternative }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A check is optional. Preserve the successful original transcription.
                }
            }
            try Task.checkCancellation()
            progress(1)
            await kit.unloadModels()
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

    struct WindowEvidence {
        private(set) var voiced = 0
        private(set) var multiple = [Int]()

        mutating func add(second: Int, framesPerWindow: Int, active: [Int], solo: [Int]) {
            guard framesPerWindow > 0, active.count == solo.count else { return }
            // The bundled segmenter uses 10-second windows, one second apart.
            let substantial = active.indices.filter {
                active[$0] * 100 >= framesPerWindow * 7 && solo[$0] * 100 >= framesPerWindow * 3
            }
            guard !substantial.isEmpty else { return }
            voiced += 1
            if substantial.count >= 2 { multiple.append(second) }
        }

        var warrantsRecheck: Bool {
            guard let first = multiple.min(), let last = multiple.max() else { return false }
            return last - first >= 10 && multiple.count >= 4 && multiple.count * 4 >= voiced
        }
    }

    /// Reuse the already loaded local model. Each output is discarded after
    /// counting active frames. Speaker IDs in different windows are unrelated.
    private static func shouldRecheck(_ samples: [Float], segmenter: SpeakerSegmenterModel) async throws -> Bool {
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
                var active = [0, 0, 0], solo = active
                for frame in 0..<589 {
                    var speaking = 0, current = 0
                    for voice in 0..<3 where ids[(window * 589 + frame) * 3 + voice].floatValue > 0.5 {
                        active[voice] += 1
                        speaking += 1
                        current = voice
                    }
                    if speaking == 1 { solo[current] += 1 }
                }
                evidence.add(second: output.chunkIndex * output.chunkStride + window, framesPerWindow: 589,
                             active: active, solo: solo)
            }
        }
        try await prediction
        try Task.checkCancellation()
        return valid && evidence.warrantsRecheck
    }
}
