// AD-376: runs one installed speech model over the clips of blank_windows.py, window by window.
//
//   <binary> <engine>:<model> <language|auto|item> <items.json> <audio folder> <out.jsonl> [ID pattern]
//
// Each window is decoded once, as before AD-376. One that comes back blank although it holds sound is then
// heard again in both ways that were compared: `halves` (what LocalASRRecovery does now) and `relaxed`
// (Whisper only: the whole window without the no-speech gate or prompt, as LocalASROutputGuard does for a blank
// recording). A clip with such a window also runs whole, without and with the second hearing.
// Models are only read, nothing is downloaded, and no sound is played.
//
// Build it like spoken_repeats.swift: `swiftc -swift-version 6` as a file named main.swift against a Debug
// GlyvoxCore, inside an app bundle next to the Metal library.
@testable import GlyvoxCore
import AVFoundation
import Foundation

struct Item: Decodable { let id: String; let language: String? }
struct Window: Encodable {
    let start, seconds: Double
    let audible: Bool
    let first: String
    let firstMs: Int
    var error, halves, relaxed: String?
    var halvesMs, relaxedMs: Int?
}
struct Row: Encodable {
    let id, engine, setting: String
    var windows: [Window] = []
    var before, after: String?
    var beforeMs, afterMs: Int?
}

func samples(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

func milliseconds(since began: Date) -> Int { Int(Date().timeIntervalSince(began) * 1000) }

let arguments = CommandLine.arguments
let parts = arguments[1].split(separator: ":", maxSplits: 1).map(String.init)
let setting = arguments[2]
let engine: any Transcriber = switch parts[0] {
case "qwen3": Qwen3ASRTranscriber(modelId: parts[1])
case "cohere": CohereTranscriber(modelId: parts[1])
case "whisper": WhisperKitTranscriber(variant: parts[1])
case "gguf": GGUFTranscriber(modelID: parts[1])
case "coreml": FluidAudioTranscriber(modelID: parts[1])
case "sherpa": SherpaTranscriber(model: SherpaTranscriber.Model.allCases.first { "\($0)" == parts[1] }!)
default: fatalError("unknown engine")
}
let windowSeconds = switch parts[0] {
case "coreml": 15.0
case "sherpa": SherpaTranscriber.chunkSeconds
default: 25.0
}
let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[3])))
    .filter { arguments.count < 7 || $0.id.range(of: arguments[6], options: .regularExpression) != nil }
let finished = Set(((try? String(contentsOfFile: arguments[5], encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
    ((try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any])?["id"] as? String
})
if !FileManager.default.fileExists(atPath: arguments[5]) { FileManager.default.createFile(atPath: arguments[5], contents: nil) }
let output = try FileHandle(forWritingTo: URL(fileURLWithPath: arguments[5]))
try output.seekToEnd()
try await engine.prepare()
let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]

for item in items where !finished.contains(item.id) {
    let audio = try samples(URL(fileURLWithPath: arguments[4]).appendingPathComponent(item.id + ".wav"))
    let language = setting == "auto" ? nil : setting == "item" ? item.language : setting
    let chinese = language == "zh" || (language == nil && item.language == "zh")
    let again = TranscriptionHints(language: language, chineseScript: chinese ? .traditional : .auto)
    var once = again
    once.hearsBlanksAgain = false
    let hints = once
    var row = Row(id: item.id, engine: arguments[1], setting: setting)
    for chunk in AudioChunker.split(audio, maxSeconds: windowSeconds) {
        var began = Date()
        var first = "", failure: String?
        do { first = try await engine.transcribe(samples: chunk.samples, hints: hints).text } catch { failure = String(describing: error) }
        var window = Window(start: chunk.startSeconds, seconds: Double(chunk.samples.count) / 16_000,
                            audible: AudioActivity.isAudible(chunk.samples), first: first, firstMs: milliseconds(since: began), error: failure)
        if first.isEmpty, failure == nil, window.audible {
            // The product's own rules, given the blank result the window already had.
            began = Date()
            window.halves = try await LocalASRRecovery().decodeAsync(chunk.samples, using: { part in
                part.count == chunk.samples.count ? LocalASRDecode(text: "")
                    : LocalASRDecode(text: try await engine.transcribe(samples: part, hints: hints).text)
            })
            window.halvesMs = milliseconds(since: began)
            if let support = engine as? any LocalASRGuardSupport {
                began = Date()
                let text = (try? await support.transcribeAfterEmptyResult(samples: chunk.samples, hints: hints).text) ?? ""
                window.relaxed = KnownHallucination.matches(text) ? "" : text
                window.relaxedMs = milliseconds(since: began)
            }
        }
        row.windows.append(window)
    }
    if row.windows.contains(where: { $0.halves != nil }) {
        var began = Date()
        row.before = try? await engine.transcribe(samples: audio, hints: hints).text
        row.beforeMs = milliseconds(since: began)
        began = Date()
        row.after = try? await engine.transcribe(samples: audio, hints: again).text
        row.afterMs = milliseconds(since: began)
    }
    output.write(try encoder.encode(row) + Data("\n".utf8))
}
await engine.unload()
