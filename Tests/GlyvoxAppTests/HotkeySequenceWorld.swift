import AppKit
import CoreGraphics
@testable import GlyvoxCore
import XCTest

/// One thing a person, macOS or Glyvox does around the shortcuts. `HotkeySequenceTests` runs
/// them in random orders; a failure prints them as code.
enum HotkeyStep: Equatable, Sendable, CustomStringConvertible {
    enum Key: UInt16, CaseIterable, Sendable {
        case control = 59, option = 58, rightOption = 61, shift = 56, command = 55, fn = 63, space = 49, e = 14, a = 0, escape = 53

        var flags: UInt64 {
            switch self {
            case .control: Hotkey.maskControl | 0x1
            case .option: Hotkey.maskAlternate | 0x20
            case .rightOption: Hotkey.maskAlternate | 0x40
            case .shift: Hotkey.maskShift | 0x2
            case .command: Hotkey.maskCommand | 0x8
            case .fn: Hotkey.maskSecondaryFn
            case .space, .e, .a, .escape: 0
            }
        }
        var isModifier: Bool { flags != 0 }
    }

    enum Shortcut: CaseIterable, Sendable {
        case controlOption, controlOptionShift, rightOption, optionSpace, controlOptionE, fnSpace

        var keys: [Key] {
            switch self {
            case .controlOption: [.control, .option]
            case .controlOptionShift: [.control, .option, .shift]
            case .rightOption: [.rightOption]
            case .optionSpace: [.option, .space]
            case .controlOptionE: [.control, .option, .e]
            case .fnSpace: [.fn, .space]
            }
        }
        var hotkey: Hotkey {
            if self == .rightOption { return Hotkey(keyCode: Key.rightOption.rawValue, isModifierOnly: true) }
            let key = keys.first { !$0.isModifier }
            return Hotkey(keyCode: key?.rawValue ?? 0, modifiers: keys.reduce(0) { $0 | $1.flags }, isModifierOnly: key == nil)
        }
    }

    case down(Key), up(Key), letGo
    /// The held key repeats by itself.
    case repeats
    case click, switchApp
    case wait(ms: Int)
    case shortcut(Shortcut), extras([Shortcut]), delay(ms: Int), toggles(Bool)
    case recorder(Bool), practice(Bool)
    case access(AccessibilityAccess)
    /// macOS turned the monitors off, or ended them.
    case tapsTimeOut, tapsDie
    /// The keys come up after a stopped monitor was checked and before it runs again.
    case letGoDuringCheck
    case secureInput(Bool)
    /// The keys are let go where no monitor can see it.
    case sleep, switchUser
    /// Nobody has confirmed whether keys that come up on the lock screen are still reported (AD-335).
    case lock(hidesKeys: Bool)
    case stallMain(Bool), stallInput(Bool)
    case otherWork(Bool), processed
    /// The message about the dictation before closes by itself.
    case messageCloses
    case quit

    /// Every kind of step, by its name in code.
    static let names = ["down", "up", "letGo", "repeats", "click", "switchApp", "wait", "shortcut", "extras", "delay", "toggles",
                        "recorder", "practice", "access", "tapsTimeOut", "tapsDie", "letGoDuringCheck", "secureInput", "sleep", "switchUser", "lock",
                        "stallMain", "stallInput", "otherWork", "processed", "messageCloses", "quit"]
    var name: String { String(description.dropFirst().prefix { $0 != "(" }) }

    var description: String {
        switch self {
        case .down(let key): ".down(.\(key))"
        case .up(let key): ".up(.\(key))"
        case .letGo: ".letGo"
        case .repeats: ".repeats"
        case .click: ".click"
        case .switchApp: ".switchApp"
        case .wait(let ms): ".wait(ms: \(ms))"
        case .shortcut(let shortcut): ".shortcut(.\(shortcut))"
        case .extras(let shortcuts): ".extras([\(shortcuts.map { ".\($0)" }.joined(separator: ", "))])"
        case .delay(let ms): ".delay(ms: \(ms))"
        case .toggles(let on): ".toggles(\(on))"
        case .recorder(let on): ".recorder(\(on))"
        case .practice(let on): ".practice(\(on))"
        case .access(let access): ".access(.\(access))"
        case .tapsTimeOut: ".tapsTimeOut"
        case .tapsDie: ".tapsDie"
        case .letGoDuringCheck: ".letGoDuringCheck"
        case .secureInput(let on): ".secureInput(\(on))"
        case .sleep: ".sleep"
        case .switchUser: ".switchUser"
        case .lock(let hides): ".lock(hidesKeys: \(hides))"
        case .stallMain(let on): ".stallMain(\(on))"
        case .stallInput(let on): ".stallInput(\(on))"
        case .otherWork(let on): ".otherWork(\(on))"
        case .processed: ".processed"
        case .messageCloses: ".messageCloses"
        case .quit: ".quit"
        }
    }
}

struct HotkeyViolation: Error, CustomStringConvertible {
    enum Rule: String, CaseIterable {
        case typing = "Every typed key reaches the app once and in order, unless its hold became a shortcut"
        case releases = "An app that was given a held-back key also gets its release"
        case stops = "Letting go ends the recording"
        case keepsHold = "A recording goes on while its shortcut is held"
        case threshold = "Nothing starts before the trigger delay"
        case oneAction = "One press starts one action"
        case letsGo = "A paused or ended shortcut listens to nothing"
        case works = "The next press works"
        case escape = "Esc belongs to the other apps unless a dictation records"
    }
    let rule: Rule
    let detail: String
    var description: String { "\(rule.rawValue): \(detail)" }
}

/// The app's own shortcut code on a made-up Mac: its keyboard, clock, monitors, registered
/// shortcuts and both threads. Nothing is installed, registered, asked for or posted.
@MainActor
final class HotkeySequenceWorld {
    typealias Key = HotkeyStep.Key
    typealias Shortcut = HotkeyStep.Shortcut

    /// Everything here runs on the main thread; the "input thread" is a queue the test drains.
    private final class Tap: HotkeyTap {
        let input: HotkeyInput
        var isValid = true
        nonisolated(unsafe) var isEnabled = false
        init(_ input: HotkeyInput) { self.input = input }
        func enable() { if isValid { isEnabled = true } }
        func invalidate() { isValid = false; isEnabled = false }
    }
    private struct Clock { let id: Int; var due: Double; let interval: Double?; let onInput: Bool; let action: () -> Void }
    /// From a key going down to it coming up again.
    private struct Hold {
        let key: Key
        var downs: [Int64] = []
        var up: Int64?
        var becameShortcut = false
        /// A monitor stopped during it, so what is left of the hold belongs to the app.
        var interrupted = false
        var releaseWasSeen = true
        /// macOS tells nobody that access changed, so a key held back then can be lost.
        var lostAccess = false
    }
    private struct Arrival { let sequence: Int64; let key: UInt16; let down: Bool; let made: Bool; let owesRelease: Bool }

    /// The workspace's notifications, and the ones about the lock.
    private let center = NotificationCenter(), session = NotificationCenter()
    private let started = ContinuousClock.now
    private var service: HotkeyService!
    private var escape: EscapeKey!
    private var permissions: SystemPermissions!
    private var presence: ScreenPresence!

    // The Mac.
    private var now = 1000.0
    private var clocks: [Clock] = []
    private var nextID = 0
    private var mainQueue: [@MainActor @Sendable () -> Void] = [], inputQueue: [@Sendable () -> Void] = []
    private var mainStalled = false, inputStalled = false, onInput = false
    /// A key or a timer, not other work, is what the input thread is busy with.
    private var pressing = false, transitions = 0
    private var held: Set<Key> = []
    private var taps: [Tap] = []
    private var registered: [UInt32: Hotkey] = [:], carbonDown: Set<UInt32> = []
    /// `known` follows once main has handled the switch.
    private var frontmost: pid_t = 100, known: pid_t = 100
    private var access = AccessibilityAccess.full
    private var secure = false
    private var chain = 0

    // What the apps got.
    private var holds: [Hold] = []
    private var sequence: Int64 = 0
    private var heldBack: Set<Int64> = []
    private var arrivals: [pid_t: [Arrival]] = [:]

    // Glyvox, wired as in `AppContainer.registerHotkeys`.
    private enum Dictation { case idle, recording, processing }
    private var dictation = Dictation.idle
    var isRecording: Bool { dictation == .recording }
    var isIdle: Bool { dictation == .idle }
    /// The shortcuts that began a recording, in order.
    private(set) var began: [Shortcut] = []
    private var startedBy: Shortcut?, startedByToggle = false
    private var main = Shortcut.controlOption, extras: [Shortcut] = []
    private var delay = 0, toggles = false, otherWork = false, quitting = false
    private var pressedToggles: Bool?, extraToggles: Bool?
    /// `counts` is false for a second ⌥ while the other one is held, and for what a password field hides.
    private typealias Down = (key: Key, at: Double, sequence: Int64, counts: Bool, held: UInt64)
    private var downs: [Down] = []
    private var lastDown: Down? { downs.last }
    /// The key behind the action that main is running, which it may get to much later.
    private var cause: [Down]?
    /// The shortcut whose press was acted on.
    private var pressedMain: Shortcut?
    /// Monitors stopped, and the check that runs every two seconds has not come round.
    private var isUnchecked = false
    /// Keys that came up while no monitor could hear them, since that check.
    private var unheard: Set<Key> = []
    private var usedDown: Int64?
    /// The person left since the last state change, which ends listening to Esc.
    private var hasLeft = false
    private var escHold: Int?
    private var escBeganWhileHolding = false
    /// macOS gave Glyvox a press of Esc that the main thread has not heard of yet.
    private var escapeWaits = false
    /// When a press last meant to stop a recording, which it does without the trigger delay.
    private var recordingSince = Double.infinity, recordingUntil = -Double.infinity
    /// What the shortcut that now waits out its trigger delay has waited through.
    private var waitedThrough: Set<Situation> = []
    private var presses = 0
    private var broken: HotkeyViolation?

    private(set) var acted: [String: Int] = [:]
    enum Situation: String, CaseIterable { case delayedStart, shortPress, heldThroughStop, secondShortcut, refused, missedRelease, delayedWhileProcessing, startedAfterProcessing, startedAfterMessage, escTapped, escHeld, escHeldPastTheEnd,
        // Esc went down while the shortcut that records was held (AD-399).
        escTappedWhileHolding, escHeldWhileHolding, escHeldAfterLettingGo }
    private(set) var reached: Set<Situation> = []

    init() {
        permissions = SystemPermissions(checkAccessibility: { [weak self] in Self.here { self?.access ?? .none } },
                                        checkMicrophone: { .authorized }, promptAccessibility: { XCTFail("Asked for access") })
        let system = HotkeySystem(
            now: { [weak self] in Self.here { self?.now ?? 0 } },
            instant: { [weak self, started] in Self.here { started.advanced(by: .seconds(self?.now ?? 0)) } },
            keyIsDown: { [weak self] code in Self.here { self?.held.contains { $0.rawValue == code } ?? false } },
            modifierFlags: { [weak self] in Self.here { self?.flags ?? 0 } },
            keysAreHidden: { [weak self] in Self.here { self?.secure ?? false } },
            frontmostApp: { [weak self] in self?.frontmost },
            access: { [weak self] in self?.access ?? .none },
            notifications: center,
            onInputThread: { [weak self] action in Self.here { self?.inputQueue.append(action) } },
            onMain: { [weak self] action in Self.here { self?.queueOnMain(action) } },
            timer: { [weak self] seconds, repeats, action in
                let id = Self.here { self?.addClock(seconds, repeats, action) ?? 0 }
                return { Self.here { self?.clocks.removeAll { $0.id == id } } }
            },
            post: { [weak self] event, proxy, target in
                nonisolated(unsafe) let event = event
                let isNested = proxy != nil
                Self.here { self?.replay(event, nested: isNested, target: target) }
            },
            makeTap: { [weak self] in self?.install($0) },
            registerHotKey: { [weak self] hotkey, id in self?.register(hotkey, id: id) })
        service = HotkeyService(permissions: permissions, system: system)
        escape = EscapeKey(system: system)
        // Nothing here waits for the person to come back.
        presence = ScreenPresence(workspace: center, session: session, settle: { throw CancellationError() }, sessionIsAway: { false },
                                  uptime: { 0 }, displayIsAsleep: { false }, holdDisplays: { {} })
        // As in `AppContainer.watchPresence`.
        presence.onLeave = { [weak self] in
            guard let self else { return }
            interruptHolds()
            service.endHolds()
            escape.leave()
            hasLeft = true
        }
        permissions.accessibilityDidChange = { [weak self] in self?.interruptHolds()
            self?.service.refreshPermissionState() }
        wire()
        addClock(2, true) { [weak self] in Self.here {
            self?.isUnchecked = false
            // The check reads the keys on the input thread, so it learns nothing while that one is busy.
            if self?.inputStalled == false { self?.unheard = [] }
            self?.permissions.refresh()
        } }
        apply()
        settle()
    }

    /// Every call comes from this thread; the system's closures only cannot say so in their types.
    private nonisolated static func here<T: Sendable>(_ body: @MainActor @Sendable () -> T) -> T { MainActor.assumeIsolated(body) }

    /// What Settings says about shortcuts that share keys (AD-330).
    func overlap(for shortcut: Shortcut) -> String? {
        service.overlap(for: shortcut == main ? nil : actions[shortcut])
    }

    func close() {
        service.suspended = true
        service.onPress = nil
        service.onRelease = nil
        service = nil
        presence = nil
        escape.leave()
        escape = nil
        clocks = []
        inputQueue = []
        mainQueue = []
    }

    private var flags: UInt64 { held.reduce(0) { $0 | $1.flags } }

    // MARK: - Threads and time

    private func queueOnMain(_ action: @escaping @MainActor @Sendable () -> Void) {
        guard pressing else { return mainQueue.append(action) }
        transitions += 1
        onMain(action)
    }

    private func onMain(_ action: @escaping @MainActor @Sendable () -> Void) {
        mainQueue.append { [weak self, downs] in
            self?.cause = downs
            action()
            self?.cause = nil
        }
    }

    /// The hold whose key was being held back has become a shortcut.
    private func markShortcut() {
        for index in holds.indices where holds[index].up == nil && holds[index].downs.contains(where: heldBack.contains)
            && !holds[index].downs.contains(where: { arrived($0) > 0 }) { holds[index].becameShortcut = true }
    }

    @discardableResult
    private func addClock(_ seconds: Double, _ repeats: Bool, _ action: @escaping @Sendable () -> Void) -> Int {
        nextID += 1
        clocks.append(Clock(id: nextID, due: now + seconds, interval: repeats ? seconds : nil, onInput: onInput, action: action))
        return nextID
    }

    private func onInputThread(pressing isPress: Bool = false, _ work: () -> Void) {
        let before = (onInput, pressing)
        (onInput, pressing) = (true, isPress)
        work()
        (onInput, pressing) = before
    }

    /// Runs what both threads have waiting.
    private func settle() {
        while true {
            if !inputStalled, !inputQueue.isEmpty {
                let action = inputQueue.removeFirst()
                onInputThread { action() }
            } else if !mainStalled, !mainQueue.isEmpty { mainQueue.removeFirst()() } else { return }
        }
    }

    private func advance(_ seconds: Double) {
        let end = now + seconds
        while let next = clocks.filter({ $0.due <= end && !($0.onInput ? inputStalled : mainStalled) }).min(by: { $0.due < $1.due }) {
            now = max(now, next.due)
            if let interval = next.interval, let index = clocks.firstIndex(where: { $0.id == next.id }) {
                clocks[index].due = now + interval
            } else { clocks.removeAll { $0.id == next.id } }
            let before = transitions
            if next.onInput { onInputThread(pressing: true) { next.action() } } else { next.action() }
            if next.onInput, transitions > before { markShortcut() }
            settle()
        }
        now = end
    }

    // MARK: - The keyboard

    private func install(_ input: HotkeyInput) -> (any HotkeyTap)? {
        guard access != .none else { return nil }
        let tap = Tap(input)
        taps.insert(tap, at: 0)
        return tap
    }

    private func register(_ hotkey: Hotkey, id: UInt32) -> HotkeySystem.Cancel? {
        guard !registered.values.contains(hotkey) else { return nil }
        registered[id] = hotkey
        return { [weak self] in
            MainActor.assumeIsolated {
                self?.registered[id] = nil
                guard let self, self.carbonDown.remove(id) != nil else { return }
                // Esc is given up while it is held when the person leaves, which `announce` notes, and in
                // one more case, a known limit: a busy main thread hears that the recording ended before it
                // hears of the press. The app then gets the rest of that press, never its beginning.
                guard hotkey.keyCode == Hotkey.escape.keyCode else { self.interruptHolds(); return }
                if self.escapeWaits, let index = self.holds.lastIndex(where: { $0.key == .escape && $0.up == nil }) { self.holds[index].interrupted = true }
            }
        }
    }

    private func press(_ key: Key, repeats: Bool = false) {
        sequence += 1
        if !repeats {
            waitedThrough = []
            downs.append((key, now, sequence, key.isModifier ? key.flags & Hotkey.relevantModifierMask & ~flags != 0 : !secure,
                          (flags | key.flags) & Hotkey.relevantModifierMask))
            held.insert(key)
            if !key.isModifier { holds.append(Hold(key: key)) }
        }
        if !key.isModifier, let index = holds.lastIndex(where: { $0.key == key }) { holds[index].downs.append(sequence) }
        send(key, down: true, repeats: repeats)
    }

    private func release(_ key: Key, seen: Bool = true) {
        sequence += 1
        held.remove(key)
        if secure { isUnchecked = true }
        if secure || inputStalled || taps.contains(where: { !$0.isEnabled }) { unheard.insert(key) }
        if !key.isModifier, let index = holds.lastIndex(where: { $0.key == key }) {
            holds[index].up = sequence
            holds[index].releaseWasSeen = seen
        }
        if seen { send(key, down: false, repeats: false) }
    }

    private func send(_ key: Key, down: Bool, repeats: Bool) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key.rawValue, keyDown: down)!
        event.type = key.isModifier ? .flagsChanged : down ? .keyDown : .keyUp
        event.flags = CGEventFlags(rawValue: flags)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
        event.timestamp = CGEventTimestamp(sequence)
        event.setIntegerValueField(.eventSourceUserData, value: 0)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(frontmost))
        travel(event, from: 0)
    }

    /// Newest monitor first, then the registered shortcuts, then the app.
    private func travel(_ event: CGEvent, from start: Int) {
        let isKey = event.type == .keyDown || event.type == .keyUp
        let listening = taps
        for index in listening.indices.dropFirst(start) {
            let tap = listening[index]
            guard tap.isEnabled, access == .full, !(secure && isKey), tap.input.mask & (1 << event.type.rawValue) != 0 else { continue }
            if inputStalled {
                // macOS waits a moment, lets the key through and turns the monitor off.
                timeOut(tap)
                continue
            }
            let outer = chain
            chain = index
            var passes = true
            onInputThread(pressing: true) {
                passes = tap.input.handle(proxy: OpaquePointer(bitPattern: 1), type: event.type, event: event) != nil
            }
            chain = outer
            if !passes, tap.input.options == .defaultTap {
                heldBack.insert(Int64(event.timestamp))
                // Held back for good unless the trigger delay runs.
                if event.type == .keyDown, !clocks.contains(where: \.onInput) { markShortcut() }
                return
            }
        }
        guard isKey else { return }
        if carbonTakes(event) { return }
        arrive(event, at: frontmost)
    }

    private func carbonTakes(_ event: CGEvent) -> Bool {
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let sequence = Int64(event.timestamp)
        if let id = carbonDown.first(where: { registered[$0]?.keyCode == code }) {
            if event.type == .keyUp {
                carbonDown.remove(id)
                onMainNow { CarbonHotkey.receive(id: id, pressed: false) }
            }
            heldBack.insert(sequence)
            return true
        }
        guard event.type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              let id = registered.first(where: { $0.value.keyCode == code && $0.value.modifiers == event.flags.rawValue & Hotkey.relevantModifierMask })?.key
        else { return false }
        carbonDown.insert(id)
        heldBack.insert(sequence)
        if let index = holds.firstIndex(where: { $0.downs.contains(sequence) }) { holds[index].becameShortcut = true }
        let isEscape = code == Hotkey.escape.keyCode
        if isEscape { escapeWaits = true }
        onMainNow { [weak self] in
            if isEscape { self?.escapeWaits = false }
            CarbonHotkey.receive(id: id, pressed: true)
        }
        return true
    }

    private func onMainNow(_ action: @escaping @MainActor @Sendable () -> Void) {
        onMain(action)
        if !mainStalled { settle() }
    }

    private func replay(_ event: CGEvent, nested: Bool, target: pid_t?) {
        if nested { travel(event.copy()!, from: chain + 1) } else { arrive(event, at: target ?? frontmost) }
    }

    private func arrive(_ event: CGEvent, at app: pid_t) {
        let sequence = Int64(event.timestamp), down = event.type == .keyDown
        let isMade = !down && holds.contains { $0.downs.contains(sequence) }
        // Keys that a failed monitor held back can only come late.
        if down, let last = arrivals[app]?.last(where: \.down), last.sequence >= sequence,
           holds.first(where: { $0.downs.contains(sequence) })?.interrupted != true {
            fail(.typing, "key \(sequence) arrived after \(last.sequence)")
        }
        arrivals[app, default: []].append(Arrival(sequence: sequence, key: UInt16(event.getIntegerValueField(.keyboardEventKeycode)), down: down, made: isMade,
            owesRelease: down && known == frontmost && heldBack.contains(sequence) && (app != frontmost || !held.contains { $0.rawValue == event.getIntegerValueField(.keyboardEventKeycode) })))
    }

    private func arrived(_ sequence: Int64) -> Int {
        arrivals.values.reduce(0) { $0 + $1.count { $0.sequence == sequence && !$0.made } }
    }

    private func timeOut(_ tap: Tap) {
        tap.isEnabled = false
        interruptHolds()
        inputQueue.append { [input = tap.input] in
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)!
            _ = input.handle(proxy: OpaquePointer(bitPattern: 1), type: .tapDisabledByTimeout, event: event)
        }
    }

    private func interruptHolds() {
        for index in holds.indices where holds[index].up == nil || holds[index].up == sequence { holds[index].interrupted = true }
    }

    // MARK: - Glyvox

    private func apply() {
        interruptHolds()
        let bindings = extras.map { HotkeyBinding(action: action(for: $0), hotkey: $0.hotkey) }
        if dictation == .recording { reached.insert(.heldThroughStop) }
        service.applyExtras(bindings)
        service.apply(main.hotkey, triggerDelayMilliseconds: delay)
    }

    private var actions: [Shortcut: HotkeyAction] = [:]
    private func action(for shortcut: Shortcut) -> HotkeyAction {
        if let action = actions[shortcut] { return action }
        let action = extras.first == shortcut ? HotkeyAction.edit : .profile(UUID())
        if !actions.values.contains(action) { actions[shortcut] = action; return action }
        actions[shortcut] = .profile(UUID())
        return actions[shortcut]!
    }

    private func wire() {
        service.shouldDelayPress = { [weak self] in self.map { !$0.toggles || $0.dictation != .recording } ?? true }
        service.onPress = { [weak self] in
            guard let self else { return }
            pressedToggles = toggles
            pressedMain = main
            begin(main, toggle: toggles)
        }
        service.onRelease = { [weak self] in
            guard let self else { return }
            let toggled = pressedToggles
            pressedToggles = nil
            if toggled == false, let pressedMain { end(pressedMain) }
        }
        service.onExtraPress = { [weak self] action in
            guard let self, let shortcut = actions.first(where: { $0.value == action })?.key else { return }
            extraToggles = toggles
            begin(shortcut, toggle: toggles)
        }
        service.onExtraRelease = { [weak self] action in
            guard let self, let shortcut = actions.first(where: { $0.value == action })?.key else { return }
            let toggled = extraToggles
            extraToggles = nil
            if toggled == false { end(shortcut) }
        }
        // `DictationPipeline` measures the hold; here it is only as long as that.
        escape.onPress = { [weak self] in
            guard let self, dictation == .recording else { return }
            if escHold != nil { fail(.oneAction, "one press of Esc counted twice") }
            escBeganWhileHolding = service.heldShortcut != nil
            escHold = addClock(DictationPipeline.cancelHoldSeconds + DictationPipeline.cancelSettleSeconds, false) { [weak self] in Self.here { self?.finishEscHold() } }
        }
        escape.onRelease = { [weak self] in
            guard let self, endEscHold() else { return }
            reached.insert(.escTapped)
            if escBeganWhileHolding { reached.insert(.escTappedWhileHolding) }
        }
        escape.onInterruption = { [weak self] in _ = self?.endEscHold() }
        // As in `AppContainer.wirePipelineStateChanges`.
        service.onHoldChange = { [weak self] in
            guard let self else { return }
            escape.hold(toggles ? nil : service.heldShortcut.flatMap { self.cancelKey($0) })
        }
    }

    @discardableResult
    private func endEscHold() -> Bool {
        defer { escHold = nil }
        guard let escHold else { return false }
        clocks.removeAll { $0.id == escHold }
        return true
    }

    private func finishEscHold() {
        escHold = nil
        guard escape.isDown, dictation != .idle else { return }
        reached.insert(dictation == .recording ? .escHeld : .escHeldPastTheEnd)
        if escBeganWhileHolding { reached.insert(service.heldShortcut != nil ? .escHeldWhileHolding : .escHeldAfterLettingGo) }
        dictation = .idle
        startedBy = nil
        changed()
    }

    private func begin(_ shortcut: Shortcut, toggle: Bool) {
        presses += 1
        guard let down = (cause ?? downs).last(where: { $0.counts || shortcut == .rightOption && $0.key == .rightOption }), let pressed = (cause ?? downs).last else { return fail(.oneAction, "\(shortcut) started without a key") }
        let isOwn = [down.key, pressed.key].contains(where: shortcut.keys.contains) || [down, pressed].contains { $0.key.flags & shortcut.hotkey.modifiers != 0 }
        if !isOwn { fail(.oneAction, "\(shortcut) started when \(down.key) had been pressed last") }
        if shortcut.hotkey.isModifierOnly, shortcut != .rightOption, ![down, pressed].contains(where: { $0.held == shortcut.hotkey.modifiers }) {
            fail(.oneAction, "\(shortcut) started from letting go of other keys")
        }
        if usedDown == pressed.sequence { fail(.oneAction, "\(shortcut) started from a press that had already started something") }
        usedDown = pressed.sequence
        let mayStop = toggle && recordingSince <= now && down.at <= recordingUntil
        if delay > 0, !mayStop {
            if now - down.at < Double(delay) / 1000 - 1e-6 { fail(.threshold, "\(shortcut) started after \(Int((now - down.at) * 1000)) of \(delay) ms") }
            reached.insert(.delayedStart)
        }
        defer { waitedThrough = [] }
        if quitting { return }
        switch dictation {
        case .idle:
            if otherWork { reached.insert(.refused); changed(); return }
            reached.formUnion(waitedThrough)
            dictation = .recording
            startedBy = shortcut
            began.append(shortcut)
            startedByToggle = toggle
            changed()
        case .recording:
            if toggle { finishRecording() } else { reached.insert(.secondShortcut) }
        // `DictationPipeline` explains it; here it only has to wait out the trigger delay first.
        case .processing: if delay > 0 { reached.insert(.delayedWhileProcessing) }
        }
    }

    private func end(_ shortcut: Shortcut) {
        guard dictation == .recording else { return }
        if let startedBy, !startedByToggle, startedBy != shortcut, isHeld(startedBy) {
            fail(.keepsHold, "letting go of \(shortcut) ended what \(startedBy) records")
        }
        finishRecording()
    }

    private func finishRecording() {
        dictation = .processing
        startedBy = nil
        changed()
    }

    private func finishProcessing() {
        guard dictation == .processing else { return }
        dictation = .idle
        waits(through: .startedAfterProcessing)
        changed()
    }

    private func waits(through situation: Situation) {
        if clocks.contains(where: \.onInput) { waitedThrough.insert(situation) }
    }

    private func changed() {
        if dictation == .recording {
            (recordingSince, recordingUntil) = (now, .infinity)
        } else { recordingUntil = min(recordingUntil, now) }
        // As in `AppContainer.updateTriggerDelay`.
        service.updateDelay(cancelPending: dictation == .recording)
        // As in `AppContainer.updateEscapeKey`.
        hasLeft = false
        escape.listen(dictation == .recording, isRecording: dictation == .recording)
    }

    private func cancelKey(_ shortcut: Hotkey) -> Hotkey? {
        service.cancelKey(whileHolding: shortcut, among: ([main] + extras).map(\.hotkey))
    }

    private func isHeld(_ shortcut: Shortcut) -> Bool {
        if let key = shortcut.keys.first(where: { !$0.isModifier }) { return held.contains(key) }
        if shortcut == .rightOption { return held.contains(.rightOption) }
        return shortcut.hotkey.modifiers & flags == shortcut.hotkey.modifiers
    }

    // MARK: - Steps

    func run(_ step: HotkeyStep) throws {
        if perform(step) { acted[step.name, default: 0] += 1 }
        settle()
        try check()
    }

    private func perform(_ step: HotkeyStep) -> Bool {
        switch step {
        case .down(let key):
            // Known limit: the same key let go and pressed again before the check looks held all along.
            if unheard.contains(key) {
                guard !mainStalled, !inputStalled else { return false }
                advance(2)
            }
            guard !held.contains(key) else { return false }
            press(key)
        case .up(let key):
            guard held.contains(key) else { return false }
            release(key)
        case .letGo:
            guard !held.isEmpty else { return false }
            for key in held.sorted(by: { $0.rawValue < $1.rawValue }) { release(key); settle() }
        case .repeats:
            guard let key = lastDown?.key, !key.isModifier, held.contains(key) else { return false }
            press(key, repeats: true)
        case .click:
            let event = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
            for tap in taps where tap.isEnabled && access == .full && tap.input.mask & (1 << CGEventType.leftMouseDown.rawValue) != 0 {
                if inputStalled { timeOut(tap); continue }
                onInputThread { _ = tap.input.handle(proxy: OpaquePointer(bitPattern: 1), type: .leftMouseDown, event: event) }
            }
        case .switchApp:
            frontmost = frontmost == 100 ? 200 : 100
            announce(NSWorkspace.didActivateApplicationNotification, in: center)
        case .wait(let ms):
            advance(Double(ms) / 1000)
        case .shortcut(let shortcut):
            guard shortcut != main, !extras.contains(shortcut), !mainStalled else { return false }
            main = shortcut
            apply()
        case .extras(let shortcuts):
            guard shortcuts != extras, !shortcuts.contains(main), !mainStalled else { return false }
            extras = shortcuts
            apply()
        case .delay(let ms):
            guard ms != delay, !mainStalled else { return false }
            delay = ms
            apply()
        case .toggles(let on):
            guard on != toggles, !mainStalled else { return false }
            toggles = on
            apply()
        case .recorder(let on):
            guard on != service.suspended, !mainStalled else { return false }
            interruptHolds()
            service.suspended = on
        case .practice(let on):
            guard on != service.rehearsing, !mainStalled else { return false }
            interruptHolds()
            service.rehearsing = on
        case .access(let new):
            guard new != access, !mainStalled else { return false }
            // Nobody changes it twice before the next check.
            if isUnchecked { advance(2) }
            for index in holds.indices where holds[index].up == nil { holds[index].lostAccess = true }
            access = new
            isUnchecked = true
            interruptHolds()
            if new == .none { for tap in taps { tap.isEnabled = false } }
        case .tapsTimeOut:
            guard taps.contains(where: \.isEnabled) else { return false }
            for tap in taps where tap.isEnabled { timeOut(tap) }
        case .tapsDie:
            guard taps.contains(where: \.isValid) else { return false }
            interruptHolds()
            isUnchecked = true
            for tap in taps { tap.invalidate() }
        case .letGoDuringCheck:
            guard !held.isEmpty, !mainStalled, !inputStalled, !secure, taps.contains(where: { $0.isValid && !$0.isEnabled }) else { return false }
            settle()
            permissions.refresh()
            while !inputQueue.isEmpty {
                let action = inputQueue.removeFirst()
                onInputThread { action() }
            }
            for key in held.sorted(by: { $0.rawValue < $1.rawValue }) { release(key) }
            settle()
        case .secureInput(let on):
            guard on != secure, !mainStalled else { return false }
            // Known limit: a release in a password field that closes within two seconds goes unnoticed.
            if isUnchecked { advance(2) }
            secure = on
            isUnchecked = true
            interruptHolds()
        case .sleep: leave(NSWorkspace.willSleepNotification, back: NSWorkspace.didWakeNotification)
        case .switchUser: leave(NSWorkspace.sessionDidResignActiveNotification, back: NSWorkspace.sessionDidBecomeActiveNotification)
        case .lock(let hidesKeys):
            leave(Notification.Name("com.apple.screenIsLocked"), back: Notification.Name("com.apple.screenIsUnlocked"), in: session, hidesKeys: hidesKeys)
        case .stallMain(let on):
            guard on != mainStalled else { return false }
            mainStalled = on
        case .stallInput(let on):
            guard on != inputStalled else { return false }
            inputStalled = on
        case .otherWork(let on):
            guard on != otherWork, dictation == .idle else { return false }
            otherWork = on
        case .processed:
            guard dictation == .processing else { return false }
            // A busy main thread takes this and a press that came meanwhile in their order.
            onMainNow { [weak self] in self?.finishProcessing() }
        case .messageCloses:
            guard dictation == .idle, !mainStalled else { return false }
            waits(through: .startedAfterMessage)
            changed()
        case .quit:
            guard !quitting, !mainStalled else { return false }
            quitting = true
            if dictation == .recording { finishRecording() }
        }
        return true
    }

    private func announce(_ name: Notification.Name, in center: NotificationCenter) {
        onMainNow { [weak self] in
            if name == NSWorkspace.didActivateApplicationNotification { self.map { $0.known = $0.frontmost } }
            center.post(name: name, object: nil)
        }
    }

    private func leave(_ name: Notification.Name, back: Notification.Name, in center: NotificationCenter? = nil, hidesKeys: Bool = true) {
        let center = center ?? self.center
        announce(name, in: center)
        settle()
        interruptHolds()
        if hidesKeys {
            if !held.isEmpty { reached.insert(.missedRelease) }
            carbonDown = []
            for key in held { release(key, seen: false) }
        } else {
            for key in held.sorted(by: { $0.rawValue < $1.rawValue }) { release(key); settle() }
        }
        advance(1)
        announce(back, in: center)
    }

    // MARK: - Rules

    private func fail(_ rule: HotkeyViolation.Rule, _ detail: String) {
        if broken == nil { broken = HotkeyViolation(rule: rule, detail: detail) }
    }

    private func check(finished: Bool = false) throws {
        taps.removeAll { !$0.isValid }
        if let broken { throw broken }
        guard !mainStalled, !inputStalled else { return }
        let takesEsc = registered.values.contains(.escape)
        if takesEsc, dictation != .recording, !held.contains(.escape) { throw HotkeyViolation(rule: .escape, detail: "it is still registered") }
        if !takesEsc, dictation == .recording, !hasLeft { throw HotkeyViolation(rule: .escape, detail: "a recording does not listen to it") }
        // With the modifiers of a held shortcut, only while that one records (AD-399).
        let combinations = registered.values.filter { $0.keyCode == Hotkey.escape.keyCode && $0 != .escape }
        let holding = dictation == .recording && !toggles ? service.heldShortcut : nil
        let expected = holding.flatMap { cancelKey($0) }
        if !escape.isDown, !held.contains(.escape), let extra = combinations.first(where: { $0 != expected }) {
            throw HotkeyViolation(rule: .escape, detail: "\(extra.displayString) is still registered")
        }
        if let expected, !hasLeft, !escape.isDown, !combinations.contains(expected) {
            throw HotkeyViolation(rule: .escape, detail: "\(expected.displayString) does not cancel while its shortcut is held")
        }
        if service.suspended || service.rehearsing {
            guard taps.isEmpty, registered.values.allSatisfy({ $0.keyCode == Hotkey.escape.keyCode }) else { throw HotkeyViolation(rule: .letsGo, detail: "\(taps.count) monitors and \(registered.count) shortcuts stay") }
        }
        let monitored = taps.allSatisfy(\.isEnabled) && access == .full && !secure && !isUnchecked
        if let startedBy, dictation == .recording, !startedByToggle, !isHeld(startedBy), monitored || finished {
            throw HotkeyViolation(rule: .stops, detail: "\(startedBy) was let go and still records")
        }
        // A key may wait only while a hold is being decided.
        let waits = clocks.contains { $0.onInput }
        for hold in holds {
            let first = hold.downs[0]
            if hold.becameShortcut {
                if arrived(first) > 0 { throw HotkeyViolation(rule: .typing, detail: "\(hold.key) both typed and started a shortcut") }
                if !hold.interrupted, let leaked = (hold.downs + [hold.up].compactMap { $0 }).first(where: { arrived($0) > 0 }) {
                    throw HotkeyViolation(rule: .releases, detail: "part \(leaked) of the \(hold.key) shortcut reached the app")
                }
            } else {
                if hold.up != nil, !waits { reachedShortPress(hold) }
                for down in hold.downs where !hold.lostAccess && hold.releaseWasSeen && arrived(down) != 1 && !(waits && (hold.up == nil || hold.interrupted) && arrived(down) == 0) {
                    throw HotkeyViolation(rule: .typing, detail: "\(hold.key) (\(down)) arrived \(arrived(down)) times")
                }
            }
        }
        guard !waits else { return }
        for (app, list) in arrivals {
            for (index, arrival) in list.enumerated() where arrival.owesRelease && !list[index...].contains(where: { !$0.down && $0.key == arrival.key }) {
                throw HotkeyViolation(rule: .releases, detail: "app \(app) still holds key \(arrival.key)")
            }
        }
    }

    private func reachedShortPress(_ hold: Hold) {
        if heldBack.contains(hold.downs[0]) { reached.insert(.shortPress) }
    }

    /// Ends every interruption, lets go of all keys and checks that the shortcut still works.
    func finish() throws {
        for step in [HotkeyStep.stallInput(false), .stallMain(false), .secureInput(false), .access(.full), .letGo,
                     .recorder(false), .practice(false), .otherWork(false), .wait(ms: 5000), .wait(ms: 5000)] {
            _ = perform(step)
            settle()
        }
        try check(finished: true)
        guard !quitting else { return }
        if dictation == .recording { finishRecording() }
        for shortcut in [main] + extras {
            if dictation == .processing { dictation = .idle; changed(); settle() }
            let before = presses
            for key in shortcut.keys { press(key); settle() }
            advance(1.2)
            guard presses > before, dictation == .recording else {
                try check()
                throw HotkeyViolation(rule: .works, detail: "\(shortcut) no longer starts")
            }
            _ = perform(.letGo)
            settle()
            try check(finished: true)
            if toggles { finishRecording() }
            guard dictation == .processing else { throw HotkeyViolation(rule: .stops, detail: "\(shortcut) no longer stops") }
        }
    }
}
