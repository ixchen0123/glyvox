import Foundation

public struct MistralTranscriber: Transcriber {
    public var id: String { "mistral:\(model)" }
    public let model: String
    public let apiKey: String?
    public let timeout: TimeInterval
    private let http: TranscriptionHTTP

    public init(model: String = "voxtral-mini-latest", apiKey: String?, timeout: TimeInterval = 180, session: URLSession? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.model = model; self.apiKey = apiKey; self.timeout = timeout
        http = TranscriptionHTTP(session: session, kind: .mistral, model: model, now: now)
    }

    public func prepare() async throws {}

    func makeRequest(samples: [Float], hints: TranscriptionHints) throws -> URLRequest {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let key = try TranscriptionHTTP.requireKey(apiKey, provider: "Mistral")
        let language = try SpeechLanguagePolicy.resolve(ASRConfig(kind: .mistral, model: model, language: hints.languageCode ?? "auto")).language
        var fields = [("model", model), ("stream", "false")]
        if let language { fields.append(("language", language)) }
        let form = MultipartForm()
        var request = URLRequest(url: URL(string: "https://api.mistral.ai/v1/audio/transcriptions")!)
        request.httpMethod = "POST"; request.timeoutInterval = CloudSpeechTime.limit(atLeast: timeout, sampleCount: samples.count)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.body(fields: fields, wav: WAVEncoder.encode(samples: samples))
        return request
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let started = Date()
        struct Reply: Decodable { let text: String; let language: String? }
        let reply = try await http.upload(Reply.self, makeRequest(samples: samples, hints: hints))
        return Transcript(text: reply.text.trimmingCharacters(in: .whitespacesAndNewlines), language: reply.language ?? hints.isoLanguage,
                          engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000))
    }
}
