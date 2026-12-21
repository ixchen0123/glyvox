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
            echo '{"type":"system","subtype":"init","tools":[]}'
            echo '{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"Wait, let me reconsider."}]}}'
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

    /// A refused request ends the run at once instead of waiting out the CLI's own
    /// retries (AD-227). The shapes are the ones the CLIs printed against a local
    /// server answering HTTP 429 on 2026-12-21: Claude Code retried 11 times over
    /// 178 seconds, emitting `api_retry` events; a used-up plan gave an error result
    /// at once; Codex printed `ERROR:` lines naming the 429 or the usage limit.
    func testRefusedRequestsEndTheRunAtOnce() async throws {
        func expectFastLimitFailure(_ refiner: CLIRefiner, prewarm: Bool = false, message: String? = nil,
                                    file: StaticString = #filePath, line: UInt = #line) async {
            var refiner = refiner
            if prewarm {
                refiner.warmSystemPrompt = PromptBuilder.systemPrompt(for: request)
                await refiner.prewarm()
            }
            let started = Date()
            do {
                _ = try await refiner.refine(request)
                XCTFail("A refused request must not deliver text", file: file, line: line)
            } catch RefinerError.http(let status, let body) {
                XCTAssertEqual(status, 429, file: file, line: line)
                if let message { XCTAssertEqual(body, message, file: file, line: line) }
            } catch {
                XCTFail("Unexpected \(error)", file: file, line: line)
            }
            // The fakes then sleep for 30 s; the deadline is 20 s.
            XCTAssertLessThan(Date().timeIntervalSince(started), 10, file: file, line: line)
        }
        let retrying = #"{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"retry_delay_ms":621,"error_status":429,"error":"rate_limit"}"#
        // ClaudeColdStopsAtTheFirst429Retry
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            echo '{"type":"system","subtype":"init","tools":[]}'
            echo '\(retrying)'
            exec /bin/sleep 30
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            await expectFastLimitFailure(CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet", timeout: 20))
        }
        // ClaudeWarmStopsAtTheFirst429Retry
        do {
            let cli = try fakeCLI("""
            read line
            echo '{"type":"system","subtype":"init","tools":[]}'
            echo '\(retrying)'
            exec /bin/sleep 30
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            await expectFastLimitFailure(CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet", timeout: 20),
                                         prewarm: true)
        }
        // ClaudeUsedUpPlanFailsWithItsOwnMessage
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            echo '{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"api_error_type":"usage_limit_reached","result":"You have hit your 5-hour limit."}'
            exit 1
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            await expectFastLimitFailure(CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet", timeout: 20),
                                         message: "You have hit your 5-hour limit.")
        }
        // ClaudeKeepsRetryingOtherErrors
        // An overloaded server is not a used-up limit: Claude Code's own retry may still answer.
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            echo '{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"retry_delay_ms":500,"error_status":529,"error":"overloaded"}'
            echo '{"type":"result","subtype":"success","is_error":false,"result":"Answer after a retry."}'
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            let result = try await CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet", timeout: 20).refine(request)
            XCTAssertEqual(result.text, "Answer after a retry.")
        }
        // CodexStopsAtItsFirstRateLimitError
        // The echoed prompt mentions a rate limit too; only error lines count.
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            printf '%s\\n' 'user' 'the rate limit is 429 too many requests' 'ERROR: is what the log says' >&2
            echo '2026-12-21T15:19:14.742154Z ERROR codex_api::endpoint::responses_websocket: failed to connect to Responses WebSocket stage=Unknown' >&2
            echo 'ERROR: Reconnecting... 1/5 (exceeded retry limit, last status: 429 Too Many Requests)' >&2
            exec /bin/sleep 30
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            await expectFastLimitFailure(CLIRefiner(tool: .codex, executable: cli.path, model: "gpt-6-astra", timeout: 20),
                                         message: "ERROR: Reconnecting... 1/5 (exceeded retry limit, last status: 429 Too Many Requests)")
        }
        // CodexStopsAtAUsedUpPlan
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            echo 'ERROR: You’ve hit your usage limit. Try again later.' >&2
            exec /bin/sleep 30
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            await expectFastLimitFailure(CLIRefiner(tool: .codex, executable: cli.path, model: "gpt-6-astra", timeout: 20))
        }
        // CodexStopsAtAReconnectNoticeForA429
        // A live run on 2026-12-21 printed this, then answered after about 45 seconds.
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            printf '\\033[2mReconnecting... 1/5 (exceeded retry limit, last status: 429 Too Many Requests)\\033[0m\\n' >&2
            exec /bin/sleep 30
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            await expectFastLimitFailure(CLIRefiner(tool: .codex, executable: cli.path, model: "gpt-6-astra", timeout: 20),
                                         message: "Reconnecting... 1/5 (exceeded retry limit, last status: 429 Too Many Requests)")
        }
        // CodexJSONErrorEventStopsTheRun
        do {
            let cli = try fakeCLI("""
            cat > /dev/null
            echo '{"type":"thread.started","thread_id":"t"}'
            echo '{"type":"error","message":"Reconnecting... 1/5 (exceeded retry limit, last status: 429 Too Many Requests)"}'
            exec /bin/sleep 30
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            await expectFastLimitFailure(CLIRefiner(tool: .codex, executable: cli.path, model: "gpt-6-astra", timeout: 20))
        }
        // EchoedPromptAloneNeverStopsCodex
        do {
            let cli = try fakeCLI("""
            previous=""
            for arg in "$@"; do
              if [ "$previous" = -o ]; then output="$arg"; fi
              previous="$arg"
            done
            cat > /dev/null
            printf '%s\\n' 'user' 'You hit your usage limit, rate limit 429' 'warning: rate limit headers missing' >&2
            printf 'Codex answer.' > "$output"
            """)
            defer { try? FileManager.default.removeItem(at: cli) }
            let result = try await CLIRefiner(tool: .codex, executable: cli.path, model: "gpt-6-astra", timeout: 20).refine(request)
            XCTAssertEqual(result.text, "Codex answer.")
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
