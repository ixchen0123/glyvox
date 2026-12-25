import Foundation

/// Cartesia's file endpoint accepts Ink-Whisper and an explicit language.
public struct CartesiaTranscriber: Transcriber {
    public var id: String { "cartesia:\(model)" }
    public let model: String
    public let apiKey: String?
    public let timeout: TimeInterval
    static let apiVersion = "2026-08-14"
    private let http: TranscriptionHTTP

    public init(model: String = "ink-whisper", apiKey: String?, timeout: TimeInterval = 180, session: URLSession? = nil) {
        self.model = model; self.apiKey = apiKey; self.timeout = timeout; http = TranscriptionHTTP(session: session)
    }

    public func prepare() async throws {}

    private var selectedModelName: String { model == "ink-whisper" ? "Ink-Whisper" : model }

    func makeRequest(samples: [Float], hints: TranscriptionHints) throws -> URLRequest {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let key = try TranscriptionHTTP.requireKey(apiKey, provider: "Cartesia")
        let language = try SpeechLanguagePolicy.resolve(ASRConfig(kind: .cartesia, model: model, language: hints.languageCode ?? "auto")).language
        guard let language else { throw SpeechLanguageError.automaticUnavailable(model: selectedModelName) }
        let form = MultipartForm()
        var request = URLRequest(url: URL(string: "https://api.cartesia.ai/stt")!)
        request.httpMethod = "POST"; request.timeoutInterval = CloudSpeechTime.limit(atLeast: timeout, sampleCount: samples.count)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "Cartesia-Version")
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.body(fields: [("model", model), ("language", language)], wav: WAVEncoder.encode(samples: samples))
        return request
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let started = Date()
        struct Reply: Decodable { let type: String; let text: String; let language: String? }
        let reply = try await http.upload(Reply.self, makeRequest(samples: samples, hints: hints))
        guard reply.type == "transcript" else { throw TranscriberError.invalidResponse }
        return Transcript(text: reply.text.trimmingCharacters(in: .whitespacesAndNewlines), language: reply.language ?? hints.isoLanguage,
                          engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000))
    }
}
