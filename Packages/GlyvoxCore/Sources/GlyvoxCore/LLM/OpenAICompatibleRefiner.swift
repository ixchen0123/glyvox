import Foundation

/// POST {baseURL}/chat/completions. Covers LM Studio, Ollama, OpenAI, Groq,
/// OpenRouter, Gemini's OpenAI-compatible endpoint, and vLLM/llama-server.
public struct OpenAICompatibleRefiner: Refiner {
    public let id: String
    public let baseURL: URL
    public let model: String
    public let apiKey: String?
    public let temperature: Double
    public let timeout: TimeInterval
    public let effort: ThinkingEffort
    public let provider: LLMProviderKind
    public let openRouterRouting: OpenRouterRouting
    /// Adds `service_tier: "priority"` where the provider and model take it (`FastMode`).
    public let fastMode: Bool
    private let session: URLSession
    var compatibility = RefinerCompatibility.shared
    /// Compared with the day a provider retires the model (`RefinementModelRetirement`).
    var now: @Sendable () -> Date = { Date() }

    public init(
        baseURL: URL,
        model: String,
        apiKey: String?,
        temperature: Double = 0.2,
        timeout: TimeInterval = 20,
        effort: ThinkingEffort = .off,
        provider: LLMProviderKind = .openAICompatible,
        openRouterRouting: OpenRouterRouting = OpenRouterRouting(),
        fastMode: Bool = false,
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.temperature = temperature
        self.timeout = timeout
        self.effort = effort
        self.provider = provider
        self.openRouterRouting = openRouterRouting
        self.fastMode = fastMode
        self.session = session ?? ProviderTransport.shared
        self.id = "openai-compatible:\(baseURL.host ?? "?")/\(model)"
    }

    /// LM Studio reuses the unchanged prompt prefix on the real request. Compute
    /// it while recording with one discarded token, preserving all inference
    /// options and the eventual full request's output budget.
    public func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {
        try Task.checkCancellation()
        let host = (baseURL.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard backend == .lmStudio, provider == .openAICompatible, request.transcript.isEmpty,
              ["localhost", "127.0.0.1", "::1"].contains(host) else { return }
        // Beyond the limit nobody knows yet which words will be named. The rules before them are reused.
        var request = request
        if PromptVocabulary.exceededLimit(request.dictionary, for: provider) != nil { request.dictionary = [] }
        var warmPayload = payload(for: request)
        warmPayload["max_tokens"] = 1
        do {
            _ = try await post(warmPayload)
            try Task.checkCancellation()
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            // Speculative preparation is optional. Unsupported requests, network
            // failures and timeouts cannot prevent normal refinement.
        }
    }

    public func refine(_ request: RefineRequest) async throws -> RefineResult {
        let started = ProcessInfo.processInfo.systemUptime
        let standard = payload(for: try await PromptVocabulary.chosen(for: request, by: provider))
        let fast = try await FastRequest(enabled: fastMode, kind: provider, model: model, endpoint: baseURL,
            wire: "openai-chat:\(provider.rawValue)", apiKey: apiKey, compatibility: compatibility)
        let full = fast.adding(to: standard)
        let minimal = standard.filter { ["model", "stream", "messages", "provider"].contains($0.key) }
        let key = try RefinerCompatibility.Key(endpoint: baseURL, wire: "openai-chat:\(provider.rawValue)", model: model,
            options: standard.filter { $0.key != "messages" }, apiKey: apiKey)
        let useMinimal = await compatibility.prefersMinimal(key)
        do {
            var (data, http) = try await post(useMinimal ? minimal : full)
            var fastRefusal: Int?
            if !useMinimal, fast.isRefusal(http.statusCode) {
                // A tier the account or workspace may not use, or its own rate
                // limit: the dictation goes on at standard speed.
                fastRefusal = http.statusCode
                (data, http) = try await post(standard)
            }
            var negotiated = false
            if http.statusCode == 400, !useMinimal {
                // A provider that rejects an optional field (reasoning_effort, temperature)
                // must not cost the user the dictation: retry with the bare request.
                (data, http) = try await post(minimal)
                negotiated = true
            } else if useMinimal, !(200..<300).contains(http.statusCode) {
                await compatibility.forget(key)
                if http.statusCode == 400 { (data, http) = try await post(full) }
            }
            guard (200..<300).contains(http.statusCode) else {
                throw RefinerError.refused(status: http.statusCode, body: String(decoding: data, as: UTF8.self), model: model, kind: provider, now: now())
            }

            struct Reply: Decodable {
                struct Choice: Decodable {
                    struct Message: Decodable { let content: String? }
                    let message: Message
                    let finish_reason: String?
                }
                struct RoutingMetadata: Decodable {
                    struct Endpoints: Decodable {
                        struct Endpoint: Decodable {
                            let provider: String?
                            let selected: Bool?
                        }
                        let available: [Endpoint]?
                    }
                    let endpoints: Endpoints?

                    var selectedProvider: String? {
                        endpoints?.available?.first { $0.selected == true }?.provider
                    }
                }
                let choices: [Choice]
                let model: String?
                let openrouterMetadata: RoutingMetadata?

                enum CodingKeys: String, CodingKey {
                    case choices, model
                    case openrouterMetadata = "openrouter_metadata"
                }
            }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
                  let content = reply.choices.first?.message.content else {
                throw RefinerError.invalidResponse
            }
            try CompletionReason.validate(reply.choices.first?.finish_reason, allowed: ["stop"])
            let text = ModelReply.finalText(content)
            guard !text.isEmpty else { throw RefinerError.emptyOutput }
            try Task.checkCancellation()
            if negotiated { await compatibility.recordSuccess(key) } else { await fast.remember(refusal: fastRefusal, in: compatibility) }
            let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            let servedBy = provider == .openRouter ? reply.openrouterMetadata?.selectedProvider : reply.model
            return RefineResult(text: text, engine: id, latencyMs: ms, promptVersion: PromptBuilder.version, servedBy: servedBy)
        } catch {
            if useMinimal { await compatibility.forget(key) }
            throw error
        }
    }

    func payload(for request: RefineRequest, minimal: Bool = false) -> [String: Any] {
        var body: [String: Any] = [
            "model": model, "stream": false,
            "messages": [
                ["role": "system", "content": PromptBuilder.systemPrompt(for: request)],
                ["role": "user", "content": PromptBuilder.userMessage(for: request)],
            ],
        ]
        // Provider restrictions are user intent, not optional compatibility fields.
        // Keep them on the 400 retry so it cannot silently change hosts.
        if provider == .openRouter { body["provider"] = openRouterRouting.preferences }
        guard !minimal else { return body }
        body["temperature"] = temperature
        if provider == .openAI {
            // Non-reasoning models reject `reasoning_effort`, and reasoning models reject
            // `temperature` unless reasoning is off (`none`).
            if let level = effort.supported(in: OpenAIReasoning.levels(for: model)) {
                body["reasoning_effort"] = level == .off ? "none" : level.rawValue
                if level != .off { body["temperature"] = nil }
            }
        } else if provider == .openRouter {
            // OpenRouter maps its `reasoning` object onto each upstream model; models that
            // must reason reject `enabled: false`, so their levels start at low.
            if let level = effort.supported(in: OpenRouterReasoning.levels(for: model)) {
                body["reasoning"] = level == .off
                    ? ["enabled": false]
                    : ["effort": level.rawValue, "exclude": true]
            }
        } else if provider == .cerebras || provider == .groq {
            // These APIs reject a level the model does not list and take no local-server
            // chat_template_kwargs; models missing from the table get temperature only.
            if let hosted = HostedReasoning(provider: provider, model: model) {
                body.merge(hosted.fields(for: effort)) { _, new in new }
            }
        } else {
            // Preserve existing LM Studio/vLLM behaviour and the one-shot 400 fallback.
            body["reasoning_effort"] = effort == .off ? "none" : effort.rawValue
            if effort == .off { body["chat_template_kwargs"] = ["enable_thinking": false] }
        }
        return body
    }

    func makeRequest(_ payload: [String: Any]) throws -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if provider == .openRouter {
            req.setValue("enabled", forHTTPHeaderField: "X-OpenRouter-Metadata")
        }
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return req
    }

    private func post(_ payload: [String: Any]) async throws -> (Data, HTTPURLResponse) {
        try await HTTPDeadline.data(for: makeRequest(payload), session: session, timeoutError: RefinerError.timeout, invalidResponse: RefinerError.invalidResponse)
    }
}
