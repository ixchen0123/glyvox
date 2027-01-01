import Foundation

/// POST {baseURL}/messages — Anthropic's native Messages API. The system prompt
/// is a top-level field, not a message, and `max_tokens` is required.
public struct AnthropicRefiner: Refiner {
    public static let version = "2023-06-01"

    public let id: String
    public let baseURL: URL
    public let model: String
    public let apiKey: String?
    public let effort: ThinkingEffort
    /// Adds `speed: "fast"` where the model takes it (`FastMode`).
    public let fastMode: Bool
    private let session: URLSession
    var compatibility = RefinerCompatibility.shared
    /// Compared with the day a provider retires the model (`RefinementModelRetirement`).
    var now: @Sendable () -> Date = { Date() }
    public let timeout: TimeInterval

    public init(baseURL: URL, model: String, apiKey: String?, effort: ThinkingEffort = .off, timeout: TimeInterval = 20, fastMode: Bool = false, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.effort = effort
        self.fastMode = fastMode
        self.timeout = timeout
        self.session = session ?? ProviderTransport.shared
        self.id = "anthropic:\(model)"
    }

    /// What the answer to a short text gets; this only caps runaway replies.
    static let maxTokens = 2048

    /// Ten minutes of speech take more than that, and an answer that reaches its cap is discarded
    /// (AD-440). Twice the estimate, since the count differs by language and model, and never so much
    /// that a request with thinking risks the provider's timeout.
    static func answerTokens(for transcript: String) -> Int {
        min(max(maxTokens, MeetingSummaryPrompt.tokenThirds(transcript) * 2 / 3), 12_000)
    }

    /// No `temperature`: Claude 4.7 and later reject it. Depth is set per model
    /// through `AnthropicThinking`: `output_config.effort` where the model takes it,
    /// and the model's own way of switching thinking on or off (a manual budget on
    /// Haiku 4.5, `between_tools` on Sonnet 5.5, nothing on Opus 5.5, which always thinks).
    /// `minimal` drops every optional field, leaving only what the Messages API
    /// requires. Used to retry a 400: a provider that rejects an optional field
    /// must not cost the user their dictation.
    func payload(for request: RefineRequest, minimal: Bool = false) -> [String: Any] {
        let answerTokens = Self.answerTokens(for: request.transcript)
        var payload: [String: Any] = [
            "model": model,
            "max_tokens": answerTokens,
            "system": PromptBuilder.systemPrompt(for: request),
            "messages": [["role": "user", "content": PromptBuilder.userMessage(for: request)]],
        ]
        guard !minimal else { return payload }
        payload.merge(AnthropicThinking(model: model).fields(for: effort, answerTokens: answerTokens)) { _, new in new }
        return payload
    }

    func makeRequest(_ payload: [String: Any]) throws -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent("messages"))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.version, forHTTPHeaderField: "anthropic-version")
        if let apiKey, !apiKey.isEmpty { req.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return req
    }

    public func refine(_ request: RefineRequest) async throws -> RefineResult {
        guard let apiKey, !apiKey.isEmpty else {
            throw EngineSetupIssue.refinementKeyMissing.error
        }
        let started = ProcessInfo.processInfo.systemUptime
        let standard = payload(for: try await PromptVocabulary.chosen(for: request, by: .anthropic))
        let fast = try await FastRequest(enabled: fastMode, kind: .anthropic, model: model, endpoint: baseURL,
            wire: "anthropic-messages", apiKey: apiKey, compatibility: compatibility)
        let full = fast.adding(to: standard)
        // The retry keeps the full request's `max_tokens`: a model that thinks by
        // default still needs the room when its thinking fields are dropped.
        let minimal = standard.filter { ["model", "max_tokens", "system", "messages"].contains($0.key) }
        let key = try RefinerCompatibility.Key(endpoint: baseURL, wire: "anthropic-messages", model: model,
            options: standard.filter { !["messages", "system", "max_tokens"].contains($0.key) }, apiKey: apiKey)
        let useMinimal = await compatibility.prefersMinimal(key)
        do {
            var (data, http) = try await send(makeRequest(useMinimal ? minimal : full))
            var fastRefusal: Int?
            if !useMinimal, fast.isRefusal(http.statusCode) {
                // Fast mode has its own rate limit and is not offered to every
                // account: the dictation goes on at standard speed.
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
                throw RefinerError.refused(status: http.statusCode, body: String(decoding: data, as: UTF8.self), model: model, kind: .anthropic, now: now())
            }
            struct Reply: Decodable {
                struct Block: Decodable { let type: String; let text: String? }
                let content: [Block]
                let model: String?
                let stop_reason: String?
            }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw RefinerError.invalidResponse }
            try CompletionReason.validate(reply.stop_reason, allowed: ["end_turn", "stop_sequence"])
            let text = ModelReply.finalText(reply.content.compactMap { $0.type == "text" ? $0.text : nil }.joined())
            guard !text.isEmpty else { throw RefinerError.emptyOutput }
            try Task.checkCancellation()
            if negotiated { await compatibility.recordSuccess(key) } else { await fast.remember(refusal: fastRefusal, in: compatibility) }
            return RefineResult(
                text: text, engine: id, latencyMs: Int((ProcessInfo.processInfo.systemUptime - started) * 1000),
                promptVersion: PromptBuilder.version, servedBy: reply.model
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
