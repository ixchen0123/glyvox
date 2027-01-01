import AppKit
@testable import GlyvoxCore
import SwiftUI
import XCTest

/// AD-384: what the recording window and VoiceOver say about Esc, and the app's own wiring of the
/// key. No key is registered or pressed, and nothing appears on a display.
@MainActor
final class CancelKeyWindowTests: XCTestCase {
    /// The capsule keeps its width from the hint to its end.
    func testTheEndIsAsWideAsTheHint() {
        for style in HUDStyle.visibleStyles {
            for timer in [HUDTimerOptions(), HUDTimerOptions(isEnabled: true, position: .left), HUDTimerOptions(isEnabled: true, position: .right)] {
                for remaining in [nil, 24, 7] {
                    func size(badge: String?, isDiscarded: Bool) -> CGSize {
                        let snapshot = HUDSnapshot(state: .recording, levels: [], elapsed: 7, countdown: remaining.map { .init(remaining: $0, lead: 30) },
                                                   badge: badge, isDiscarded: isDiscarded)
                        return NSHostingView(rootView: IndicatorView(snapshot: snapshot, style: style, timer: timer)).fittingSize
                    }
                    let hint = size(badge: HUDCancelText.hint, isDiscarded: false)
                    XCTAssertEqual(hint.height, 34)
                    XCTAssertEqual(size(badge: nil, isDiscarded: true), hint, "\(style)")
                    XCTAssertGreaterThan(hint.width, size(badge: nil, isDiscarded: false).width)
                }
            }
        }
    }

    /// The window stays for a second and then leaves by itself, also with None and when the pipeline
    /// reports idle again. A new recording takes it over at once.
    func testAHeldEscSaysThatTheRecordingIsGone() async throws {
        for style in [HUDStyle.classic, .none] {
            for isFollowed in [false, true] {
                let window = Window(style: style)
                defer { window.close() }
                window.enter(.recording)
                window.discard()
                XCTAssertEqual(window.spoken, [HUDCancelText.discarded])
                let panel = try XCTUnwrap(window.panel)
                XCTAssertTrue(panel.isVisible, "\(style)")
                try await window.sleeper.expect(HUDCancelText.discardedSeconds)
                window.controller.update(for: .idle, isStateChange: false)
                window.controller.update(for: .idle)
                window.controller.deliveryCompleted()
                XCTAssertTrue(panel.isVisible)
                XCTAssertEqual(panel.alphaValue, 1)
                if isFollowed { window.enter(.recording) }
                window.sleeper.finish()
                if isFollowed {
                    for _ in 0..<20 { await Task.yield() }
                    XCTAssertEqual(panel.isVisible, style != .none)
                } else {
                    let deadline = Date().addingTimeInterval(10)
                    while panel.isVisible, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
                    XCTAssertFalse(panel.isVisible)
                }
                XCTAssertEqual(window.spoken.count, 1)
            }
        }
    }

    /// Without it a short press would look like a cancelled recording.
    func testNoneOpensForTheHint() {
        let window = Window(style: .none)
        defer { window.close() }
        window.enter(.recording)
        let before = window.layouts
        window.pipeline.showsCancelHint = true
        window.controller.cancelHintChanged()
        XCTAssertGreaterThan(window.layouts, before)
        XCTAssertEqual(window.spoken, [], "The microphone would record it")
    }

    func testTheHintIsSpokenOnceTheMicrophoneIsClosed() {
        let window = Window(style: .classic)
        defer { window.close() }
        window.enter(.recording)
        window.pipeline.cancelHintSession = window.pipeline.generation
        window.controller.update(for: .recording, isStateChange: false)
        XCTAssertEqual(window.spoken, [])
        window.enter(.transcribing)
        window.enter(.refining)
        window.enter(.transcribing)
        XCTAssertEqual(window.spoken, [HUDCancelText.spokenHint])
    }

    /// The app's own wiring from the key to the pipeline, with a keyboard and a clock of the test.
    func testTheKeyReachesThePipeline() async throws {
        let keyboard = Keyboard(), sleeper = Sleeper()
        let fixture = IsolatedContainer(hotkeys: keyboard.system)
        defer { fixture.tearDown() }
        let container = fixture.container, pipeline = container.pipeline
        pipeline.clock.sleep = { try? await sleeper.wait($0) }
        defer { sleeper.finish() }
        container.wirePipelineStateChanges()
        func enter(_ state: PipelineState) { pipeline.state = state; pipeline.onStateChange?(state) }
        XCTAssertNil(keyboard.escape, "Other apps get Esc")
        enter(.recording)
        try keyboard.press(true)
        XCTAssertTrue(pipeline.showsCancelHint)
        try keyboard.press(false)
        XCTAssertTrue(pipeline.isRecording && pipeline.showsCancelHint)

        // The end of the hold comes first, the release that was waiting right after it.
        try keyboard.press(true)
        try await sleeper.expect(DictationPipeline.cancelHoldSeconds)
        sleeper.finish()
        try await sleeper.expect(DictationPipeline.cancelSettleSeconds)
        try keyboard.press(false)
        sleeper.finish(DictationPipeline.cancelSettleSeconds)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(pipeline.isRecording && pipeline.showsCancelHint)

        // Held, although nobody may read the keyboard: `keyIsDown` says no throughout.
        try keyboard.press(true)
        try await sleeper.expect(DictationPipeline.cancelHoldSeconds)
        sleeper.finish()
        try await sleeper.expect(DictationPipeline.cancelSettleSeconds)
        XCTAssertTrue(pipeline.isRecording)
        sleeper.finish()
        let deadline = Date().addingTimeInterval(10)
        while pipeline.isRecording, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pipeline.state, .idle)
        XCTAssertFalse(pipeline.showsCancelHint)
        XCTAssertNotNil(keyboard.escape, "The rest of the press is still Glyvox's")
        try keyboard.press(false)
        XCTAssertNil(keyboard.escape)

        // Someone locks the Mac while Esc is held.
        enter(.recording)
        try keyboard.press(true)
        let session = NotificationCenter()
        container.watchPresence(ScreenPresence(workspace: NotificationCenter(), session: session, settle: {}, sessionIsAway: { true }))
        session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        XCTAssertFalse(pipeline.showsCancelHint)
        XCTAssertNil(keyboard.escape)
    }

    /// The app's own wiring for a shortcut that is held to talk (AD-399): Dictation, Edit and a profile.
    func testEscWithAHeldShortcutReachesThePipeline() async throws {
        let keyboard = Keyboard(), sleeper = Sleeper()
        let fixture = IsolatedContainer(hotkeys: keyboard.system)
        defer { fixture.tearDown() }
        let container = fixture.container, pipeline = container.pipeline, settings = container.settings
        pipeline.clock.sleep = { try? await sleeper.wait($0) }
        defer { sleeper.finish() }
        container.wirePipelineStateChanges()
        func enter(_ state: PipelineState) { pipeline.state = state; pipeline.onStateChange?(state) }
        let control = Hotkey.maskControl, option = Hotkey.maskAlternate
        settings.hotkey = .optionSpace
        settings.editHotkey = Hotkey(keyCode: 14, modifiers: control | option)
        settings.profileHotkeys = [ProfileHotkey(profileID: container.profiles.profiles[0].id, hotkey: Hotkey(keyCode: 14, modifiers: control))]
        container.hotkeys.apply(settings.hotkey)
        container.hotkeys.applyExtras(container.extraHotkeyBindings)

        for (shortcut, modifiers) in [(Hotkey.optionSpace, option), (settings.editHotkey!, control | option), (settings.profileHotkeys[0].hotkey!, control)] {
            let escape = Hotkey(keyCode: 53, modifiers: modifiers)
            try keyboard.press(true, shortcut)
            XCTAssertNil(keyboard.ids[escape], "Nothing records yet")
            enter(.recording)
            XCTAssertEqual(keyboard.escapes, [.escape, escape])
            try keyboard.press(true, escape)
            XCTAssertTrue(pipeline.showsCancelHint)
            try keyboard.press(false, escape)
            XCTAssertTrue(pipeline.isRecording)

            // The shortcut is let go while Esc is down, and the hold goes on for the same dictation.
            try keyboard.press(true, escape)
            try await sleeper.expect(DictationPipeline.cancelHoldSeconds)
            try keyboard.press(false, shortcut)
            XCTAssertEqual(keyboard.escapes, [.escape, escape])
            sleeper.finish()
            try await sleeper.expect(DictationPipeline.cancelSettleSeconds)
            sleeper.finish()
            let deadline = Date().addingTimeInterval(10)
            while pipeline.isRecording, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(pipeline.state, .idle)
            try keyboard.press(false, escape)
            XCTAssertEqual(keyboard.escapes, [])
        }

        // In Toggle the shortcut comes up before anyone needs Esc.
        settings.hotkeyBehavior = .toggle
        try keyboard.press(true, .optionSpace)
        enter(.recording)
        XCTAssertEqual(keyboard.escapes, [.escape])
        try keyboard.press(false, .optionSpace)
        enter(.idle)
        XCTAssertEqual(keyboard.escapes, [])
    }

    /// The app's own wiring: whoever leaves the Mac lets go of Dictation, Edit and a profile shortcut
    /// (AD-446). macOS reports nothing here, and the next press begins again.
    func testLeavingTheMacLetsGoOfEveryShortcut() throws {
        let keyboard = Keyboard(), workspace = NotificationCenter(), session = NotificationCenter()
        let fixture = IsolatedContainer(hotkeys: keyboard.system)
        defer { fixture.tearDown() }
        let container = fixture.container, settings = container.settings
        container.watchPresence(ScreenPresence(workspace: workspace, session: session, settle: {}, sessionIsAway: { true }))
        let edit = Hotkey(keyCode: 14, modifiers: Hotkey.maskControl | Hotkey.maskAlternate)
        let profile = Hotkey(keyCode: 14, modifiers: Hotkey.maskControl)
        settings.hotkey = .optionSpace
        settings.editHotkey = edit
        settings.profileHotkeys = [ProfileHotkey(profileID: container.profiles.profiles[0].id, hotkey: profile)]
        container.hotkeys.apply(settings.hotkey)
        container.hotkeys.applyExtras(container.extraHotkeyBindings)
        var released = 0
        container.hotkeys.onRelease = { released += 1 }
        container.hotkeys.onExtraRelease = { _ in released += 1 }
        for (center, name) in [(workspace, NSWorkspace.willSleepNotification), (workspace, NSWorkspace.sessionDidResignActiveNotification),
                               (session, Notification.Name("com.apple.screenIsLocked"))] {
            for shortcut in [Hotkey.optionSpace, edit, profile] {
                released = 0
                try keyboard.press(true, shortcut)
                XCTAssertEqual(container.hotkeys.heldShortcut, shortcut)
                center.post(name: name, object: nil)
                XCTAssertNil(container.hotkeys.heldShortcut, "\(name.rawValue), \(shortcut.displayString)")
                XCTAssertEqual(released, 1)
                // The release may still be reported on the lock screen.
                try keyboard.press(false, shortcut)
                XCTAssertEqual(released, 1)
            }
        }
    }

    /// Settings and setup name Esc only where it works, and a shortcut of the person's own comes first.
    func testEscIsOfferedOnlyWhereItCancels() throws {
        let keyboard = Keyboard()
        let fixture = IsolatedContainer(hotkeys: keyboard.system)
        defer { fixture.tearDown() }
        let container = fixture.container, settings = container.settings
        XCTAssertTrue(container.escapeCancelsDictation, "⌃⌥, the default")
        let command = Hotkey(keyCode: 14, modifiers: Hotkey.maskCommand | Hotkey.maskShift)
        for shortcut in [command, Hotkey(keyCode: 54, isModifierOnly: true), Hotkey(keyCode: 63, isModifierOnly: true)] {
            settings.hotkey = shortcut
            settings.hotkeyBehavior = .hold
            XCTAssertFalse(container.escapeCancelsDictation, shortcut.displayString)
            settings.hotkeyBehavior = .toggle
            XCTAssertTrue(container.escapeCancelsDictation, shortcut.displayString)
        }
        settings.hotkeyBehavior = .hold
        settings.hotkey = .controlOption
        settings.editHotkey = Hotkey(keyCode: 53, modifiers: Hotkey.maskControl | Hotkey.maskAlternate)
        XCTAssertFalse(container.escapeCancelsDictation)

        // VoiceOver jumps to the top of the app with ⌃⌥⇧Esc.
        settings.editHotkey = nil
        settings.hotkey = Hotkey(keyCode: 0, modifiers: Hotkey.maskControl | Hotkey.maskAlternate | Hotkey.maskShift, isModifierOnly: true)
        XCTAssertTrue(container.escapeCancelsDictation)
        keyboard.voiceOverIsOn = true
        XCTAssertFalse(container.escapeCancelsDictation)
        settings.hotkey = .controlOption
        XCTAssertTrue(container.escapeCancelsDictation)
    }

    /// Sleeps until the test says so.
    @MainActor
    private final class Sleeper {
        private var waiting: [(seconds: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []

        func wait(_ seconds: TimeInterval) async throws {
            try Task.checkCancellation()
            await withCheckedContinuation { waiting.append((seconds, $0)) }
            try Task.checkCancellation()
        }
        /// Every sleep, or those of one length.
        func finish(_ seconds: TimeInterval? = nil) {
            let due = waiting.filter { seconds == nil || $0.seconds == seconds }
            waiting.removeAll { seconds == nil || $0.seconds == seconds }
            due.forEach { $0.continuation.resume() }
        }
        func expect(_ seconds: TimeInterval) async throws {
            let deadline = Date().addingTimeInterval(10)
            while !waiting.contains(where: { $0.seconds == seconds }), Date() < deadline { try await Task.sleep(for: .milliseconds(2)) }
            XCTAssertTrue(waiting.contains { $0.seconds == seconds }, "Nothing waits for \(seconds) s")
        }
    }

    /// A recording window far outside every display.
    @MainActor
    private final class Window {
        let fixture = IsolatedContainer()
        let sleeper = Sleeper()
        private let clipboard = NSPasteboard.withUniqueName()
        private(set) var controller: IndicatorPanelController!
        private(set) var spoken: [String] = []
        private(set) var layouts = 0
        private(set) var panel: NSWindow?
        var pipeline: DictationPipeline { fixture.container.pipeline }

        init(style: HUDStyle) {
            controller = IndicatorPanelController(pipeline: pipeline, style: { style }, messagePasteboard: clipboard, screenFrame: { [weak self] in
                self?.layouts += 1
                return NSRect(x: -30_000, y: -30_000, width: 800, height: 600)
            }, announce: { [weak self] text, window in
                self?.spoken.append(text)
                self?.panel = window
            }, sleep: { [sleeper] in try await sleeper.wait($0) })
        }
        func enter(_ state: PipelineState) {
            pipeline.state = state
            controller.update(for: state)
        }
        func discard() {
            pipeline.isDiscardingRecording = true
            enter(.idle)
            pipeline.isDiscardingRecording = false
        }
        func close() {
            sleeper.finish()
            controller.deliveryCompleted()
            panel?.orderOut(nil)
            clipboard.releaseGlobally()
            fixture.tearDown()
        }
    }

    /// What macOS would do with the registered Esc.
    @MainActor
    private final class Keyboard {
        private(set) var ids: [Hotkey: UInt32] = [:]
        var voiceOverIsOn = false
        var escape: UInt32? { ids[.escape] }
        /// Every combination with Esc that is registered.
        var escapes: Set<Hotkey> { Set(ids.keys.filter { $0.keyCode == Hotkey.escape.keyCode }) }

        var system: HotkeySystem {
            var system = HotkeySystem.inert
            system.notifications = NotificationCenter()
            system.registerHotKey = { hotkey, id in
                self.ids[hotkey] = id
                return { MainActor.assumeIsolated { if self.ids[hotkey] == id { self.ids[hotkey] = nil } } }
            }
            system.voiceOverIsOn = { self.voiceOverIsOn }
            return system
        }
        func press(_ down: Bool, _ hotkey: Hotkey = .escape) throws {
            CarbonHotkey.receive(id: try XCTUnwrap(ids[hotkey]), pressed: down)
        }
    }
}
