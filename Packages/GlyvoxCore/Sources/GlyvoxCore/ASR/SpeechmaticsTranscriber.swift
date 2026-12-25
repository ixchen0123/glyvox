import Foundation

public struct SpeechmaticsTranscriber: Transcriber {
    public var id: String { "speechmatics:\(model)" }
    public let model: String
    public let apiKey: String?
    public let timeout: TimeInterval
    private let http: TranscriptionHTTP
    private let copies: CloudCopies?
    private let pollInterval: TimeInterval
    var clock = CloudSpeechClock.live
    private static let base = URL(string: "https://eu1.asr.api.speechmatics.com/v2")!

    public init(model: String = "enhanced", apiKey: String?, timeout: TimeInterval = 180, session: URLSession? = nil, pollInterval: TimeInterval = 0.5,
                copies: CloudCopies? = nil) {
        self.model = model; self.apiKey = apiKey; self.timeout = timeout; http = TranscriptionHTTP(session: session)
        self.pollInterval = pollInterval; self.copies = copies
    }

    public func prepare() async throws {}

    func payload(hints: TranscriptionHints) throws -> [String: Any] {
        let language = try SpeechLanguagePolicy.resolve(ASRConfig(kind: .speechmatics, model: model, language: hints.languageCode ?? "auto")).language
        var config: [String: Any] = ["model": model, "language": language == "zh" ? "cmn" : language ?? "auto"]
        let terms = hints.vocabularyTerms.prefix(100).map { ["content": String($0.prefix(100))] }
        if !terms.isEmpty { config["additional_vocab"] = terms }
        return ["type": "transcription", "transcription_config": config]
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let key = try TranscriptionHTTP.requireKey(apiKey, provider: "Speechmatics")
        let config = try JSONSerialization.data(withJSONObject: payload(hints: hints))
        let started = Date(), deadline = clock.now().addingTimeInterval(CloudSpeechTime.limit(atLeast: timeout, sampleCount: samples.count))
        var made: [CloudCopy] = []
        do {
            struct Created: Decodable { let id: String }
            let form = MultipartForm()
            var create = try CloudSpeechResources.request(Self.base.appendingPathComponent("jobs"), method: "POST", key: key, deadline: deadline, now: clock.now())
            create.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
            create.httpBody = form.body(fields: [("config", String(decoding: config, as: UTF8.self))],
                                        wav: WAVEncoder.encode(samples: samples), fileField: "data_file", jsonFields: ["config"])
            let created = try await http.upload(Created.self, create)
            guard CloudSpeechResources.isResourceID(created.id) else { throw TranscriberError.invalidResponse }
            made = [.init(.speechmaticsJob, created.id)]
            await copies?.add(made[0])
            struct Details: Decodable {
                struct Job: Decodable { let id: String; let status: String }
                let job: Job
            }
            let reader = CloudSpeechReader(http: http, key: key, deadline: deadline, pollInterval: pollInterval, clock: clock)
            _ = try await reader.poll(Details.self, Self.base.appendingPathComponent("jobs/\(created.id)")) { details in
                let job = details.job
                guard job.id == created.id else { throw TranscriberError.invalidResponse }
                if ["rejected", "deleted", "expired"].contains(job.status) {
                    throw TranscriberError.jobFailed("Speechmatics", job.status)
                }
                guard ["running", "queued", "done"].contains(job.status) else { throw TranscriberError.invalidResponse }
                return job.status == "done"
            }
            var components = URLComponents(url: Self.base.appendingPathComponent("jobs/\(created.id)/transcript"), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "format", value: "txt")]
            guard let text = String(data: try await reader.data(components.url!), encoding: .utf8) else { throw TranscriberError.invalidResponse }
            await CloudSpeechResources.release(made, key: key, http: http, copies: copies)
            made = []
            try Task.checkCancellation()
            return Transcript(text: text.trimmingCharacters(in: .whitespacesAndNewlines), language: hints.isoLanguage,
                              engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000))
        } catch {
            await CloudSpeechResources.release(made, key: key, http: http, copies: copies)
            throw made.isEmpty ? error : TranscriberError.afterUpload(error)
        }
    }
}
