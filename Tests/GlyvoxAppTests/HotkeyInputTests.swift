import CoreGraphics
import GlyvoxCore
import Synchronization
import XCTest

final class HotkeyInputTests: XCTestCase {
    /// A fake input queue and explicit timestamps keep recovery tests independent
    /// of the scheduler, keyboard state and Accessibility permission.
    @MainActor
    func testRecoveryRequiresOnePromptReplyDespiteRepeatedPolls() async throws {
        let recovery = HotkeyTapRecovery()
        let start = ContinuousClock.now
        var replies: [HotkeyTapRecovery.Reply] = []
        var enables = 0
        for _ in 0..<1000 {
            recovery.probe(at: start, enqueue: { replies.append($0) }) { enables += 1 }
        }
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(enables, 0)
        let reply = try XCTUnwrap(replies.first)
        reply(start.advanced(by: .milliseconds(5)))
        reply(start.advanced(by: .milliseconds(6)))
        XCTAssertEqual(enables, 1)
    }

    @MainActor
    func testExpiredRecoveryStaysDisabledUntilANewProbeSucceeds() async throws {
        let recovery = HotkeyTapRecovery()
        let start = ContinuousClock.now
        var replies: [HotkeyTapRecovery.Reply] = []
        var enables = 0
        recovery.probe(at: start, enqueue: { replies.append($0) }) { enables += 1 }
        let later = start.advanced(by: .seconds(2))
        for _ in 0..<1000 {
            recovery.probe(at: later, enqueue: { replies.append($0) }) { enables += 1 }
        }
        XCTAssertEqual(replies.count, 1, "A stalled queue must not accumulate probes")
        let late = try XCTUnwrap(replies.first)
        late(later)
        XCTAssertEqual(enables, 0, "Polling cannot refresh the original deadline")
        recovery.probe(at: later, enqueue: { replies.append($0) }) { enables += 1 }
        XCTAssertEqual(replies.count, 2)
        late(later)
        XCTAssertEqual(enables, 0)
        let fresh = try XCTUnwrap(replies.last)
        fresh(later.advanced(by: .milliseconds(1)))
        XCTAssertEqual(enables, 1)
    }

    @MainActor
    func testStopAndRestartInvalidateEvenATimelyRecoveryReply() async throws {
        let recovery = HotkeyTapRecovery()
        let now = ContinuousClock.now
        var replies: [HotkeyTapRecovery.Reply] = []
        var enabled: [String] = []
        recovery.probe(at: now, enqueue: { replies.append($0) }) { enabled.append("old") }
        let old = try XCTUnwrap(replies.first)
        for _ in 0..<100 {
            recovery.invalidate()
            recovery.probe(at: now, enqueue: { replies.append($0) }) { enabled.append("stale") }
        }
        XCTAssertEqual(replies.count, 1)
        old(now)
        XCTAssertTrue(enabled.isEmpty)
        recovery.probe(at: now, enqueue: { replies.append($0) }) { enabled.append("new") }
        old(now)
        XCTAssertTrue(enabled.isEmpty, "A duplicate response must not consume the new probe")
        let fresh = try XCTUnwrap(replies.last)
        fresh(now)
        XCTAssertEqual(enabled, ["new"])
    }

    func testDefaultNeverInterceptsTypingOrClicks() {
        for key in [Hotkey.controlOption, Hotkey(keyCode: 61, isModifierOnly: true),
                    Hotkey(keyCode: 63, isModifierOnly: true)] {
            let input = HotkeyInput(hotkey: key, delay: 0, target: nil) { _, _ in XCTFail() }
            XCTAssertEqual(input.options, .listenOnly)
            XCTAssertEqual(input.mask, 1 << CGEventType.flagsChanged.rawValue)
            let delayed = HotkeyInput(hotkey: key, delay: 200, target: nil) { _, _ in XCTFail() }
            XCTAssertEqual(delayed.options, .listenOnly)
            for type in [CGEventType.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
                XCTAssertNotEqual(delayed.mask & (1 << type.rawValue), 0)
            }
            XCTAssertEqual(delayed.mask & (1 << CGEventType.keyUp.rawValue), 0)
        }
    }

    /// Synthetic events only. Never install a system tap or post keyboard input.
    @MainActor
    func testFilteringAndHoldTimerDoNotWaitForMain() async throws {
        let finished = DispatchSemaphore(value: 0)
        var transitions: [HotkeyPressState.Transition] = []
        let input = HotkeyInput(hotkey: .optionSpace, delay: 30, target: nil,
                                replay: { _, _, _ in XCTFail("Unexpected replay") }) { _, action in
            transitions.append(action)
        }
        XCTAssertEqual(input.options, .defaultTap)
        HotkeyRunLoop.shared.perform {
            XCTAssertFalse(Thread.isMainThread)
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true)!
            event.flags = .maskAlternate
            for _ in 0..<1000 {
                for type in [CGEventType.keyDown, .keyUp, .leftMouseDown] {
                    XCTAssertTrue(input.handle(proxy: nil, type: type, event: event)?.takeUnretainedValue() === event)
                }
            }
            event.setIntegerValueField(.keyboardEventKeycode, value: 49)
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            XCTAssertNil(input.handle(proxy: nil, type: .keyDown, event: event))
            // The trigger timer must fire here even with main blocked.
            Timer.scheduledTimer(withTimeInterval: 0.08, repeats: false) { _ in
                let release = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: false)!
                XCTAssertNil(input.handle(proxy: nil, type: .keyUp, event: release))
                finished.signal()
            }
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 1), .success)
        XCTAssertTrue(transitions.isEmpty)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertEqual(transitions, [.pressed, .released])
    }

    /// Measure handler time separately from the time between input-thread
    /// callbacks. No tap is installed and events never leave this process.
    @MainActor
    func testTypingAndMousePassThroughDuringAOneSecondMainThreadStall() async {
        struct Measurement: Sendable {
            var callbackTimes: [UInt64] = []
            var durations: [UInt64] = []
            var passed = 0
        }
        let sink = Mutex(Measurement())
        let finished = DispatchSemaphore(value: 0)
        let inputs = [Hotkey.controlOption, .optionSpace].map { hotkey in
            HotkeyInput(hotkey: hotkey, delay: 200, target: nil,
                        replay: { _, _, _ in XCTFail("No replay for ordinary input") }) { _, _ in
                XCTFail("Ordinary typing must not trigger dictation")
            }
        }
        HotkeyRunLoop.shared.perform {
            _ = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { timer in
                let now = DispatchTime.now().uptimeNanoseconds
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true) else {
                    timer.invalidate()
                    finished.signal()
                    return
                }
                event.flags = []
                var elapsed: [UInt64] = []
                var passed = 0
                for _ in 0..<10 {
                    for type in [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
                        for input in inputs {
                            let start = DispatchTime.now().uptimeNanoseconds
                            let value = input.handle(proxy: nil, type: type, event: event)
                            elapsed.append(DispatchTime.now().uptimeNanoseconds - start)
                            if value?.takeUnretainedValue() === event { passed += 1 }
                        }
                    }
                }
                let count = sink.withLock {
                    $0.callbackTimes.append(now)
                    $0.durations.append(contentsOf: elapsed)
                    $0.passed += passed
                    return $0.callbackTimes.count
                }
                if count == 100 {
                    timer.invalidate()
                    finished.signal()
                }
            }
        }
        // A synchronous call to main from either handler would block until timeout.
        XCTAssertEqual(finished.wait(timeout: .now() + 4), .success)
        let result = sink.withLock { $0 }
        XCTAssertEqual(result.callbackTimes.count, 100)
        XCTAssertEqual(result.passed, 8_000)
        let timings = result.durations.sorted()
        let gaps = zip(result.callbackTimes, result.callbackTimes.dropFirst()).map { $1 - $0 }
        guard let longest = timings.last, let gap = gaps.max() else { return XCTFail("No measurements") }
        let p99 = timings[(timings.count - 1) * 99 / 100]
        print("HOTKEY_STALL passed=\(result.passed) handler_p99_ns=\(p99) handler_max_ns=\(longest) max_tick_gap_ns=\(gap)")
    }

    @MainActor
    func testChangingFocusReplaysOnceToOriginalApp() async {
        let replayed = Mutex<[CGEventType]>([])
        let input = HotkeyInput(hotkey: .optionSpace, delay: 500, target: 123, replay: { event, _, target in
            XCTAssertEqual(target, 123)
            replayed.withLock { $0.append(event.type) }
        }) { _, _ in XCTFail("Cancelled hold must not start dictation") }
        await withCheckedContinuation { continuation in
            HotkeyRunLoop.shared.perform {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true)!
                event.flags = .maskAlternate
                event.setIntegerValueField(.eventTargetUnixProcessID, value: 123)
                XCTAssertNil(input.handle(proxy: nil, type: .keyDown, event: event))
                input.focusChanged(to: 456)
                input.reset()
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        XCTAssertEqual(replayed.withLock { $0 }, [.keyDown, .keyUp])
    }

    @MainActor
    func testModifierCancellationAndToggleStop() async {
        var transitions: [HotkeyPressState.Transition] = []
        let input = HotkeyInput(hotkey: .controlOption, delay: 500, target: nil) { _, action in
            transitions.append(action)
        }
        await withCheckedContinuation { continuation in
            HotkeyRunLoop.shared.perform {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: true)!
                for reason in 0...4 {
                    event.flags = [.maskControl, .maskAlternate]
                    XCTAssertNotNil(input.handle(proxy: nil, type: .flagsChanged, event: event))
                    switch reason {
                    case 0: XCTAssertNotNil(input.handle(proxy: nil, type: .leftMouseDown, event: event))
                    case 1: XCTAssertNotNil(input.handle(proxy: nil, type: .keyDown, event: event))
                    case 2: input.focusChanged(to: nil)
                    case 3: input.updateDelay(0, cancelPending: true)
                    default: break // Toggle stop is immediate.
                    }
                    event.flags = []
                    XCTAssertNotNil(input.handle(proxy: nil, type: .flagsChanged, event: event))
                }
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        XCTAssertEqual(transitions, [.pressed, .released])
    }
}
