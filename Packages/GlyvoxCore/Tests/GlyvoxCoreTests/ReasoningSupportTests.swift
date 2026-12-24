import XCTest
@testable import GlyvoxCore

/// Every refinement provider offers only the reasoning levels the chosen model
/// accepts and sends them in that model's own fields: a field a model rejects
/// costs a 400 and a retry that runs at the model's default depth.
final class ReasoningSupportTests: XCTestCase {
    private let request = RefineRequest(transcript: "嗯 今天下午開會", profile: RefinementProfile.defaults[0],
                                        context: .empty, family: .general, dictionary: [])

    private func anthropic(_ model: String, _ effort: ThinkingEffort) -> [String: Any] {
        AnthropicRefiner(baseURL: URL(string: "https://api.anthropic.com/v1")!, model: model, apiKey: "k", effort: effort)
            .payload(for: request)
    }

    private func thinking(_ body: [String: Any]) -> [String: Any]? { body["thinking"] as? [String: Any] }
    private func effort(_ body: [String: Any]) -> String? { (body["output_config"] as? [String: Any])?["effort"] as? String }

    /// Claude: each generation's thinking switch, effort range and token room.
    func testAnthropicShapesFollowEachClaudeGeneration() {
        // Haiku 4.5 takes no effort and thinks only with a manual budget.
        XCTAssertEqual(ReasoningSupport.efforts(for: .anthropic, model: "claude-haiku-4-5-20251001"), [.off, .low, .medium, .high])
        let haikuOff = anthropic("claude-haiku-4-5-20251001", .off)
        XCTAssertNil(haikuOff["output_config"])
        XCTAssertNil(haikuOff["thinking"])
        XCTAssertEqual(haikuOff["max_tokens"] as? Int, AnthropicRefiner.maxTokens)
        let haikuMedium = anthropic("claude-haiku-4-5", .medium)
        XCTAssertNil(haikuMedium["output_config"])
        XCTAssertEqual(thinking(haikuMedium)?["type"] as? String, "enabled")
        XCTAssertEqual(thinking(haikuMedium)?["budget_tokens"] as? Int, 4096)
        XCTAssertEqual(haikuMedium["max_tokens"] as? Int, 4096 + AnthropicRefiner.maxTokens)
        XCTAssertEqual(thinking(anthropic("claude-haiku-4-5", .max))?["budget_tokens"] as? Int, 8192)

        // Opus 4.5 takes effort as well as a budget; Claude 3.5 takes neither.
        XCTAssertEqual(effort(anthropic("claude-opus-4-5-20251101", .high)), "high")
        XCTAssertEqual(thinking(anthropic("claude-opus-4-5-20251101", .high))?["type"] as? String, "enabled")
        XCTAssertEqual(ReasoningSupport.efforts(for: .anthropic, model: "claude-3-5-haiku-20241022"), [])
        let old = anthropic("claude-3-5-haiku-20241022", .high)
        XCTAssertNil(old["thinking"])
        XCTAssertNil(old["output_config"])
        XCTAssertEqual(ReasoningSupport.efforts(for: .anthropic, model: "claude-3-7-sonnet-20250219"), [.off, .low, .medium, .high])

        // 4.6 to 4.8 think only when asked; omitting thinking turns it off.
        XCTAssertEqual(ReasoningSupport.efforts(for: .anthropic, model: "claude-sonnet-4-6"), [.off, .low, .medium, .high, .max])
        XCTAssertEqual(ReasoningSupport.efforts(for: .anthropic, model: "claude-opus-4-8"), [.off, .low, .medium, .high, .xhigh, .max])
        let opus48Off = anthropic("claude-opus-4-8", .off)
        XCTAssertNil(opus48Off["thinking"])
        XCTAssertEqual(effort(opus48Off), "low")
        let opus48High = anthropic("claude-opus-4-8", .high)
        XCTAssertEqual(thinking(opus48High)?["type"] as? String, "adaptive")
        XCTAssertEqual(effort(opus48High), "high")
        XCTAssertEqual(opus48High["max_tokens"] as? Int, 16_000)
        XCTAssertEqual(effort(anthropic("claude-sonnet-4-6", .xhigh)), "high")

        // Opus 5, Sonnet 5 and Haiku 5.5 think by default and accept `disabled`.
        for model in ["claude-opus-5", "claude-sonnet-5", "claude-haiku-5-5"] {
            XCTAssertEqual(ReasoningSupport.efforts(for: .anthropic, model: model), [.off, .low, .medium, .high, .xhigh, .max], model)
            let off = anthropic(model, .off)
            XCTAssertEqual(thinking(off)?["type"] as? String, "disabled", model)
            XCTAssertEqual(effort(off), "low", model)
            let max = anthropic(model, .max)
            XCTAssertNil(max["thinking"], model)
            XCTAssertEqual(effort(max), "max", model)
        }

        // Sonnet 5.5 rejects `disabled`: thinking goes off with `between_tools` alone.
        let sonnet55 = anthropic("claude-sonnet-5-5", .off)
        XCTAssertEqual(thinking(sonnet55)?.count, 1)
        XCTAssertEqual(thinking(sonnet55)?["type"] as? String, "between_tools")
        XCTAssertEqual(effort(sonnet55), "low")
        XCTAssertNil(thinking(anthropic("claude-sonnet-5-5", .xhigh)))

        // Opus 5.5, Fable and Mythos cannot stop thinking: Off maps to low effort, with room to think.
        for model in ["claude-opus-5-5", "claude-fable-5-2", "claude-mythos-5-1", "claude-opus-6", "claude-future"] {
            XCTAssertEqual(ReasoningSupport.efforts(for: .anthropic, model: model), [.low, .medium, .high, .xhigh, .max], model)
            let off = anthropic(model, .off)
            XCTAssertNil(off["thinking"], model)
            XCTAssertEqual(effort(off), "low", model)
            XCTAssertEqual(off["max_tokens"] as? Int, 4096, model)
            XCTAssertNil(off["temperature"], model)
        }
    }

    private func chat(_ kind: LLMProviderKind, _ model: String, _ effort: ThinkingEffort) -> [String: Any] {
        OpenAICompatibleRefiner(baseURL: URL(string: kind.defaultBaseURL)!, model: model, apiKey: "k",
                                effort: effort, provider: kind).payload(for: request)
    }

    /// OpenAI: each GPT generation's `reasoning_effort` values, and `temperature` only
    /// where reasoning is off or absent.
    func testOpenAISendsOnlyLevelsTheModelTakes() {
        // GPT-4.1 and GPT-4o do not reason and reject the field.
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "gpt-4.1-mini"), [])
        let mini = chat(.openAI, "gpt-4.1-mini", .high)
        XCTAssertNil(mini["reasoning_effort"])
        XCTAssertNotNil(mini["temperature"])
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "gpt-4o-2024-08-06"), [])
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "gpt-5-chat-latest"), [])

        // The original GPT-5 has `minimal` but no `none`, and never takes temperature.
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "gpt-5-mini"), [.minimal, .low, .medium, .high])
        let gpt5 = chat(.openAI, "gpt-5-mini", .off)
        XCTAssertEqual(gpt5["reasoning_effort"] as? String, "minimal")
        XCTAssertNil(gpt5["temperature"])

        // 5.1 adds `none`, where temperature is allowed again; 5.2 adds xhigh, 5.6 max.
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "gpt-5.1"), [.off, .low, .medium, .high])
        let none = chat(.openAI, "gpt-5.2", .off)
        XCTAssertEqual(none["reasoning_effort"] as? String, "none")
        XCTAssertNotNil(none["temperature"])
        let high = chat(.openAI, "gpt-5.4-mini", .high)
        XCTAssertEqual(high["reasoning_effort"] as? String, "high")
        XCTAssertNil(high["temperature"])
        XCTAssertEqual(chat(.openAI, "gpt-5.5", .max)["reasoning_effort"] as? String, "xhigh")
        XCTAssertEqual(chat(.openAI, "gpt-5.6-terra", .max)["reasoning_effort"] as? String, "max")

        // GPT-6: Astra always reasons; Sol took `none` only at 6.0; Terra and Luna still at 6.1.
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "gpt-6-astra"), [.low, .medium, .high, .xhigh, .max])
        let astra = chat(.openAI, "gpt-6.3-astra", .off)
        XCTAssertEqual(astra["reasoning_effort"] as? String, "low")
        XCTAssertNil(astra["temperature"])
        XCTAssertTrue(ReasoningSupport.efforts(for: .openAI, model: "gpt-6-sol").contains(.off))
        XCTAssertFalse(ReasoningSupport.efforts(for: .openAI, model: "gpt-6.1-sol").contains(.off))
        XCTAssertTrue(ReasoningSupport.efforts(for: .openAI, model: "gpt-6.1-terra").contains(.off))
        XCTAssertFalse(ReasoningSupport.efforts(for: .openAI, model: "gpt-7").contains(.off))
        // GPT-6.3 Astra takes max only on the Responses API; a saved max becomes xhigh.
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "gpt-6.3-astra"), [.low, .medium, .high, .xhigh])
        XCTAssertEqual(chat(.openAI, "gpt-6.3-astra", .max)["reasoning_effort"] as? String, "xhigh")
        XCTAssertEqual(chat(.openAI, "gpt-6.2-astra", .max)["reasoning_effort"] as? String, "max")
        XCTAssertFalse(ReasoningSupport.efforts(for: .openAI, model: "gpt-7").contains(.max))

        // The o-series took low to high; fine-tunes follow their base model.
        XCTAssertEqual(chat(.openAI, "o4-mini", .xhigh)["reasoning_effort"] as? String, "high")
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "ft:gpt-4.1-mini:org::abc"), [])
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAI, model: "custom-model"), [])
    }

    /// OpenRouter's `reasoning` object follows the upstream family, so a model that must
    /// reason never receives `enabled: false` and a model that cannot reason receives nothing.
    func testOpenRouterFollowsTheUpstreamFamily() {
        let opus = chat(.openRouter, "anthropic/claude-opus-5.5", .off)
        XCTAssertEqual((opus["reasoning"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertEqual(ReasoningSupport.efforts(for: .openRouter, model: "anthropic/claude-haiku-4.5"), [.off, .low, .medium, .high])
        XCTAssertNil(chat(.openRouter, "openai/gpt-4.1-mini", .high)["reasoning"])
        // OpenRouter lists max for GPT-6.3 Astra, and Google's routing of retired IDs is not its own.
        XCTAssertEqual((chat(.openRouter, "openai/gpt-6.3-astra", .max)["reasoning"] as? [String: Any])?["effort"] as? String, "max")
        XCTAssertEqual(ReasoningSupport.efforts(for: .openRouter, model: "google/gemini-2.5-flash"), [.off, .low, .medium, .high])
        XCTAssertEqual(ReasoningSupport.efforts(for: .openRouter, model: "google/gemini-3.7-flash"), [.low, .medium, .high])
        XCTAssertEqual(ReasoningSupport.efforts(for: .openRouter, model: "google/gemini-helium"), [.minimal, .low, .medium, .high, .xhigh])
        XCTAssertEqual((chat(.openRouter, "openai/gpt-oss-120b", .off)["reasoning"] as? [String: Any])?["effort"] as? String, "low")
        let other = chat(.openRouter, "deepseek/deepseek-v4", .off)
        XCTAssertEqual((other["reasoning"] as? [String: Any])?["enabled"] as? Bool, false)
        let medium = chat(.openRouter, "deepseek/deepseek-v4", .medium)
        XCTAssertEqual((medium["reasoning"] as? [String: Any])?["effort"] as? String, "medium")
        XCTAssertEqual((medium["reasoning"] as? [String: Any])?["exclude"] as? Bool, true)
    }

    private func gemini(_ model: String, _ effort: ThinkingEffort) -> [String: Any]? {
        GeminiRefiner(baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta")!, model: model,
                      apiKey: "k", effort: effort).payload(for: request)["generationConfig"] as? [String: Any]
    }

    /// Gemini 2.5 Flash-Lite takes a budget, Gemini 3 and 4 a level; never both, and no
    /// sampling from Gemini 3 on.
    func testGeminiUsesABudgetOrALevelPerGeneration() {
        XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: "gemini-2.5-flash-lite"), [.off, .low, .medium, .high])
        XCTAssertEqual(gemini("gemini-2.5-flash-lite", .off)?["thinkingConfig"] as? [String: Int], ["thinkingBudget": 0])
        XCTAssertEqual(gemini("gemini-2.5-flash-lite", .medium)?["thinkingConfig"] as? [String: Int], ["thinkingBudget": 4096])
        XCTAssertNotNil(gemini("gemini-2.5-flash-lite", .off)?["temperature"])

        // Helium goes from minimal to xhigh and always thinks.
        XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: "gemini-helium"), [.minimal, .low, .medium, .high, .xhigh])
        XCTAssertEqual(gemini("gemini-helium", .off)?["thinkingConfig"] as? [String: String], ["thinkingLevel": "minimal"])
        XCTAssertEqual(gemini("gemini-helium", .max)?["thinkingConfig"] as? [String: String], ["thinkingLevel": "xhigh"])
        XCTAssertNil(gemini("gemini-helium", .low)?["temperature"])

        XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: "gemini-3.6-flash"), [.minimal, .low, .medium, .high])
        let flash = gemini("gemini-3.6-flash", .off)
        XCTAssertEqual(flash?["thinkingConfig"] as? [String: String], ["thinkingLevel": "minimal"])
        XCTAssertNil(flash?["temperature"])
        XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: "gemini-3.1-flash-lite"), [.minimal, .low, .medium, .high])
        XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: "gemini-3.8-flash"), [.low, .medium, .high])
        XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: "gemini-3.1-pro-preview"), [.low, .medium, .high])
        XCTAssertEqual(gemini("gemini-4-carbon", .max)?["thinkingConfig"] as? [String: String], ["thinkingLevel": "high"])
        XCTAssertEqual(gemini("gemini-4-neon", .max)?["thinkingConfig"] as? [String: String], ["thinkingLevel": "xhigh"])
        XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: "gemini-flash-latest"), [.low, .medium, .high])

        // Models without a thinking control get neither field.
        XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: "gemma-3-27b-it"), [])
        XCTAssertNil(gemini("gemma-3-27b-it", .high)?["thinkingConfig"])
        XCTAssertEqual(ReasoningSupport.efforts(for: .openRouter, model: "google/gemini-3.6-flash"), [.minimal, .low, .medium, .high])
    }

    /// Google answers retired IDs with a newer model, so they take that model's level and
    /// no sampling. The request still names the model the person chose.
    func testRetiredGeminiIDsTakeTheControlsOfTheModelThatAnswers() throws {
        let cases: [(model: String, levels: [ThinkingEffort], off: String)] = [
            ("gemini-2.5-pro", [.low, .medium, .high], "low"),
            ("gemini-2.5-flash", [.minimal, .low, .medium, .high], "minimal"),
            ("models/gemini-2.5-flash", [.minimal, .low, .medium, .high], "minimal"),
            ("gemini-3.5-flash", [.minimal, .low, .medium, .high], "minimal"),
            ("gemini-3.7-flash", [.low, .medium, .high], "low"),
            ("gemini-4-argon", [.low, .medium, .high], "low"),
        ]
        for (model, levels, off) in cases {
            XCTAssertEqual(ReasoningSupport.efforts(for: .gemini, model: model), levels, model)
            XCTAssertEqual(gemini(model, .off)?["thinkingConfig"] as? [String: String], ["thinkingLevel": off], model)
            XCTAssertEqual(gemini(model, .medium)?["thinkingConfig"] as? [String: String], ["thinkingLevel": "medium"], model)
            XCTAssertEqual(gemini(model, .max)?["thinkingConfig"] as? [String: String], ["thinkingLevel": "high"], model)
            XCTAssertNil(gemini(model, .off)?["temperature"], model)
        }
        let refiner = GeminiRefiner(baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta")!,
                                    model: "gemini-2.5-pro", apiKey: "k")
        let sent = try refiner.makeRequest(refiner.payload(for: request))
        XCTAssertEqual(sent.url?.lastPathComponent, "gemini-2.5-pro:generateContent")
    }

    /// Cerebras and Groq reject levels a model does not list, so each model offers its own.
    func testHostedProvidersOfferEachModelsOwnLevels() {
        XCTAssertEqual(ReasoningSupport.efforts(for: .cerebras, model: "gpt-oss-120b"), [.low, .medium, .high])
        XCTAssertEqual(ReasoningSupport.efforts(for: .cerebras, model: "qwen-3.8-27b"), [.off, .low, .medium, .high])
        XCTAssertEqual(chat(.cerebras, "inkling-2-small", .max)["reasoning_effort"] as? String, "xhigh")
        XCTAssertEqual(chat(.cerebras, "zai-glm-5.3-flash", .medium)["reasoning_effort"] as? String, "low")
        XCTAssertNil(chat(.cerebras, "inkling-2-small", .max)["include_reasoning"])
        let muse = chat(.groq, "meta-models/muse-spark-open", .off)
        XCTAssertEqual(muse["reasoning_effort"] as? String, "low")
        XCTAssertEqual(muse["include_reasoning"] as? Bool, false)
        XCTAssertEqual(ReasoningSupport.efforts(for: .groq, model: "llama-3.3-70b-versatile"), [])
        XCTAssertNil(chat(.groq, "llama-3.3-70b-versatile", .high)["reasoning_effort"])
        // A custom server keeps the standard levels and the local thinking switch.
        XCTAssertEqual(ReasoningSupport.efforts(for: .openAICompatible, model: "anything"), ThinkingEffort.standard)
        XCTAssertEqual(ReasoningSupport.efforts(for: .appleIntelligence, model: ""), [])
    }

    /// The 400 retry still drops every optional field but keeps the room to think.
    func testAnthropicMinimalRetryKeepsTokenRoom() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReasoningURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        ReasoningURLProtocol.reset(statuses: [400, 200], reply: #"{"content":[{"type":"text","text":"今天下午開會。"}],"stop_reason":"end_turn"}"#)
        let refiner = AnthropicRefiner(baseURL: URL(string: "https://anthropic-retry.test/v1")!, model: "claude-opus-5-5",
                                       apiKey: "k", effort: .high, session: session)
        _ = try await refiner.refine(request)
        let bodies = ReasoningURLProtocol.bodies
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(Set(bodies[1].keys), ["model", "max_tokens", "system", "messages"])
        XCTAssertEqual(bodies[1]["max_tokens"] as? Int, 16_000)
    }
}

/// Answers with queued statuses and records each request body.
private final class ReasoningURLProtocol: URLProtocol {
    /// Request bodies stay Data under the lock; JSON objects are decoded per read.
    private static let state = Locked((statuses: [Int](), reply: "", bodies: [Data]()))

    static func reset(statuses: [Int], reply: String) { state.withLock { $0 = (statuses, reply, []) } }
    static var bodies: [[String: Any]] {
        state.value.bodies.map { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] ?? [:] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let (status, reply) = Self.state.withLock { state -> (Int, String) in
            state.bodies.append(data)
            return (state.statuses.isEmpty ? 200 : state.statuses.removeFirst(), state.reply)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((status == 200 ? reply : #"{"error":"bad"}"#).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
