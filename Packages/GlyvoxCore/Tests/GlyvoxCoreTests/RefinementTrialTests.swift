#if os(macOS)
import Foundation
import Synchronization
import XCTest
@testable import GlyvoxCore

/// AD-244: one sample request, judged as dictation judges it, with a plain reason when
/// it fails. Every tool here is a stand-in; nothing starts Claude Code or Codex or
/// sends a request.
final class RefinementTrialTests: XCTestCase {
    private struct StubRefiner: Refiner {
        let id = "stub"
        let answer: @Sendable () async throws -> String
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            RefineResult(text: try await answer(), engine: id, latencyMs: 1, promptVersion: "test")
        }
    }

    private final class Calls: Sendable {
        let requests = Mutex(0)
        let offline = Mutex(0)
        let logins = Mutex(0)
    }

    private let request = RefineRequest(transcript: "um so this is a test uh today we need to buy milk",
                                        profile: RefinementProfile.defaults[0], context: .empty, family: .general, dictionary: [])

    private func trial(offline: [Bool] = [false], signedOut: Bool = false, calls: Calls = Calls(),
                       answer: @escaping @Sendable () async throws -> String) -> RefinementTrial {
        RefinementTrial(makeRefiner: { _ in
            StubRefiner {
                calls.requests.withLock { $0 += 1 }
                return try await answer()
            }
        }, isOffline: {
            calls.offline.withLock { count in
                defer { count += 1 }
                return offline[min(count, offline.count - 1)]
            }
        }, isSignedOut: { _ in
            calls.logins.withLock { $0 += 1 }
            return signedOut
        })
    }

    private func failure(_ trial: RefinementTrial) async -> RefinementTrial.Failure? {
        do {
            _ = try await trial.run(LLMConfig(kind: .claudeCode), request: request)
            return nil
        } catch { return error as? RefinementTrial.Failure }
    }

    func testOneRequestDecidesAndEachFailureNamesTheMostCertainReason() async throws {
        // A good answer: one request, and nobody asks about the login.
        do {
            let calls = Calls()
            let answer = try await trial(calls: calls) { "This is a test. Today we need to buy milk." }
                .run(LLMConfig(kind: .claudeCode), request: request)
            XCTAssertEqual(answer.text, "This is a test. Today we need to buy milk.")
            XCTAssertEqual(calls.requests.withLock { $0 }, 1)
            XCTAssertEqual(calls.logins.withLock { $0 }, 0)
        }
        // Offline before sending: the tool never starts.
        do {
            let calls = Calls()
            let reason = await failure(trial(offline: [true], signedOut: true, calls: calls) { "never" })
            XCTAssertEqual(reason, .offline)
            XCTAssertEqual(calls.requests.withLock { $0 }, 0)
            XCTAssertEqual(calls.logins.withLock { $0 }, 0)
        }
        // A provider on this Mac works without a network.
        do {
            let local = trial(offline: [true]) { "This is a test. Today we need to buy milk." }
            _ = try await local.run(LLMConfig(kind: .appleIntelligence), request: request)
        }
        // The network went away during the request.
        do {
            let reason = await failure(trial(offline: [false, true], signedOut: true) { throw RefinerError.timeout })
            XCTAssertEqual(reason, .offline)
        }
        // A used-up plan is signed in, so the login is not asked.
        do {
            let calls = Calls()
            let reason = await failure(trial(signedOut: true, calls: calls) { throw RefinerError.http(status: 429, body: "limit") })
            XCTAssertEqual(reason, .limitReached)
            XCTAssertEqual(calls.logins.withLock { $0 }, 0)
        }
        // Signed out wins over the time limit it may have caused; one request, one question.
        for error in [RefinerError.timeout, .toolFailed(name: "Claude Code", message: "x"), .http(status: 401, body: "")] {
            let calls = Calls()
            let reason = await failure(trial(signedOut: true, calls: calls) { throw error })
            XCTAssertEqual(reason, .signedOut)
            XCTAssertEqual(calls.requests.withLock { $0 }, 1)
            XCTAssertEqual(calls.logins.withLock { $0 }, 1)
        }
        do {
            let late = await failure(trial { throw RefinerError.timeout })
            XCTAssertEqual(late, .timedOut)
            let unknown = await failure(trial { throw RefinerError.toolFailed(name: "Codex", message: "x") })
            XCTAssertEqual(unknown, .unavailable)
        }
        // An answer dictation would discard is not a working provider.
        do {
            let calls = Calls()
            let reason = await failure(trial(signedOut: true, calls: calls) { "這是一個測試，今天我們要買牛奶。" })
            XCTAssertEqual(reason, .unavailable)
            XCTAssertEqual(calls.logins.withLock { $0 }, 0)
        }
        // Nor is one that lost most of what it was given (AD-385).
        do {
            let long = RefineRequest(transcript: request.transcript + " and tell anna that the meeting on friday moves to ten in the big room",
                                     profile: request.profile, context: .empty, family: .general, dictionary: [])
            let lost = trial { "This is a test." }
            do {
                _ = try await lost.run(LLMConfig(kind: .claudeCode), request: long)
                XCTFail("A lost dictation is not a good answer")
            } catch { XCTAssertEqual(error as? RefinementTrial.Failure, .unavailable) }
            do {
                _ = try await RefinementTrial.answer(from: StubRefiner { "This is a test." }, to: long)
                XCTFail("A lost dictation is not a good answer")
            } catch { XCTAssertEqual(error.localizedDescription, "Refinement left out most of what you said.") }
        }
        // No tool to run.
        do {
            let missing = RefinementTrial(makeRefiner: { _ in nil }, isOffline: { false }, isSignedOut: { _ in false })
            let reason = await failure(missing)
            XCTAssertEqual(reason, .unavailable)
        }
    }

    /// The limit covers finding the model as well as the request, and cancelling is never a failure.
    func testTheTimeLimitCoversPreparationAndCancellingNamesNoReason() async throws {
        var slow = RefinementTrial(makeRefiner: { _ in
            try? await Task.sleep(for: .seconds(30))
            return nil
        }, isOffline: { false }, isSignedOut: { _ in false })
        slow.requestSeconds = 0.05
        let started = Date()
        let reason = await failure(slow)
        XCTAssertEqual(reason, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertLessThanOrEqual(RefinementTrial.requestSeconds + RefinementTrial.loginSeconds + 2 * NetworkPath.system.answerSeconds, 60, "Setup says up to a minute")

        let calls = Calls()
        let (running, signal) = AsyncStream.makeStream(of: Void.self)
        let waiting = trial(signedOut: true, calls: calls) {
            signal.yield()
            try await Task.sleep(for: .seconds(30))
            return "never"
        }
        let request = request
        let task = Task { try await waiting.run(LLMConfig(kind: .claudeCode), request: request) }
        for await _ in running { break }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A cancelled check must not answer")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(calls.logins.withLock { $0 }, 0)
    }

    /// Only exit code 1 of the status command means signed out. Its output is never needed,
    /// and an old Claude Code without the command is never given it as a prompt.
    func testOnlyTheKnownExitCodeMeansSignedOut() async throws {
        func signedOut(_ body: String, tool: CLIRefiner.Tool = .claudeCode, timeout: TimeInterval = 30) async throws -> Bool {
            let cli = try fakeCLI(body)
            defer { try? FileManager.default.removeItem(at: cli) }
            // Read first, and kept: a busy Mac may need longer for it than the app waits.
            let support = CLIFlagSupport()
            if tool == .claudeCode { _ = await support.capabilities(tool: tool, executable: cli.path, timeout: 30) }
            return await CLIRefiner.isSignedOut(tool: tool, executable: cli.path, timeout: timeout, support: support)
        }
        let help = #"[ "$1" = "--help" ] && printf 'Commands:\n  auth        Manage authentication\n  --tools <t>\n' && exit 0"#
        let status = #"[ "$1 $2" = "auth status" ]"#
        let out = try await signedOut("\(help)\n\(status) && echo someone@example.com && exit 1\nexit 0")
        XCTAssertTrue(out)
        let signedIn = try await signedOut("\(help)\nexit 0")
        XCTAssertFalse(signedIn)
        let unknown = try await signedOut("\(help)\nexit 2")
        XCTAssertFalse(unknown)
        let silent = try await signedOut("\(help)\nexec /bin/sleep 30", timeout: 0.2)
        XCTAssertFalse(silent)
        let marker = TestScratch.directory.appendingPathComponent("glyvox-auth-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let old = try await signedOut("[ \"$1\" = \"--help\" ] && echo '  --tools <t>  authorised tools' && exit 0\n: > '\(marker.path)'\nexit 1")
        XCTAssertFalse(old)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "A version without the command must not run it")
        let codex = try await signedOut("[ \"$1 $2\" = \"login status\" ] && exit 1\nexit 0", tool: .codex)
        XCTAssertTrue(codex)
        // An unknown subcommand exits 2.
        let oldCodex = try await signedOut("exit 2", tool: .codex)
        XCTAssertFalse(oldCodex)
    }

    /// The exit code of a tool is not an HTTP status, and a status it names still is.
    func testAToolsExitCodeNeverReadsAsAnHTTPStatus() {
        let failed = RefinerError.toolFailed(name: "Claude Code", message: "Not logged in")
        XCTAssertEqual(failed.localizedDescription, "Claude Code reported an error: Not logged in")
        XCTAssertEqual(RefinerError.toolFailed(name: "Codex", message: "").localizedDescription, "Codex reported an error.")
        func thrown(_ json: String) -> (any Error)? {
            do { _ = try CLIRefiner.claudeResult(fromOutput: json); return nil } catch { return error }
        }
        guard case RefinerError.toolFailed? = thrown(#"{"type":"result","is_error":true,"result":"Not logged in"}"#) else {
            return XCTFail("No HTTP status was named")
        }
        guard case RefinerError.http(status: 401, body: _)? = thrown(#"{"type":"result","is_error":true,"api_error_status":401,"result":"x"}"#) else {
            return XCTFail("A named HTTP status is kept")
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
