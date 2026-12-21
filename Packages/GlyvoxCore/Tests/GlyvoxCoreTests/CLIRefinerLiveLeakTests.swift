#if os(macOS)
import Foundation
import XCTest
@testable import GlyvoxCore

/// Measures how often the subscription CLIs return more than the refined text
/// (AD-227): reasoning, notes or a second version in the answer. It runs the real
/// CLIs through `CLIRefiner` exactly as dictation does (Claude Code warm, Codex
/// cold), so it spends subscription usage and is off unless
/// `GLYVOX_CLI_LEAK_OUT=<empty directory>` is set (through
/// `TEST_RUNNER_GLYVOX_CLI_LEAK_OUT`). Each CLI runs behind a shell shim that
/// only copies its output: Claude Code's stream-json events, and Codex's events
/// (`--json` changes only its stdout) with its final message file. The request
/// is the app's. `results.jsonl` holds one line per run; replay it through
/// `RefinementFidelity` offline. Optional: `GLYVOX_CLI_LEAK_TOOLS=claude,codex`,
/// `GLYVOX_CLI_LEAK_CLAUDE=<path>`, `GLYVOX_CLI_LEAK_CODEX=<path>`,
/// `GLYVOX_CLI_LEAK_RUNS=claudeCode:sonnet:high:2` (tool, model, effort, samples).
final class CLIRefinerLiveLeakTests: XCTestCase {
    /// The reported dictation and ten short, unclear ones in several languages:
    /// questions and fragments a model is tempted to answer or discuss.
    static let samples = [
        "简体制筹划,请问有吗?",
        "嗯那個就是說明天再看看吧",
        "what was that thing again",
        "這個要不要改成那樣比較好?",
        "ok so like the the one we said",
        "明日のあれ、どうなった?",
        "그거 다시 확인해 줄래요?",
        "¿y entonces qué hacemos con eso?",
        "幫我查一下 deploy 有沒有過",
        "hmm is it fine or not",
        "那个 PR 你看了吗 还是没",
    ]

    struct Run {
        let tool: CLIRefiner.Tool
        let model: String
        let effort: ThinkingEffort
        let samples: Int
    }

    func testLiveCLIOutputLeak() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let outPath = environment["GLYVOX_CLI_LEAK_OUT"], !outPath.isEmpty else {
            throw XCTSkip("Set GLYVOX_CLI_LEAK_OUT to run the subscription CLIs")
        }
        let out = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let tools = Set((environment["GLYVOX_CLI_LEAK_TOOLS"] ?? "claude,codex").split(separator: ",").map(String.init))
        let home = NSHomeDirectory()
        let claude = environment["GLYVOX_CLI_LEAK_CLAUDE"] ?? "\(home)/.local/bin/claude"
        let codex = environment["GLYVOX_CLI_LEAK_CODEX"] ?? "\(home)/.local/bin/codex"
        let claudeShim = try shim(at: out.appendingPathComponent("claude-shim"), script: """
        #!/bin/bash
        set -o pipefail
        '\(claude)' "$@" | tee "$GLYVOX_CLI_LEAK_DIR/raw-$GLYVOX_CLI_LEAK_TAG.jsonl"
        """)
        let codexShim = try shim(at: out.appendingPathComponent("codex-shim"), script: """
        #!/bin/bash
        args=(); output=""; previous=""
        for arg in "$@"; do
          args+=("$arg")
          if [ "$arg" = exec ] && [ ${#args[@]} -eq 1 ]; then args+=(--json); fi
          if [ "$previous" = -o ]; then output="$arg"; fi
          previous="$arg"
        done
        '\(codex)' "${args[@]}" > "$GLYVOX_CLI_LEAK_DIR/raw-$GLYVOX_CLI_LEAK_TAG.jsonl"
        status=$?
        if [ -n "$output" ] && [ -f "$output" ]; then cp "$output" "$GLYVOX_CLI_LEAK_DIR/last-$GLYVOX_CLI_LEAK_TAG.txt"; fi
        exit $status
        """)
        setenv("GLYVOX_CLI_LEAK_DIR", out.path, 1)
        defer { unsetenv("GLYVOX_CLI_LEAK_DIR"); unsetenv("GLYVOX_CLI_LEAK_TAG") }

        var runs: [Run] = []
        if let spec = environment["GLYVOX_CLI_LEAK_RUNS"], !spec.isEmpty {
            // "claudeCode:sonnet:high:2,codex:gpt-6-astra:off:11": tool, model, effort, samples.
            for item in spec.split(separator: ",") {
                let parts = item.split(separator: ":").map(String.init)
                guard parts.count == 4, let tool = CLIRefiner.Tool(rawValue: parts[0]),
                      let effort = ThinkingEffort(rawValue: parts[2]), let count = Int(parts[3]) else {
                    throw XCTSkip("Unreadable GLYVOX_CLI_LEAK_RUNS item \(item)")
                }
                runs.append(Run(tool: tool, model: parts[1], effort: effort, samples: min(count, Self.samples.count)))
            }
        } else if tools.contains("claude") {
            runs += [Run(tool: .claudeCode, model: "haiku", effort: .off, samples: Self.samples.count),
                     Run(tool: .claudeCode, model: "haiku", effort: .high, samples: Self.samples.count)]
        }
        if environment["GLYVOX_CLI_LEAK_RUNS"] == nil, tools.contains("codex") {
            runs += [Run(tool: .codex, model: "gpt-6-astra", effort: .off, samples: Self.samples.count),
                     Run(tool: .codex, model: "gpt-6-astra", effort: .medium, samples: 6)]
        }
        let results = out.appendingPathComponent("results.jsonl")
        if !FileManager.default.fileExists(atPath: results.path) {
            FileManager.default.createFile(atPath: results.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: results)
        try handle.seekToEnd()
        defer { try? handle.close() }
        for run in runs {
            for (index, transcript) in Self.samples.prefix(run.samples).enumerated() {
                let tag = "\(run.tool.rawValue)-\(run.model)-\(run.effort.rawValue)-\(index)"
                setenv("GLYVOX_CLI_LEAK_TAG", tag, 1)
                let request = RefineRequest(transcript: transcript, profile: RefinementProfile.defaults[0],
                                            context: .empty, family: .general, dictionary: [])
                var refiner = CLIRefiner(tool: run.tool, executable: run.tool == .claudeCode ? claudeShim.path : codexShim.path,
                                         model: run.model, effort: run.effort, timeout: 90)
                if run.tool == .claudeCode {
                    // Dictation starts Claude Code while the user speaks.
                    refiner.warmSystemPrompt = PromptBuilder.systemPrompt(for: request)
                    await refiner.prewarm()
                }
                var line: [String: Any] = ["tag": tag, "tool": run.tool.rawValue, "model": run.model,
                                           "effort": run.effort.rawValue, "transcript": transcript]
                let started = Date()
                do {
                    let result = try await refiner.refine(request)
                    line["text"] = result.text
                } catch {
                    line["error"] = String(describing: error)
                }
                line["seconds"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
                var data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
                data.append(0x0A)
                handle.write(data)
            }
        }
    }

    private func shim(at url: URL, script: String) throws -> URL {
        try (script + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}
#endif
