import XCTest
@testable import GlyvoxCore

final class CompletionResponseTests: XCTestCase {
    func testTruncatedProviderResponsesAreRejectedBeforeReturningText() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CompletionFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://fixture.invalid/v1")!
        let cases: [(any Refiner, String, String)] = [
            (OpenAICompatibleRefiner(baseURL: url, model: "test", apiKey: "fixture", session: session),
             #"{"choices":[{"message":{"content":"partial"},"finish_reason":"length"}]}"#, "length"),
            (AnthropicRefiner(baseURL: url, model: "test", apiKey: "fixture", session: session),
             #"{"content":[{"type":"text","text":"partial"}],"stop_reason":"max_tokens"}"#, "max_tokens"),
            (GeminiRefiner(baseURL: url, model: "test", apiKey: "fixture", session: session),
             #"{"candidates":[{"content":{"parts":[{"text":"partial"}]},"finishReason":"MAX_TOKENS"}]}"#, "MAX_TOKENS"),
        ]
        let request = RefineRequest(transcript: "Complete original words", profile: RefinementProfile.defaults[0],
                                    context: .empty, family: .general, dictionary: [])
        for (refiner, body, _) in cases {
            CompletionFixtureProtocol.body = body
            do { _ = try await refiner.refine(request); XCTFail("Must reject partial output") }
            catch RefinerError.incompleteOutput {}
        }
    }

    /// AD-225: thinking blocks and Gemini thought summaries never reach the answer, while reasoning a
    /// model writes into its text block does, so `RefinementFidelity` must reject it before delivery.
    func testThinkingBlocksStayOutOfTheAnswerAndReasoningInTextIsRejected() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CompletionFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://fixture.invalid/v1")!
        let transcript = "简体制筹划,请问有吗?"
        let request = RefineRequest(transcript: transcript, profile: RefinementProfile.defaults[0],
                                    context: .empty, family: .general, dictionary: [])
        func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self) }

        let anthropic = AnthropicRefiner(baseURL: url, model: "claude-haiku-5-5", apiKey: "fixture", effort: .low, session: session)
        CompletionFixtureProtocol.body = try json([
            "model": "claude-haiku-5-5", "stop_reason": "end_turn",
            "content": [
                ["type": "thinking", "thinking": "The user said 簡體制籌劃.", "signature": "fixture"],
                ["type": "text", "text": "簡體版籌劃，請問有嗎？"],
            ],
        ])
        let clean = try await anthropic.refine(request)
        XCTAssertEqual(clean.text, "簡體版籌劃，請問有嗎？")
        XCTAssertNil(RefinementFidelity.violation(output: clean.text, transcript: transcript, recentDictations: [],
                                                  allowsLanguageChange: false))

        CompletionFixtureProtocol.body = try json([
            "model": "claude-haiku-5-5", "stop_reason": "end_turn",
            "content": [["type": "text", "text": RefinementFidelityTests.leakedFinal]],
        ])
        let leaked = try await anthropic.refine(request)
        XCTAssertTrue(leaked.text.contains("Wait, let me reconsider"))
        XCTAssertEqual(RefinementFidelity.violation(output: leaked.text, transcript: transcript, recentDictations: [],
                                                    allowsLanguageChange: false), .includesReasoning)

        let gemini = GeminiRefiner(baseURL: url, model: "gemini-3.5-flash", apiKey: "fixture", session: session)
        CompletionFixtureProtocol.body = try json([
            "candidates": [[
                "finishReason": "STOP",
                "content": ["parts": [
                    ["text": "Considering whether 簡體制 is a word.", "thought": true],
                    ["text": "簡體版籌劃，請問有嗎？"],
                ]],
            ]],
        ])
        let geminiResult = try await gemini.refine(request)
        XCTAssertEqual(geminiResult.text, "簡體版籌劃，請問有嗎？")
    }

    /// AD-225, replayed from each provider's documented response shape (not live calls):
    /// reasoning in its own field never reaches the answer, and reasoning a server leaves in
    /// the answer field is cut by `ModelReply` (tags, Harmony) before the fidelity check.
    func testDocumentedReasoningFieldsAndInlineReasoningNeverReachTheAnswer() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CompletionFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://fixture.invalid/v1")!
        let answer = "Please send the report to Anna before Friday."
        let request = RefineRequest(transcript: "please send the report to anna before friday", profile: RefinementProfile.defaults[0],
                                    context: .empty, family: .general, dictionary: [])
        func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self) }
        func chat(_ message: [String: Any]) throws -> String {
            try json(["choices": [["message": message.merging(["role": "assistant"]) { a, _ in a }, "finish_reason": "stop"]]])
        }

        let openAIShapes: [(String, String)] = [
            // DeepSeek `reasoning_content`; LM Studio 0.3.23+, Ollama /v1, Cerebras parsed and OpenRouter `reasoning`.
            ("deepseek", try chat(["content": answer, "reasoning_content": "Anna is a name."])),
            ("reasoning", try chat(["content": answer, "reasoning": "We need to capitalise Anna."])),
            ("openrouter", try chat(["content": answer, "reasoning": "Anna is a name.",
                                     "reasoning_details": [["type": "reasoning.text", "text": "Anna is a name."]]])),
            // Groq `reasoning_format: raw` and servers without a reasoning parser.
            ("raw think", try chat(["content": "<think>\nAnna is a name.\n</think>\n\n\(answer)"])),
            ("template opened think", try chat(["content": "Anna is a name.\n</think>\n\n\(answer)"])),
            ("empty think", try chat(["content": "<think>\n\n</think>\n\n\(answer)"])),
            // gpt-oss Harmony passed through with and without its special tokens.
            ("harmony", try chat(["content": "<|channel|>analysis<|message|>We need to capitalise Anna.<|end|><|start|>assistant<|channel|>final<|message|>\(answer)<|return|>"])),
            ("flattened harmony", try chat(["content": "analysisWe need to capitalise Anna.assistantfinal\(answer)"])),
        ]
        let openAI = OpenAICompatibleRefiner(baseURL: url, model: "test", apiKey: "fixture", session: session)
        for (name, body) in openAIShapes {
            CompletionFixtureProtocol.body = body
            let result = try await openAI.refine(request)
            XCTAssertEqual(result.text, answer, name)
            XCTAssertNil(RefinementFidelity.violation(output: result.text, transcript: request.transcript, recentDictations: [],
                                                      allowsLanguageChange: false), name)
        }

        let anthropic = AnthropicRefiner(baseURL: url, model: "claude-haiku-5-5", apiKey: "fixture", effort: .low, session: session)
        CompletionFixtureProtocol.body = try json([
            "stop_reason": "end_turn",
            "content": [["type": "redacted_thinking", "data": "fixture"], ["type": "thinking", "thinking": "", "signature": "fixture"],
                        ["type": "text", "text": answer]],
        ])
        let anthropicResult = try await anthropic.refine(request)
        XCTAssertEqual(anthropicResult.text, answer)

        let gemini = GeminiRefiner(baseURL: url, model: "gemini-3.5-flash", apiKey: "fixture", session: session)
        CompletionFixtureProtocol.body = try json([
            "candidates": [["finishReason": "STOP", "content": ["parts": [
                ["text": "**Capitalising names**\nAnna is a name.", "thought": true],
                ["text": answer, "thoughtSignature": "fixture"],
            ]]]],
        ])
        let geminiResult = try await gemini.refine(request)
        XCTAssertEqual(geminiResult.text, answer)
    }
}

private final class CompletionFixtureProtocol: URLProtocol {
    private static let reply = Locked("")
    static var body: String {
        get { reply.value }
        set { reply.value = newValue }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
