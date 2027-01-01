import Foundation
import GlyvoxCore
import XCTest

/// Random orders of keys, interruptions and settings through the app's own shortcut code
/// (AD-328). `HotkeyViolation.Rule` lists what must hold after every step. Nothing listens to
/// the keyboard, registers a shortcut, posts a key or asks for access.
///
/// A failure prints its seed and the shortest order that still breaks the rule. Paste that order
/// into a test below to keep it. `GLYVOX_LONG_TESTS=1` runs many more seeds;
/// `GLYVOX_SEQUENCE_SEEDS=12-40` runs some again.
@MainActor
final class HotkeySequenceTests: XCTestCase {
    func testRandomOrdersNeverLoseAKeyOrARelease() {
        let environment = ProcessInfo.processInfo.environment
        let isLong = environment["GLYVOX_LONG_TESTS"] == "1"
        var seeds: ClosedRange<UInt64> = 1...(isLong ? 20_000 : 300)
        if let range = environment["GLYVOX_SEQUENCE_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }), let first = range.first,
           let last = range.last, first <= last { seeds = first...last }

        var failures: [(seed: UInt64, steps: [HotkeyStep], violation: HotkeyViolation)] = []
        var reached: [String: Int] = [:]
        for seed in seeds {
            let steps = HotkeySequenceGenerator.steps(seed: seed)
            if let result = Self.violation(in: steps, reached: &reached) {
                failures.append((seed, Array(steps.prefix(result.count)), result.violation))
            }
        }
        // Situations count sequences, steps count each time one did something.
        let expected = HotkeySequenceWorld.Situation.allCases.map(\.rawValue) + HotkeyStep.names.map { "." + $0 }
        let report = expected.map { "\($0) \(reached[$0] ?? 0)" }.joined(separator: ", ")
        XCTContext.runActivity(named: "\(seeds.count) sequences reached: \(report)") { _ in }
        if seeds.count >= 2000 {
            let missing = expected.filter { reached[$0] == nil }
            XCTAssertTrue(missing.isEmpty, "The steps never reach \(missing), so these rules prove nothing there")
        }
        // One report per rule: the same fault breaks many seeds.
        for rule in HotkeyViolation.Rule.allCases {
            let found = failures.filter { $0.violation.rule == rule }
            guard let shortest = found.min(by: { $0.steps.count < $1.steps.count }) else { continue }
            let short = Self.shorten(shortest.steps, rule: rule) ?? (shortest.steps, shortest.violation)
            XCTFail("""
            \(rule.rawValue): \(found.count) of \(seeds.count) seeds, such as \(found.prefix(8).map { String($0.seed) }.joined(separator: ", "))
            \(short.violation.detail)
            [\(short.steps.map(\.description).joined(separator: ", "))]
            """)
        }
    }

    // MARK: - Orders that once broke a rule

    /// macOS reports no release for a shortcut that is no longer registered.
    func testChangingAHeldShortcutEndsItsRecording() {
        assertHolds([.shortcut(.optionSpace), .down(.option), .down(.space), .practice(true)])
        assertHolds([.shortcut(.optionSpace), .down(.option), .down(.space), .shortcut(.rightOption), .letGo])
    }

    func testSleepAnotherUserAndTheLockEndAHeldRecording() {
        for shortcut in HotkeyStep.Shortcut.allCases {
            for away in Self.departures {
                assertHolds([.shortcut(shortcut)] + shortcut.keys.map(HotkeyStep.down) + [away])
            }
        }
    }

    /// Nobody saw the keys come up, so the first press after unlocking the Mac looked like the one
    /// before and did nothing, above all with a single key such as right ⌥ (AD-446). One that waited
    /// out its trigger delay when the person left starts nothing.
    func testTheFirstPressAfterComingBackWorks() throws {
        for shortcut in HotkeyStep.Shortcut.allCases {
            let other = shortcut == .fnSpace ? HotkeyStep.Shortcut.rightOption : .fnSpace
            for setUp: [HotkeyStep] in [[.shortcut(shortcut)], [.shortcut(other), .extras([shortcut])]] {
                for (delay, toggles) in [(0, false), (0, true), (500, false)] {
                    for away in Self.departures {
                        let keys = shortcut.keys.map(HotkeyStep.down), name = "\(shortcut), delay \(delay), toggles \(toggles), \(away)"
                        let world = HotkeySequenceWorld()
                        defer { world.close() }
                        let before = setUp + [.delay(ms: delay), .toggles(toggles)] + keys + [.wait(ms: 100), away]
                        for step in before { try world.run(step) }
                        XCTAssertEqual(world.began, delay == 0 ? [shortcut] : [], name)
                        // In Toggle no held key keeps the recording going, and the next press ends it.
                        XCTAssertEqual(world.isRecording, toggles, name)
                        for step in [.processed] + keys + [.wait(ms: 600)] { try world.run(step) }
                        XCTAssertEqual(world.began.count, delay == 0 && !toggles ? 2 : 1, name)
                        XCTAssertEqual(world.isRecording, !toggles, name)
                        try world.run(.letGo)
                        XCTAssertFalse(world.isRecording, name)
                    }
                }
            }
        }
    }

    /// ⌃⌥ is part of ⌃⌥E: E must neither stop what ⌃⌥ records nor count as another press.
    func testAShortcutInsideALongerOneStaysOneHold() {
        for toggles in [false, true] {
            assertHolds([.extras([.controlOptionE]), .toggles(toggles), .down(.control), .down(.option), .down(.e), .up(.e), .wait(ms: 700), .letGo])
        }
        assertHolds([.shortcut(.controlOptionE), .extras([.controlOption]), .down(.control), .down(.option), .down(.e), .up(.control)])
        assertHolds([.extras([.controlOptionShift]), .down(.control), .down(.option), .down(.shift), .up(.shift), .wait(ms: 700), .letGo])
        assertHolds([.shortcut(.fnSpace), .extras([.controlOptionShift, .controlOption]), .down(.control), .down(.option), .down(.shift), .up(.shift), .wait(ms: 700), .letGo])
        assertHolds([.shortcut(.optionSpace), .extras([.rightOption]), .down(.rightOption), .down(.space), .up(.space), .wait(ms: 700), .letGo])
    }

    /// The monitor of ⌃⌥E holds E back, so the one of ⌃⌥ never sees it.
    func testALongerShortcutCancelsAShorterOneThatWaits() {
        assertHolds([.shortcut(.fnSpace), .extras([.controlOption, .controlOptionE]), .delay(ms: 200),
                     .down(.control), .down(.option), .down(.e), .wait(ms: 700), .letGo])
    }

    /// Settings warns about exactly the shortcuts that cannot start (AD-330): pressing their keys
    /// in the order they are printed starts the shorter one, and only a trigger delay changes that.
    func testSettingsExplainsAShortcutThatAnotherOneStartsFirst() throws {
        var warned = 0
        for main in HotkeyStep.Shortcut.allCases {
            for extra in HotkeyStep.Shortcut.allCases where extra != main {
                for (pressed, other) in [(extra, main), (main, extra)] {
                    for delay in [0, 200] {
                        let world = HotkeySequenceWorld()
                        defer { world.close() }
                        for step in [.shortcut(main), .extras([extra]), .delay(ms: delay)] + pressed.keys.map(HotkeyStep.down) + [.wait(ms: 700)] {
                            try world.run(step)
                        }
                        let explained = world.overlap(for: pressed)
                        XCTAssertEqual(world.began.first, explained == nil ? pressed : other, "\(pressed) beside \(other), delay \(delay)")
                        if delay > 0 { XCTAssertNil(explained) }
                        guard let explained else { continue }
                        warned += 1
                        XCTAssertTrue(explained.contains(other.hotkey.localizedDisplayString), explained)
                        XCTAssertEqual(explained.contains("Dictation"), other == main, explained)
                    }
                }
            }
        }
        // ⌃⌥ inside ⌃⌥⇧ and ⌃⌥E, each as the dictation shortcut and as another one.
        XCTAssertEqual(warned, 4)
    }

    func testTheTriggerDelayStartsNothingOnceItsMonitorStopped() {
        assertHolds([.shortcut(.rightOption), .delay(ms: 500), .down(.rightOption), .wait(ms: 199), .tapsDie, .letGo, .down(.rightOption)])
        assertHolds([.shortcut(.optionSpace), .delay(ms: 500), .down(.option), .down(.space), .secureInput(true), .repeats])
    }

    /// Every state change of the dictation before used to drop a shortcut that was waiting out its
    /// trigger delay, so its words were lost without a sign (AD-378).
    func testAShortcutKeepsWaitingWhileTheDictationBeforeEnds() throws {
        for toggles in [false, true] {
            let world = HotkeySequenceWorld()
            defer { world.close() }
            let first: [HotkeyStep] = [.shortcut(.rightOption), .toggles(toggles), .delay(ms: 200), .down(.rightOption), .wait(ms: 300), .letGo]
            let stop: [HotkeyStep] = toggles ? [.down(.rightOption), .letGo] : []
            for step in first + stop + [.wait(ms: 50), .down(.rightOption), .wait(ms: 100), .processed, .wait(ms: 150)] { try world.run(step) }
            XCTAssertEqual(world.began, [.rightOption, .rightOption], "toggles \(toggles)")
            XCTAssertTrue(world.reached.contains(.startedAfterProcessing))
        }
    }

    /// The message about the dictation before closes after five seconds, which is a state change too.
    /// The key held back meanwhile still goes to the app after a short press, and to nobody otherwise.
    func testAShortcutKeepsWaitingWhileAMessageCloses() throws {
        for shortcut in [HotkeyStep.Shortcut.rightOption, .optionSpace] {
            for (held, starts) in [(50, false), (150, true)] {
                let world = HotkeySequenceWorld()
                defer { world.close() }
                let keys = shortcut.keys.map(HotkeyStep.down)
                let first: [HotkeyStep] = [.shortcut(shortcut), .delay(ms: 200)] + keys + [.wait(ms: 300), .letGo, .processed]
                let second: [HotkeyStep] = keys + [.wait(ms: 100), .messageCloses, .wait(ms: held), .letGo]
                for step in first + second { try world.run(step) }
                XCTAssertEqual(world.began.count, starts ? 2 : 1, "\(shortcut) held for \(held) ms more")
                XCTAssertEqual(world.reached.contains(.startedAfterMessage), starts)
            }
        }
    }

    /// The delay is over and the dictation before ends while the app is busy. Whichever comes first,
    /// the press either starts a dictation or is one that was ignored, never both or neither.
    func testAPressAndTheEndOfADictationAtTheSameMomentHaveOneResult() throws {
        let first: [HotkeyStep] = [.shortcut(.rightOption), .delay(ms: 200), .down(.rightOption), .wait(ms: 300), .letGo,
                                   .down(.rightOption), .wait(ms: 100), .stallMain(true)]
        for (order, starts) in [([.processed, .wait(ms: 150)], true), ([.wait(ms: 150), .processed], false)] as [([HotkeyStep], Bool)] {
            let world = HotkeySequenceWorld()
            defer { world.close() }
            for step in first + order + [.stallMain(false)] { try world.run(step) }
            XCTAssertEqual(world.began.count, starts ? 2 : 1)
            XCTAssertEqual(world.reached.contains(.delayedWhileProcessing), !starts)
        }
    }

    /// In Toggle too: during processing the next press starts a dictation or is ignored, and neither
    /// may come from keys that were only passing by.
    func testTheTriggerDelayAppliesDuringProcessing() throws {
        for (held, counts) in [(100, false), (300, true)] {
            let world = HotkeySequenceWorld()
            defer { world.close() }
            for step: HotkeyStep in [.shortcut(.rightOption), .toggles(true), .delay(ms: 200), .down(.rightOption), .wait(ms: 300), .letGo,
                                     .down(.rightOption), .letGo, .down(.rightOption), .wait(ms: held), .letGo] { try world.run(step) }
            XCTAssertEqual(world.reached.contains(.delayedWhileProcessing), counts, "held for \(held) ms")
        }
    }

    /// Seed 320: a check that comes while the input thread is busy has not seen that the key came up.
    func testAKeyPressedAgainBeforeAnyCheckIsLeftOut() {
        assertHolds([.extras([.rightOption, .controlOptionE]), .delay(ms: 500), .down(.control), .down(.option), .down(.e), .stallInput(true),
                     .up(.e), .switchApp, .secureInput(true), .access(.someApps), .down(.e)])
    }

    func testLosingAccessWhileTheTriggerDelayRunsStartsNothing() {
        assertHolds([.delay(ms: 500), .down(.option), .down(.control), .access(.someApps), .down(.shift), .wait(ms: 700)])
    }

    func testAPasswordFieldNeverKeepsARecordingOrAKey() {
        assertHolds([.shortcut(.fnSpace), .down(.fn), .down(.space), .secureInput(true), .letGo])
        assertHolds([.shortcut(.optionSpace), .delay(ms: 500), .down(.option), .down(.space), .secureInput(true), .letGo])
    }

    func testLettingGoWhileAMonitorIsRestoredEndsTheRecording() {
        assertHolds([.shortcut(.controlOption), .down(.control), .down(.option), .tapsTimeOut, .letGoDuringCheck])
    }

    /// Letting go of ⇧ first leaves ⌃⌥, and letting go of one ⌥ leaves the other: nobody pressed anything.
    func testLettingGoOfMoreKeysStartsNothing() {
        assertHolds([.toggles(true), .down(.shift), .down(.control), .down(.option), .up(.shift), .wait(ms: 700)])
        assertHolds([.down(.option), .down(.rightOption), .down(.shift), .down(.control), .up(.shift), .up(.option), .wait(ms: 700)])
    }

    /// Esc cancels only when held (AD-384), and the app in front must not get the rest of that press:
    /// neither when the recording is gone nor when it ended by itself meanwhile.
    func testEscBelongsToGlyvoxUntilItComesUp() throws {
        let recording: [HotkeyStep] = [.shortcut(.rightOption), .toggles(true), .down(.rightOption), .wait(ms: 300), .letGo]
        let held: [HotkeyStep] = [.down(.escape), .wait(ms: 700), .repeats, .wait(ms: 200), .repeats, .up(.escape)]
        let ended: [HotkeyStep] = [.down(.escape), .wait(ms: 200), .down(.rightOption), .up(.rightOption)]
        let late: [HotkeyStep] = [.down(.escape), .wait(ms: 820), .up(.escape), .wait(ms: 100)]
        for (steps, situation) in [(late, HotkeySequenceWorld.Situation.escTapped), (held, .escHeld), (ended + [.wait(ms: 700), .up(.escape)], .escHeldPastTheEnd),
                                   (ended + [.up(.escape), .wait(ms: 700)], .escTapped)] {
            assertHolds(recording + steps + [.down(.escape), .up(.escape)])
            let world = HotkeySequenceWorld()
            defer { world.close() }
            for step in recording + steps { try world.run(step) }
            XCTAssertEqual(world.reached.intersection([.escTapped, .escHeld, .escHeldPastTheEnd]), [situation])
        }
        assertHolds(recording + [.down(.escape), .wait(ms: 200), .sleep, .down(.escape), .up(.escape)])
        // The recording ends in the same busy moment in which Esc goes down.
        assertHolds([.down(.control), .down(.option), .stallMain(true), .letGo, .down(.escape)])
    }

    /// Esc arrives together with the modifiers of the shortcut that is held to talk, which macOS treats
    /// as other keys than Esc alone (AD-399). A tap changes nothing, a full hold cancels.
    func testEscWorksWhileTheShortcutIsHeld() throws {
        for shortcut in HotkeyStep.Shortcut.allCases {
            for isExtra in [false, true] {
                let other = HotkeyStep.Shortcut.fnSpace == shortcut ? HotkeyStep.Shortcut.rightOption : .fnSpace
                let setUp: [HotkeyStep] = isExtra ? [.shortcut(other), .extras([shortcut])] : [.shortcut(shortcut)]
                for delay in [0, 200] {
                    let press = setUp + [.delay(ms: delay)] + shortcut.keys.map(HotkeyStep.down) + [.wait(ms: 700)]
                    for (held, situation) in [(300, HotkeySequenceWorld.Situation.escTappedWhileHolding), (900, .escHeldWhileHolding)] {
                        let steps = press + [.down(.escape), .repeats, .wait(ms: held), .repeats, .up(.escape), .wait(ms: 900)]
                        assertHolds(steps + [.letGo, .down(.escape), .up(.escape)])
                        let world = HotkeySequenceWorld()
                        defer { world.close() }
                        for step in steps { try world.run(step) }
                        // fn cannot be registered, so the app in front gets Esc as before.
                        XCTAssertEqual(world.reached.intersection([.escTappedWhileHolding, .escHeldWhileHolding, .escHeldAfterLettingGo]),
                                       shortcut == .fnSpace ? [] : [situation], "\(shortcut), delay \(delay)")
                        XCTAssertEqual(world.isRecording, shortcut == .fnSpace || situation == .escTappedWhileHolding, "\(shortcut), delay \(delay)")
                    }
                }
            }
        }
    }

    /// The recording ends with the shortcut, but Esc went down for it (AD-384): still held after 0.8
    /// seconds it cancels that dictation, let go earlier it cancels nothing. Until it comes up the app
    /// in front gets none of it.
    func testLettingGoOfTheShortcutFirstKeepsTheHoldOfEsc() throws {
        for shortcut in HotkeyStep.Shortcut.allCases where shortcut != .fnSpace {
            for (held, cancels) in [(300, false), (900, true)] {
                let steps: [HotkeyStep] = [.shortcut(shortcut)] + shortcut.keys.map(HotkeyStep.down) + [.wait(ms: 700), .down(.escape), .wait(ms: 100)]
                    + shortcut.keys.map(HotkeyStep.up) + [.wait(ms: held), .repeats, .up(.escape)]
                assertHolds(steps + [.down(.escape), .up(.escape)])
                let world = HotkeySequenceWorld()
                defer { world.close() }
                for step in steps { try world.run(step) }
                XCTAssertEqual(world.reached.contains(.escHeldAfterLettingGo), cancels, "\(shortcut)")
                XCTAssertEqual(world.isIdle, cancels, "\(shortcut)")
                XCTAssertFalse(world.reached.contains(.escHeldWhileHolding))
            }
        }
    }

    /// Whoever leaves the Mac, changes the shortcut or lets go gets Esc back at once.
    func testEscWithTheShortcutEndsWithTheRecording() {
        let recording: [HotkeyStep] = [.down(.control), .down(.option), .wait(ms: 300)]
        for end: HotkeyStep in Self.departures + [.shortcut(.rightOption), .toggles(true), .recorder(true), .practice(true), .quit] {
            assertHolds(recording + [end, .down(.escape), .up(.escape)])
            assertHolds(recording + [.down(.escape), .wait(ms: 200), end, .wait(ms: 700), .up(.escape), .down(.escape), .up(.escape)])
        }
        // The shortcut comes up in the same busy moment in which Esc goes down.
        assertHolds(recording + [.stallMain(true), .up(.option), .down(.escape)])
        assertHolds(recording + [.stallMain(true), .down(.escape), .up(.option), .wait(ms: 900), .stallMain(false), .up(.escape)])
    }

    /// macOS may report the key once more when the modifiers come up. It is one press, and it ends
    /// when either of the two reports that the key came up.
    func testBothKindsOfEscMakeOnePress() {
        var system = HotkeySystem.inert
        let registered = RegisteredIDs()
        system.registerHotKey = { hotkey, id in
            XCTAssertNil(registered.ids[hotkey], "macOS refuses the same keys twice")
            registered.ids[hotkey] = id
            return { MainActor.assumeIsolated { registered.ids[hotkey] = nil } }
        }
        let together = Hotkey(keyCode: 53, modifiers: Hotkey.maskControl | Hotkey.maskAlternate)
        func receive(_ hotkey: Hotkey, _ pressed: Bool) { CarbonHotkey.receive(id: registered.ids[hotkey] ?? 0, pressed: pressed) }
        let escape = EscapeKey(system: system)
        var heard: [String] = []
        escape.onPress = { heard.append("press") }
        escape.onRelease = { heard.append("release") }
        escape.onInterruption = { heard.append("interruption") }

        escape.hold(.escape)
        escape.listen(true, isRecording: true)
        XCTAssertEqual(Set(registered.ids.keys), [.escape], "F5 has no modifiers")
        escape.listen(false)
        escape.hold(together)
        XCTAssertEqual(registered.ids.count, 0, "Nothing records")
        escape.listen(true)
        XCTAssertEqual(Set(registered.ids.keys), [.escape], "A text that waits to be sent needs Esc alone")
        escape.listen(true, isRecording: true)
        XCTAssertEqual(Set(registered.ids.keys), [.escape, together])

        for (first, second) in [(together, Hotkey.escape), (Hotkey.escape, together)] {
            for last in [first, second] {
                heard = []
                receive(first, true)
                receive(second, true)
                XCTAssertTrue(escape.isDown)
                XCTAssertEqual(heard, ["press"])
                receive(last, false)
                XCTAssertFalse(escape.isDown)
                receive(last == first ? second : first, false)
                XCTAssertEqual(heard, ["press", "release"])
            }
        }

        // The shortcut is let go and the recording ends while Esc is down: both stay until it comes up.
        heard = []
        receive(together, true)
        escape.hold(nil)
        escape.listen(false)
        XCTAssertEqual(Set(registered.ids.keys), [.escape, together])
        receive(together, false)
        XCTAssertEqual(registered.ids.count, 0)
        XCTAssertEqual(heard, ["press", "release"])

        // Leaving ends the press once, whichever began it.
        for key in [together, Hotkey.escape] {
            heard = []
            escape.hold(together)
            escape.listen(true, isRecording: true)
            receive(key, true)
            escape.leave()
            XCTAssertEqual(heard, ["press", "interruption"])
            XCTAssertEqual(registered.ids.count, 0)
        }

        // A shortcut the person sets to the same keys gets them at once.
        heard = []
        escape.listen(true, isRecording: true)
        receive(together, true)
        escape.yield(to: [.controlOption, together])
        XCTAssertEqual(Set(registered.ids.keys), [.escape])
        XCTAssertEqual(heard, ["press", "interruption"])
        escape.leave()
    }

    /// macOS 15.0 refuses ⌥ with Esc. Esc alone goes on working and nothing else changes.
    func testARefusedRegistrationLeavesEscAlone() {
        var system = HotkeySystem.inert
        let registered = RegisteredIDs()
        system.registerHotKey = { hotkey, id in
            guard hotkey == .escape else { return nil }
            registered.ids[hotkey] = id
            return {}
        }
        let escape = EscapeKey(system: system)
        var heard: [String] = []
        escape.onPress = { heard.append("press") }
        escape.onRelease = { heard.append("release") }
        escape.hold(Hotkey(keyCode: 53, modifiers: Hotkey.maskAlternate))
        escape.listen(true, isRecording: true)
        CarbonHotkey.receive(id: registered.ids[.escape] ?? 0, pressed: true)
        CarbonHotkey.receive(id: registered.ids[.escape] ?? 0, pressed: false)
        XCTAssertEqual(heard, ["press", "release"])
        escape.leave()
    }

    /// Leaving is no release: nobody can say whether Esc is still held.
    func testLeavingInterruptsAHeldEsc() {
        var system = HotkeySystem.inert
        let registered = RegisteredID()
        system.registerHotKey = { _, id in registered.id = id; return {} }
        let escape = EscapeKey(system: system)
        var heard: [String] = []
        escape.onPress = { heard.append("press") }
        escape.onRelease = { heard.append("release") }
        escape.onInterruption = { heard.append("interruption") }
        escape.listen(true)
        CarbonHotkey.receive(id: registered.id, pressed: true)
        XCTAssertTrue(escape.isDown, "The keyboard itself, which nobody may be allowed to read, says no")
        CarbonHotkey.receive(id: registered.id, pressed: false)
        XCTAssertEqual(heard, ["press", "release"])
        XCTAssertFalse(escape.isDown)
        CarbonHotkey.receive(id: registered.id, pressed: true)
        escape.leave()
        XCTAssertEqual(heard, ["press", "release", "press", "interruption"])
    }

    private static let departures: [HotkeyStep] = [.sleep, .switchUser, .lock(hidesKeys: true), .lock(hidesKeys: false)]

    private func assertHolds(_ steps: [HotkeyStep], file: StaticString = #filePath, line: UInt = #line) {
        var reached: [String: Int] = [:]
        guard let result = Self.violation(in: steps, reached: &reached) else { return }
        XCTFail("\(result.violation.rule.rawValue): \(result.violation.detail), after step \(result.count)", file: file, line: line)
    }

    /// Otherwise the shortcut would stay held, and no shortcut would start anything again.
    func testAPressAfterAReleaseThatCarbonNeverReportedCountsAgain() {
        var system = HotkeySystem.live
        system.notifications = NotificationCenter()
        let registered = RegisteredID()
        system.registerHotKey = { _, id in registered.id = id; return {} }
        let hotkey = CarbonHotkey(system: system)
        var heard: [String] = []
        hotkey.onPress = { heard.append("press") }
        hotkey.onRelease = { heard.append("release") }
        XCTAssertTrue(hotkey.register(.optionSpace))
        CarbonHotkey.receive(id: registered.id, pressed: true)
        CarbonHotkey.receive(id: registered.id, pressed: true)
        XCTAssertTrue(heard == ["press", "release", "press"], "\(heard)")
        hotkey.unregister()
    }

    @MainActor
    private final class RegisteredID { var id: UInt32 = 0 }
    @MainActor
    private final class RegisteredIDs { var ids: [Hotkey: UInt32] = [:] }

    // MARK: - Running

    /// Runs `steps`, then ends every interruption. Nil when every rule held.
    private static func violation(in steps: [HotkeyStep], reached: inout [String: Int]) -> (violation: HotkeyViolation, count: Int)? {
        let world = HotkeySequenceWorld()
        defer {
            for situation in world.reached { reached[situation.rawValue, default: 0] += 1 }
            for (step, count) in world.acted { reached["." + step, default: 0] += count }
            world.close()
        }
        var done = 0
        do {
            for step in steps {
                done += 1
                try world.run(step)
            }
            try world.finish()
            return nil
        } catch let violation as HotkeyViolation {
            return (violation, done)
        } catch {
            return (HotkeyViolation(rule: .works, detail: "The test itself failed: \(error)"), done)
        }
    }

    /// Removes steps, large runs first, while the same rule still breaks.
    private static func shorten(_ failing: [HotkeyStep], rule: HotkeyViolation.Rule) -> (steps: [HotkeyStep], violation: HotkeyViolation)? {
        var steps = failing, ignored: [String: Int] = [:]
        var last: HotkeyViolation?
        var size = max(1, steps.count / 2)
        while true {
            var start = 0, removedAny = false
            while start < steps.count {
                var fewer = steps
                fewer.removeSubrange(start..<min(start + size, steps.count))
                if let result = violation(in: fewer, reached: &ignored), result.violation.rule == rule {
                    (steps, last, removedAny) = (Array(fewer.prefix(result.count)), result.violation, true)
                } else { start += size }
            }
            if size > 1 { size /= 2 } else if !removedAny { break }
        }
        return last.map { (steps, $0) }
    }
}

/// The same seed always gives the same steps, on every Mac.
struct HotkeySequenceGenerator {
    private var state: UInt64

    private mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    private mutating func pick<T>(_ choices: [(Int, T)]) -> T {
        var left = Int(next() % UInt64(choices.reduce(0) { $0 + $1.0 }))
        for (weight, value) in choices {
            if left < weight { return value }
            left -= weight
        }
        return choices[choices.count - 1].1
    }

    private mutating func chance(_ percent: UInt64) -> Bool { next() % 100 < percent }
    private mutating func any<T>(_ choices: [T]) -> T { choices[Int(next() % UInt64(choices.count))] }

    /// Steps come in short scenes, since a purely random order rarely completes a shortcut.
    static func steps(seed: UInt64) -> [HotkeyStep] {
        // Never a multiple of the step above: seeds would then share one stream, each a value later.
        var random = HotkeySequenceGenerator(state: seed)
        let interruptions = random.pick([(1, UInt64(0)), (3, 12), (2, 30)])
        var main = random.any(HotkeyStep.Shortcut.allCases)
        var extras = random.extras(beside: main)
        var steps: [HotkeyStep] = [.shortcut(main), .extras(extras), .delay(ms: random.any([0, 0, 200, 500])), .toggles(random.chance(35))]
        for _ in 0..<(2 + random.next() % 5) {
            if random.chance(15) {
                main = random.any(HotkeyStep.Shortcut.allCases.filter { !extras.contains($0) })
                steps.append(.shortcut(main))
            }
            if random.chance(10) { extras = random.extras(beside: main); steps.append(.extras(extras)) }
            for step in random.scene(random.any([main] + extras)) {
                if random.chance(interruptions) { steps.append(random.interruption()) }
                steps.append(step)
            }
        }
        return steps
    }

    private mutating func extras(beside main: HotkeyStep.Shortcut) -> [HotkeyStep.Shortcut] {
        var left = HotkeyStep.Shortcut.allCases.filter { $0 != main }, extras: [HotkeyStep.Shortcut] = []
        for _ in 0..<any([0, 1, 2, 3]) { extras.append(left.remove(at: Int(next() % UInt64(left.count)))) }
        return extras
    }

    private mutating func scene(_ shortcut: HotkeyStep.Shortcut) -> [HotkeyStep] {
        if chance(12) { return escape(shortcut) }
        if chance(12) { return escapeWhileHolding(shortcut) }
        var keys = shortcut.keys
        // Modifiers go down in any order, the key last.
        if keys.count > 2 || shortcut.hotkey.isModifierOnly, chance(50) { keys.swapAt(0, 1 % keys.count) }
        var steps = keys.map(HotkeyStep.down)
        let hold = pick([(2, 40), (2, 199), (1, 200), (3, 260), (2, 700), (1, 2500)])
        switch pick([(5, 0), (2, 1), (2, 2), (1, 3), (1, 4)]) {
        case 0: steps += [.wait(ms: hold)]
        case 1: steps += [.wait(ms: hold), .repeats, .repeats, .wait(ms: hold)]
        // Another key while the shortcut is held, or one more modifier.
        case 2: steps += [.wait(ms: any([10, 300])), .down(.a), .wait(ms: 20), .up(.a), .wait(ms: hold)]
        case 3: steps += [.wait(ms: any([10, 300])), .down(any([.shift, .command])), .wait(ms: hold), .up(any([.shift, .command]))]
        default: steps = [.down(any([.shift, .command])), .down(.a), .up(.a)] + steps + [.wait(ms: hold), .up(any([.shift, .command]))]
        }
        // The dictation before ends, or its message closes, while this shortcut waits out its trigger delay.
        if chance(15) { steps.insert(contentsOf: [.wait(ms: 50), .processed], at: steps.count - 1) }
        if chance(15) { steps.insert(contentsOf: [.wait(ms: 50), .messageCloses], at: steps.count - 1) }
        if chance(25) { steps.append(interruption()) }
        if chance(5) { steps += [.tapsTimeOut, .letGoDuringCheck] }
        steps += chance(50) ? [.letGo] : (chance(50) ? keys : keys.reversed()).map(HotkeyStep.up)
        if chance(70) { steps.append(.letGo) }
        if chance(75) { steps.append(.processed) }
        if chance(50) { steps.append(.wait(ms: any([20, 400, 2100]))) }
        return steps
    }

    /// Esc during a recording that needs no held keys, since Glyvox listens to Esc alone.
    private mutating func escape(_ shortcut: HotkeyStep.Shortcut) -> [HotkeyStep] {
        let press = shortcut.keys.map(HotkeyStep.down) + [.wait(ms: 700), .letGo]
        let held = HotkeyStep.wait(ms: any([50, 300, 900]))
        let middle: [HotkeyStep] = switch next() % 4 {
        case 0: press
        case 1: [any([.sleep, .switchUser, lock(), .repeats])]
        default: [.repeats]
        }
        return [.processed, .toggles(true)] + press + [.down(.escape), held] + middle + [held, .up(.escape), .processed]
    }

    /// Esc while the shortcut is held to talk, let go in either order (AD-399).
    private mutating func escapeWhileHolding(_ shortcut: HotkeyStep.Shortcut) -> [HotkeyStep] {
        let held = HotkeyStep.wait(ms: any([50, 300, 900]))
        let middle: [HotkeyStep] = switch next() % 5 {
        case 0: [.up(any(shortcut.keys))]
        case 1: shortcut.keys.map(HotkeyStep.up)
        case 2: [any([.sleep, .switchUser, lock(), .processed, .stallMain(true)])]
        default: [.repeats]
        }
        return [.processed, .toggles(false)] + shortcut.keys.map(HotkeyStep.down) + [.wait(ms: 700), .down(.escape), held] + middle
            + [held, .up(.escape), .stallMain(false), .letGo, .processed]
    }

    private mutating func lock() -> HotkeyStep { .lock(hidesKeys: chance(70)) }

    private mutating func interruption() -> HotkeyStep {
        switch next() % 26 {
        case 0: .click
        case 1: .switchApp
        case 2, 3: .wait(ms: any([10, 150, 600, 2100]))
        case 4: .delay(ms: any([0, 200, 500]))
        case 5: .toggles(chance(50))
        case 6: .recorder(chance(50))
        case 7: .practice(chance(40))
        case 8, 9: .access(any([.full, .full, .someApps, .none]))
        case 10: .tapsTimeOut
        case 11: .tapsDie
        case 12, 13: .secureInput(chance(50))
        case 14: .sleep
        case 15: .switchUser
        case 16: .stallMain(chance(50))
        case 17: .stallInput(chance(50))
        case 18: .otherWork(chance(40))
        case 19: .repeats
        case 20: .processed
        case 21: chance(15) ? .quit : .letGo
        case 23: .letGoDuringCheck
        case 24: lock()
        case 22: .shortcut(any(HotkeyStep.Shortcut.allCases))
        default: .down(any(HotkeyStep.Key.allCases))
        }
    }
}
