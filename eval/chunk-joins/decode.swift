// AD-311: decodes the stretches of audio that real.py asks for with one installed model.
//
//   <binary> <engine>:<model> <jobs.jsonl> <out.jsonl>
//
// Each job names a WAV and a sample range. `qwen3-long` and `gguf-long` call the model without Glyvox's
// 25-second windows, with the same options and recovery, to see what longer windows would do.
// Finished jobs are skipped, so a run can stop and go on. Models are only read, nothing is
// downloaded and no sound is played.
// Build and run it like seams.swift.
@testable import GlyvoxCore
import AVFoundation
import CTranscribe
import Foundation
import Qwen3ASR

struct Job: Decodable { let key, file: String; let from, to: Int }
struct Row: Codable { let key, text: String; let ms: Int }

func samples(_ path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

/// transcribe.cpp as GGUFTranscriber calls it, for one job at a time.
final class LongGGUF {
    let model: OpaquePointer

    init(_ id: String) {
        guard transcribe_init_backends_default() == TRANSCRIBE_OK else { fatalError("backend") }
        var params = transcribe_model_load_params()
        transcribe_model_load_params_init(&params)
        var handle: OpaquePointer?
        let file = LocalModels.ggufFile(for: id)!
        guard transcribe_model_load_file(file.path, &params, &handle) == TRANSCRIBE_OK, let handle else { fatalError("load") }
        model = handle
        var caps = transcribe_capabilities()
        transcribe_capabilities_init(&caps)
        _ = transcribe_model_get_capabilities(model, &caps)
        print("max_audio_ms", caps.max_audio_ms)
    }

    func text(_ audio: [Float]) -> LocalASRDecode {
        var session: OpaquePointer?
        guard transcribe_session_init(model, nil, &session) == TRANSCRIBE_OK, let session else { fatalError("session") }
        defer { transcribe_session_free(session) }
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.task = TRANSCRIBE_TASK_TRANSCRIBE
        params.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
        params.diarize = TRANSCRIBE_DIARIZE_MODE_OFF
        let status = audio.withUnsafeBufferPointer { transcribe_run(session, $0.baseAddress, Int32($0.count), &params) }
        let text = transcribe_full_text(session).map { String(cString: $0) } ?? ""
        return switch status {
        case TRANSCRIBE_OK: LocalASRDecode(text: text)
        case TRANSCRIBE_ERR_OUTPUT_TRUNCATED: LocalASRDecode(text: text, end: .truncated)
        case TRANSCRIBE_ERR_OUTPUT_REPETITION: LocalASRDecode(text: text, end: .repetition)
        default: fatalError("status \(status.rawValue)")
        }
    }
}

let arguments = CommandLine.arguments
let parts = arguments[1].split(separator: ":", maxSplits: 1).map(String.init)
let hints = TranscriptionHints(language: nil, chineseScript: .auto)
var engine: (any Transcriber)?
var long: Qwen3ASRModel?
var gguf: LongGGUF?
switch parts[0] {
case "qwen3": engine = Qwen3ASRTranscriber(modelId: parts[1])
case "qwen3-long": long = try await Qwen3ASRModel.fromPretrained(modelId: parts[1], cacheDir: LocalModels.qwen3Folder(for: parts[1]), offlineMode: true)
case "gguf-long": gguf = LongGGUF(parts[1])
case "gguf": engine = GGUFTranscriber(modelID: parts[1])
case "sherpa": engine = SherpaTranscriber(model: SherpaTranscriber.Model.allCases.first { "\($0)" == parts[1] }!)
default: fatalError("unknown engine")
}
try await engine?.prepare()

let decoder = JSONDecoder(), encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
let jobs = try String(contentsOfFile: arguments[2], encoding: .utf8).split(separator: "\n").map { try decoder.decode(Job.self, from: Data($0.utf8)) }
if !FileManager.default.fileExists(atPath: arguments[3]) { FileManager.default.createFile(atPath: arguments[3], contents: nil) }
let done = Set(try String(contentsOfFile: arguments[3], encoding: .utf8).split(separator: "\n").map { try decoder.decode(Row.self, from: Data($0.utf8)).key })
let output = FileHandle(forWritingAtPath: arguments[3])!
try output.seekToEnd()
var audio: [String: [Float]] = [:]
for job in jobs where !done.contains(job.key) {
    if audio[job.file] == nil { audio[job.file] = try samples(job.file) }
    let part = Array(audio[job.file]![job.from..<job.to])
    let began = Date()
    let text: String
    if let long {
        var options = try Qwen3ASRTranscriber.decodingOptions(for: hints)
        text = try LocalASRRecovery().decode(part, using: { piece in
            options.maxTokens = piece.count / 1000 + 48 // 16 a second, as the app allows
            let text = long.transcribe(audio: piece, sampleRate: 16_000, options: options)
            // The app counts tokens here; the runtime does not say when it stopped at its cap.
            return LocalASRDecode(text: text, end: text.count * 2 > options.maxTokens * 3 ? .truncated : .complete)
        })
    } else if let gguf {
        text = try LocalASRRecovery().decode(part, using: { gguf.text($0) })
    } else {
        text = try await engine!.transcribe(samples: part, hints: hints).text
    }
    try output.write(contentsOf: encoder.encode(Row(key: job.key, text: text, ms: Int(Date().timeIntervalSince(began) * 1000))) + Data("\n".utf8))
}
await engine?.unload()
if let gguf { transcribe_model_free(gguf.model) } // Metal aborts at exit while a model is loaded.
