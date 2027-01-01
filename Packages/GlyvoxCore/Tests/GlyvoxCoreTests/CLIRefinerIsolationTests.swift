#if os(macOS)
import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-227: subscription CLIs receive only Glyvox's own system and user text.
/// Fake CLIs only; `scripts/verify-cli-refiner-context.py` checks the real requests.
final class CLIRefinerIsolationTests: XCTestCase {
    /// The Swift constants, the shared spec the request check builds from, help-based
    /// option detection, and the arguments and environment cold and warm runs receive.
    func testIsolationMatchesSpecSkipsUnlistedOptionsAndReachesColdAndWarmRuns() async throws {
        // SwiftConstantsMatchTheVerificationSpec
        do {
            let spec = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("scripts/cli-refiner-isolation.json")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: spec)) as? [String: Any])
            let claude = try XCTUnwrap(json["claudeCode"] as? [String: Any])
            let codex = try XCTUnwrap(json["codex"] as? [String: Any])
            XCTAssertEqual(claude["flagGroups"] as? [[String]], CLIRefiner.Tool.claudeIsolationFlagGroups)
            XCTAssertEqual(claude["setEnvironment"] as? [String: String], CLIRefiner.Tool.claudeIsolationEnvironment)
            XCTAssertEqual(claude["removeEnvironment"] as? [String], CLIRefiner.Tool.claudeRemovedEnvironment)
            XCTAssertEqual(claude["removeEnvironmentPrefixes"] as? [String], CLIRefiner.Tool.claudeRemovedEnvironmentPrefixes)
            XCTAssertEqual(Set(claude["keepEnvironment"] as? [String] ?? []), CLIRefiner.Tool.claudeKeptEnvironment)
            XCTAssertEqual(claude["keepEnvironmentPrefixes"] as? [String], CLIRefiner.Tool.claudeKeptEnvironmentPrefixes)
            // A host Claude Code session's variables go; the login's stay.
            for key in ["CLAUDECODE", "CLAUDE_CODE_USER_EMAIL", "CLAUDE_CODE_HOST_SHORT_SCRATCHPAD",
                        "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_AGENT_SDK_VERSION", "CLAUDE_EFFORT", "MAX_THINKING_TOKENS"] {
                XCTAssertTrue(CLIRefiner.Tool.removesFromClaudeEnvironment(key), key)
            }
            for key in ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK",
                        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "HOME", "ANTHROPIC_API_KEY"] {
                XCTAssertFalse(CLIRefiner.Tool.removesFromClaudeEnvironment(key), key)
            }
            XCTAssertEqual(codex["flags"] as? [String], CLIRefiner.Tool.codexIsolationFlags)
            XCTAssertEqual(codex["overrides"] as? [String], CLIRefiner.codexIsolationOverrides)
            let privateHome = try XCTUnwrap(codex["privateHome"] as? [String: Any])
            XCTAssertEqual(privateHome["linkedFiles"] as? [String], CodexPrivateHome.linkedFiles)
            XCTAssertEqual(Set(privateHome["instructionFiles"] as? [String] ?? []), Set(CodexPrivateHome.instructionFiles))
            XCTAssertEqual(json["hostTextGuard"] as? String, CLIRefiner.hostTextGuard)
        }
        // HelpListsTheOptionsAVersionAccepts
        do {
            let help = "Usage: claude [options]\n  --tools <tools...>  Tools\n  --restricted\n  -p, --print\n  --strict-mcp-config, --disable-slash-commands"
            XCTAssertEqual(CLIFlagSupport.parse(help), ["--tools", "--restricted", "--print", "--strict-mcp-config", "--disable-slash-commands"])
            // Reading the options and the model list turns usage statistics off too (AD-361), for Claude Code alone.
            XCTAssertEqual(CLIRefiner.Tool.claudeCode.launchEnvironment["DISABLE_TELEMETRY"], "1")
            XCTAssertEqual(CLIRefiner.Tool.claudeCode.launchEnvironment["DISABLE_ERROR_REPORTING"], "1")
            XCTAssertEqual(CLIRefiner.Tool.codex.launchEnvironment, CLIRefiner.Tool.environment)
            let cli = try fakeCLI(#"[ "$1" = "--help" ] && [ "$DISABLE_TELEMETRY$DISABLE_ERROR_REPORTING" = 11 ] && echo "  --tools <t>  --restricted --strict-mcp-config --disable-slash-commands" && exit 0; exit 3"#)
            defer { try? FileManager.default.removeItem(at: cli) }
            let detected = await CLIFlagSupport().capabilities(tool: .claudeCode, executable: cli.path, timeout: 30)
            let flags = try XCTUnwrap(detected.flags)
            XCTAssertFalse(flags.contains("--safe-mode"))
            XCTAssertEqual(detected.rejectedOverrides, [])
            let failing = try fakeCLI("exit 2")
            defer { try? FileManager.default.removeItem(at: failing) }
            let unknown = await CLIFlagSupport().capabilities(tool: .codex, executable: failing.path, timeout: 30)
            XCTAssertEqual(unknown, CLICapabilities(), "A failed help run passes every option, as before")
        }
        // CodexDropsConfigurationKeysAnOlderVersionCallsUnknown
        do {
            XCTAssertEqual(CLIFlagSupport.unknownField(in: "Error: unknown configuration field `features.goals` for -c/--config."), "features.goals")
            XCTAssertEqual(CLIFlagSupport.overrideKey(#"web_search="disabled""#), "web_search")
            let cli = try fakeCLI(#"""
            case " $* " in
              *" exec --help "*) echo "  --ephemeral  --ignore-user-config  --sandbox <MODE>"; exit 0 ;;
              *" features list "*)
                case " $* " in
                  *" analytics.enabled=false "*) echo 'Error: unknown configuration field `analytics.enabled` for -c/--config.' >&2; exit 1 ;;
                  *" features.goals=false "*) echo 'Error: unknown configuration field `features.goals` for -c/--config.' >&2; exit 1 ;;
                esac
                exit 0 ;;
            esac
            exit 3
            """#)
            defer { try? FileManager.default.removeItem(at: cli) }
            let detected = await CLIFlagSupport().capabilities(tool: .codex, executable: cli.path, timeout: 30)
            XCTAssertEqual(detected.rejectedOverrides, ["analytics.enabled", "features.goals"])
            let refiner = CLIRefiner(tool: .codex, executable: cli.path, model: "m", capabilities: detected)
            let args = refiner.arguments(outputFile: URL(fileURLWithPath: "/tmp/last-message.txt"), systemPrompt: "S")
            XCTAssertFalse(args.contains("analytics.enabled=false"))
            XCTAssertFalse(args.contains("features.goals=false"))
            XCTAssertFalse(args.contains("--ignore-rules"))
            XCTAssertTrue(args.contains("features.hooks=false"))
            XCTAssertTrue(args.contains("--ignore-user-config"))
        }
        // OlderVersionsRunWithoutOptionsTheyDoNotList
        do {
            let out = URL(fileURLWithPath: "/tmp/last-message.txt")
            let old = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "sonnet",
                                 capabilities: CLICapabilities(flags: ["--tools", "--restricted", "--strict-mcp-config"]))
            let args = old.arguments(outputFile: out, systemPrompt: "S")
            XCTAssertEqual(args[args.firstIndex(of: "--tools")! + 1], "")
            XCTAssertFalse(args.contains("--safe-mode"))
            XCTAssertFalse(args.contains("--no-session-persistence"))
            XCTAssertTrue(old.warmArguments(systemPrompt: "S").contains("--strict-mcp-config"))
            let current = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "sonnet")
            XCTAssertTrue(CLIRefiner.Tool.claudeIsolationArguments.allSatisfy(current.arguments(outputFile: out, systemPrompt: "S").contains))
            let oldCodex = CLIRefiner(tool: .codex, executable: "/bin/true", model: "m",
                                      capabilities: CLICapabilities(flags: ["--ephemeral", "--sandbox"]))
            let codexArgs = oldCodex.arguments(outputFile: out, systemPrompt: "S")
            XCTAssertTrue(codexArgs.contains("--ephemeral"))
            XCTAssertFalse(codexArgs.contains("--ignore-rules"))
            XCTAssertFalse(codexArgs.contains("--ignore-user-config"))
            XCTAssertTrue(codexArgs.contains("analytics.enabled=false"))
            let codex = CLIRefiner(tool: .codex, executable: "/bin/true", model: "m").arguments(outputFile: out, systemPrompt: "S")
            XCTAssertTrue(CLIRefiner.Tool.codexIsolationFlags.allSatisfy(codex.contains))
        }
        // ColdAndWarmClaudeRunsGetTheIsolationEnvironmentButKeepTheLogin
        do {
            let directory = TestScratch.directory.appendingPathComponent("glyvox-cli-isolation-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let record = directory.appendingPathComponent("env")
            let cli = try fakeCLI("""
            env > '\(record.path)'
            case " $* " in
              *" --input-format stream-json "*) read line; echo '{"type":"result","result":"Warm."}' ;;
              *) cat > /dev/null; echo '{"type":"system","subtype":"init"}'; echo '{"type":"result","result":"Cold."}' ;;
            esac
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            setenv("CLAUDE_CODE_SIMPLE", "1", 1)
            setenv("CLAUDE_CODE_ATTRIBUTION_HEADER", "1", 1)
            setenv("CLAUDE_CODE_DISABLE_ARTIFACT", "0", 1)
            setenv("CLAUDE_CODE_HOST_SHORT_SCRATCHPAD", "/tmp/host", 1)
            setenv("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1", 1)
            defer {
                unsetenv("CLAUDE_CODE_SIMPLE"); unsetenv("CLAUDE_CODE_ATTRIBUTION_HEADER"); unsetenv("CLAUDE_CODE_DISABLE_ARTIFACT")
                unsetenv("CLAUDE_CODE_HOST_SHORT_SCRATCHPAD"); unsetenv("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC")
            }
            let request = RefineRequest(transcript: "test", profile: RefinementProfile.defaults[0], context: .empty, family: .general, dictionary: [])
            var refiner = CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet")
            for expected in ["Cold.", "Warm."] {
                if expected == "Warm." {
                    refiner.warmSystemPrompt = PromptBuilder.systemPrompt(for: request)
                    await refiner.prewarm()
                }
                let result = try await refiner.refine(request)
                XCTAssertEqual(result.text, expected)
                var environment: [String: String] = [:]
                try await waitUntil("\(expected) the tool writes down its environment") {
                    let lines = (try? String(contentsOf: record, encoding: .utf8)) ?? ""
                    environment = Dictionary(lines.split(separator: "\n").compactMap { line -> (String, String)? in
                        let parts = line.split(separator: "=", maxSplits: 1)
                        return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
                    }, uniquingKeysWith: { _, last in last })
                    return environment["PATH"] != nil
                }
                XCTAssertEqual(environment["CLAUDE_CODE_ATTRIBUTION_HEADER"], "0")
                XCTAssertEqual(environment["CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS"], "1")
                XCTAssertEqual(environment["CLAUDE_CODE_DISABLE_ARTIFACT"], "1", "Nothing is published from a dictation")
                XCTAssertEqual(environment["DISABLE_TELEMETRY"], "1", "No usage statistics about runs Glyvox starts (AD-361)")
                XCTAssertEqual(environment["DISABLE_ERROR_REPORTING"], "1")
                XCTAssertEqual(environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"], "1", "The person's own choice stays")
                XCTAssertNil(environment["CLAUDE_CODE_SIMPLE"], "--bare mode would refuse the subscription login")
                XCTAssertNil(environment["CLAUDE_CODE_HOST_SHORT_SCRATCHPAD"], "a host session's scratchpad reaches the prompt")
                XCTAssertEqual(environment["HOME"], NSHomeDirectory(), "The login lives in the user's own home")
                try? FileManager.default.removeItem(at: record)
            }
            let codex = CLIRefiner(tool: .codex, executable: "/bin/true", model: "m").environment
            XCTAssertNil(codex["CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS"])
        }
    }

    /// Codex runs with a home of Glyvox's own that links only to the user's login, so
    /// its global AGENTS.md, config and skills stay out; a refreshed token still lands
    /// in the user's file. Without a linkable login it keeps the user's home and the
    /// rules say the CLI's own text is not part of the task, as they always do for
    /// Claude Code.
    func testCodexPrivateHomeLinksOnlyTheLoginAndRulesAnswerTheCLIsOwnText() throws {
        let fileManager = FileManager.default
        let root = TestScratch.directory.appendingPathComponent("glyvox-codex-source-\(UUID().uuidString)")
        let source = root.appendingPathComponent("codex", isDirectory: true)
        try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
        let home = CodexPrivateHome.location(for: source)
        defer { try? fileManager.removeItem(at: root); try? fileManager.removeItem(at: home) }
        for (name, text) in [("auth.json", #"{"tokens":"old"}"#), ("auth.lock", ""), ("AGENTS.md", "Write Traditional Chinese."),
                             ("config.toml", #"model = "x""#)] {
            try text.write(to: source.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try fileManager.createDirectory(at: source.appendingPathComponent("skills"), withIntermediateDirectories: true)

        // OnlyTheLoginIsLinked
        // A stale copy and a planted instruction file are replaced or removed.
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        try "copied".write(to: home.appendingPathComponent("auth.json"), atomically: true, encoding: .utf8)
        try "planted".write(to: home.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(CodexPrivateHome.prepare(source: source), home)
        XCTAssertEqual(Set(try fileManager.contentsOfDirectory(atPath: home.path)), ["auth.json", "auth.lock"])
        for name in ["auth.json", "auth.lock"] {
            XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: home.appendingPathComponent(name).path),
                           source.appendingPathComponent(name).path)
        }
        let mode = try XCTUnwrap(fileManager.attributesOfItem(atPath: home.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o077, 0, "only this user may read the home")
        XCTAssertEqual(CodexPrivateHome.prepare(source: source), home, "a second run reuses the links")

        // ARefreshedTokenReachesTheUsersOwnFile
        // Codex resolves the link and replaces its target atomically (storage_file.rs).
        let target = home.appendingPathComponent("auth.json").resolvingSymlinksInPath()
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".auth-refresh")
        try #"{"tokens":"new"}"#.write(to: temporary, atomically: false, encoding: .utf8)
        XCTAssertEqual(rename(temporary.path, target.path), 0)
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("auth.json"), encoding: .utf8), #"{"tokens":"new"}"#)
        XCTAssertNotNil(try? fileManager.destinationOfSymbolicLink(atPath: home.appendingPathComponent("auth.json").path))

        // CodexRunsUseThePrivateHomeAndKeepTheRulesAsTheyAre
        setenv("CODEX_HOME", source.path, 1)
        defer { unsetenv("CODEX_HOME") }
        let out = root.appendingPathComponent("run/last-message.txt")
        try fileManager.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let codex = CLIRefiner(tool: .codex, executable: "/bin/true", model: "m")
        XCTAssertEqual(codex.environment["CODEX_HOME"], home.path)
        XCTAssertFalse(codex.codexUsesUserHome)
        try codex.prepareCodexFiles(outputFile: out, systemPrompt: "S")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("run/instructions.txt"), encoding: .utf8), "S")

        // WithoutALinkableLoginCodexKeepsTheUsersHomeAndTheRulesWin
        try fileManager.removeItem(at: source.appendingPathComponent("auth.json"))
        XCTAssertNil(CodexPrivateHome.prepare(source: source))
        XCTAssertEqual(codex.environment["CODEX_HOME"], source.path)
        XCTAssertTrue(codex.codexUsesUserHome)
        try codex.prepareCodexFiles(outputFile: out, systemPrompt: "S")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("run/instructions.txt"), encoding: .utf8),
                       "S\n\n" + CLIRefiner.hostTextGuard)

        // ClaudeCodeAlwaysGetsTheRule
        // Its identity sentence, account email reminder and environment message stay.
        let claude = CLIRefiner(tool: .claudeCode, executable: "/bin/true", model: "sonnet")
        for args in [claude.arguments(outputFile: out, systemPrompt: "S"), claude.warmArguments(systemPrompt: "S")] {
            XCTAssertEqual(args[args.firstIndex(of: "--system-prompt")! + 1], "S\n\n" + CLIRefiner.hostTextGuard)
        }
    }

    private func fakeCLI(_ body: String) throws -> URL {
        let url = TestScratch.directory.appendingPathComponent("glyvox-fake-cli-\(UUID().uuidString)")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}
#endif
