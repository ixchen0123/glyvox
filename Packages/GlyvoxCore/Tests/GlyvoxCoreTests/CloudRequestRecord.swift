import Foundation
import Synchronization
@testable import GlyvoxCore

/// Everything Glyvox sends for a cloud speech model, as text: each HTTP request of a whole
/// transcription against a fake server, and the frames of its live text. Nothing reaches a provider.
enum CloudRequestRecord {
    static let hints: [(name: String, hints: TranscriptionHints)] = [
        ("auto", .init()),
        ("zh with terms", .init(language: "zh-TW", vocabulary: ["Glyvox", "C++", "one two three four five six seven"], chineseScript: .traditional)),
        ("en with terms", .init(language: "en", vocabulary: ["Glyvox"])),
        ("ja", .init(language: "ja")),
    ]
    static let samples: [Float] = [0, 0.2, -0.2]
    static let file = "11111111-1111-4111-8111-111111111111"
    static let job = "22222222-2222-4222-8222-222222222222"

    /// The models offered before AD-344, with the text recorded for each case.
    static func beforeNewModels() async throws -> [String: String] {
        var record: [String: String] = [:]
        for (kind, models) in [(ASRProviderKind.soniox, ["stt-async-v5"]), (.assemblyAI, ["universal-3-5-pro", "universal-3-6-pro-preview"]),
                               (.elevenLabs, ["scribe_v2", "scribe_v2_medical"]), (.mistral, ["voxtral-mini-latest"]),
                               (.gemini, ["gemini-3.5-transcribe"])] {
            for model in models {
                for (name, hints) in hints {
                    record["\(kind.rawValue)/\(model), \(name)"] = try await transcription(kind, model, hints)
                    record["\(kind.rawValue)/\(model), \(name), live"] = try await live(kind, model, hints)
                }
            }
        }
        for language in ["", "zh"] {
            var document = TranscriptDocument(recordingID: "asset", title: "Test", configuration: .init(engine: .soniox, language: language))
            document.remoteFileID = file
            record["Transcribe, Soniox, \(language.isEmpty ? "auto" : language)"] = try await media(document)
        }
        return record
    }

    static func transcription(_ kind: ASRProviderKind, _ model: String, _ hints: TranscriptionHints) async throws -> String {
        let session = CloudRequestServer.session(model: model)
        let engine: any Transcriber = switch kind {
        case .soniox: SonioxTranscriber(model: model, apiKey: "key", session: session, pollInterval: 0)
        case .assemblyAI: AssemblyAITranscriber(model: model, apiKey: "key", session: session, pollInterval: 0)
        case .elevenLabs: ElevenLabsTranscriber(modelId: model, apiKey: "key", session: session)
        case .mistral: MistralTranscriber(model: model, apiKey: "key", session: session)
        case .gemini: GeminiTranscriber(model: model, apiKey: "key", session: session, pollInterval: 0)
        default: fatalError("\(kind) is not recorded")
        }
        let transcript = try await engine.transcribe(samples: samples, hints: hints)
        return (CloudRequestServer.take() + ["engine " + transcript.engine]).joined(separator: "\n")
    }

    static func media(_ document: TranscriptDocument) async throws -> String {
        let nowhere = URL(fileURLWithPath: "/nonexistent")
        _ = try await SonioxMediaTranscriber(key: "key", session: CloudRequestServer.session(model: ""))
            .transcribe(url: nowhere, stagingDirectory: nowhere, document: document) { _, _ in }
        return CloudRequestServer.take().joined(separator: "\n")
    }

    static func live(_ kind: ASRProviderKind, _ model: String, _ hints: TranscriptionHints) async throws -> String {
        let config = ASRConfig(kind: kind, model: model, language: hints.language ?? "")
        guard let provider = CloudStreaming.provider(for: config, hints: hints) else { return "no live text" }
        var lines = ["engine \(provider.engineID), becomes the transcript: \(provider.matchesBatchModel)"]
        // Gemini's connection starts with a token from its server.
        if kind == .gemini {
            lines.append(text(try GeminiStreaming.tokenRequest(apiKey: "key", now: Date(timeIntervalSince1970: 0)), body: nil))
        } else {
            lines.append(text(try await provider.request(apiKey: "key"), body: nil))
        }
        for frame in provider.startFrames() + [provider.audioFrame(Data([1, 0, 2, 0]))] + provider.endFrames() {
            switch frame {
            case .text(let text): lines.append("text " + text)
            case .data(let data): lines.append("data " + data.base64EncodedString())
            }
        }
        return lines.joined(separator: "\n")
    }

    /// One request as text. Only what differs between two runs of the same code is evened out: the
    /// order of JSON keys and the random multipart boundary.
    static func text(_ request: URLRequest, body: Data?) -> String {
        var headers = (request.allHTTPHeaderFields ?? [:]).filter { $0.key != "Content-Length" }
        var body = body ?? request.httpBody ?? Data()
        if let type = headers["Content-Type"], let mark = type.range(of: "boundary=") {
            let boundary = String(type[mark.upperBound...])
            headers["Content-Type"] = type.replacingOccurrences(of: boundary, with: "BOUNDARY")
            body = replacing(Data(boundary.utf8), with: Data("BOUNDARY".utf8), in: body)
        }
        var written = "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "")\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) { written += "  \(name): \(value)\n" }
        if let object = try? JSONSerialization.jsonObject(with: body),
           let sorted = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) {
            return written + "  " + String(decoding: sorted, as: UTF8.self)
        }
        let audio = body.range(of: Data("RIFF".utf8)).map { $0.lowerBound..<($0.lowerBound + WAVEncoder.encode(samples: samples).count) }
        guard let audio else { return written + "  " + String(decoding: body, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n  ") }
        let around = String(decoding: body[..<audio.lowerBound], as: UTF8.self) + "<\(body[audio].base64EncodedString())>"
            + String(decoding: body[audio.upperBound...], as: UTF8.self)
        return written + "  " + around.replacingOccurrences(of: "\r\n", with: "\n  ")
    }

    private static func replacing(_ old: Data, with new: Data, in data: Data) -> Data {
        var rest = data[...], result = Data()
        while let found = rest.range(of: old) {
            result += rest[..<found.lowerBound] + new
            rest = rest[found.upperBound...]
        }
        return result + rest
    }
}

/// Answers every provider's requests the way a finished transcription does, and writes them down.
final class CloudRequestServer: URLProtocol {
    private static let state = Mutex((model: "", requests: [String]()))

    static func session(model: String) -> URLSession {
        state.withLock { $0 = (model, []) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudRequestServer.self]
        return URLSession(configuration: configuration)
    }

    static func take() -> [String] {
        state.withLock { state in
            defer { state.requests = [] }
            return state.requests
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let model = Self.state.withLock { state in
            state.requests.append(CloudRequestRecord.text(request, body: body))
            return state.model
        }
        var headers = ["Content-Type": "application/json"]
        let path = request.url?.path ?? "", file = CloudRequestRecord.file, job = CloudRequestRecord.job
        let gemini = "https://generativelanguage.googleapis.com/v1beta/files/fixture"
        let reply: String
        switch path {
        case "/upload/v1beta/files" where request.value(forHTTPHeaderField: "X-Goog-Upload-Command") == "start":
            headers["X-Goog-Upload-URL"] = "https://generativelanguage.googleapis.com/upload/v1beta/files?upload_id=fixture"
            reply = "{}"
        case "/upload/v1beta/files":
            reply = #"{"file":{"name":"files/fixture","uri":"\#(gemini)","state":"ACTIVE"}}"#
        case "/v1beta/interactions":
            reply = #"{"status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":"Hello"}]}]}"#
        case "/v2/upload": reply = #"{"upload_url":"https://cdn.assemblyai.com/upload/fixture"}"#
        case "/v1/files": reply = #"{"id":"\#(file)"}"#
        case _ where path.hasSuffix("/transcript") && path.hasPrefix("/v1/"): reply = #"{"text":"Hello","tokens":[]}"#
        default: reply = #"{"id":"\#(job)","status":"completed","text":"Hello","speech_model_used":"\#(model)"}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private var body: Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}
