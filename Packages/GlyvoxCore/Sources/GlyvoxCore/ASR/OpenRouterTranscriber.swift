import Foundation

/// OpenRouter's transcription endpoint uses JSON with base64-encoded audio,
/// unlike the multipart OpenAI-compatible transcription endpoint.
public struct OpenRouterTranscriber: Transcriber {
    public let id: String
    public let model: String
    public let apiKey: String?
    public let timeout: TimeInterval
    private let http: TranscriptionHTTP

    public init(model: String = "openai/whisper-1", apiKey: String?, timeout: TimeInterval = 75,
                session: URLSession? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.model = model
        self.apiKey = apiKey
        self.timeout = timeout
        self.id = "openRouter:\(model)"
        self.http = TranscriptionHTTP(session: session, kind: .openRouter, model: model, now: now)
    }

    public func prepare() async throws {}

    func makeRequest(samples: [Float], hints: TranscriptionHints) throws -> URLRequest {
        try preparedRequest(samples: samples, hints: hints).request
    }

    /// `recorded` is the length of the whole recording when `samples` is one of its parts: the
    /// parts are sent at the same time and share the connection.
    private func preparedRequest(samples: [Float], hints: TranscriptionHints, recorded: Int? = nil) throws -> (request: URLRequest, language: String?) {
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let language = try SpeechLanguagePolicy.resolve(ASRConfig(
            kind: .openRouter, model: model, language: hints.language ?? ""
        )).language
        let key = try TranscriptionHTTP.requireKey(apiKey, provider: "OpenRouter")

        var body: [String: Any] = [
            "model": model,
            "input_audio": ["data": WAVEncoder.encode(samples: samples).base64EncodedString(), "format": "wav"]
        ]
        if let language { body["language"] = language }

        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        // OpenRouter documents an approximately 60-second upstream limit.
        // Leave time for upload and response delivery before the local deadline.
        request.timeoutInterval = CloudSpeechTime.limit(atLeast: timeout, sampleCount: recorded ?? samples.count)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return (request, language)
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let started = Date()
        struct Reply: Decodable {
            struct Word: Decodable { let word: String?; let start, end, confidence: Double? }
            let text: String
            let words: WordConfidence.Lenient<Word>?
            let usage: CloudOutputCap.Usage?
        }
        let result = try await CloudOutputCap.transcribe(samples, model: model) { [recorded = samples.count] samples in
            let prepared = try preparedRequest(samples: samples, hints: hints, recorded: recorded)
            let reply = try await http.upload(Reply.self, prepared.request)
            // Words come back only when the upstream model reports them (AD-190).
            let cues = WordConfidence.marked(WordConfidence.spokenWords((reply.words?.items ?? []).compactMap { word in
                guard let text = word.word, let start = word.start, let end = word.end else { return nil }
                return .init(text: text, start: start, end: end, probability: word.confidence)
            }), engine: id)
            return .init(text: reply.text.trimmingCharacters(in: .whitespacesAndNewlines),
                         language: prepared.language, cues: cues, usage: reply.usage)
        }
        var transcript = Transcript(text: result.text, language: result.language, engine: id,
                                    latencyMs: Int(Date().timeIntervalSince(started) * 1000))
        transcript.cues = result.cues
        return transcript
    }
}
