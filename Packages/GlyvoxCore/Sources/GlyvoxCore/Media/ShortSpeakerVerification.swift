import CoreML
import Foundation

/// A short interjection may be lost before clustering, when a ten-second
/// window contains mostly one speaker. Check the same audio with two shorter
/// masks. These anonymous features live only for the duration of this call.
enum ShortSpeakerVerification {
    struct Window {
        let second: Int
        let width: Int
        let vector: [Float] // unit length
    }

    static func detect(in windows: [Window], duration: Double) -> LocalSpeakerDiarizer.BriefChange? {
        // A change must be unusual relative to the dominant speaker at BOTH
        // scales. Ignore adjacent windows as references: they share samples.
        let short = outliers(windows.filter { $0.width == 2 })
        let long = outliers(windows.filter { $0.width == 3 })
        guard let first = short.keys.min(), let last = short.keys.max(),
              let leading = long.keys.min(), let trailing = long.keys.max(),
              last - first <= 5, short.count == last - first + 1,
              leading >= first - 3, trailing <= last + 1,
              long.count >= trailing - leading,
              short.keys.allSatisfy({ long[$0] != nil || long[$0 - 1] != nil }),
              short.count >= 2 || (short[first] ?? 0) >= 0.75 else { return nil }
        // Overlapping longer windows can cover a syllable missed by a
        // two-second window interrupted by a pause. Require strong support.
        let sustained = long.filter { $0.value >= 0.65 }
        let left = min(first, sustained.keys.min() ?? first)
        let right = max(last + 2, (sustained.keys.max() ?? last - 1) + 3)
        guard right - left <= 8 else { return nil }
        let start = left <= 1 ? 0 : Double(left)
        let end = duration - Double(right) < 1.5 ? nil : Double(right)
        return .init(start: start, end: end)
    }

    private static func outliers(_ windows: [Window]) -> [Int: Float] {
        guard windows.count >= 12, let size = windows.first?.vector.count, size > 0,
              windows.allSatisfy({ $0.vector.count == size }),
              Set(windows.map(\.second)).count == windows.count else { return [:] }
        func median(_ values: [Float]) -> Float {
            let sorted = values.sorted()
            return sorted[sorted.count / 2]
        }
        var distances: [Int: Float] = [:]
        for w in windows {
            var independent: [Float] = []
            for other in windows where abs(other.second - w.second) >= w.width {
                var dot: Float = 0
                for i in w.vector.indices { dot += w.vector[i] * other.vector[i] }
                independent.append(1 - dot)
            }
            distances[w.second] = median(independent)
        }
        let center = median(Array(distances.values))
        let deviation = median(distances.values.map { abs($0 - center) })
        let threshold = max(0.5, center + max(0.25, 4 * deviation))
        return distances.filter { $0.value > threshold }
    }

    #if arch(arm64)
    static func verify(_ samples: [Float], speech: [SpeakerInterval]) async throws -> LocalSpeakerDiarizer.BriefChange? {
        let length = samples.count / 16_000
        guard (30...90).contains(length), LocalSpeakerDiarizer.eligibleClusters(speech) == 1,
              speech.reduce(0.0, { $0 + $1.end - $1.start }) >= Double(length) * 0.5 else { return nil }
        try Task.checkCancellation()
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        func load(_ name: String) async throws -> MLModel {
            let url = LocalSpeakerDiarizer.folder.appendingPathComponent("speaker_embedder/pyannote-v3/W8A16")
                .appendingPathComponent(name + ".mlmodelc")
            return try await MLModel.load(contentsOf: url, configuration: configuration)
        }
        let preprocessor = try await load("SpeakerEmbedderPreprocessor")
        let embedder = try await load("SpeakerEmbedder")
        var windows: [Window] = []
        // A single inference supports 64 masks. Each full input has at most
        // 28 three-second and 29 two-second windows, one second apart.
        for start in stride(from: 0, through: length - 2, by: 28) {
            try Task.checkCancellation()
            // Right-align the last input. Padding changes the level statistics
            // of otherwise identical speech, creating a spurious voice.
            let origin = min(start, length - 30)
            var regions: [(second: Int, width: Int)] = []
            for second in start..<min(start + 28, length - 1) {
                for width in 2...3 where second + width <= length {
                    let active = speech.reduce(0.0) { total, span in
                        total + max(0, min(span.end, Double(second + width)) - max(span.start, Double(second)))
                    }
                    if active >= Double(width) * 0.7 { regions.append((second, width)) }
                }
            }
            guard !regions.isEmpty else { continue }
            let batch = try autoreleasepool { () throws -> [Window]? in
                let audio = try MLMultiArray(shape: [1, 480000], dataType: .float16)
                let waveform = audio.dataPointer.assumingMemoryBound(to: Float16.self)
                for i in 0..<audio.count { waveform[i] = Float16(samples[origin * 16_000 + i]) }
                let input = try MLDictionaryFeatureProvider(dictionary: ["waveforms": audio])
                let prepared = try preprocessor.prediction(from: input)
                guard let features = prepared.featureValue(for: "preprocessor_output_1")?.multiArrayValue else { return nil }
                let masks = try MLMultiArray(shape: [1, 64, 1767], dataType: .float16)
                let mask = masks.dataPointer.assumingMemoryBound(to: Float16.self)
                mask.initialize(repeating: 0, count: masks.count)
                for (index, region) in regions.enumerated() {
                    let offset = region.second - origin
                    for frame in offset * 1767 / 30 ..< (offset + region.width) * 1767 / 30 {
                        mask[index * 1767 + frame] = 1
                    }
                }
                try Task.checkCancellation()
                let request = try MLDictionaryFeatureProvider(dictionary: [
                    "speaker_masks": masks, "preprocessor_output_1": features
                ])
                let result = try embedder.prediction(from: request)
                guard let vectors = result.featureValue(for: "speaker_embeddings")?.multiArrayValue,
                      vectors.shape.map(\.intValue) == [1, 64, 256] else { return nil }
                return regions.enumerated().compactMap { index, region in
                    let vector = (0..<256).map { vectors[index * 256 + $0].floatValue }
                    let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
                    guard norm.isFinite, norm > 0 else { return nil }
                    return Window(second: region.second, width: region.width, vector: vector.map { $0 / norm })
                }
            }
            guard let batch, batch.count == regions.count else { return nil }
            windows.append(contentsOf: batch)
        }
        try Task.checkCancellation()
        return detect(in: windows, duration: Double(samples.count) / 16_000)
    }
    #endif
}
