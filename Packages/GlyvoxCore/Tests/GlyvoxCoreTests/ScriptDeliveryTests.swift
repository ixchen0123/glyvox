import XCTest
@testable import GlyvoxCore

final class ScriptDeliveryTests: XCTestCase {
    /// Text and path are literal, the working directory is the script's parent, and a
    /// successful noisy script may discard its bounded output.
    func testLiteralDeliveryFromScriptParentIncludingNoisyOutput() async throws {
        let fixture = try ScriptFixture(body: "/bin/cat > received.txt\n/usr/bin/printf '%s' \"$#\" > argc.txt\n/bin/pwd > cwd.txt\n", name: "delivery ; $(literal).sh")
        defer { fixture.remove() }
        let text = "繁體中文🙂\n'quoted' \"double\" $HOME; $(touch injected) `touch injected`\nlast line"
        XCTAssertNil(ScriptDelivery.unavailableReason(path: fixture.script.path))
        try await ScriptDelivery.send(text: text, to: fixture.script.path)
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appendingPathComponent("received.txt")), Data(text.utf8))
        XCTAssertEqual(try fixture.read("argc.txt"), "0")
        let actualDirectory = URL(fileURLWithPath: try fixture.read("cwd.txt").trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(actualDirectory.resolvingSymlinksInPath(), fixture.directory.resolvingSymlinksInPath())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("injected").path))

        let noisy = try ScriptFixture(body: "/bin/cat > received.txt\n/usr/bin/head -c 2000000 /dev/zero\n")
        defer { noisy.remove() }
        try await ScriptDelivery.send(text: "received exactly once", to: noisy.script.path)
        XCTAssertEqual(try noisy.read("received.txt"), "received exactly once")
    }

    func testUnavailablePathsFailBeforeLaunching() async throws {
        let fixture = try ScriptFixture(body: "touch must-not-run\n", executable: false)
        defer { fixture.remove() }
        for path in ["relative.sh", "", "/tmp/no-script-\(UUID().uuidString)", fixture.directory.path, fixture.script.path] {
            XCTAssertNotNil(ScriptDelivery.unavailableReason(path: path))
            do {
                try await ScriptDelivery.send(text: "text", to: path)
                XCTFail("Expected unavailable path: \(path)")
            } catch ScriptDelivery.Failure.unavailable(_) {}
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("must-not-run").path))
    }

    /// A nonzero exit (bounded details), a timeout and cancellation each run once and are never retried.
    func testNonzeroExitTimeoutAndCancellationAreBoundedAndNotRetried() async throws {
        let fixture = try ScriptFixture(body: "/bin/cat >/dev/null\nprintf 'attempt\\n' >> attempts.txt\n/usr/bin/head -c 5000 /dev/zero | /usr/bin/tr '\\0' E >&2\nexit 17\n")
        defer { fixture.remove() }
        do {
            try await ScriptDelivery.send(text: "literal", to: fixture.script.path)
            XCTFail("Expected script failure")
        } catch ScriptDelivery.Failure.exited(let status, let detail) {
            XCTAssertEqual(status, 17)
            XCTAssertEqual(detail.count, 300)
        }
        XCTAssertEqual(try fixture.read("attempts.txt"), "attempt\n")

        let slow = try ScriptFixture(body: "printf 'attempt\\n' >> attempts.txt\nexec /bin/sleep 30\n")
        defer { slow.remove() }
        let started = Date()
        do {
            // One second lets the script start even when parallel test clones load the Mac.
            try await ScriptDelivery.send(text: "text", to: slow.script.path, timeout: 1)
            XCTFail("Expected timeout")
        } catch ScriptDelivery.Failure.timeout {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(try slow.read("attempts.txt"), "attempt\n")

        let cancelled = try ScriptFixture(body: "printf 'attempt\\n' >> attempts.txt\nexec /bin/sleep 30\n")
        defer { cancelled.remove() }
        let task = Task { try await ScriptDelivery.send(text: "text", to: cancelled.script.path) }
        try await waitUntil("the script notes its attempt") { (try? cancelled.read("attempts.txt")) == "attempt\n" }
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try cancelled.read("attempts.txt"), "attempt\n")
    }

    /// Quitting stops a script that is still running. It is not started again, and no other starts (AD-329).
    func testQuittingStopsARunningScriptWithoutRepeatingIt() async throws {
        let fixture = try ScriptFixture(body: "printf 'attempt\\n' >> attempts.txt\n/bin/sleep 50 &\nprintf '%s' \"$!\" > child.txt\nwait\n")
        defer { fixture.remove() }
        let scripts = CLIToolProcesses(endsGroup: false)
        let path = fixture.script.path
        let task = Task { try await ScriptDelivery.send(text: "text", to: path, timeout: 60, scripts: scripts) }
        var child: pid_t?
        try await waitUntil("the script starts its child") {
            child = (try? fixture.read("child.txt")).flatMap { pid_t($0) }
            return child != nil
        }
        let started = ContinuousClock.now
        await scripts.stopAll(closing: true)
        do {
            try await task.value
            XCTFail("Expected the stopped script to fail")
        } catch ScriptDelivery.Failure.exited {}
        // The child holds the script's output open, which must not hold back the text.
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(20))
        XCTAssertNotEqual(kill(try XCTUnwrap(child), 0), 0)
        do {
            try await ScriptDelivery.send(text: "text", to: path, timeout: 60, scripts: scripts)
            XCTFail("Expected no script to start while quitting")
        } catch is CancellationError {}
        XCTAssertEqual(try fixture.read("attempts.txt"), "attempt\n")
    }

    /// Only the script itself is watched: what it leaves running on purpose goes on.
    func testAFinishedScriptKeepsWhatItStarted() async throws {
        let fixture = try ScriptFixture(body: "/bin/sleep 60 </dev/null >/dev/null 2>&1 &\nprintf '%s' \"$!\" > child.txt\n")
        defer { fixture.remove() }
        let scripts = CLIToolProcesses(grace: 0.1, endsGroup: false)
        try await ScriptDelivery.send(text: "text", to: fixture.script.path, timeout: 30, scripts: scripts)
        let child = try XCTUnwrap(pid_t(try fixture.read("child.txt")))
        defer { kill(child, SIGKILL) }
        await scripts.stopAll(closing: true)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(kill(child, 0), 0)
    }

    /// AD-360: a child that keeps the script's output open no longer turns finished work into a
    /// timeout, and a script that failed still says so.
    func testAChildThatHoldsTheOutputDoesNotHoldBackTheResult() async throws {
        func script(status: Int32) throws -> ScriptFixture {
            try ScriptFixture(body: "/bin/cat > received.txt\n/bin/sleep 60 &\nprintf '%s' \"$!\" > child.txt\nexit \(status)\n")
        }
        for status in [Int32(0), 7] {
            let fixture = try script(status: status)
            defer { fixture.remove() }
            let started = ContinuousClock.now
            var exited: Int32 = 0
            do {
                try await ScriptDelivery.send(text: "text", to: fixture.script.path, timeout: 55, scripts: CLIToolProcesses(endsGroup: false))
            } catch ScriptDelivery.Failure.exited(let code, _) { exited = code }
            XCTAssertEqual(exited, status)
            XCTAssertLessThan(ContinuousClock.now - started, .seconds(40))
            XCTAssertEqual(try fixture.read("received.txt"), "text")
            let child = try XCTUnwrap(pid_t(try fixture.read("child.txt")))
            XCTAssertEqual(kill(child, 0), 0, "It goes on after its script")
            kill(child, SIGKILL)
        }
    }

    /// What a script left running still writes after the result is in. That must not end it (AD-360).
    func testAChildThatWritesAfterItsScriptFinishesItsWork() async throws {
        // The child waits for the result, writes more than a pipe holds to each stream, then does its work.
        let fixture = try ScriptFixture(body: """
        /bin/cat > received.txt
        (
          until [ -e delivered ]; do /bin/sleep 0.05; done
          /usr/bin/head -c 200000 /dev/zero
          /usr/bin/head -c 200000 /dev/zero >&2
          /usr/bin/touch finished
        ) &
        printf '%s' "$!" > child.txt

        """)
        defer { fixture.remove() }
        try await ScriptDelivery.send(text: "text", to: fixture.script.path, timeout: 30, scripts: CLIToolProcesses(endsGroup: false))
        let child = try XCTUnwrap(pid_t(try fixture.read("child.txt")))
        defer { kill(child, SIGKILL) }
        try Data().write(to: fixture.directory.appendingPathComponent("delivered"))
        try await waitUntil("the child finishes after the result") {
            FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("finished").path)
        }
    }
}

private struct ScriptFixture {
    let directory: URL
    let script: URL

    init(body: String, name: String = "delivery.sh", executable: Bool = true) throws {
        directory = TestScratch.directory.appendingPathComponent("glyvox-script-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        script = directory.appendingPathComponent(name)
        try Data(("#!/bin/sh\nset -eu\n" + body).utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: script.path)
    }

    func read(_ name: String) throws -> String { try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}
