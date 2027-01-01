import Foundation

/// xAI's native STT endpoint; multipart options must precede the audio part
/// (https://docs.grok.com/developers/rest-api-reference/inference/speech-to-text, checked 2027-01-02).
public struct XAITranscriber: Transcriber {
    public var id: String { "xAI:\(model)" }
    public let model: String
    public let apiKey: String?
    public let timeout: TimeInterval
    private let http: TranscriptionHTTP

    public init(model: String = "grok-voice-transcribe-2.0", apiKey: String?, timeout: TimeInterval = 180, session: URLSession? = nil) {
        self.model = model; self.apiKey = apiKey; self.timeout = timeout; http = TranscriptionHTTP(session: session)
    }

    public func prepare() async throws {}

    func makeRequest(samples: [Float], hints: TranscriptionHints) throws -> URLRequest {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let key = try TranscriptionHTTP.requireKey(apiKey, provider: "xAI")
        let language = try SpeechLanguagePolicy.resolve(ASRConfig(kind: .xAI, model: model, language: hints.languageCode ?? "auto")).language
        var fields = [("model", model)]
        // Formatting needs a language: with automatic detection xAI answers it with a 400.
        if let language { fields += [("language", language), ("format", "true")] }
        fields += Self.keyterms(hints).map { ("keyterm", $0) }
        let form = MultipartForm()
        var request = URLRequest(url: URL(string: "https://api.x.ai/v1/stt")!)
        request.httpMethod = "POST"; request.timeoutInterval = CloudSpeechTime.limit(atLeast: timeout, sampleCount: samples.count)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.body(fields: fields, wav: WAVEncoder.encode(samples: samples))
        return request
    }

    /// xAI takes at most 100 terms of at most 50 characters. A longer one is left out, since
    /// one cut short would name another word.
    static func keyterms(_ hints: TranscriptionHints) -> [String] {
        Array(hints.vocabularyTerms.filter { $0.count <= 50 }.prefix(100))
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let started = Date()
        struct Reply: Decodable { let text: String; let language: String? }
        let reply = try await http.upload(Reply.self, makeRequest(samples: samples, hints: hints))
        return Transcript(text: reply.text.trimmingCharacters(in: .whitespacesAndNewlines), language: reply.language ?? hints.isoLanguage,
                          engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000))
    }
}
