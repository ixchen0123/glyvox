import XCTest
@testable import GlyvoxCore

/// Each provider speaks its own API: these lock the request shapes down, since
/// a wrong field name only shows up as a 400 at dictation time.
final class RefinerWireTests: XCTestCase {
    private func sampleRequest() -> RefineRequest {
        RefineRequest(
            transcript: "嗯 這是測試",
            profile: RefinementProfile.defaults[0],
            context: .empty,
            family: .general,
            dictionary: []
        )
    }

    private func json(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func testAnthropicMessagesShape() throws {
        let refiner = AnthropicRefiner(baseURL: URL(string: "https://api.anthropic.com/v1")!, model: "claude-haiku-4-5-20251001", apiKey: "sk-test")
        let request = try refiner.makeRequest(refiner.payload(for: sampleRequest()))

        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), AnthropicRefiner.version)

        let body = try json(request)
        XCTAssertEqual(body["model"] as? String, "claude-haiku-4-5-20251001")
        XCTAssertEqual(body["max_tokens"] as? Int, AnthropicRefiner.maxTokens)
        // The system prompt is a top-level field here, never a message.
        XCTAssertTrue((body["system"] as? String ?? "").contains("FIDELITY"))
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"] as? String, "user")
        XCTAssertTrue((messages[0]["content"] as? String ?? "").contains("<transcription>"))
    }

    /// AD-440: an answer to ten minutes of speech reached the cap of a short dictation and was discarded.
    func testALongTextGetsRoomForItsAnswerFromAnthropic() throws {
        var request = sampleRequest()
        func cap(_ characters: Int, _ model: String, _ effort: ThinkingEffort = .off, minimal: Bool = false) throws -> Int {
            request.transcript = String(repeating: "會", count: characters)
            let refiner = AnthropicRefiner(baseURL: URL(string: "https://api.anthropic.com/v1")!, model: model, apiKey: "sk-test", effort: effort)
            return try XCTUnwrap(refiner.payload(for: request, minimal: minimal)["max_tokens"] as? Int)
        }
        for model in ["claude-haiku-4-5-20251001", "claude-opus-5-5"] {
            let short = try cap(200, model), long = try cap(3_000, model)
            XCTAssertEqual(try cap(1_000, model), short, "A usual dictation asks for what it always did")
            XCTAssertEqual(long - short, 6_000 - AnthropicRefiner.maxTokens, model)
            XCTAssertLessThanOrEqual(try cap(60_000, model, .max), 21_000, model)
        }
        XCTAssertEqual(try cap(3_000, "claude-haiku-4-5-20251001", minimal: true), 6_000)
    }

    func testGeminiGenerateContentShape() throws {
        let refiner = GeminiRefiner(baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta")!, model: "gemini-2.5-flash", apiKey: "key-test")
        let request = try refiner.makeRequest(refiner.payload(for: sampleRequest()))

        XCTAssertEqual(request.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "key-test")

        let body = try json(request)
        let system = try XCTUnwrap(body["systemInstruction"] as? [String: Any])
        let systemParts = try XCTUnwrap(system["parts"] as? [[String: Any]])
        XCTAssertTrue((systemParts[0]["text"] as? String ?? "").contains("FIDELITY"))
        let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
        XCTAssertEqual(contents[0]["role"] as? String, "user")
        let generation = try XCTUnwrap(body["generationConfig"] as? [String: Any])
        // Google answers this retired ID with 3.5 Flash-Lite, which takes a level.
        XCTAssertEqual(generation["thinkingConfig"] as? [String: String], ["thinkingLevel": "minimal"])
        XCTAssertNil(generation["temperature"])

        // A 400 is retried with only the required fields.
        let retry = try refiner.makeRequest(refiner.payload(for: sampleRequest(), minimal: true))
        XCTAssertNil(try json(retry)["generationConfig"])
    }

    /// The factory picks each provider's wire; switching providers keeps each model choice.
    @MainActor
    func testFactoryPicksTheProviderWireAndSwitchingKeepsEachModelChoice() async {
        do {
            let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
            var config = LLMConfig()
            for (kind, expected) in [
                (LLMProviderKind.openAICompatible, "OpenAICompatibleRefiner"),
                (.openAI, "OpenAICompatibleRefiner"),
                (.openRouter, "OpenAICompatibleRefiner"),
                (.cerebras, "OpenAICompatibleRefiner"),
                (.groq, "OpenAICompatibleRefiner"),
                (.anthropic, "AnthropicRefiner"),
                (.gemini, "GeminiRefiner"),
            ] {
                config.select(kind)
                config.model = "fixture-model"
                let refiner = await factory.refiner(for: config)
                XCTAssertEqual(String(describing: Swift.type(of: refiner!)), expected, "\(kind)")
                if let chat = refiner as? OpenAICompatibleRefiner {
                    XCTAssertEqual(chat.provider, kind)
                    XCTAssertEqual(chat.baseURL, config.endpoint)
                }
            }
            config.select(.none)
            let off = await factory.refiner(for: config)
            XCTAssertNil(off)
        }
        do {
            var config = LLMConfig(kind: .openAICompatible, model: "google/gemma-4-26b-a4b-qat")
            config.select(.anthropic)
            XCTAssertEqual(config.model, "", "Glyvox recommends no provider's model")
            config.model = "claude-opus-5"
            config.select(.openAICompatible)
            XCTAssertEqual(config.model, "google/gemma-4-26b-a4b-qat")
            config.select(.anthropic)
            XCTAssertEqual(config.model, "claude-opus-5")
            // Cloud providers use their own endpoint, the editable one stays local.
            XCTAssertEqual(config.endpoint?.host, "api.anthropic.com")
            XCTAssertEqual(config.keyRef, "llm.anthropic")
        }
    }

    /// A retired or mistyped model is named instead of shown as a bare HTTP error (AD-284).
    func testAMissingModelIsReportedByEveryWire() async {
        for wire in ["chat", "anthropic", "gemini"] {
            let fixture = RefinerCompatibilityFixture(mode: .modelMissing, wire: wire)
            defer { fixture.close() }
            let refiner: any Refiner = switch wire {
            case "anthropic": AnthropicRefiner(baseURL: fixture.url, model: "fixture", apiKey: "k", session: fixture.session)
            case "gemini": GeminiRefiner(baseURL: fixture.url, model: "fixture", apiKey: "k", session: fixture.session)
            default: fixture.chat()
            }
            do {
                _ = try await refiner.refine(fixture.request())
                XCTFail(wire)
            } catch RefinerError.modelUnavailable(let model) {
                XCTAssertEqual(model, "fixture")
            } catch { XCTFail("\(wire): \(error)") }
        }
    }

    /// Native wires remember only successful compatibility negotiation, reject incomplete minimal output
    /// without learning, and renegotiate options for changed credentials on every wire.
    func testNativeWiresNegotiateCompatibilityOnlyFromCompleteSuccessPerCredential() async throws {
        do {
            for wire in ["anthropic", "gemini"] {
                let fixture = RefinerCompatibilityFixture(wire: wire)
                defer { fixture.close() }
                let refiner = compatibilityRefiner(wire: wire, fixture: fixture)
                _ = try await refiner.refine(fixture.request())
                _ = try await refiner.refine(fixture.request(transcript: "Different original words"))
                XCTAssertEqual(fixture.bodies.count, 3, wire)
                let option = wire == "anthropic" ? "output_config" : "generationConfig"
                XCTAssertNotNil(fixture.bodies[0][option])
                XCTAssertNil(fixture.bodies[1][option])
                XCTAssertNil(fixture.bodies[2][option])
                if wire == "anthropic" {
                    let messages = try XCTUnwrap(fixture.bodies[2]["messages"] as? [[String: String]])
                    XCTAssertTrue(messages[0]["content"]?.contains("Different original words") == true)
                    // The remembered minimal body keeps the full request's room to think.
                    XCTAssertEqual(fixture.bodies[2]["max_tokens"] as? Int, fixture.bodies[0]["max_tokens"] as? Int)
                    XCTAssertEqual(fixture.bodies[0]["system"] as? String, fixture.bodies[2]["system"] as? String)
                } else {
                    let contents = try XCTUnwrap(fixture.bodies[2]["contents"] as? [[String: Any]])
                    let parts = try XCTUnwrap(contents[0]["parts"] as? [[String: String]])
                    XCTAssertTrue(parts[0]["text"]?.contains("Different original words") == true)
                    XCTAssertNotNil(fixture.bodies[2]["systemInstruction"])
                }
            }
        }
        do {
            for wire in ["anthropic", "gemini"] {
                let fixture = RefinerCompatibilityFixture(mode: .incomplete, wire: wire)
                defer { fixture.close() }
                let refiner = compatibilityRefiner(wire: wire, fixture: fixture)
                for _ in 0..<2 {
                    do { _ = try await refiner.refine(fixture.request()); XCTFail("Expected incomplete output") }
                    catch RefinerError.incompleteOutput {}
                }
                XCTAssertEqual(fixture.bodies.count, 4, wire)
                let option = wire == "anthropic" ? "output_config" : "generationConfig"
                XCTAssertNotNil(fixture.bodies[2][option], "Incomplete minimal output must not suppress future options")
            }
        }
        do {
            for wire in ["chat", "anthropic", "gemini"] {
                let fixture = RefinerCompatibilityFixture(wire: wire)
                defer { fixture.close() }
                let compatibility = RefinerCompatibility()
                for credential in ["fixture-account-a", "fixture-account-b"] {
                    let refiner: any Refiner
                    if wire == "chat" {
                        var chat = OpenAICompatibleRefiner(baseURL: fixture.url, model: "fixture", apiKey: credential, session: fixture.session)
                        chat.compatibility = compatibility
                        refiner = chat
                    } else if wire == "anthropic" {
                        var anthropic = AnthropicRefiner(baseURL: fixture.url, model: "fixture", apiKey: credential, session: fixture.session)
                        anthropic.compatibility = compatibility
                        refiner = anthropic
                    } else {
                        var gemini = GeminiRefiner(baseURL: fixture.url, model: "fixture", apiKey: credential, session: fixture.session)
                        gemini.compatibility = compatibility
                        refiner = gemini
                    }
                    _ = try await refiner.refine(fixture.request())
                }
                XCTAssertEqual(fixture.bodies.count, 4, "A different account must first try its full options: \(wire)")
            }
        }
    }

    private func compatibilityRefiner(wire: String, fixture: RefinerCompatibilityFixture) -> any Refiner {
        if wire == "anthropic" {
            var refiner = AnthropicRefiner(baseURL: fixture.url, model: "fixture", apiKey: "fixture", session: fixture.session)
            refiner.compatibility = RefinerCompatibility()
            return refiner
        }
        var refiner = GeminiRefiner(baseURL: fixture.url, model: "fixture", apiKey: "fixture", session: fixture.session)
        refiner.compatibility = RefinerCompatibility()
        return refiner
    }
}

/// The CLI providers spend the user's subscription, so the flags that keep a call
/// cheap and side-effect free are part of the contract, not an implementation detail.
final class CLIRefinerTests: XCTestCase {
    private let out = URL(fileURLWithPath: "/tmp/last-message.txt")

    /// Claude Code runs without tools or user config and switches to streaming I/O for warm starts;
    /// Codex runs one-shot in a temporary directory.
    func testClaudeCodeAndCodexArgumentsKeepCallsCheapAndSideEffectFree() {
        do {
            let refiner = CLIRefiner(tool: .claudeCode, executable: "/usr/local/bin/claude", model: "sonnet")
            let args = refiner.arguments(outputFile: out, systemPrompt: "SYSTEM")

            XCTAssertEqual(args.first, "-p")
            // Claude Code adds text of its own that cannot be removed; the rules answer it (AD-227).
            XCTAssertEqual(args[args.firstIndex(of: "--system-prompt")! + 1], "SYSTEM\n\n" + CLIRefiner.hostTextGuard)
            XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "sonnet")
            // Without an empty tool set the CLI ships ~15k tokens of schemas per call.
            XCTAssertEqual(args[args.firstIndex(of: "--tools")! + 1], "")
            for flag in ["--restricted", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence", "--safe-mode"] {
                XCTAssertTrue(args.contains(flag), flag)
            }
            // Streamed, so a refused request shows while Claude Code retries it (AD-227).
            XCTAssertEqual(args[args.firstIndex(of: "--output-format")! + 1], "stream-json")
            XCTAssertTrue(args.contains("--verbose"))
            XCTAssertFalse(args.contains("--input-format"))
        }
        do {
            let refiner = CLIRefiner(tool: .codex, executable: "/usr/local/bin/codex", model: "gpt-6-astra")
            let args = refiner.arguments(outputFile: out, systemPrompt: "SYSTEM")

            XCTAssertEqual(args.first, "exec")
            XCTAssertEqual(args.last, "-")  // prompt arrives on stdin
            XCTAssertEqual(args[args.firstIndex(of: "-o")! + 1], out.path)
            XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "gpt-6-astra")
            for flag in ["--ephemeral", "--ignore-user-config", "--skip-git-repo-check"] {
                XCTAssertTrue(args.contains(flag), flag)
            }
            XCTAssertEqual(args[args.firstIndex(of: "--sandbox")! + 1], "read-only")
        }
        do {
            let refiner = CLIRefiner(tool: .claudeCode, executable: "/usr/local/bin/claude", model: "sonnet", effort: .low)
            let args = refiner.warmArguments(systemPrompt: "SYSTEM")
            // The process is started before the transcript exists, so it has to read stdin
            // as a stream and answer as a stream.
            XCTAssertEqual(args[args.firstIndex(of: "--input-format")! + 1], "stream-json")
            XCTAssertEqual(args[args.firstIndex(of: "--output-format")! + 1], "stream-json")
            XCTAssertEqual(args.filter { $0 == "--verbose" }.count, 1)  // required with streaming output
            XCTAssertEqual(args[args.firstIndex(of: "--effort")! + 1], "low")
            XCTAssertTrue(refiner.supportsWarmStart)
            XCTAssertFalse(CLIRefiner(tool: .codex, executable: "/usr/local/bin/codex", model: "").supportsWarmStart)
        }
    }

    /// Effort reaches each provider; both CLIs receive only the transcript on stdin.
    func testEffortReachesEachProviderAndCLIsReceiveOnlyTheTranscript() {
        do {
            let claude = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "", effort: .medium)
            XCTAssertEqual(claude.arguments(outputFile: out, systemPrompt: "S")[claude.arguments(outputFile: out, systemPrompt: "S").firstIndex(of: "--effort")! + 1], "medium")
            let codex = CLIRefiner(tool: .codex, executable: "/bin/true", model: "", effort: .off)
            XCTAssertTrue(codex.arguments(outputFile: out, systemPrompt: "S").contains("model_reasoning_effort=\"low\""))

            // Claude 4.7+ reject `temperature`; depth is set through output_config.effort.
            let anthropic = AnthropicRefiner(baseURL: URL(string: "https://api.anthropic.com/v1")!, model: "claude-sonnet-5", apiKey: "k", effort: .low)
            let request = RefineRequest(transcript: "測試", profile: RefinementProfile.defaults[0], context: .empty, family: .general, dictionary: [])
            let payload = anthropic.payload(for: request)
            XCTAssertNil(payload["temperature"])
            XCTAssertEqual((payload["output_config"] as? [String: Any])?["effort"] as? String, "low")
            // The 400 retry falls back to the bare spec body.
            let minimal = anthropic.payload(for: request, minimal: true)
            XCTAssertNil(minimal["output_config"])
            XCTAssertNil(minimal["thinking"])
            XCTAssertNotNil(minimal["messages"])
        }
        do {
            let request = RefineRequest(transcript: "測試", profile: RefinementProfile.defaults[0], context: .empty, family: .general, dictionary: [])
            let claude = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "")
            let codex = CLIRefiner(tool: .codex, executable: "/bin/true", model: "")
            XCTAssertFalse(claude.input(for: request).contains("FIDELITY"))
            XCTAssertFalse(codex.input(for: request).contains("FIDELITY"))
            XCTAssertEqual(codex.input(for: request), PromptBuilder.userMessage(for: request))
            // An empty model means "whatever the CLI is set to", so no --model flag.
            XCTAssertFalse(claude.arguments(outputFile: out, systemPrompt: "S").contains("--model"))
        }
    }
}
