import Foundation
import os

/// Batch transcription supports Glyvox's full recording length without chunking.
public struct AssemblyAITranscriber: Transcriber {
    public var id: String { "assemblyAI:\(model)" }
    public let model: String
    public let apiKey: String?
    public let timeout: TimeInterval
    private let http: TranscriptionHTTP
    private let copies: CloudCopies?
    private let pollInterval: TimeInterval
    var clock = CloudSpeechClock.live
    private let now: @Sendable () -> Date
    private static let base = URL(string: "https://api.assemblyai.com/v2")!
    static let stt37 = "assemblyai-stt-3-7"
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "cloud-speech")

    public init(model: String = "universal-3-5-pro", apiKey: String?, timeout: TimeInterval = 180, session: URLSession? = nil, pollInterval: TimeInterval = 0.5,
                copies: CloudCopies? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.model = model
        self.apiKey = apiKey; self.timeout = timeout; http = TranscriptionHTTP(session: session)
        self.pollInterval = pollInterval; self.now = now; self.copies = copies
    }

    public func prepare() async throws {}

    func payload(audioURL: String, hints: TranscriptionHints) throws -> [String: Any] {
        // The one ID known to belong to the WebSocket API only; any other saved model is sent as it is.
        guard model != "universal-3-6-pro" else {
            throw TranscriberError.providerFailure("AssemblyAI", String(localized: "\(model) can’t transcribe recordings. Choose another model in Models.", bundle: .module))
        }
        let language = try SpeechLanguagePolicy.resolve(ASRConfig(kind: .assemblyAI, model: model, language: hints.languageCode ?? "auto")).language
        let terms = Self.terms(hints, model: model)
        if model == Self.stt37 {
            // It has no `expected_languages` or `code_switching`: it follows language switches by
            // itself, and `language_codes`, which excludes detection, names what to expect.
            var body: [String: Any] = ["audio_url": audioURL, "speech_models": [model], "disfluencies": false]
            if let language { body["language_codes"] = Array(Set([language, "en"])).sorted() } else { body["language_detection"] = true }
            // Sending the field raises the price, so it is there only with terms in it.
            if !terms.isEmpty { body["keyterms_prompt"] = terms }
            return body
        }
        var options: [String: Any] = ["code_switching": true]
        if let language {
            options["expected_languages"] = Array(Set([language, "en"])).sorted()
        } else if model == "universal-3-5-pro" {
            options["expected_languages"] = SpeechLanguagePolicy.assemblyLanguages
        }
        var body: [String: Any] = ["audio_url": audioURL, "speech_models": [model],
                                   "language_detection": true, "language_detection_options": options]
        // This model's own default. Its replacement keeps filler words unless told not to (AD-283).
        if model == "universal-3-5-pro" { body["disfluencies"] = false }
        if !terms.isEmpty { body["keyterms_prompt"] = terms }
        return body
    }

    /// The vocabulary a request for `model` carries. STT-3.7 charges more for a file sent with
    /// any, so "Vocabulary in speech recognition" turns it off there (AD-344).
    static func terms(_ hints: TranscriptionHints, model: String) -> [String] {
        guard model != stt37 || hints.biasOnDeviceSpeech else { return [] }
        // A phrase that AssemblyAI does not take leaves its place to a later word (AD-471).
        return Array(hints.vocabularyTerms.filter { $0.split(whereSeparator: \.isWhitespace).count <= 6 }.prefix(100))
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let key = try TranscriptionHTTP.requireKey(apiKey, provider: "AssemblyAI")
        // Validate language before uploading audio.
        _ = try payload(audioURL: "", hints: hints)
        let started = Date(), deadline = clock.now().addingTimeInterval(CloudSpeechTime.limit(atLeast: timeout, sampleCount: samples.count))
        var made: [CloudCopy] = [], isOrdered = false
        do {
            struct Upload: Decodable { let upload_url: String }
            var upload = try CloudSpeechResources.request(Self.base.appendingPathComponent("upload"), method: "POST", key: key, prefix: "", deadline: deadline, now: clock.now())
            upload.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            upload.httpBody = WAVEncoder.encode(samples: samples)
            let audio = try await http.upload(Upload.self, upload, storage: .free).upload_url
            guard let url = URL(string: audio), url.scheme == "https", url.host != nil else { throw TranscriberError.invalidResponse }
            struct Job: Decodable {
                let id: String
                let status: String
                let text: String?
                let language_code: String?
                let speech_model_used: String?
                let error: String?
                struct Word: Decodable { let text: String?; let start, end: Double?; let confidence: Double? }
                let words: WordConfidence.Lenient<Word>?
            }
            var create = try CloudSpeechResources.request(Self.base.appendingPathComponent("transcript"), method: "POST", key: key, prefix: "", deadline: deadline, now: clock.now())
            create.setValue("application/json", forHTTPHeaderField: "Content-Type")
            create.httpBody = try JSONSerialization.data(withJSONObject: payload(audioURL: audio, hints: hints))
            isOrdered = true
            let created = try await http.order(Job.self, create)
            guard UUID(uuidString: created.id) != nil else { throw TranscriberError.invalidResponse }
            made = [.init(.assemblyAIJob, created.id)]
            await copies?.add(made[0])
            let reader = CloudSpeechReader(http: http, key: key, prefix: "", deadline: deadline, pollInterval: pollInterval, clock: clock)
            let job = try await reader.poll(Job.self, Self.base.appendingPathComponent("transcript/\(created.id)"), first: created) { job in
                guard job.id == created.id else { throw TranscriberError.invalidResponse }
                if job.status == "error" { throw TranscriberError.jobFailed("AssemblyAI", job.error) }
                guard ["queued", "processing", "completed"].contains(job.status) else { throw TranscriberError.invalidResponse }
                return job.status == "completed"
            }
            guard let text = job.text else { throw TranscriberError.invalidResponse }
            // The model that really answered, which History records.
            var engine = id
            if let used = job.speech_model_used, used != model,
               !(model == "universal-3-6-pro-preview" && used == "universal-3-6-pro") {
                // AssemblyAI announced this switch for a retired model (AD-283), and Glyvox knows
                // nothing of the names a saved model outside its list answers to (AD-289). Any
                // other listed model answering is a failure.
                let isUnlisted = !SpeechModelInfo.models(for: .assemblyAI).contains { $0.id == model }
                guard isUnlisted || SpeechModelRetirement.of(.assemblyAI, model: model)?.accepts(used, at: now()) == true else {
                    throw TranscriberError.providerFailure("AssemblyAI", String(localized: "Requested \(model), but AssemblyAI used \(used). Choose another model or retry.", bundle: .module))
                }
                engine = "assemblyAI:\(used)"
                Self.log.notice("AssemblyAI replaced \(model, privacy: .public) with \(used, privacy: .public)")
            }
            await CloudSpeechResources.release(made, key: key, http: http, copies: copies)
            made = []
            try Task.checkCancellation()
            var transcript = Transcript(text: text.trimmingCharacters(in: .whitespacesAndNewlines), language: job.language_code ?? hints.isoLanguage,
                                        engine: engine, latencyMs: Int(Date().timeIntervalSince(started) * 1000))
            // Word times are milliseconds (AD-190).
            transcript.cues = WordConfidence.marked(WordConfidence.spokenWords((job.words?.items ?? []).compactMap { word in
                guard let text = word.text, let start = word.start, let end = word.end else { return nil }
                return .init(text: text, start: start / 1000, end: end / 1000, probability: word.confidence)
            }), engine: engine)
            return transcript
        } catch {
            await CloudSpeechResources.release(made, key: key, http: http, copies: copies)
            throw isOrdered ? TranscriberError.afterUpload(error) : error
        }
    }
}
