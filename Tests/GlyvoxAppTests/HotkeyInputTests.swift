import CoreGraphics
import GlyvoxCore
import Synchronization
import XCTest

final class HotkeyInputTests: XCTestCase {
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
