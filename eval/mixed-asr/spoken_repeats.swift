// AD-271: runs one installed speech model over the clips of spoken_repeats.py.
//
//   <binary> <engine>:<model> <language|auto|item> <items.json> <audio folder> <out.jsonl> [ID pattern]
//
// It calls the engine directly, so LocalASROutputGuard changes nothing. Built against GlyvoxCore from before
// AD-271 it writes what the decoder produced (<work>/raw); built against a later one it writes what the engine
// returns now (<work>/new). With GLYVOX_BASE=<raw .jsonl> it runs only the clips whose raw text repeats.
// Models are only read, nothing is downloaded, and no sound is played.
//
// Compile it with `swiftc -swift-version 6` as a file named main.swift against a Debug GlyvoxCore, and put the
// binary inside an app bundle next to the Metal library: MLX and transcribe.cpp need it.
@testable import GlyvoxCore
import AVFoundation
import Foundation

struct Item: Decodable { let id: String; let language: String? }
struct Row: Encodable { let id, engine, setting, text: String; let cut: Bool; let error: String?; let ms: Int }

func samples(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

/// ID and text of every finished row.
func rows(_ path: String) -> [String: String] {
    var texts: [String: String] = [:]
    for line in ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n") {
        guard let row = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], let id = row["id"] as? String else { continue }
        texts[id] = row["error"] == nil ? row["text"] as? String : ""
    }
    return texts
}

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
case "apple": AppleSpeechTranscriber(locale: parts[1])
default: fatalError("unknown engine")
}
let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[3])))
    .filter { arguments.count < 7 || $0.id.range(of: arguments[6], options: .regularExpression) != nil }
let done = rows(arguments[5])
if !FileManager.default.fileExists(atPath: arguments[5]) { FileManager.default.createFile(atPath: arguments[5], contents: nil) }
let output = try FileHandle(forWritingTo: URL(fileURLWithPath: arguments[5]))
try output.seekToEnd()
if parts[0] == "apple" {
    // Preparing Apple Speech could download a language, so it runs only with an installed one.
    guard await engine.isReady() else { print("language not installed"); exit(4) }
} else {
    try await engine.prepare()
}
let base = ProcessInfo.processInfo.environment["GLYVOX_BASE"].map(rows)
let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
for item in items where done[item.id] == nil {
    if let base, TranscriptRepetition.loop(in: TranscriptRepetition.units(base[item.id] ?? "")) == nil { continue }
    let audio = try samples(URL(fileURLWithPath: arguments[4]).appendingPathComponent(item.id + ".wav"))
    let language = setting == "auto" ? nil : setting == "item" ? item.language : setting
    let chinese = language == "zh" || (language == nil && item.language == "zh")
    let began = Date()
    var transcript: Transcript?, failure: String?
    do {
        transcript = try await engine.transcribe(samples: audio, hints: TranscriptionHints(language: language, chineseScript: chinese ? .traditional : .auto))
    } catch { failure = String(describing: error) }
    let row = Row(id: item.id, engine: arguments[1], setting: setting, text: transcript?.text ?? "",
                  cut: transcript?.adjustments.contains(.repetitionTrimmed) ?? false, error: failure, ms: Int(Date().timeIntervalSince(began) * 1000))
    output.write(try encoder.encode(row) + Data("\n".utf8))
}
await engine.unload()
