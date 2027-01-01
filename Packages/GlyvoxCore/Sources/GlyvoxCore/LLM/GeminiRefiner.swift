import Foundation

/// POST {baseURL}/models/{model}:generateContent — Gemini's native API. The
/// system prompt is `systemInstruction`; thinking follows `GeminiThinking`, and a
/// 400 is retried once without the optional fields.
public struct GeminiRefiner: Refiner {
    public let id: String
    public let baseURL: URL
    public let model: String
    public let apiKey: String?
    public let temperature: Double
    private let session: URLSession
    var compatibility = RefinerCompatibility.shared
    /// Compared with the day a provider retires the model (`RefinementModelRetirement`).
    var now: @Sendable () -> Date = { Date() }
    public let timeout: TimeInterval
    public let effort: ThinkingEffort
    /// Adds top-level `service_tier: "priority"` where the model takes it (`FastMode`).
    public let fastMode: Bool

    public init(baseURL: URL, model: String, apiKey: String?, temperature: Double = 0.2, timeout: TimeInterval = 20, effort: ThinkingEffort = .off, fastMode: Bool = false, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.temperature = temperature
        self.timeout = timeout
        self.session = session ?? ProviderTransport.shared
        self.effort = effort
        self.fastMode = fastMode
        self.id = "gemini:\(model)"
    }

    /// `minimal` leaves only the fields generateContent requires, so a model that
    /// rejects an optional one still answers. The thinking control follows the model
    /// (`GeminiThinking`): a token budget on 2.5 Flash-Lite, a level from Gemini 3 on.
    func payload(for request: RefineRequest, minimal: Bool = false) -> [String: Any] {
        var payload: [String: Any] = [
            "systemInstruction": ["parts": [["text": PromptBuilder.systemPrompt(for: request)]]],
            "contents": [["role": "user", "parts": [["text": PromptBuilder.userMessage(for: request)]]]],
        ]
        guard !minimal else { return payload }
        let thinking = GeminiThinking(model: model)
        var generationConfig: [String: Any] = [:]
        if thinking.takesTemperature { generationConfig["temperature"] = temperature }
        if let config = thinking.thinkingConfig(for: effort) { generationConfig["thinkingConfig"] = config }
        if !generationConfig.isEmpty { payload["generationConfig"] = generationConfig }
        return payload
    }

    func makeRequest(_ payload: [String: Any]) throws -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent("models/\(model):generateContent"))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty { req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key") }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return req
    }

    public func refine(_ request: RefineRequest) async throws -> RefineResult {
        guard let apiKey, !apiKey.isEmpty else {
            throw EngineSetupIssue.refinementKeyMissing.error
        }
        let started = ProcessInfo.processInfo.systemUptime
        let standard = payload(for: try await PromptVocabulary.chosen(for: request, by: .gemini))
        let fast = try await FastRequest(enabled: fastMode, kind: .gemini, model: model, endpoint: baseURL,
            wire: "gemini-generate-content", apiKey: apiKey, compatibility: compatibility)
        let full = fast.adding(to: standard)
        let minimal = standard.filter { ["systemInstruction", "contents"].contains($0.key) }
        let key = try RefinerCompatibility.Key(endpoint: baseURL, wire: "gemini-generate-content", model: model,
            options: standard.filter { !["contents", "systemInstruction"].contains($0.key) }, apiKey: apiKey)
        let useMinimal = await compatibility.prefersMinimal(key)
        do {
            var (data, http) = try await send(makeRequest(useMinimal ? minimal : full))
            var fastRefusal: Int?
            if !useMinimal, fast.isRefusal(http.statusCode) {
                // Priority inference is for paid Tier 2 and 3 projects and has its
                // own rate limit: the dictation goes on at standard speed.
                fastRefusal = http.statusCode
                (data, http) = try await send(makeRequest(standard))
            }
            var negotiated = false
            if http.statusCode == 400, !useMinimal {
                (data, http) = try await send(makeRequest(minimal))
                negotiated = true
            } else if useMinimal, !(200..<300).contains(http.statusCode) {
                await compatibility.forget(key)
                if http.statusCode == 400 { (data, http) = try await send(makeRequest(full)) }
            }
            guard (200..<300).contains(http.statusCode) else {
                throw RefinerError.refused(status: http.statusCode, body: String(decoding: data, as: UTF8.self), model: model, kind: .gemini, now: now())
            }
            struct Reply: Decodable {
                struct Candidate: Decodable {
                    struct Content: Decodable {
                        /// `thought` marks a thought summary, which is never part of the answer.
                        struct Part: Decodable { let text: String?; let thought: Bool? }
                        let parts: [Part]?
                    }
                    let content: Content?
                    let finishReason: String?
                }
                let candidates: [Candidate]?
                let modelVersion: String?
            }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw RefinerError.invalidResponse }
            try CompletionReason.validate(reply.candidates?.first?.finishReason, allowed: ["STOP"])
            let parts = reply.candidates?.first?.content?.parts?.filter { $0.thought != true }.compactMap(\.text) ?? []
            let text = ModelReply.finalText(parts.joined())
            guard !text.isEmpty else { throw RefinerError.emptyOutput }
            try Task.checkCancellation()
            if negotiated { await compatibility.recordSuccess(key) } else { await fast.remember(refusal: fastRefusal, in: compatibility) }
            return RefineResult(
                text: text, engine: id, latencyMs: Int((ProcessInfo.processInfo.systemUptime - started) * 1000),
                promptVersion: PromptBuilder.version, servedBy: reply.modelVersion
            )
        } catch {
            if useMinimal { await compatibility.forget(key) }
            throw error
        }
    }

    private func send(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await HTTPDeadline.data(for: req, session: session, timeoutError: RefinerError.timeout, invalidResponse: RefinerError.invalidResponse)
    }
}
