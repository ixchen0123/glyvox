import XCTest
@testable import GlyvoxCore

/// Fast mode (AD-168): each provider's own field, offered exactly where requests send
/// it, and a refused fast tier never costs the dictation.
final class FastModeTests: XCTestCase {
    private func request(_ transcript: String = "Complete original words") -> RefineRequest {
        .init(transcript: transcript, profile: RefinementProfile.defaults[0], context: .empty, family: .general, dictionary: [])
    }

    /// The table names each provider's field and offers it only on models that take it.
    func testEachProviderNamesItsFastTierOnlyForModelsThatTakeIt() {
        let speed = FastMode.Field(key: "speed", value: "fast")
        let priority = FastMode.Field(key: "service_tier", value: "priority")
        for model in ["claude-opus-5-5", "claude-fable-5-2", "claude-mythos-5-2", "claude-opus-5-5-20260901"] {
            XCTAssertEqual(FastMode.field(for: .anthropic, model: model), speed, model)
        }
        // Opus 5.6 has it only on Google Cloud, Opus 5 needs a beta header and granted access,
        // and a model Anthropic does not list yet never gets it from its number.
        for model in ["claude-opus-5-6", "claude-opus-6", "claude-fable-5-3", "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-1"] {
            XCTAssertNil(FastMode.field(for: .anthropic, model: model), model)
        }
        for model in ["gpt-6.3-astra", "gpt-6.2-astra-healthcare", "gpt-5.1-2025-11-13", "gpt-6.1-terra", "gpt-5.6-sol", "gpt-5.5", "gpt-5.4-mini", "gpt-4.1", "gpt-4o", "gpt-4o-mini"] {
            XCTAssertEqual(FastMode.field(for: .openAI, model: model), priority, model)
        }
        // OpenAI prices no Fast tier for these.
        for model in ["gpt-6.2-cyber", "gpt-6-rosalind", "gpt-6.3-astra-law", "gpt-5.3-codex", "gpt-7", "gpt-5.4-nano", "gpt-5.5-pro", "o4-mini", "gpt-oss-120b", "ft:gpt-4.1:acme::abc", "gpt-4", "gpt-3.5-turbo", "gpt-4o-mini-transcribe"] {
            XCTAssertNil(FastMode.field(for: .openAI, model: model), model)
        }
        for model in ["gemini-helium", "gemini-4-hydrogen", "gemini-3.5-flash-lite", "gemini-3.7-flash", "models/gemini-3.8-flash", "gemini-4-carbon", "gemini-3.6-flash", "gemini-3.1-pro-preview", "gemini-3-flash-preview", "gemini-2.5-flash-lite", "gemini-flash-latest"] {
            XCTAssertEqual(FastMode.field(for: .gemini, model: model), priority, model)
        }
        for model in ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-3-pro-preview", "gemini-2.5-flash-preview-tts", "gemini-robotics-er-1.6-preview", "gemini-5-carbon"] {
            XCTAssertNil(FastMode.field(for: .gemini, model: model), model)
        }
        // OpenRouter falls back to a standard endpoint itself, so every model may ask.
        XCTAssertEqual(FastMode.field(for: .openRouter, model: "deepseek/deepseek-v4"), priority)
        for kind in [LLMProviderKind.openAICompatible, .groq, .cerebras, .claudeCode, .codex, .appleIntelligence, .none] {
            XCTAssertFalse(FastMode.isAvailable(for: kind, model: "claude-opus-5-5"), "\(kind)")
        }
    }

    /// The field rides on the full request of every wire, never on the minimal retry, and
    /// is absent when the switch is off or the model has no fast tier.
    func testEveryWireSendsItsFieldOnlyWhenOnAndSupported() async throws {
        for (wire, model, key) in [("anthropic", "claude-opus-5-5", "speed"), ("chat", "gpt-5.5", "service_tier"), ("gemini", "gemini-3.6-flash", "service_tier")] {
            for (enabled, model, sent) in [(true, model, true), (false, model, false), (true, "fixture", false)] {
                let fixture = RefinerCompatibilityFixture(mode: .supported, wire: wire)
                defer { fixture.close() }
                let result = try await refiner(wire: wire, model: model, fastMode: enabled, fixture: fixture).refine(request())
                XCTAssertEqual(result.text, "Complete original words")
                XCTAssertEqual(fixture.bodies.count, 1, "\(wire) \(model) \(enabled)")
                XCTAssertEqual(fixture.bodies[0][key] as? String, sent ? (key == "speed" ? "fast" : "priority") : nil, "\(wire) \(model) \(enabled)")
            }
        }
    }

    /// A refused fast tier resends the same request at standard speed. A rate limit (429) or a full
    /// tier (529) is tried again next time; an account that may not use the tier (403, 400) goes straight
    /// to standard speed for the cached period, per credential. A failing options negotiation never
    /// remembers fast mode.
    func testRefusedFastTierFallsBackAndOnlyLastingRefusalsAreRemembered() async throws {
        for (wire, model) in [("anthropic", "claude-opus-5-5"), ("chat", "gpt-5.5"), ("gemini", "gemini-3.6-flash")] {
            let key = wire == "anthropic" ? "speed" : "service_tier"
            for status in [429, 529] {
                let fixture = RefinerCompatibilityFixture(mode: .supported, wire: wire)
                fixture.refuseFast = status
                defer { fixture.close() }
                let refiner = refiner(wire: wire, model: model, fastMode: true, fixture: fixture)
                let first = try await refiner.refine(request())
                XCTAssertEqual(first.text, "Complete original words")
                _ = try await refiner.refine(request("Different words"))
                XCTAssertEqual(fixture.bodies.count, 4, "\(wire) \(status)")
                XCTAssertNotNil(fixture.bodies[0][key])
                XCTAssertNil(fixture.bodies[1][key], "The fallback is the standard request")
                let prompt = { (body: [String: Any]) in (body["messages"] ?? body["contents"]) as? NSObject }
                XCTAssertTrue(prompt(fixture.bodies[0])?.isEqual(prompt(fixture.bodies[1])) == true, "The fallback resends the same prompt")
                XCTAssertNotNil(fixture.bodies[2][key], "\(wire) \(status) passes by itself and is not remembered")
            }
            for status in [403, 400] {
                let fixture = RefinerCompatibilityFixture(mode: .supported, wire: wire)
                fixture.refuseFast = status
                defer { fixture.close() }
                let compatibility = RefinerCompatibility()
                let refiner = refiner(wire: wire, model: model, fastMode: true, fixture: fixture, compatibility: compatibility)
                _ = try await refiner.refine(request())
                _ = try await refiner.refine(request("Different words"))
                XCTAssertEqual(fixture.bodies.count, 3, "\(wire) \(status)")
                XCTAssertNil(fixture.bodies[2][key], "\(wire) \(status): a lasting refusal goes straight to standard speed")
                XCTAssertNotNil(fixture.bodies[2]["temperature"] ?? fixture.bodies[2]["generationConfig"] ?? fixture.bodies[2]["output_config"] ?? fixture.bodies[2]["max_tokens"],
                                "Standard speed keeps the full request, not the minimal one")
                // Another key is another account.
                let other = self.refiner(wire: wire, model: model, fastMode: true, fixture: fixture, compatibility: compatibility, apiKey: "other")
                _ = try await other.refine(request())
                XCTAssertNotNil(fixture.bodies[3][key], "\(wire) \(status)")
            }
            do {
                // Fast and its standard resend both fail on an optional field: the negotiated minimal
                // request answers, carries no fast field, and fast mode is not blamed.
                let fixture = RefinerCompatibilityFixture(mode: .unsupported, wire: wire)
                defer { fixture.close() }
                let compatibility = RefinerCompatibility()
                let refiner = refiner(wire: wire, model: model, fastMode: true, fixture: fixture, compatibility: compatibility)
                let first = try await refiner.refine(request())
                XCTAssertEqual(first.text, "Complete original words")
                XCTAssertEqual(fixture.bodies.count, 3, wire)
                XCTAssertNotNil(fixture.bodies[0][key])
                XCTAssertNil(fixture.bodies[1][key])
                XCTAssertNil(fixture.bodies[2][key], "The minimal retry never carries fast mode")
                let fastKey = try FastMode.refusalKey(endpoint: fixture.url, wire: fastWire(wire), model: model, apiKey: "fixture")
                let remembered = await compatibility.prefersMinimal(fastKey)
                XCTAssertFalse(remembered, wire)
            }
        }
    }

    /// Both CLIs take fast mode only where their catalogue offers it, and a warm Claude Code session
    /// started at one speed is never reused for the other.
    func testCLIsAskForFastModeFromTheirCatalogue() throws {
        let out = URL(fileURLWithPath: "/tmp/last-message.txt")
        do {
            let fast = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "opus", fastMode: true)
            let args = fast.arguments(outputFile: out, systemPrompt: "S")
            XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: "--settings")) + 1], #"{"fastMode":true}"#)
            XCTAssertTrue(fast.warmArguments(systemPrompt: "S").contains("--settings"))
            let standard = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "opus")
            XCTAssertFalse(standard.arguments(outputFile: out, systemPrompt: "S").contains("--settings"))
            XCTAssertNotEqual(fast.warmKey(systemPrompt: "S"), standard.warmKey(systemPrompt: "S"))
            XCTAssertNil(fast.environment["CLAUDE_CODE_DISABLE_FAST_MODE"])
        }
        do {
            let fast = CLIRefiner(tool: .codex, executable: "/bin/true", model: "gpt-6.1-terra", fastMode: true)
            let args = fast.arguments(outputFile: out, systemPrompt: "S")
            XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: #"service_tier="fast""#)) - 1], "-c")
            XCTAssertEqual(args.last, "-")
            XCTAssertFalse(CLIRefiner(tool: .codex, executable: "/bin/true", model: "gpt-6.1-terra")
                .arguments(outputFile: out, systemPrompt: "S").contains(#"service_tier="fast""#))
        }
        do {
            let codex = try CLIModelCatalog.parseCodex(["data": [
                ["model": "gpt-6.1-terra", "additionalSpeedTiers": ["fast"]],
                ["model": "gpt-6-luna", "serviceTiers": [["id": "priority", "name": "Fast"]]],
                ["model": "older", "additionalSpeedTiers": [], "serviceTiers": []],
                ["model": "oldest"],
            ]])
            XCTAssertEqual(codex.map(\.supportsFastMode), [true, true, false, false])
            let claude = try CLIModelCatalog.parseClaude(["models": [
                ["value": "default", "resolvedModel": "claude-opus-5-5", "supportsFastMode": true],
                ["value": "sonnet", "resolvedModel": "claude-sonnet-5-5", "supportsFastMode": false],
                ["value": "haiku"],
            ]])
            XCTAssertEqual(claude.map(\.id), ["default", "claude-opus-5-5", "sonnet", "claude-sonnet-5-5", "haiku"])
            XCTAssertEqual(claude.map(\.supportsFastMode), [false, true, false, false, false])
            // Settings, the command and the request all ask this way.
            XCTAssertEqual(CLIModelInfo.selected("", in: claude)?.supportsFastMode, false,
                           "Without a chosen model Claude Code could bill another one at fast mode prices")
            XCTAssertEqual(CLIModelInfo.selected("claude-opus-5-5", in: claude)?.supportsFastMode, true)
        }
        do {
            // The same names on an account whose default is Opus 5.6, in either order.
            let entries: [[String: Any]] = [
                ["value": "default", "resolvedModel": "claude-opus-5-6", "supportsFastMode": true],
                ["value": "opus", "resolvedModel": "claude-opus-5-6[1m]", "supportsFastMode": true],
                ["value": "claude-opus-5-6", "supportsFastMode": true],
                ["value": "claude-opus-5-5", "supportsFastMode": true],
                ["value": "fable", "resolvedModel": "claude-fable-5-2", "supportsFastMode": true],
            ]
            for models in [entries, entries.reversed()] {
                let claude = try CLIModelCatalog.parseClaude(["models": models])
                for model in ["", "default", "opus", "claude-opus-5-6", "claude-opus-5-6[1m]"] {
                    XCTAssertEqual(CLIModelInfo.selected(model, in: claude)?.supportsFastMode, false, model)
                }
                for model in ["claude-opus-5-5", "fable", "claude-fable-5-2"] {
                    XCTAssertEqual(CLIModelInfo.selected(model, in: claude)?.supportsFastMode, true, model)
                }
            }
            // The alias goes by the model it means today.
            let today = try CLIModelCatalog.parseClaude(["models": [
                ["value": "opus", "resolvedModel": "claude-opus-5-5", "supportsFastMode": true],
            ]])
            XCTAssertEqual(CLIModelInfo.selected("opus", in: today)?.supportsFastMode, true)
        }
    }

    /// The switch is remembered per provider, survives a round trip and reaches each API refiner.
    @MainActor
    func testSwitchIsPerProviderPersistedAndReachesTheRefiner() async throws {
        var config = LLMConfig()
        XCTAssertFalse(config.fastMode)
        config.select(.anthropic)
        config.fastMode = true
        config.select(.openAI)
        XCTAssertFalse(config.fastMode, "Each provider starts with its own switch")
        config.select(.anthropic)
        XCTAssertTrue(config.fastMode)
        let decoded = try JSONDecoder().decode(LLMConfig.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(decoded.fastMode)
        XCTAssertEqual(decoded.fastModeByProvider, config.fastModeByProvider)
        let older = try JSONDecoder().decode(LLMConfig.self, from: Data(#"{"kind":"anthropic","model":"claude-opus-5-5"}"#.utf8))
        XCTAssertFalse(older.fastMode, "Configs saved before fast mode stay at standard speed")

        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
        for kind in [LLMProviderKind.anthropic, .openAI, .openRouter, .gemini] {
            var config = LLMConfig()
            config.select(kind)
            config.model = "fixture-model"
            config.fastMode = true
            let refiner = await factory.refiner(for: config)
            let fast = (refiner as? AnthropicRefiner)?.fastMode ?? (refiner as? OpenAICompatibleRefiner)?.fastMode ?? (refiner as? GeminiRefiner)?.fastMode
            XCTAssertEqual(fast, true, "\(kind)")
        }
    }

    private func fastWire(_ wire: String) -> String {
        wire == "anthropic" ? "anthropic-messages" : wire == "gemini" ? "gemini-generate-content" : "openai-chat:openAI"
    }

    private func refiner(wire: String, model: String, fastMode: Bool, fixture: RefinerCompatibilityFixture,
                         compatibility: RefinerCompatibility = RefinerCompatibility(), apiKey: String = "fixture") -> any Refiner {
        switch wire {
        case "anthropic":
            var refiner = AnthropicRefiner(baseURL: fixture.url, model: model, apiKey: apiKey, fastMode: fastMode, session: fixture.session)
            refiner.compatibility = compatibility
            return refiner
        case "gemini":
            var refiner = GeminiRefiner(baseURL: fixture.url, model: model, apiKey: apiKey, fastMode: fastMode, session: fixture.session)
            refiner.compatibility = compatibility
            return refiner
        default:
            var refiner = OpenAICompatibleRefiner(baseURL: fixture.url, model: model, apiKey: apiKey, provider: .openAI,
                                                  fastMode: fastMode, session: fixture.session)
            refiner.compatibility = compatibility
            return refiner
        }
    }
}
