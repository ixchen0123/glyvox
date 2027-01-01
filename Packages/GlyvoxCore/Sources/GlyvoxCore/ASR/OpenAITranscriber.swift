import Foundation

/// GPT-Transcribe uses languages[] and keywords[], unlike the legacy Whisper wire.
public struct OpenAITranscriber: Transcriber {
    public var id: String { "openAI:\(model)" }
    public let model: String
    public let apiKey: String?
    public let timeout: TimeInterval
    private let http: TranscriptionHTTP

    public init(model: String = "gpt-transcribe", apiKey: String?, timeout: TimeInterval = 60, session: URLSession? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.model = model
        self.apiKey = apiKey
        self.timeout = timeout
        self.http = TranscriptionHTTP(session: session, kind: .openAI, model: model, now: now)
    }

    public func prepare() async throws {}

    /// The selected language as OpenAI takes it, in files and live text. It rejects a code it does not
    /// know, and accepts ISO 639-1 and only some three-letter codes. Filipino is `fil`, which those do
    /// not name; its ISO 639-1 code is Tagalog's, `tl`.
    /// https://developers.openai.com/api/docs/guides/speech-to-text and
    /// https://developers.openai.com/api/docs/guides/realtime-transcription, checked 2027-01-02.
    static func languageCode(_ hints: TranscriptionHints) -> String? {
        hints.isoLanguage == "fil" ? "tl" : hints.isoLanguage
    }

    /// `recorded` is the length of the whole recording when `samples` is one of its parts: the
    /// parts are sent at the same time and share the connection.
    func makeRequest(samples: [Float], hints: TranscriptionHints, recorded: Int? = nil) throws -> URLRequest {
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let key = try TranscriptionHTTP.requireKey(apiKey, provider: "OpenAI")
        var fields = [("model", model), ("response_format", "json")]
        if model == "gpt-transcribe" {
            if let language = Self.languageCode(hints) { fields.append(("languages[]", language)) }
            // These characters cause the entire request to be rejected by OpenAI.
            let forbidden = CharacterSet(charactersIn: "<>\r\n")
            for term in hints.vocabularyTerms.filter({ $0.rangeOfCharacter(from: forbidden) == nil }).prefix(100) {
                fields.append(("keywords[]", String(term.prefix(100))))
            }
        } else {
            if let language = Self.languageCode(hints) { fields.append(("language", language)) }
            if let prompt = hints.promptText { fields.append(("prompt", prompt)) }
        }
        let form = MultipartForm()
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = CloudSpeechTime.limit(atLeast: timeout, sampleCount: recorded ?? samples.count)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.body(fields: fields, wav: WAVEncoder.encode(samples: samples))
        return request
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let started = Date()
        struct Reply: Decodable {
            struct Language: Decodable { let code: String }
            let text: String
            let languages: [Language]?
            let usage: CloudOutputCap.Usage?
        }
        let result = try await CloudOutputCap.transcribe(samples, model: model) { [recorded = samples.count] samples in
            let reply = try await http.upload(Reply.self, makeRequest(samples: samples, hints: hints, recorded: recorded))
            return .init(text: reply.text.trimmingCharacters(in: .whitespacesAndNewlines),
                         language: reply.languages?.first?.code, usage: reply.usage)
        }
        return Transcript(text: result.text, language: result.language ?? hints.isoLanguage,
                          engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000))
    }
}
