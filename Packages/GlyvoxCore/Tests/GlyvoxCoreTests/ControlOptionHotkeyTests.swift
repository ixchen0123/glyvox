import XCTest
@testable import GlyvoxCore

final class ControlOptionHotkeyTests: XCTestCase {
    private let combination = Hotkey.maskControl | Hotkey.maskAlternate

    @MainActor func testDefaultAndSavedShortcutsAndRightToLeftDisplay() {
        // DefaultAndSavedShortcuts
        do {
            let suite = "glyvox.hotkey-test.\(UUID().uuidString)"
            let defaults = TestScratch.defaults(suite)
            defer { TestScratch.removeDefaults(suite) }
            let settings = AppSettings(defaults: defaults)
            XCTAssertEqual(settings.hotkey, .controlOption)
            XCTAssertEqual(settings.hotkeyBehavior, .hold)
            XCTAssertEqual(settings.hotkey.keyCaps, ["⌃", "⌥"])

            for shortcut in [Hotkey.optionSpace, Hotkey(keyCode: 61, isModifierOnly: true), .controlOption] {
                settings.hotkey = shortcut
                XCTAssertEqual(AppSettings(defaults: defaults).hotkey, shortcut)
            }
        }
        // DisplayStringKeepsKeyOrderInsideRightToLeftText
        // Right-to-left sentences must not reorder the caps: modifiers stay ahead of the key.
        do {
            XCTAssertEqual(Hotkey.controlOption.localizedDisplayString, "\u{2066}\u{2068}⌃\u{2069} \u{2068}⌥\u{2069}\u{2069}")
            let visible = Hotkey.optionSpace.localizedDisplayString.unicodeScalars
                .filter { !(0x2066...0x2069).contains($0.value) }
            XCTAssertEqual(String(String.UnicodeScalarView(visible)), Hotkey.optionSpace.displayCaps.joined(separator: " "))
            XCTAssertEqual(Hotkey.optionSpace.displayString, "⌥ Space")
        }
    }

    /// What Esc arrives as while each kind of shortcut is held (AD-399).
    func testEscKeepsTheModifiersOfAHeldShortcut() {
        let control = Hotkey.maskControl, option = Hotkey.maskAlternate, shift = Hotkey.maskShift
        let command = Hotkey.maskCommand, fn = Hotkey.maskSecondaryFn
        let taken: [(Hotkey, UInt64)] = [
            (.controlOption, control | option), (.optionSpace, option),
            (Hotkey(keyCode: 0, modifiers: control | option | shift, isModifierOnly: true), control | option | shift),
            (Hotkey(keyCode: 14, modifiers: control | option), control | option),
            (Hotkey(keyCode: 58, isModifierOnly: true), option), (Hotkey(keyCode: 61, isModifierOnly: true), option),
            (Hotkey(keyCode: 59, isModifierOnly: true), control), (Hotkey(keyCode: 62, isModifierOnly: true), control),
            (Hotkey(keyCode: 56, isModifierOnly: true), shift), (Hotkey(keyCode: 60, isModifierOnly: true), shift),
            // F5 is saved with fn, which nobody holds.
            (Hotkey(keyCode: 96, modifiers: fn), 0), (Hotkey(keyCode: 96, modifiers: fn | control), control),
        ]
        for (shortcut, modifiers) in taken {
            XCTAssertEqual(shortcut.cancelKey(), Hotkey(keyCode: 53, modifiers: modifiers), shortcut.displayString)
        }
        let left: [Hotkey] = [
            Hotkey(keyCode: 54, isModifierOnly: true), Hotkey(keyCode: 55, isModifierOnly: true), Hotkey(keyCode: 63, isModifierOnly: true),
            Hotkey(keyCode: 0, modifiers: command | option, isModifierOnly: true), Hotkey(keyCode: 0, modifiers: fn | control, isModifierOnly: true),
            Hotkey(keyCode: 14, modifiers: command | shift), Hotkey(keyCode: 49, modifiers: fn), Hotkey(keyCode: 96, modifiers: fn | command),
            Hotkey(keyCode: 53, modifiers: control | option),
        ]
        for shortcut in left { XCTAssertNil(shortcut.cancelKey(), shortcut.displayString) }
        // The person's own shortcut comes first.
        let own = Hotkey(keyCode: 53, modifiers: control | option)
        XCTAssertNil(Hotkey.controlOption.cancelKey(beside: [.optionSpace, own]))
        XCTAssertNotNil(Hotkey.optionSpace.cancelKey(beside: [.optionSpace, own]))
    }

    /// Either press/release order on either side, unrelated keys and extra modifiers, other modifiers during a hold, interruption recovery.
    func testPressStateHandlesEitherSideOrderOtherKeysAndInterruptions() {
        // EitherPressAndReleaseOrderOnEitherSide
        do {
            for control: UInt16 in [59, 62] {
                for option: UInt16 in [58, 61] {
                    for order in [[control, option], [option, control]] {
                        for released in [control, option] {
                            var state = HotkeyPressState()
                            let firstFlags = Hotkey.modifierFlag(for: order[0])!
                            XCTAssertNil(state.handle(.flagsChanged, hotkey: .controlOption,
                                                      keyCode: order[0], flags: firstFlags).transition)
                            let press = state.handle(.flagsChanged, hotkey: .controlOption,
                                                     keyCode: order[1], flags: combination)
                            XCTAssertEqual(press.transition, .pressed)
                            XCTAssertFalse(press.consumesEvent)
                            XCTAssertNil(state.handle(.flagsChanged, hotkey: .controlOption,
                                                      keyCode: order[1], flags: combination).transition)

                            let remaining = combination & ~Hotkey.modifierFlag(for: released)!
                            let release = state.handle(.flagsChanged, hotkey: .controlOption,
                                                       keyCode: released, flags: remaining)
                            XCTAssertEqual(release.transition, .released)
                            XCTAssertFalse(release.consumesEvent)
                            XCTAssertFalse(state.isDown)
                            // Re-holding the released modifier starts the next dictation.
                            XCTAssertEqual(state.handle(.flagsChanged, hotkey: .controlOption,
                                                        keyCode: released, flags: combination).transition, .pressed)
                        }
                    }
                }
            }
        }
        // UnrelatedKeysAndExtraModifiersDoNotStartRecording
        do {
            var state = HotkeyPressState()
            for event in [HotkeyPressState.Event.keyDown, .keyUp] {
                let result = state.handle(event, hotkey: .controlOption, keyCode: 0, flags: combination)
                XCTAssertNil(result.transition)
                XCTAssertFalse(result.consumesEvent)
            }
            XCTAssertNil(state.handle(.flagsChanged, hotkey: .controlOption, keyCode: 58,
                                      flags: combination | Hotkey.maskCommand).transition)
            XCTAssertFalse(state.isDown)
        }
        // OtherModifiersDoNotInterruptAnActiveHold
        do {
            var state = HotkeyPressState()
            _ = state.handle(.flagsChanged, hotkey: .controlOption, keyCode: 58, flags: combination)
            XCTAssertNil(state.handle(.flagsChanged, hotkey: .controlOption, keyCode: 55,
                                      flags: combination | Hotkey.maskCommand).transition)
            XCTAssertNil(state.handle(.flagsChanged, hotkey: .controlOption, keyCode: 55,
                                      flags: combination).transition)
            XCTAssertEqual(state.handle(.flagsChanged, hotkey: .controlOption, keyCode: 59,
                                        flags: Hotkey.maskAlternate).transition, .released)
        }
        // InterruptionRecoveryUsesBothModifierFlagsAndHealthyPollsDoNotRelease
        do {
            var state = HotkeyPressState()
            _ = state.handle(.flagsChanged, hotkey: .controlOption, keyCode: 58, flags: combination)
            XCTAssertNil(state.reconcile(afterInterruption: false, hotkey: .controlOption,
                                         modifierFlags: 0, keyIsDown: false))
            XCTAssertNil(state.reconcile(afterInterruption: true, hotkey: .controlOption,
                                         modifierFlags: combination, keyIsDown: false))
            XCTAssertTrue(state.isDown)
            XCTAssertEqual(state.reconcile(afterInterruption: true, hotkey: .controlOption,
                                           modifierFlags: Hotkey.maskControl, keyIsDown: true), .released)
            XCTAssertNil(state.reconcile(afterInterruption: true, hotkey: .controlOption,
                                         modifierFlags: combination, keyIsDown: true))
            XCTAssertFalse(state.isDown)
        }
    }

}
