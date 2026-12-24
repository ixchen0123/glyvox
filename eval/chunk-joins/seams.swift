// AD-307: what one installed model writes around the seams of a long dictation.
//
//   <binary> <engine>:<model> <window seconds> <work folder of prepare.py> <out.jsonl>
//
// For each clip: the engine's own text for the whole recording, and its text for each window alone,
// which shows where the seams are. For engines with live text that becomes the transcript, also what
// the live session returns for the same recording. Models are only read, nothing is downloaded and
// no sound is played. Compile as main.swift against a Debug GlyvoxCore, as eval/mixed-asr/spoken_repeats.swift says.
@testable import GlyvoxCore
import AVFoundation
import Foundation

struct Item: Decodable { let id, language: String }
struct Row: Encodable { let id, engine, text: String; let windows: [String]; let ends: [Double]; let live: String? }

func samples(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

let arguments = CommandLine.arguments
let parts = arguments[1].split(separator: ":", maxSplits: 1).map(String.init)
let engine: any Transcriber = switch parts[0] {
case "qwen3": Qwen3ASRTranscriber(modelId: parts[1])
case "gguf": GGUFTranscriber(modelID: parts[1])
case "sherpa": SherpaTranscriber(model: SherpaTranscriber.Model.allCases.first { "\($0)" == parts[1] }!)
default: fatalError("unknown engine")
}
let seconds = Double(arguments[2])!
let work = URL(fileURLWithPath: arguments[3])
let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: work.appendingPathComponent("items.json")))
try await engine.prepare()
let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
var output = Data()
for item in items {
    let audio = try samples(work.appendingPathComponent("audio/\(item.id).wav"))
    let hints = TranscriptionHints(language: nil, chineseScript: item.language == "zh" ? .traditional : .auto)
    let whole = try await engine.transcribe(samples: audio, hints: hints)
    var windows: [String] = [], ends: [Double] = [], end = 0
    for chunk in AudioChunker.split(audio, maxSeconds: seconds) {
        windows.append(try await engine.transcribe(samples: chunk.samples, hints: hints).text)
        end += chunk.samples.count
        ends.append(Double(end) / 16_000)
    }
    var live: String?
    if parts[0] == "sherpa" {
        let finals = ModelPreviewFinals(segment: { part in
            let transcript = try await engine.transcribe(samples: part, hints: hints)
            return (transcript, transcript.text)
        }, tail: { try await engine.transcribe(samples: $0, hints: hints) })
        let session = ModelSpeechPreview.start(decode: { _ in "" }, finals: finals, onText: { _ in }, onIssue: { print($0) })
        session.append(audio)
        let deadline = Date().addingTimeInterval(30)
        while session.metrics.commits < windows.count - 1, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        live = await session.finishTranscript(capture: audio)?.text
    }
    output += try encoder.encode(Row(id: item.id, engine: arguments[1], text: whole.text, windows: windows, ends: ends, live: live)) + Data("\n".utf8)
}
await engine.unload()
try output.write(to: URL(fileURLWithPath: arguments[4]))
