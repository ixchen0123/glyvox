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

    /// AD-279: quitting left the tool running, with nobody to read its answer or end it. The
    /// stand-in ignores the first signal, and a request that was cancelled first has already
    /// returned by then. A warm process that is answering has left its pool.
    func testStoppingToolsWaitsForEveryProcessEvenAfterItsRequestWasCancelled() async throws {
        for (warm, cancelled) in [(false, false), (false, true), (true, false), (true, true)] {
            let label = "warm=\(warm) cancelled=\(cancelled)"
            let cli = try fakeCLI("""
            trap '' TERM
            read line
            echo $$ > "$0.pid"
            while :; do /bin/sleep 0.1; done
            """)
            let pidFile = URL(fileURLWithPath: cli.path + ".pid")
            defer { for url in [cli, pidFile] { try? FileManager.default.removeItem(at: url) } }
            let request = request, tools = CLIToolProcesses()
            var refiner = CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet", timeout: 30)
            refiner.network = NetworkPath(offline: { AsyncStream { $0.yield(false) } }, answerSeconds: 0.2)
            refiner.tools = tools
            if warm {
                refiner.warmSystemPrompt = PromptBuilder.systemPrompt(for: request)
                await refiner.prewarm()
            }
            let ready = refiner
            let answer = Task { try await ready.refine(request) }
            // Written once the request has arrived, so the tool is answering.
            var pid: Int32?
            for _ in 0..<1000 where pid == nil {
                pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                try await Task.sleep(for: .milliseconds(5))
            }
            let running = try XCTUnwrap(pid, "\(label): the stand-in never started")
            if cancelled {
                answer.cancel()
                _ = await answer.result
            }
            let began = ContinuousClock.now
            await tools.stopAll(closing: false)
            // Not by the request's own 30-second deadline.
            XCTAssertLessThan(began.duration(to: .now), .seconds(15), label)
            XCTAssertEqual(kill(running, 0), -1, "\(label): the process outlived the app")
            if case .success = await answer.result { XCTFail("\(label): a stopped tool has no answer") }
        }
    }

    /// Nothing starts behind a quit that has begun; a reset lets tools start again.
    func testNoToolStartsOnceQuittingStoppedThem() async throws {
        let cli = try fakeCLI("""
        echo started > "$0.started"
        cat > /dev/null
        echo '{"type":"result","subtype":"success","is_error":false,"result":"Answer."}'
        """)
        let started = URL(fileURLWithPath: cli.path + ".started")
        defer { for url in [cli, started] { try? FileManager.default.removeItem(at: url) } }
        var refiner = CLIRefiner(tool: .claudeCode, executable: cli.path, model: "sonnet", timeout: 20)
        refiner.network = NetworkPath(offline: { AsyncStream { $0.yield(false) } }, answerSeconds: 0.2)
        refiner.tools = CLIToolProcesses()
        await refiner.tools.stopAll(closing: false)
        let answer = try await refiner.refine(request)
        XCTAssertEqual(answer.text, "Answer.")
        try FileManager.default.removeItem(at: started)

        await refiner.tools.stopAll(closing: true)
        do { _ = try await refiner.refine(request); XCTFail("Quitting has begun") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path))
    }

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

    /// AD-264: the system's network state, never the CLI's output, ends a run early.
    /// The state is injected; no test changes this Mac's network.
    func testAMissingNetworkEndsTheRunAndAnUnstableOneDoesNot() async throws {
        /// `states` arrive at once, now and for each later look.
        func network(_ states: [Bool], later: [Bool]? = nil) -> NetworkPath {
            let looks = Locked(0)
            return NetworkPath(offline: {
                let look = looks.withLock { look in defer { look += 1 }; return look }
                return AsyncStream { continuation in
                    (look == 0 ? states : later ?? states).forEach { continuation.yield($0) }
                }
            }, answerSeconds: 0.2, lossSeconds: 0.2)
        }
        func refiner(_ tool: CLIRefiner.Tool, _ cli: URL, _ network: NetworkPath) -> CLIRefiner {
            var refiner = CLIRefiner(tool: tool, executable: cli.path, model: "test-model", timeout: 20)
            refiner.network = network
            return refiner
        }
        let claudeAnswer = #"echo '{"type":"result","subtype":"success","is_error":false,"result":"Answer."}'"#
        let codexAnswer = """
        previous=""
        for arg in "$@"; do
          if [ "$previous" = -o ]; then output="$arg"; fi
          previous="$arg"
        done
        cat > /dev/null
        /bin/sleep 1
        printf 'Answer.' > "$output"
        """
        // NoNetworkNeverStartsTheTool
        for tool in [CLIRefiner.Tool.claudeCode, .codex] {
            let cli = try fakeCLI("/usr/bin/touch \"$0.started\"\nexec /bin/sleep 30")
            defer { try? FileManager.default.removeItem(at: cli) }
            do {
                _ = try await refiner(tool, cli, network([true])).refine(request)
                XCTFail("\(tool) cannot answer without a network")
            } catch RefinerError.offline {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: cli.path + ".started"))
        }
        // OnlyClaudeCodeWithAServerOnThisMacWorksWithoutANetwork
        for (server, local) in [("http://127.0.0.1:4000", true), ("http://localhost:4000/v1", true), ("https://gateway.example", false)] {
            XCTAssertEqual(CLIRefiner.needsNetwork(.claudeCode, environment: ["ANTHROPIC_BASE_URL": server]), !local, server)
            XCTAssertTrue(CLIRefiner.needsNetwork(.codex, environment: ["ANTHROPIC_BASE_URL": server]), server)
        }
        XCTAssertTrue(CLIRefiner.needsNetwork(.claudeCode, environment: [:]))
        // ALastingLossStopsColdWarmAndCodexRuns
        // Silent tools: Claude Code prints nothing while a service does not answer.
        for (tool, warm) in [(CLIRefiner.Tool.claudeCode, false), (.claudeCode, true), (.codex, false)] {
            let cli = try fakeCLI("echo $$ > \"$0.pid\"\nexec /bin/sleep 30")
            let pidFile = URL(fileURLWithPath: cli.path + ".pid")
            defer { [cli, pidFile].forEach { try? FileManager.default.removeItem(at: $0) } }
            var lossy = refiner(tool, cli, network([false], later: [false, true, true]))
            // Long enough for the shell to write its process ID.
            lossy.network.lossSeconds = 2
            if warm {
                lossy.warmSystemPrompt = PromptBuilder.systemPrompt(for: request)
                await lossy.prewarm()
            }
            let started = Date()
            do {
                _ = try await lossy.refine(request)
                XCTFail("\(tool) cannot answer without a network")
            } catch RefinerError.offline {}
            // The tool sleeps for 30 s and its deadline is 20 s.
            XCTAssertLessThan(Date().timeIntervalSince(started), 12, "\(tool) warm=\(warm)")
            let pid = try XCTUnwrap(pid_t(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            for _ in 0..<500 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNotEqual(kill(pid, 0), 0, "\(tool) warm=\(warm) is still running")
        }
        // AMomentaryLossAndAnUnknownStateKeepWaiting
        // The answer takes a second, five times the time a loss has to last here.
        for path in [network([false], later: [false, true, false]), network([])] {
            let claude = try fakeCLI("cat > /dev/null\n/bin/sleep 1\n" + claudeAnswer), codex = try fakeCLI(codexAnswer)
            defer { [claude, codex].forEach { try? FileManager.default.removeItem(at: $0) } }
            let first = try await refiner(.claudeCode, claude, path).refine(request)
            XCTAssertEqual(first.text, "Answer.")
            let second = try await refiner(.codex, codex, path).refine(request)
            XCTAssertEqual(second.text, "Answer.")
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
