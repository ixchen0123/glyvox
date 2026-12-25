import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import GlyvoxCore
import os

/// Lifecycle and app actions stay on main. No synchronous trip back to
/// AppKit is allowed while WindowServer waits for a filtering tap.
@MainActor
final class EventTapHotkey {
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "hotkey")
    var hotkey: Hotkey = .controlOption
    var onPress: (@MainActor () -> Void)?
    var onRelease: (@MainActor () -> Void)?
    var triggerDelayMilliseconds = 0
    var shouldDelayPress: @MainActor () -> Bool = { true }

    var isActive: Bool {
        guard let tap, tap.isValid else { return false }
        return tap.isEnabled
    }
    private var tap: (any HotkeyTap)?
    private var input: HotkeyInput?
    private let group: HotkeyInputGroup
    private let recovery = HotkeyTapRecovery()
    private var deliveredPress = false
    private var keysWereHidden = false
    private var retryTimer: HotkeySystem.Cancel?
    private var interruptionObservers: [NSObjectProtocol] = []

    private let createsTap: Bool
    private let system: HotkeySystem
    var isStarted: Bool { tap != nil || retryTimer != nil }

    init(createsTap: Bool = true, system: HotkeySystem = .live, group: HotkeyInputGroup = HotkeyInputGroup()) {
        self.createsTap = createsTap
        self.group = group
        self.system = system
        interruptionObservers.append(system.notifications.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.focusChanged() } })
        for name in HotkeySystem.departures {
            interruptionObservers.append(system.notifications.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.endHold() } })
        }
    }

    isolated deinit {
        for observer in interruptionObservers { system.notifications.removeObserver(observer) }
        stop()
    }

    private func focusChanged() {
        guard let input, triggerDelayMilliseconds > 0 else { return }
        let pid = system.frontmostApp()
        system.onInputThread { input.focusChanged(to: pid) }
    }

    /// The Mac sleeps or shows another user: nobody will see the keys come up.
    private func endHold() {
        guard let input else { return }
        system.onInputThread { input.reset() }
    }

    func updateDelay(cancelPending: Bool = false) {
        guard let input, triggerDelayMilliseconds > 0 else { return }
        let delay = shouldDelayPress() ? triggerDelayMilliseconds : 0
        system.onInputThread { input.updateDelay(delay, cancelPending: cancelPending) }
    }

    func start() {
        guard tap == nil, retryTimer == nil else { return }
        if !createTap() {
            retryTimer = system.timer(3, true) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.tap == nil else { return }
                    if self.createTap() { self.retryTimer?(); self.retryTimer = nil }
                }
            }
        }
    }

    func stop() {
        recovery.invalidate()
        retryTimer?()
        retryTimer = nil
        tap?.invalidate()
        tap = nil
        // Keep the unretained C callback context alive past any in-flight
        // callback. Retire it on its own run loop and ignore queued actions.
        if let input { system.onInputThread { input.reset() } }
        input = nil
        if deliveredPress {
            deliveredPress = false
            onRelease?()
        }
    }

    /// The permissions health poll retries disabled taps. Never immediately
    /// re-enable from a timeout callback while the input thread is overloaded.
    func refresh() {
        guard let tap, let input else { start(); return }
        guard tap.isValid else {
            stop()
            start()
            return
        }
        guard !tap.isEnabled else {
            recovery.invalidate()
            // A password field hides keys, also the release of a held one.
            let areHidden = !hotkey.isModifierOnly && system.keysAreHidden()
            if areHidden || keysWereHidden { system.onInputThread { input.reconcile() } }
            keysWereHidden = areHidden
            return
        }
        let system = system
        recovery.probe(at: system.instant()) { reply in
            system.onInputThread {
                input.reconcile()
                system.onMain { reply(system.instant()) }
            }
        } enable: { [weak self] in
            guard let self, self.input === input, let tap = self.tap,
                  tap.isValid, !tap.isEnabled else { return }
            Self.log.notice("input thread responsive; restoring disabled event tap")
            tap.enable()
            // The keys may have come up after the check above and before this.
            self.system.onInputThread { input.reconcile() }
        }
    }

    private func createTap() -> Bool {
        let access = system.access()
        guard createsTap, access != .none else { return false }
        let input = HotkeyInput(hotkey: hotkey, delay: triggerDelayMilliseconds,
                                target: system.frontmostApp(), system: system, group: group) {
            [weak self] sender, transition in
            guard let self, self.input === sender else { return }
            switch transition {
            case .pressed:
                // Access was taken away meanwhile, so nobody would hear the keys come up.
                let current = self.system.access()
                guard current == access || current == .full else { return }
                self.deliveredPress = true
                self.onPress?()
            case .released:
                guard self.deliveredPress else { return }
                self.deliveredPress = false
                self.onRelease?()
            }
        }
        guard let tap = system.makeTap(input) else {
            Self.log.error("event tap unavailable despite Accessibility trust")
            return false
        }
        let hidesKeys = !hotkey.isModifierOnly
        input.canHearRelease = { [weak tap, system] in tap?.isEnabled == true && !(hidesKeys && system.keysAreHidden()) }
        self.input = input
        self.tap = tap
        updateDelay()
        tap.enable()
        return true
    }
}

/// Only one round trip per monitor. Expire replies when they arrive, without
/// queuing more work on a stalled thread or creating another polling timer.
@MainActor
final class HotkeyTapRecovery {
    typealias Reply = @MainActor @Sendable (ContinuousClock.Instant) -> Void
    private var pendingID: UUID?
    private var onReady: (@MainActor () -> Void)?

    func probe(at start: ContinuousClock.Instant = ContinuousClock.now, enqueue: (@escaping Reply) -> Void,
               enable: @escaping @MainActor () -> Void) {
        guard pendingID == nil else { return }
        let id = UUID()
        pendingID = id
        onReady = enable
        // Include both queues: even a prompt reply can be stale by the time
        // main can use it. A later poll never extends this deadline.
        let deadline = start.advanced(by: .milliseconds(100))
        enqueue { [weak self] received in
            guard let self, self.pendingID == id else { return }
            let action = self.onReady
            self.pendingID = nil
            self.onReady = nil
            if received < deadline { action?() }
        }
    }

    func invalidate() {
        // Drop authority to enable immediately, but keep the single slot
        // occupied until the queued work drains, even across stop/start.
        onReady = nil
    }
}

/// One sleeping run loop shared by dictation, profile and Edit shortcuts.
/// Published once at startup, then only used via thread-safe CFRunLoop APIs.
final class HotkeyRunLoop: @unchecked Sendable {
    static let shared = HotkeyRunLoop()
    private(set) var loop: CFRunLoop!

    private init() {
        let ready = DispatchSemaphore(value: 0)
        let worker = Thread {
            RunLoop.current.add(Port(), forMode: .default)
            self.loop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopRun()
        }
        worker.name = "Glyvox shortcuts"
        worker.qualityOfService = .userInteractive
        worker.start()
        ready.wait()
    }

    func perform(_ action: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, action)
        CFRunLoopWakeUp(loop)
    }
}

/// All mutable state is confined to HotkeyRunLoop after registration. Only
/// actual shortcut transitions cross to main, in order, never raw input.
final class HotkeyInput: @unchecked Sendable {
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "hotkey")
    private static let replayMarker: Int64 = 0x4144_5452_4947
    private let hotkey: Hotkey
    private let deliver: @MainActor @Sendable (HotkeyInput, HotkeyPressState.Transition) -> Void
    private let replay: @Sendable (CGEvent, CGEventTapProxy?, pid_t?) -> Void
    private var delay: Int
    private var target: pid_t?
    private var trigger = HotkeyTriggerState()
    private var triggerTimer: HotkeySystem.Cancel?
    private let system: HotkeySystem
    private let group: HotkeyInputGroup
    /// Whether a release would still arrive. Set once, before the first event.
    var canHearRelease: @Sendable () -> Bool = { true }
    private var bufferedEvents: [CGEvent] = []
    private var bufferedTarget: pid_t?
    let options: CGEventTapOptions
    let mask: CGEventMask

    init(hotkey: Hotkey, delay: Int, target: pid_t?, system: HotkeySystem = .live, group: HotkeyInputGroup = HotkeyInputGroup(),
         replay: (@Sendable (CGEvent, CGEventTapProxy?, pid_t?) -> Void)? = nil,
         deliver: @escaping @MainActor @Sendable (HotkeyInput, HotkeyPressState.Transition) -> Void) {
        self.hotkey = hotkey
        self.delay = delay
        self.target = target
        self.system = system
        self.group = group
        self.replay = replay ?? system.post
        self.deliver = deliver
        options = hotkey.isModifierOnly ? .listenOnly : .defaultTap
        var events: [CGEventType] = hotkey.isModifierOnly ? [.flagsChanged] : [.keyDown, .keyUp]
        if delay > 0 {
            events += [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        }
        mask = events.reduce(0) { $0 | (1 << $1.rawValue) }
    }

    func makeTap() -> CFMachPort? {
        CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                          options: options, eventsOfInterest: mask, callback: { proxy, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let input = Unmanaged<HotkeyInput>.fromOpaque(refcon).takeUnretainedValue()
            return autoreleasepool { input.handle(proxy: proxy, type: type, event: event) }
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    }

    func focusChanged(to pid: pid_t?) {
        target = pid
        apply(trigger.cancelPending())
    }

    /// Another shortcut took a key, so the keys held here belong to that one.
    func yield() { apply(trigger.cancelPending()) }

    func updateDelay(_ delay: Int, cancelPending: Bool) {
        self.delay = delay
        if cancelPending { apply(trigger.cancelPending()) }
    }

    func reset() { apply(trigger.reset()) }

    func reconcile() {
        guard trigger.isDown else { return }
        apply(trigger.reconcile(
            hotkey: hotkey,
            modifierFlags: system.modifierFlags(),
            keyIsDown: system.keyIsDown(hotkey.keyCode)
        ))
    }

    func handle(proxy: CGEventTapProxy?, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Self.log.notice("event tap interrupted: type=\(type.rawValue, privacy: .public)")
            reconcile()
            return pass
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.replayMarker else { return pass }
        let kind: HotkeyPressState.Event
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if trigger.deadline != nil { apply(trigger.cancelPending(), proxy: proxy) }
            return pass
        default: return pass
        }
        let key = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        if trigger.deadline == nil {
            if hotkey.isModifierOnly {
                guard type == .flagsChanged else { return pass }
            } else if key != hotkey.keyCode || type == .flagsChanged { return pass }
        }
        let checkSide = hotkey.isModifierOnly && hotkey.modifiers == 0 && key == hotkey.keyCode && type == .flagsChanged
        let result = trigger.handle(
            kind,
            hotkey: hotkey,
            keyCode: key,
            flags: event.flags.rawValue,
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            modifierKeyIsDown: checkSide && system.keyIsDown(hotkey.keyCode),
            now: system.now(),
            delayMilliseconds: delay
        )
        group.join(self)
        if kind == .keyDown, result.disposition != .pass { group.yield(to: self) }
        apply(result, proxy: proxy)
        switch result.disposition {
        case .buffer:
            guard let copy = event.copy() else {
                // Never eat a key when it cannot be safely returned later.
                apply(trigger.cancelPending(), proxy: proxy)
                return Unmanaged.passUnretained(event)
            }
            if bufferedEvents.isEmpty {
                let pid = pid_t(exactly: event.getIntegerValueField(.eventTargetUnixProcessID))
                bufferedTarget = pid.flatMap { $0 > 0 ? $0 : nil } ?? target
            }
            bufferedEvents.append(copy)
            return nil
        case .consume: return nil
        case .pass: return Unmanaged.passUnretained(event)
        }
    }

    private func apply(_ result: HotkeyTriggerState.Result, proxy: CGEventTapProxy? = nil) {
        if result.replayBuffered {
            var events = bufferedEvents
            bufferedEvents.removeAll()
            if proxy == nil || !canHearRelease(), let last = events.last,
               bufferedTarget != target ||
                !system.keyIsDown(UInt16(truncatingIfNeeded: last.getIntegerValueField(.keyboardEventKeycode))),
               let release = last.copy() {
                // A focus change or missed release must not leave the original
                // app with a held key. This never releases an active dictation.
                release.type = .keyUp
                release.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
                events.append(release)
            }
            for event in events { replay(event, proxy, bufferedTarget) }
            bufferedTarget = nil
        }
        if result.discardBuffered {
            bufferedEvents.removeAll()
            bufferedTarget = nil
        }
        syncTimer()
        if result.missedRelease { system.onMain { self.deliver(self, .released) } }
        if let transition = result.transition {
            system.onMain { self.deliver(self, transition) }
        }
    }

    static func post(_ event: CGEvent, proxy: CGEventTapProxy?, target: pid_t?) {
        if let proxy {
            // Post before the triggering event to preserve ordinary typing order.
            event.tapPostEvent(proxy)
        } else {
            event.setIntegerValueField(.eventSourceUserData, value: replayMarker)
            if let target { event.postToPid(target) }
            else { event.post(tap: .cgSessionEventTap) }
        }
    }

    private func syncTimer() {
        guard let deadline = trigger.deadline else {
            triggerTimer?()
            triggerTimer = nil
            return
        }
        guard triggerTimer == nil else { return }
        triggerTimer = system.timer(max(0, deadline - system.now()), false) { [weak self] in
            guard let self else { return }
            self.triggerTimer = nil
            // Without a monitor the keys may be up already: give them back instead of starting.
            self.apply(self.canHearRelease() ? self.trigger.fire(now: self.system.now()) : self.trigger.cancelPending())
        }
    }
}

/// The shortcuts that share the keyboard. macOS shows a key that one monitor holds back to no
/// other, so a shorter shortcut would not notice that a longer one is being pressed.
/// Used only on the input thread.
final class HotkeyInputGroup: @unchecked Sendable {
    private struct Member { weak var input: HotkeyInput? }
    private var members: [Member] = []

    func join(_ input: HotkeyInput) {
        guard !members.contains(where: { $0.input === input }) else { return }
        members.removeAll { $0.input == nil }
        members.append(Member(input: input))
    }

    func yield(to owner: HotkeyInput) {
        for member in members where member.input !== owner { member.input?.yield() }
    }
}

/// An installed event tap.
@MainActor
protocol HotkeyTap: AnyObject, Sendable {
    var isValid: Bool { get }
    nonisolated var isEnabled: Bool { get }
    func enable()
    func invalidate()
}

/// Everything the shortcuts ask of macOS, so tests can press keys, stall threads and stop the
/// monitor without a tap, a registered shortcut or a posted key.
struct HotkeySystem: Sendable {
    typealias Cancel = () -> Void
    /// After these nobody sees the keys come up.
    static let departures = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification]

    var now: @Sendable () -> TimeInterval
    var instant: @Sendable () -> ContinuousClock.Instant
    var keyIsDown: @Sendable (UInt16) -> Bool
    var modifierFlags: @Sendable () -> UInt64
    /// A password field, or a terminal with Secure Keyboard Entry, is being typed into.
    var keysAreHidden: @Sendable () -> Bool
    var frontmostApp: @MainActor @Sendable () -> pid_t?
    var access: @MainActor @Sendable () -> AccessibilityAccess
    var notifications: NotificationCenter
    var onInputThread: @Sendable (@escaping @Sendable () -> Void) -> Void
    var onMain: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
    /// Runs on the calling thread's run loop, once or repeatedly, until the result is called.
    var timer: @Sendable (TimeInterval, _ repeats: Bool, @escaping @Sendable () -> Void) -> Cancel
    var post: @Sendable (CGEvent, CGEventTapProxy?, pid_t?) -> Void
    var makeTap: @MainActor @Sendable (HotkeyInput) -> (any HotkeyTap)?
    /// Returns what ends the registration, or nil when macOS refuses it.
    var registerHotKey: @MainActor @Sendable (Hotkey, _ id: UInt32) -> Cancel?
    var voiceOverIsOn: @MainActor @Sendable () -> Bool = { false }

    static let live = HotkeySystem(
        now: { ProcessInfo.processInfo.systemUptime },
        instant: { ContinuousClock.now },
        keyIsDown: { CGEventSource.keyState(.combinedSessionState, key: $0) },
        modifierFlags: { CGEventSource.flagsState(.combinedSessionState).rawValue },
        keysAreHidden: { IsSecureEventInputEnabled() },
        frontmostApp: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        access: { AccessibilityAccess.current },
        notifications: NSWorkspace.shared.notificationCenter,
        onInputThread: { HotkeyRunLoop.shared.perform($0) },
        onMain: { action in DispatchQueue.main.async { action() } },
        timer: { seconds, repeats, action in
            let timer = Timer(timeInterval: seconds, repeats: repeats) { _ in action() }
            RunLoop.current.add(timer, forMode: .common)
            return { timer.invalidate() }
        },
        post: { HotkeyInput.post($0, proxy: $1, target: $2) },
        makeTap: { SystemHotkeyTap($0) },
        registerHotKey: { CarbonHotkey.registerWithSystem($0, id: $1) },
        voiceOverIsOn: { NSWorkspace.shared.isVoiceOverEnabled })

    #if DEBUG
    /// Asks macOS for nothing: every shortcut counts as registered and no key ever arrives.
    static let inert = HotkeySystem(
        now: live.now, instant: live.instant, keyIsDown: { _ in false }, modifierFlags: { 0 }, keysAreHidden: { false },
        frontmostApp: { nil }, access: { .none }, notifications: NotificationCenter(), onInputThread: { $0() }, onMain: live.onMain,
        timer: { _, _, _ in {} }, post: { _, _, _ in }, makeTap: { _ in nil }, registerHotKey: { _, _ in {} })
    #endif
}

@MainActor
private final class SystemHotkeyTap: HotkeyTap {
    private nonisolated(unsafe) let port: CFMachPort
    private let source: CFRunLoopSource

    init?(_ input: HotkeyInput) {
        guard let port = input.makeTap(), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else { return nil }
        self.port = port
        self.source = source
        CFRunLoopAddSource(HotkeyRunLoop.shared.loop, source, .defaultMode)
    }

    var isValid: Bool { CFMachPortIsValid(port) }
    nonisolated var isEnabled: Bool { CGEvent.tapIsEnabled(tap: port) }
    func enable() { CGEvent.tapEnable(tap: port, enable: true) }
    func invalidate() {
        CFRunLoopSourceInvalidate(source)
        CFMachPortInvalidate(port)
    }
}
