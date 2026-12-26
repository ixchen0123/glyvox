import Foundation

/// File upload -> async job -> poll -> text. Cleanup is scoped to this call's IDs.
public struct SonioxTranscriber: Transcriber {
    public var id: String { "soniox:\(model)" }
    public let model: String
    public let apiKey: String?
    public let timeout: TimeInterval
    private let http: TranscriptionHTTP
    private let copies: CloudCopies?
    private let pollInterval: TimeInterval
    var clock = CloudSpeechClock.live
    private static let base = URL(string: "https://api.soniox.com/v1")!

    public init(model: String = "stt-async-v5", apiKey: String?, timeout: TimeInterval = 60, session: URLSession? = nil, pollInterval: TimeInterval = 0.5,
                copies: CloudCopies? = nil) {
        self.model = model
        self.apiKey = apiKey
        self.timeout = timeout
        self.http = TranscriptionHTTP(session: session)
        self.pollInterval = pollInterval
        self.copies = copies
    }

    public func prepare() async throws {}

    func payload(fileID: String, hints: TranscriptionHints) -> [String: Any] {
        var body: [String: Any] = ["model": model, "file_id": fileID, "enable_language_identification": true]
        if let language = hints.isoLanguage { body["language_hints"] = [language] }
        // Hints stay non-strict so Chinese/English code-switching remains possible.
        let terms = hints.vocabularyTerms.prefix(100).map { String($0.prefix(100)) }
        if !terms.isEmpty { body["context"] = ["terms": terms] }
        return body
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let key = try TranscriptionHTTP.requireKey(apiKey, provider: "Soniox")
        let started = Date()
        let deadline = clock.now().addingTimeInterval(CloudSpeechTime.limit(atLeast: timeout, sampleCount: samples.count))
        // The job goes before the file it reads.
        var made: [CloudCopy] = [], isOrdered = false
        do {
            struct Upload: Decodable { let id: String }
            let form = MultipartForm()
            var upload = try CloudSpeechResources.request(Self.base.appendingPathComponent("files"), method: "POST", key: key, deadline: deadline, now: clock.now())
            upload.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
            upload.httpBody = form.body(fields: [], wav: WAVEncoder.encode(samples: samples))
            let fileID = try await http.upload(Upload.self, upload, storage: .freeOnceAnswered).id
            guard UUID(uuidString: fileID) != nil else { throw TranscriberError.invalidResponse }
            made = [.init(.sonioxFile, fileID)]
            await copies?.add(made[0])

            struct Job: Decodable { let id: String; let status: String; let error_message: String? }
            var create = try CloudSpeechResources.request(Self.base.appendingPathComponent("transcriptions"), method: "POST", key: key, deadline: deadline, now: clock.now())
            create.setValue("application/json", forHTTPHeaderField: "Content-Type")
            create.httpBody = try JSONSerialization.data(withJSONObject: payload(fileID: fileID, hints: hints))
            isOrdered = true
            let created = try await http.order(Job.self, create)
            guard UUID(uuidString: created.id) != nil else { throw TranscriberError.invalidResponse }
            made.insert(.init(.sonioxJob, created.id), at: 0)
            await copies?.add(made[0])
            let reader = CloudSpeechReader(http: http, key: key, deadline: deadline, pollInterval: pollInterval, clock: clock)
            let jobURL = Self.base.appendingPathComponent("transcriptions/\(created.id)")
            _ = try await reader.poll(Job.self, jobURL, first: created) { job in
                guard job.id == created.id else { throw TranscriberError.invalidResponse }
                if job.status == "error" { throw TranscriberError.jobFailed("Soniox", job.error_message) }
                guard ["queued", "processing", "completed"].contains(job.status) else { throw TranscriberError.invalidResponse }
                return job.status == "completed"
            }
            struct Reply: Decodable {
                struct Token: Decodable {
                    let language: String?
                    let text: String?
                    let start_ms: Double?
                    let end_ms: Double?
                    let confidence: Double?
                }
                let text: String
                let tokens: WordConfidence.Lenient<Token>?
            }
            let reply = try await reader.decode(Reply.self, jobURL.appendingPathComponent("transcript"))
            var transcript = Transcript(text: reply.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                        language: reply.tokens?.items.compactMap(\.language).first ?? hints.isoLanguage,
                                        engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000))
            // Sub-word tokens; a leading space starts a word (AD-190).
            transcript.cues = WordConfidence.marked(WordConfidence.words((reply.tokens?.items ?? []).compactMap { token in
                guard let text = token.text, let start = token.start_ms, let end = token.end_ms else { return nil }
                return .init(text: text, start: start / 1000, end: end / 1000, probability: token.confidence)
            }), engine: id)
            await CloudSpeechResources.release(made, key: key, http: http, copies: copies)
            return transcript
        } catch {
            await CloudSpeechResources.release(made, key: key, http: http, copies: copies)
            throw isOrdered ? TranscriberError.afterUpload(error) : error
        }
    }
}
