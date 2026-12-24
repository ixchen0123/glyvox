import XCTest
@testable import GlyvoxCore

final class CLIProcessTests: XCTestCase {
    /// Literal input round trip, bounded streams, exit status and stderr, and a Claude failure message after large metadata.
    func testOutputIsDrainedBoundedAndFailuresKeepStatusAndMessage() async throws {
        // LiteralInputRoundTripsWhileOutputIsDrained
        do {
            let process = makeProcess("/bin/cat")
            let text = String(repeating: "繁體中文🙂\n$HOME; 'quoted' $(not-executed)\n", count: 4_000)
            let output = try await CLIProcess.run(process, input: text, timeout: 5)
            XCTAssertEqual(output.status, 0)
            XCTAssertEqual(output.stdout, text)
            XCTAssertFalse(output.stdoutTruncated)
            XCTAssertFalse(output.stderrTruncated)
        }
        // BothOutputStreamsAreBoundedButFullyDrained
        do {
            let bytes = CLIProcess.outputLimit * 3
            let process = makeProcess("/bin/sh", ["-c", "/usr/bin/head -c \(bytes) /dev/zero; /usr/bin/head -c \(bytes) /dev/zero >&2; /bin/cat >/dev/null"])
            let output = try await CLIProcess.run(process, input: String(repeating: "input", count: 100_000), timeout: 5)
            XCTAssertEqual(output.status, 0)
            XCTAssertEqual(output.stdout.utf8.count, CLIProcess.outputLimit)
            XCTAssertEqual(output.stderr.utf8.count, CLIProcess.outputLimit)
            XCTAssertTrue(output.stdoutTruncated)
            XCTAssertTrue(output.stderrTruncated)
        }
        // ExitStatusAndStderrArePreserved
        do {
            let process = makeProcess("/bin/sh", ["-c", "printf 'failure details' >&2; exit 17"])
            let output = try await CLIProcess.run(process, input: "", timeout: 2)
            XCTAssertEqual(output.status, 17)
            XCTAssertEqual(output.stderr, "failure details")
        }
        // ClaudeFailureKeepsTheMessageAfterLargeMetadata
        do {
            let script = TestScratch.directory.appendingPathComponent("glyvox-cli-failure-\(UUID())")
            defer { try? FileManager.default.removeItem(at: script) }
            let json = try JSONSerialization.data(withJSONObject: [
                "duration_api_ms": 0, "metadata": String(repeating: "x", count: 800),
                "is_error": true, "result": "Subscription is unavailable. Sign in again."
            ], options: [.sortedKeys])
            let body = "#!/bin/sh\n/bin/cat >/dev/null\nprintf '%s' '\(String(decoding: json, as: UTF8.self))'\nexit 1\n"
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let refiner = CLIRefiner(tool: .claudeCode, executable: script.path, model: "", timeout: 2)
            let request = RefineRequest(transcript: "Test transcript", profile: RefinementProfile.defaults[0],
                                        context: .empty, family: .general, dictionary: [])
            do {
                _ = try await refiner.refine(request)
                XCTFail("A failed CLI must never return text")
            } catch RefinerError.toolFailed(let name, let message) {
                XCTAssertEqual(name, "Claude Code")
                XCTAssertEqual(message, "Subscription is unavailable. Sign in again.")
            }
        }
    }

    /// Blocked stdin and inherited pipes hit the deadline, cancellation stops the process, early exit and missing executables fail without SIGPIPE or waiting.
    func testDeadlinesCancellationAndLaunchFailuresStopPromptly() async throws {
        // DeadlineBoundsBlockedStdin
        do {
            let process = makeProcess("/bin/sleep", ["30"])
            let started = Date()
            do {
                _ = try await CLIProcess.run(process, input: String(repeating: "x", count: 8_388_608), timeout: 0.2)
                XCTFail("Expected timeout")
            } catch RefinerError.timeout {}
            XCTAssertLessThan(Date().timeIntervalSince(started), 2)
            try await waitForExit(process)
        }
        // ParentExitDoesNotDisableDeadlineForInheritedPipes
        do {
            // The selected shell exits immediately; its child retains the output pipes.
            let file = TestScratch.directory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let process = makeProcess("/bin/sh", ["-c", "/bin/sleep 30 & echo $! > \"$1\"; exit 0", "sh", file.path])
            do {
                _ = try await CLIProcess.run(process, input: "", timeout: 1)
                XCTFail("Expected inherited-pipe timeout")
            } catch RefinerError.timeout {}
            XCTAssertFalse(process.isRunning)
            let written = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            let child = try XCTUnwrap(pid_t(written))
            XCTAssertEqual(kill(child, 0), 0, "The deadline did not wait for the child to close the pipes")
            kill(child, SIGKILL)
        }
        // CancellationStopsProcessWithBlockedStdin
        do {
            let process = makeProcess("/bin/sleep", ["30"])
            let operation = Task { try await CLIProcess.run(process, input: String(repeating: "x", count: 8_388_608), timeout: 10) }
            for _ in 0..<100 where !process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(process.isRunning)
            let started = Date()
            operation.cancel()
            do {
                _ = try await operation.value
                XCTFail("Expected cancellation")
            } catch is CancellationError {}
            XCTAssertLessThan(Date().timeIntervalSince(started), 1)
            try await waitForExit(process)
        }
        // EarlyExitBeforeLargeInputDoesNotRaiseSIGPIPEOrReportDelivery
        do {
            let process = makeProcess("/usr/bin/true")
            do {
                _ = try await CLIProcess.run(process, input: String(repeating: "x", count: 8_388_608), timeout: 2)
                XCTFail("Expected incomplete stdin delivery")
            } catch CLIProcess.Failure.incompleteInput {}
            XCTAssertFalse(process.isRunning)
        }
        // MissingExecutableFailsWithoutWaitingForDeadline
        do {
            let process = makeProcess("/tmp/glyvox-missing-\(UUID().uuidString)")
            let started = Date()
            do {
                _ = try await CLIProcess.run(process, input: "", timeout: 10)
                XCTFail("Expected launch failure")
            } catch CLIProcess.Failure.launchFailed(_) {}
            XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        }
    }

    private func makeProcess(_ path: String, _ arguments: [String] = []) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        return process
    }

    private func waitForExit(_ process: Process) async throws {
        for _ in 0..<200 where process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(process.isRunning)
    }
}
