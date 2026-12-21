#if os(macOS)
import Foundation
import XCTest
@testable import GlyvoxCore

/// Only the final answer of a subscription CLI becomes the refined text (AD-227).
/// The event shapes are the ones the CLIs printed in the live check of
/// 2026-12-21 (Claude Code 2.1.348, codex-cli 0.178.0): Claude Code sends a
/// thinking-only assistant message before the text and a `result` event holding
/// the text alone; Codex prints thread, turn, reasoning and message events while
/// its `-o` file holds only the last agent message.
final class CLIRefinerOutputTests: XCTestCase {
    private let request = RefineRequest(transcript: "test", profile: RefinementProfile.defaults[0],
                                        context: .empty, family: .general, dictionary: [])

    func testOnlyTheFinalAnswerIsReadFromColdWarmAndCodexRuns() async throws {
        // ClaudeColdReadsOnlyTheResultField
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            echo '{"type":"result","subtype":"success","is_error":false,"result":"Cold answer.","usage":{"thinking":"Wait, let me reconsider"}}'
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            let result = try await CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet").refine(request)
            XCTAssertEqual(result.text, "Cold answer.")
        }
        // ClaudeWarmSkipsThinkingAndAssistantEventsUntilTheResult
        do {
            let cli = try fakeCLI("""
            read line
            echo '{"type":"system","subtype":"init","tools":[]}'
            echo '{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"Wait, let me reconsider the recognition."}]}}'
            echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Draft that is not the result."}]}}'
            echo '{"type":"rate_limit_event"}'
            echo '{"type":"result","subtype":"success","is_error":false,"result":"Warm answer."}'
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            var refiner = CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet")
            refiner.warmSystemPrompt = PromptBuilder.systemPrompt(for: request)
            await refiner.prewarm()
            let result = try await refiner.refine(request)
            XCTAssertEqual(result.text, "Warm answer.")
        }
        // CodexReadsOnlyTheLastMessageFile
        do {
            let cli = try fakeCLI("""
            previous=""
            for arg in "$@"; do
              if [ "$previous" = -o ]; then output="$arg"; fi
              previous="$arg"
            done
            cat > /dev/null
            echo '{"type":"item.completed","item":{"type":"reasoning","text":"The speaker probably means X."}}'
            echo '{"type":"item.completed","item":{"type":"agent_message","text":"Let me check the transcript first."}}'
            echo 'thinking: the user likely means something else' >&2
            printf 'Codex answer.' > "$output"
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            let result = try await CLIRefiner(tool: .codex, executable: cli.path, model: "gpt-6-astra").refine(request)
            XCTAssertEqual(result.text, "Codex answer.")
        }
        // CodexWithoutAFinalMessageIsEmptyNotItsStdout
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            echo '{"type":"item.completed","item":{"type":"reasoning","text":"Reasoning only."}}'
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            do {
                _ = try await CLIRefiner(tool: .codex, executable: cli.path, model: "gpt-6-astra").refine(request)
                XCTFail("A run without a final message must not deliver its stdout")
            } catch RefinerError.emptyOutput {}
        }
    }

    private func fakeCLI(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-fake-cli-\(UUID().uuidString)")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}
#endif
