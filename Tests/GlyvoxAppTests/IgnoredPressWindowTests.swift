import AppKit
@testable import GlyvoxCore
import SwiftUI
import XCTest

/// AD-378: the recording window says that a press during processing records nothing, and a press
/// that still waits out its trigger delay is not lost.
final class IgnoredPressWindowTests: XCTestCase {
    /// The capsule widens once, for the label, and then keeps its size through every stage.
    @MainActor
    func testCapsuleKeepsOneSizeUntilTheEarlierDictationEnds() {
        func size(_ state: PipelineState, _ style: HUDStyle, _ timer: HUDTimerOptions, notRecording: Bool, stopped: Bool = false) -> CGSize {
            let snapshot = HUDSnapshot(state: state, levels: [], elapsed: 7, stoppedAtLimit: stopped, notRecording: notRecording)
            return NSHostingView(rootView: IndicatorView(snapshot: snapshot, style: style, timer: timer)).fittingSize
        }
        var sizes: Set<CGFloat> = []
        for style in HUDStyle.visibleStyles {
            for enabled in [false, true] {
                for position in HUDTimerOptions.Position.allCases {
                    let timer = HUDTimerOptions(isEnabled: enabled, position: position)
                    for state in [PipelineState.preparingModel, .transcribing, .refining, .inserting] {
                        let shown = size(state, style, timer, notRecording: true)
                        XCTAssertEqual(shown.height, 34)
                        XCTAssertGreaterThan(shown.width, size(state, style, timer, notRecording: false).width)
                        sizes.insert(shown.width)
                    }
                    sizes.insert(size(.transcribing, style, timer, notRecording: true, stopped: true).width)
                }
            }
        }
        XCTAssertEqual(sizes.count, 1, "\(sizes)")
    }

    /// VoiceOver hears each part once. No recording window opens here.
    @MainActor
    func testEachPartIsSpokenOnce() {
        let fixture = IsolatedContainer()
        defer { fixture.tearDown() }
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        var spoken: [String] = []
        let panel = IndicatorPanelController(pipeline: fixture.container.pipeline, style: { .none }, messagePasteboard: clipboard,
                                             announce: { text, _ in spoken.append(text) })
        panel.update(for: .transcribing)
        panel.ignoredPress(.notRecording)
        panel.update(for: .refining)
        panel.ignoredPress(.explained("Explanation"))
        XCTAssertEqual(spoken, [HUDNotRecordingLabel.text, "Explanation"])
    }

    /// The app's own wiring: every state of the dictation before reaches the shortcuts, also when
    /// its message closes, and none of them drops a press that waits. No key is really listened to.
    @MainActor
    func testNoStateOfTheEarlierDictationDropsAWaitingPress() throws {
        let keys = FakeKeys()
        let fixture = IsolatedContainer(hotkeys: keys.system)
        defer { fixture.tearDown() }
        let container = fixture.container
        container.wirePipelineStateChanges()
        var presses = 0
        container.hotkeys.onPress = { presses += 1 }
        container.hotkeys.apply(Hotkey(keyCode: 61, isModifierOnly: true), triggerDelayMilliseconds: 200)
        defer { container.hotkeys.suspended = true }
        let states: [PipelineState] = [.transcribing, .refining, .inserting, .notice("Message"), .failed("Message"), .idle]
        for (count, state) in states.enumerated() {
            try keys.press(true)
            XCTAssertNotNil(keys.timer)
            container.pipeline.onStateChange?(state)
            let timer = try XCTUnwrap(keys.timer, "\(state) dropped the press")
            (keys.now, keys.timer) = (timer.due, nil)
            timer.action()
            XCTAssertEqual(presses, count + 1, "\(state)")
            try keys.press(false)
        }
    }

    /// One monitored key and its trigger delay. Everything runs on the main thread.
    @MainActor
    private final class FakeKeys: HotkeyTap {
        private var input: HotkeyInput?
        private var isDown = false
        var isValid = true
        nonisolated(unsafe) var isEnabled = false
        var now = 1000.0
        var timer: (due: Double, action: @Sendable () -> Void)?

        func enable() { isEnabled = true }
        func invalidate() { isValid = false; isEnabled = false }

        var system: HotkeySystem {
            var system = HotkeySystem.inert
            system.now = { MainActor.assumeIsolated { self.now } }
            system.keyIsDown = { _ in MainActor.assumeIsolated { self.isDown } }
            system.access = { .full }
            system.onMain = { action in MainActor.assumeIsolated { action() } }
            system.timer = { seconds, repeats, action in
                guard !repeats else { return {} }
                MainActor.assumeIsolated { self.timer = (self.now + seconds, action) }
                return { MainActor.assumeIsolated { self.timer = nil } }
            }
            system.makeTap = { input in
                self.input = input
                (self.isValid, self.isEnabled) = (true, false)
                return self
            }
            return system
        }

        /// Right Option, alone.
        func press(_ down: Bool) throws {
            isDown = down
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 61, keyDown: down))
            event.type = .flagsChanged
            event.flags = CGEventFlags(rawValue: down ? Hotkey.maskAlternate | 0x40 : 0)
            _ = try XCTUnwrap(input).handle(proxy: nil, type: .flagsChanged, event: event)
        }
    }
}
