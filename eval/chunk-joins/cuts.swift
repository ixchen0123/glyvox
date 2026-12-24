// AD-307: how many words does a cut cost, by the way its position is chosen?
//
//   <binary> <engine>:<model> <work folder of prepare.py> <seconds between seams> <out.jsonl>
//
// Around many moments of each clip it decodes 24 seconds whole, then the same audio cut in two at the
// point each rule picks from the same six seconds. The whole decode is the reference, so an error the
// model makes anyway does not count. Every clip also runs with steady noise at about -50 dBFS, since a
// synthetic pause is digital silence and a room is not. Build and run it like seams.swift.
@testable import GlyvoxCore
import AVFoundation
import Foundation

struct Item: Decodable { let id: String }
struct Row: Encodable { let id: String; let noise: Bool; let at: Double; let whole: String; let cuts: [String: Double]; let texts: [String: String] }

func samples(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

/// The centre of the 20 ms frame with the least energy around it. `reach` frames on each side count,
/// all the same or, with `fades`, less the farther away they are. A reach of 0 is the rule before AD-307.
func cut(_ audio: [Float], _ range: Range<Int>, reach: Int, fades: Bool) -> Int {
    let energies = stride(from: range.lowerBound, to: range.upperBound - 319, by: 320).map { start in
        audio[start..<(start + 320)].reduce(Float(0)) { $0 + $1 * $1 }
    }
    var best = 0, least = Float.greatestFiniteMagnitude
    for index in energies.indices where index >= reach && index < energies.count - reach {
        var sum: Float = 0
        for offset in -reach...reach {
            sum += energies[index + offset] * (fades ? 1 - Float(abs(offset)) / Float(reach + 1) : 1)
        }
        if sum < least { least = sum; best = index }
    }
    return range.lowerBound + best * 320 + 160
}

let rules: [(name: String, reach: Int, fades: Bool)] = [
    ("frame20", 0, false), ("box100", 2, false), ("box300", 7, false),
    ("fade220", 5, true), ("fade300", 7, true), ("fade420", 10, true),
]
let arguments = CommandLine.arguments
let parts = arguments[1].split(separator: ":", maxSplits: 1).map(String.init)
let engine: any Transcriber = switch parts[0] {
case "qwen3": Qwen3ASRTranscriber(modelId: parts[1])
case "gguf": GGUFTranscriber(modelID: parts[1])
case "sherpa": SherpaTranscriber(model: SherpaTranscriber.Model.allCases.first { "\($0)" == parts[1] }!)
default: fatalError("unknown engine")
}
let work = URL(fileURLWithPath: arguments[2]), step = Double(arguments[3])!
let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: work.appendingPathComponent("items.json")))
try await engine.prepare()
func text(_ audio: ArraySlice<Float>) async throws -> String {
    try await engine.transcribe(samples: Array(audio), hints: TranscriptionHints(language: nil, chineseScript: .auto)).text
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
let destination = URL(fileURLWithPath: arguments[4])
var output = Data()
for item in items {
    let clean = try samples(work.appendingPathComponent("audio/\(item.id).wav"))
    for noise in [false, true] {
        var seed: UInt64 = 7
        let audio = !noise ? clean : clean.map { sample in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return sample + (Float(seed >> 40) / Float(1 << 24) - 0.5) * 0.011
        }
        var end = 16.0
        while end + 8 <= Double(audio.count) / 16_000 {
            let from = Int((end - 16) * 16_000), at = Int(end * 16_000), to = at + 8 * 16_000
            let whole = try await text(audio[from..<to])
            var cuts: [String: Double] = [:], texts: [String: String] = [:], decoded: [Int: String] = [:]
            for rule in rules {
                let position = cut(audio, (at - 6 * 16_000)..<at, reach: rule.reach, fades: rule.fades)
                if decoded[position] == nil {
                    decoded[position] = try await text(audio[from..<position]) + " " + text(audio[position..<to])
                }
                cuts[rule.name] = Double(position) / 16_000
                texts[rule.name] = decoded[position]
            }
            output += try encoder.encode(Row(id: item.id, noise: noise, at: end, whole: whole, cuts: cuts, texts: texts)) + Data("\n".utf8)
            try output.write(to: destination)
            end += step
        }
    }
}
await engine.unload()
