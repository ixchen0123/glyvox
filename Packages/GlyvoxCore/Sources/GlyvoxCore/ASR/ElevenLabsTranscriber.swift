import Foundation

/// ElevenLabs Scribe file transcription. Paid keyterm prompting is opt-in
/// upstream and deliberately omitted; dictionary correction still runs last.
public struct ElevenLabsTranscriber: Transcriber {
    public let id: String
    public let modelId: String
    public let apiKey: String?
    public let timeout: TimeInterval
    private let http: TranscriptionHTTP

    public init(modelId: String = "scribe_v2", apiKey: String?, timeout: TimeInterval = 60, id: String? = nil, session: URLSession? = nil) {
        self.modelId = modelId
        self.apiKey = apiKey
        self.timeout = timeout
        self.http = TranscriptionHTTP(session: session)
        self.id = id ?? "elevenlabs:\(modelId)"
    }

    public func prepare() async throws {}

    func makeRequest(samples: [Float], hints: TranscriptionHints) throws -> URLRequest {
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let apiKey = try TranscriptionHTTP.requireKey(apiKey, provider: "ElevenLabs")

        var fields: [(String, String)] = [("model_id", modelId), ("tag_audio_events", "false"), ("diarize", "false")]
        if let lang = hints.isoLanguage { fields.append(("language_code", lang)) }
        let form = MultipartForm()

        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!)
        request.httpMethod = "POST"
        request.timeoutInterval = CloudSpeechTime.limit(atLeast: timeout, sampleCount: samples.count)
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.httpBody = form.body(fields: fields, wav: WAVEncoder.encode(samples: samples))

        return request
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let started = Date()
        struct Reply: Decodable {
            struct Word: Decodable { let text: String?; let start, end, logprob: Double?; let type: String? }
            let text: String
            let language_code: String?
            let words: WordConfidence.Lenient<Word>?
        }
        let reply = try await http.upload(Reply.self, makeRequest(samples: samples, hints: hints))
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        var transcript = Transcript(text: reply.text.trimmingCharacters(in: .whitespacesAndNewlines), language: reply.language_code ?? hints.language, engine: id, latencyMs: ms)
        // Word entries carry the log probability of the word (AD-190); spacing
        // and audio-event entries are not words.
        transcript.cues = WordConfidence.marked(WordConfidence.spokenWords((reply.words?.items ?? []).compactMap { word in
            guard word.type == nil || word.type == "word", let text = word.text, let start = word.start, let end = word.end else { return nil }
            return .init(text: text, start: start, end: end, probability: word.logprob.map { exp(min(0, $0)) })
        }), engine: id)
        return transcript
    }
}
