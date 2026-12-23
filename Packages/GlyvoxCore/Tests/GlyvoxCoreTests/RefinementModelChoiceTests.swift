import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-284: Glyvox recommends no provider's model. Refinement starts off, a provider waits for
/// the user's own model, and every setup from before keeps exactly what it used.
@MainActor
final class RefinementModelChoiceTests: XCTestCase {
    private let gemma = "google/gemma-4-26b-a4b-qat"

    // MARK: Choosing

    func testProvidersAndServersStartWithoutAModelAndRememberTheUsersOwn() throws {
        XCTAssertEqual(LLMConfig().kind, .none)
        XCTAssertFalse(LLMConfig().needsModel)
        var config = LLMConfig()
        for kind in LLMProviderKind.allCases where kind != .none {
            config.select(kind)
            XCTAssertEqual(config.model, "", "\(kind) starts without a model")
            XCTAssertEqual(config.needsModel, kind.isCloud || kind == .openAICompatible, "\(kind)")
            config.model = "  "
            XCTAssertEqual(config.needsModel, kind.isCloud || kind == .openAICompatible, "Blank is not a model: \(kind)")
            config.model = "\(kind.rawValue)-choice"
            XCTAssertFalse(config.needsModel, "\(kind)")
        }
        config = try JSONDecoder().decode(LLMConfig.self, from: JSONEncoder().encode(config))
        for kind in LLMProviderKind.allCases where kind != .none {
            config.select(kind)
            XCTAssertEqual(config.model, "\(kind.rawValue)-choice", "\(kind) keeps the user's model")
        }

        config = LLMConfig(kind: .openAICompatible, model: "studio-model")
        let studio = EndpointPreset.llm[0], ollama = EndpointPreset.llm[1]
        config.select(ollama)
        XCTAssertEqual(config.baseURL, ollama.baseURL)
        XCTAssertEqual(config.keyRef, ollama.keyRef)
        XCTAssertTrue(config.needsModel, "Another server's model may not exist here")
        config.model = "ollama-model"
        config.select(studio)
        XCTAssertEqual(config.model, "studio-model")
        config = try JSONDecoder().decode(LLMConfig.self, from: JSONEncoder().encode(config))
        config.select(ollama)
        XCTAssertEqual(config.model, "ollama-model")
        config.select(ollama)
        XCTAssertEqual(config.model, "ollama-model", "Choosing the same server again changes nothing")
        config.select(.anthropic)
        config.select(.openAICompatible)
        XCTAssertEqual(config.model, "ollama-model")
    }

    // MARK: Setups from before

    func testANewInstallationStartsOffAndStaysOff() throws {
        try withDefaults { defaults in
            XCTAssertEqual(settings(defaults).llm, LLMConfig())
            XCTAssertNil(defaults.data(forKey: "settings.llm"), "Nothing the user did not choose is written")
            // The next launch looks like an earlier version's: marked, maybe with other settings.
            XCTAssertEqual(settings(defaults, launchedBefore: true).llm.kind, .none)
            defaults.set(true, forKey: "settings.usedLater")
            XCTAssertEqual(settings(defaults, launchedBefore: true).llm.kind, .none)
        }
        // Someone who quit in the middle of their first guided setup never used refinement.
        try withDefaults { defaults in
            defaults.set(Data(#"{"step":"speech","dismissed":false,"completed":false,"skippedMissing":false}"#.utf8), forKey: "onboarding.progress")
            XCTAssertEqual(settings(defaults, launchedBefore: true).llm.kind, .none)
        }
        #if os(macOS)
        // Reset All leaves marks behind that must not read as an earlier version's setup.
        let suite = "glyvox-model-choice-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(LLMConfig(kind: .openAI, model: "old")), forKey: "settings.llm")
        AppResetAdapters.resetPreferences(in: defaults, domains: [suite])
        XCTAssertTrue(AppIdentity.importedLegacyDefaults(defaults))
        XCTAssertEqual(settings(defaults, launchedBefore: true).llm, LLMConfig())
        #endif
    }

    /// A setup that never saved a refinement choice ran LM Studio with Gemma. It is written down
    /// once, whatever shows that the app was used before.
    func testAnUntouchedEarlierSetupKeepsWhatItRan() throws {
        let evidence: [(String, Bool, (UserDefaults) -> Void)] = [
            ("another setting", false, { $0.set(true, forKey: "settings.livePreviewEnabled") }),
            ("an earlier launch", true, { _ in }),
            ("setup finished", true, { $0.set(Data(#"{"step":"done","dismissed":true,"completed":true}"#.utf8), forKey: "onboarding.progress") }),
            ("setup skipped", true, { $0.set(Data(#"{"step":"speech","dismissed":true}"#.utf8), forKey: "onboarding.progress") }),
        ]
        for (name, launchedBefore, seed) in evidence {
            try withDefaults { defaults in
                seed(defaults)
                let first = settings(defaults, launchedBefore: launchedBefore)
                XCTAssertEqual(first.llm.kind, .openAICompatible, name)
                XCTAssertEqual(first.llm.model, gemma, name)
                XCTAssertEqual(first.llm.baseURL, "http://localhost:1234/v1", name)
                XCTAssertFalse(first.llm.needsModel, name)
                let saved = try XCTUnwrap(defaults.data(forKey: "settings.llm"), name)
                XCTAssertEqual(try JSONDecoder().decode(LLMConfig.self, from: saved), first.llm, name)
                XCTAssertEqual(settings(defaults, launchedBefore: true).llm, first.llm, name)
                // Only once: a choice that is gone later is not brought back.
                defaults.removeObject(forKey: "settings.llm")
                XCTAssertEqual(settings(defaults, launchedBefore: true).llm.kind, .none, name)
            }
        }
    }

    func testSavedChoicesAreReadUnchangedIncludingFilledInAndUnreadableOnes() throws {
        // Models Glyvox once filled in are the user's setup now; the stored bytes stay as they are.
        for (kind, model) in [(LLMProviderKind.openAI, "gpt-4.1-mini"), (.gemini, "gemini-2.5-flash"), (.claudeCode, "sonnet"),
                              (.codex, ""), (.openAICompatible, gemma), (.none, gemma), (.appleIntelligence, "")] {
            try withDefaults { defaults in
                let config = LLMConfig(kind: kind, model: model, modelByProvider: ["anthropic": "claude-haiku-4-5-20251001"])
                let data = try JSONEncoder().encode(config)
                defaults.set(data, forKey: "settings.llm")
                var loaded = settings(defaults, launchedBefore: true).llm
                XCTAssertEqual(loaded, config, "\(kind)")
                XCTAssertFalse(loaded.needsModel, "\(kind)")
                XCTAssertEqual(defaults.data(forKey: "settings.llm"), data, "\(kind)")
                loaded.select(.anthropic)
                XCTAssertEqual(loaded.model, "claude-haiku-4-5-20251001")
            }
        }
        // Older data without some fields means what it meant when it was written.
        try withDefaults { defaults in
            defaults.set(Data(#"{"timeoutSeconds":45}"#.utf8), forKey: "settings.llm")
            let llm = settings(defaults, launchedBefore: true).llm
            XCTAssertEqual(llm.kind, .openAICompatible)
            XCTAssertEqual(llm.model, gemma)
            XCTAssertEqual(llm.timeoutSeconds, 45)
        }
        try withDefaults { defaults in
            let unreadable = Data("not a configuration".utf8)
            defaults.set(unreadable, forKey: "settings.llm")
            XCTAssertEqual(settings(defaults, launchedBefore: true).llm.model, gemma)
            XCTAssertEqual(defaults.data(forKey: "settings.llm"), unreadable)
        }
    }

    /// Some servers run one model whatever the request says, and "Custom" started without one.
    func testAServerThatRanWithoutAModelKeepsWorkingButANewOneAsks() throws {
        try withDefaults { defaults in
            let address = "http://localhost:8000/v1"
            defaults.set(try JSONEncoder().encode(LLMConfig(kind: .openAICompatible, baseURL: address)), forKey: "settings.llm")
            let kept = settings(defaults, launchedBefore: true)
            XCTAssertFalse(kept.llm.needsModel)
            let again = settings(defaults, launchedBefore: true)
            XCTAssertFalse(again.llm.needsModel, "The mark is saved")
            again.llm.baseURL = "http://localhost:9000/v1"
            XCTAssertTrue(again.llm.needsModel, "Another address is a new choice")
        }
        // The same setup while another provider is active.
        try withDefaults { defaults in
            defaults.set(try JSONEncoder().encode(LLMConfig(kind: .openAI, baseURL: "http://localhost:8000/v1", model: "own",
                                                            modelByProvider: ["openAICompatible": ""])), forKey: "settings.llm")
            var llm = settings(defaults, launchedBefore: true).llm
            llm.select(.openAICompatible)
            XCTAssertFalse(llm.needsModel)
        }
        // A server chosen without a model from now on is not taken for one of those.
        try withDefaults { defaults in
            settings(defaults).llm = LLMConfig(kind: .openAICompatible)
            XCTAssertTrue(settings(defaults, launchedBefore: true).llm.needsModel)
        }
    }

    /// Quitting an older version during setup practice leaves the real choice in its restore copy.
    func testAPracticeCopyFromAnEarlierVersionIsRestoredUnchanged() throws {
        for config in [LLMConfig(kind: .openAI, model: "gpt-4.1-mini"), LLMConfig(kind: .openAICompatible, model: gemma),
                       LLMConfig(kind: .openAICompatible, baseURL: "http://localhost:8000/v1")] {
            try withDefaults { defaults in
                var paused = config
                paused.select(.none)
                defaults.set(try JSONEncoder().encode(paused), forKey: "settings.llm")
                let copy = try JSONSerialization.data(withJSONObject: [
                    "llm": JSONSerialization.jsonObject(with: JSONEncoder().encode(config)),
                    "output": JSONSerialization.jsonObject(with: JSONEncoder().encode(TextOutputDestination.cursor), options: .fragmentsAllowed),
                ])
                defaults.set(copy, forKey: "onboarding.restore")
                let llm = settings(defaults, launchedBefore: true).llm
                XCTAssertEqual(llm.kind, config.kind)
                XCTAssertEqual(llm.model, config.model)
                XCTAssertEqual(llm.baseURL, config.baseURL)
                XCTAssertFalse(llm.needsModel)
                XCTAssertNil(defaults.data(forKey: "onboarding.restore"))
            }
        }
    }

    // MARK: Without a model

    func testNothingIsSentOrReadWithoutAModel() async {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("No key is needed yet"); return nil })
        for kind in LLMProviderKind.allCases where kind.isCloud || kind == .openAICompatible {
            let refiner = await factory.refiner(for: LLMConfig(kind: kind))
            do {
                _ = try await refiner?.refine(request)
                XCTFail("\(kind) refined without a model")
            } catch RefinerError.modelNotChosen {} catch { XCTFail("\(kind): \(error)") }
        }
        XCTAssertEqual(RefinerError.modelNotChosen.localizedDescription, RecordingPrerequisites.missingRefinementModel)
    }

    // MARK: A model the provider does not offer

    func testEachProvidersAnswerAboutAMissingModelIsRecognized() {
        let missing: [(String, Int, String, String)] = [
            ("OpenAI", 404, "gpt-old", #"{"error":{"message":"The model `gpt-old` does not exist or you do not have access to it.","type":"invalid_request_error","param":null,"code":"model_not_found"}}"#),
            ("Groq", 400, "llama-old", #"{"error":{"message":"The model `llama-old` has been decommissioned and is no longer supported.","type":"invalid_request_error","code":"model_decommissioned"}}"#),
            ("Cerebras", 404, "qwen-old", #"{"message":"Model qwen-old does not exist or you do not have access to it.","type":"not_found_error","param":"model","code":"model_not_found"}"#),
            ("Anthropic", 404, "claude-old", #"{"type":"error","error":{"type":"not_found_error","message":"model: claude-old"}}"#),
            ("Gemini", 404, "gemini-old", #"{"error":{"code":404,"message":"models/gemini-old is not found for API version v1beta, or is not supported for generateContent.","status":"NOT_FOUND"}}"#),
            ("Gemini, retired", 404, "gemini-old", #"{"error":{"code":404,"message":"This model models/gemini-old is no longer available.","status":"NOT_FOUND"}}"#),
            ("OpenRouter", 400, "maker/old", #"{"error":{"message":"maker/old is not a valid model ID","code":400}}"#),
            ("OpenRouter, no host", 404, "maker/old", #"{"error":{"message":"No endpoints found for maker/old.","code":404}}"#),
            ("Ollama", 404, "qwen3:8b", #"{"error":{"message":"model \"qwen3:8b\" not found, try pulling it first","type":"api_error","param":null,"code":null}}"#),
            ("OpenAI, no access", 403, "gpt-6", #"{"error":{"message":"Project `p` does not have access to model `gpt-6`","type":"invalid_request_error","param":null,"code":"model_not_found"}}"#),
            ("Claude Code", 404, "claude-old", "There's an issue with the selected model (claude-old). It may not exist or you may not have access to it."),
            ("Codex", 1, "gpt-old", #"ERROR: {"detail":"The 'gpt-old' model is not supported when using Codex with a ChatGPT account."}"#),
        ]
        for (name, status, model, body) in missing {
            guard case .modelUnavailable(model) = RefinerError.refused(status: status, body: body, model: model) else {
                XCTFail(name)
                continue
            }
        }
        let other: [(String, Int, String, String)] = [
            ("a wrong server address", 404, "gpt-old", "404 page not found"),
            ("a refused key", 401, "gpt-old", #"{"error":{"message":"Incorrect API key provided","code":"invalid_api_key"}}"#),
            ("a key without permission", 403, "gpt-old", #"{"error":{"message":"This key may not exist or has no access to gpt-old.","code":"permission_denied"}}"#),
            ("a rate limit that names the model", 429, "gpt-old", #"{"error":{"message":"Rate limit reached for gpt-old. Limit not found.","code":"rate_limit_exceeded"}}"#),
            ("a rejected option", 400, "gpt-old", #"{"error":{"message":"Unsupported parameter: 'temperature' is not supported with gpt-old.","code":"unsupported_parameter"}}"#),
            ("a server error", 503, "gpt-old", "model gpt-old not found"),
        ]
        for (name, status, model, body) in other {
            guard case .http(status, body) = RefinerError.refused(status: status, body: body, model: model) else {
                XCTFail("\(name) is not a missing model")
                continue
            }
        }
    }

    // MARK: Fixtures

    private let request = RefineRequest(transcript: "Complete original words", profile: RefinementProfile.defaults[0],
                                        context: .empty, family: .general, dictionary: [])

    private func settings(_ defaults: UserDefaults, launchedBefore: Bool = false) -> AppSettings {
        AppSettings(defaults: defaults, preferredLanguages: ["en-US"], launchedBefore: launchedBefore)
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "glyvox-model-choice-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }
}

#if os(macOS)
/// Claude Code and Codex without a chosen model use the tool's own default. Fake tools only.
final class CLIDefaultModelTests: XCTestCase {
    private let request = RefineRequest(transcript: "Complete original words", profile: RefinementProfile.defaults[0],
                                        context: .empty, family: .general, dictionary: [])

    /// AD-227: only the catalogue for one named model keeps Codex's own tools and instructions out,
    /// so a request without a name is never sent.
    func testCodexIsNeverRunWithoutANamedModel() async throws {
        let cli = try LoggedCodex()
        defer { cli.remove() }
        let factory = await EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
        let config = LLMConfig(kind: .codex, cliPaths: ["codex": cli.executable.path])
        func refined() async -> (any Error)? {
            do { _ = try await factory.refiner(for: config)?.refine(request); return nil } catch { return error }
        }

        for mode in ["fails", "no-default"] {
            try cli.answer(mode)
            guard case RefinerError.codexDefaultUnknown? = await refined() else { return XCTFail(mode) }
            XCTAssertFalse(try cli.runs().contains { $0.contains("exec") }, "\(mode): Codex must not run")
            XCTAssertTrue(try cli.runs().contains { $0.contains("app-server") }, "\(mode): Codex is asked first")
        }
        do {
            _ = try await CLIRefiner(tool: .codex, executable: cli.executable.path, model: "").refine(request)
            XCTFail("No model")
        } catch RefinerError.codexDefaultUnknown {} catch { XCTFail("\(error)") }
        XCTAssertFalse(try cli.runs().contains { $0.contains("exec") })

        // With an answer, every request names the model and carries its catalogue.
        try cli.answer("reported-default")
        let first = await refined()
        XCTAssertNil(first)
        for model in ["reported-default", "own-choice"] {
            if model == "own-choice" {
                var chosen = config
                chosen.model = model
                _ = try await factory.refiner(for: chosen)?.refine(request)
            }
            let run = try XCTUnwrap(cli.runs().last { $0.contains("exec") && $0.contains("|-o|") })
            XCTAssertTrue(run.contains("|--model|\(model)|"), run)
            XCTAssertTrue(run.contains("model_catalog_json="), run)
            XCTAssertTrue(run.contains("catalog:\(model)"), "The catalogue describes the same model: \(run)")
        }

        // The answer stands through later failed lookups, until this installation changes.
        try cli.answer("fails")
        _ = try? await CLIModelCatalog.shared.models(tool: .codex, executable: cli.executable.path, refresh: true, timeout: 2)
        let remembered = await factory.refiner(for: config)
        XCTAssertEqual((remembered as? CLIRefiner)?.model, "reported-default")
        try cli.update()
        guard case RefinerError.codexDefaultUnknown? = await refined() else { return XCTFail("An updated Codex is asked again") }
        try cli.answer("newer-default")
        let updated = await factory.refiner(for: config)
        XCTAssertEqual((updated as? CLIRefiner)?.model, "newer-default")
    }

    /// AD-264: looking up the default is part of refinement, so it does not wait for a network
    /// that is not there. An answer from before still stands.
    func testCodexIsNotAskedForItsDefaultWithoutANetwork() async throws {
        let cli = try LoggedCodex()
        defer { cli.remove() }
        try cli.answer("reported-default")
        let isOffline = Locked(true)
        let catalog = CLIModelCatalog(network: NetworkPath(offline: {
            AsyncStream { $0.yield(isOffline.withLock { $0 }) }
        }, answerSeconds: 5, lossSeconds: 0.2))
        func ask() async throws -> [CLIModelInfo] {
            try await catalog.models(tool: .codex, executable: cli.executable.path, needsDefault: true, timeout: 20)
        }

        do { _ = try await ask(); XCTFail("No network, no answer") } catch RefinerError.offline {}
        XCTAssertEqual(try cli.runs(), [], "Codex must not start")
        isOffline.withLock { $0 = false }
        let online = try await ask()
        XCTAssertEqual(CLIModelInfo.selected("", in: online)?.id, "reported-default", "Asked again once the network is back")
        isOffline.withLock { $0 = true }
        let remembered = try await ask()
        XCTAssertEqual(remembered, online)
    }

    /// Without a model Claude Code uses its own default; everything that keeps its context out stays.
    func testClaudeCodeKeepsEveryIsolationOptionWithoutAModel() {
        let out = URL(fileURLWithPath: "/tmp/last-message.txt")
        let unnamed = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "")
        let named = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "sonnet")
        for (args, reference) in [(unnamed.arguments(outputFile: out, systemPrompt: "S"), named.arguments(outputFile: out, systemPrompt: "S")),
                                  (unnamed.warmArguments(systemPrompt: "S"), named.warmArguments(systemPrompt: "S"))] {
            var expected = reference
            let index = expected.firstIndex(of: "--model")!
            expected.removeSubrange(index...index + 1)
            XCTAssertEqual(args, expected, "Only the model itself is missing")
            for group in CLIRefiner.Tool.claudeIsolationFlagGroups {
                XCTAssertTrue(args.indices.contains { args[$0...].starts(with: group) }, group.joined(separator: " "))
            }
        }
        XCTAssertEqual(unnamed.environment, named.environment)
    }

    func testAToolsAnswerAboutAMissingModelIsNamed() async throws {
        let cli = try fakeCLI("""
        cat > /dev/null
        printf '%s\\n' 'model: old-model' 'user: Complete original words' >&2
        printf '%s\\n' "ERROR: {\\"detail\\":\\"The 'old-model' model is not supported when using Codex with a ChatGPT account.\\"}" >&2
        exit 1
        """)
        defer { try? FileManager.default.removeItem(at: cli) }
        // Claude Code names the problem without an HTTP status when it checks the model itself.
        let claude = try fakeCLI("""
        cat > /dev/null
        printf '%s\\n' '{"type":"result","is_error":true,"result":"There is an issue with the selected model (old-model). It may not exist or you may not have access to it."}'
        exit 1
        """)
        defer { try? FileManager.default.removeItem(at: claude) }
        for (tool, executable) in [(CLIRefiner.Tool.codex, cli), (.claudeCode, claude)] {
            do {
                _ = try await CLIRefiner(tool: tool, executable: executable.path, model: "old-model").refine(request)
                XCTFail("\(tool): a refused model is an error")
            } catch RefinerError.modelUnavailable(let model) {
                XCTAssertEqual(model, "old-model")
            } catch { XCTFail("\(tool): \(error)") }
        }
    }

    private func fakeCLI(_ body: String) throws -> URL {
        let url = TestScratch.directory.appendingPathComponent("glyvox-fake-cli-\(UUID().uuidString)")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}

/// A fake Codex that logs its arguments and answers `model/list` as told.
private struct LoggedCodex {
    let folder = TestScratch.directory.appendingPathComponent("glyvox-logged-codex-\(UUID().uuidString)", isDirectory: true)
    var executable: URL { folder.appendingPathComponent("codex") }
    private var log: URL { folder.appendingPathComponent("runs") }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try answer("fails")
        try write(version: 1)
    }

    /// "fails", "no-default" or the model reported as default.
    func answer(_ mode: String) throws {
        try mode.write(to: folder.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    }

    /// Another size, as an update gives it.
    func update() throws { try write(version: (try String(contentsOf: executable, encoding: .utf8)).count) }

    func runs() throws -> [String] {
        guard FileManager.default.fileExists(atPath: log.path) else { return [] }
        return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    private func write(version: Int) throws {
        let body = """
        #!/bin/sh
        # \(String(repeating: "v", count: version % 97 + 1))
        here="\(folder.path)"
        line="|"
        out=""
        previous=""
        for argument in "$@"; do
          line="$line$argument|"
          [ "$previous" = "-o" ] && out="$argument"
          previous="$argument"
        done
        if [ -n "$out" ]; then
          line="$line catalog:$(sed -n 's/.*"slug":"\\([^"]*\\)".*/\\1/p' "$(dirname "$out")/model.json")"
        fi
        printf '%s\\n' "$line" >> "$here/runs"
        mode=$(cat "$here/mode")
        case "$1" in
        app-server)
          [ "$mode" = "fails" ] && exit 1
          flag=true
          [ "$mode" = "no-default" ] && flag=false
          IFS= read -r line; printf '%s\\n' '{"id":1,"result":{}}'
          IFS= read -r line; IFS= read -r line
          printf '%s\\n' "{\\"id\\":2,\\"result\\":{\\"data\\":[{\\"model\\":\\"other\\"},{\\"model\\":\\"$mode\\",\\"isDefault\\":$flag}],\\"nextCursor\\":null}}"
          ;;
        *)
          if [ -n "$out" ]; then cat > /dev/null; printf '%s' 'Complete original words' > "$out"; fi
          ;;
        esac
        exit 0
        """
        try body.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }
}
#endif
