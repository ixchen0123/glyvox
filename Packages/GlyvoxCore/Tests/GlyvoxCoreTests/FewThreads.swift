import XCTest

/// Leaves this process only a few of the threads that Swift tasks and `DispatchQueue.global()` share,
/// so a Mac with many cores fails where a small one would: code that waits on such a thread for
/// another one never ends (AD-332). GlyvoxAppTests compiles this file too.
///
/// `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1` is no substitute. It lets one task run at a time but
/// leaves the other threads to `DispatchQueue.global()`, so nothing waits.
enum FewThreads {
    /// Runs `work` with `free` shared threads. Past `seconds` it gives the others back, so that whatever
    /// waits can end, and the test fails. Without a shared thread `Task.sleep` never wakes, so a limit
    /// inside `work` cannot do this. The threads are always back before the next test. It starts on the
    /// main actor: a test on a shared thread would keep one of those it waits for.
    @MainActor static func leave<T>(_ free: Int, atMost seconds: TimeInterval, file: StaticString = #filePath, line: UInt = #line,
                                    _ work: @MainActor () async throws -> T) async rethrows -> T {
        let threads = HeldThreads(max(0, ProcessInfo.processInfo.activeProcessorCount - free), atMost: seconds)
        if !threads.areHeld { XCTFail("Other work kept the shared threads, so this proves nothing", file: file, line: line) }
        defer {
            if !threads.giveBack() {
                XCTFail("Stopped until the limit of \(seconds) seconds gave the shared threads back: something waits on one of them for another", file: file, line: line)
            }
        }
        return try await work()
    }
}

private final class HeldThreads: Sendable {
    private let gate = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0), limitOver = DispatchSemaphore(value: 0)
    let areHeld: Bool

    /// Blocks the calling thread until `count` threads are held.
    init(_ count: Int, atMost seconds: TimeInterval) {
        let started = DispatchSemaphore(value: 0)
        // Threads held at this priority count against every lower one as well.
        for _ in 0..<count { Task.detached(priority: .userInitiated) { [gate] in Self.hold(gate, started) } }
        let deadline = DispatchTime.now() + 10
        areHeld = (0..<count).allSatisfy { _ in started.wait(timeout: deadline) == .success }
        // A thread of its own keeps the time, since the shared ones are taken.
        let clock = Thread { [gate, ended, limitOver] in
            if ended.wait(timeout: .now() + seconds) == .timedOut { limitOver.signal() }
            for _ in 0..<count { gate.signal() }
        }
        clock.qualityOfService = .userInitiated
        clock.start()
    }

    private static func hold(_ gate: DispatchSemaphore, _ started: DispatchSemaphore) {
        started.signal()
        gate.wait()
    }

    /// False when the limit had already given them back.
    func giveBack() -> Bool {
        ended.signal()
        return limitOver.wait(timeout: .now()) == .timedOut
    }
}
