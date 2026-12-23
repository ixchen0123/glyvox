import AppKit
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
        guard let tap, CFMachPortIsValid(tap) else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var input: HotkeyInput?
    private let recovery = HotkeyTapRecovery()
    private var deliveredPress = false
    private var retryTimer: Timer?
    private var interruptionObservers: [NSObjectProtocol] = []

    private let createsTap: Bool
    var isStarted: Bool { tap != nil || retryTimer != nil }

    init(createsTap: Bool = true) {
        self.createsTap = createsTap
        for name in [NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            interruptionObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.focusChanged() } })
        }
    }

    isolated deinit {
        for observer in interruptionObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        stop()
    }

    private func focusChanged() {
        guard let input, triggerDelayMilliseconds > 0 else { return }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        HotkeyRunLoop.shared.perform { input.focusChanged(to: pid) }
    }

    func updateDelay(cancelPending: Bool = false) {
        guard let input, triggerDelayMilliseconds > 0 else { return }
        let delay = shouldDelayPress() ? triggerDelayMilliseconds : 0
        HotkeyRunLoop.shared.perform { input.updateDelay(delay, cancelPending: cancelPending) }
    }

    func start() {
        guard tap == nil, retryTimer == nil else { return }
        if !createTap() {
            retryTimer?.invalidate()
            let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.tap == nil else { return }
                    if self.createTap() { self.retryTimer?.invalidate(); self.retryTimer = nil }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            retryTimer = timer
        }
    }

    func stop() {
        recovery.invalidate()
        retryTimer?.invalidate()
        retryTimer = nil
        if let source { CFRunLoopSourceInvalidate(source) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        // Keep the unretained C callback context alive past any in-flight
        // callback. Retire it on its own run loop and ignore queued actions.
        if let input { HotkeyRunLoop.shared.perform { input.reset() } }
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
        guard CFMachPortIsValid(tap) else {
            stop()
            start()
            return
        }
        guard !CGEvent.tapIsEnabled(tap: tap) else {
            recovery.invalidate()
            return
        }
        recovery.probe { reply in
            HotkeyRunLoop.shared.perform {
                input.reconcile()
                DispatchQueue.main.async { reply(ContinuousClock.now) }
            }
        } enable: { [weak self] in
            guard let self, self.input === input, let tap = self.tap,
                  CFMachPortIsValid(tap), !CGEvent.tapIsEnabled(tap: tap) else { return }
            Self.log.notice("input thread responsive; restoring disabled event tap")
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func createTap() -> Bool {
        guard createsTap, AccessibilityAccess.current != .none else { return false }
        let input = HotkeyInput(hotkey: hotkey, delay: triggerDelayMilliseconds,
                                target: NSWorkspace.shared.frontmostApplication?.processIdentifier) {
            [weak self] sender, transition in
            guard let self, self.input === sender else { return }
            switch transition {
            case .pressed:
                self.deliveredPress = true
                self.onPress?()
            case .released:
                guard self.deliveredPress else { return }
                self.deliveredPress = false
                self.onRelease?()
            }
        }
        guard let tap = input.makeTap(),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            Self.log.error("event tap unavailable despite Accessibility trust")
            return false
        }
        self.input = input
        self.tap = tap
        self.source = source
        updateDelay()
        CFRunLoopAddSource(HotkeyRunLoop.shared.loop, source, .defaultMode)
        CGEvent.tapEnable(tap: tap, enable: true)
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
    private var triggerTimer: Timer?
    private var bufferedEvents: [CGEvent] = []
    private var bufferedTarget: pid_t?
    let options: CGEventTapOptions
    let mask: CGEventMask

    init(hotkey: Hotkey, delay: Int, target: pid_t?,
         replay: @escaping @Sendable (CGEvent, CGEventTapProxy?, pid_t?) -> Void = HotkeyInput.post,
         deliver: @escaping @MainActor @Sendable (HotkeyInput, HotkeyPressState.Transition) -> Void) {
        self.hotkey = hotkey
        self.delay = delay
        self.target = target
        self.replay = replay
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

    func updateDelay(_ delay: Int, cancelPending: Bool) {
        self.delay = delay
        if cancelPending { apply(trigger.cancelPending()) }
    }

    func reset() { apply(trigger.reset()) }

    func reconcile() {
        guard trigger.isDown else { return }
        apply(trigger.reconcile(
            hotkey: hotkey,
            modifierFlags: CGEventSource.flagsState(.combinedSessionState).rawValue,
            keyIsDown: CGEventSource.keyState(.combinedSessionState, key: hotkey.keyCode)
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
            modifierKeyIsDown: checkSide && CGEventSource.keyState(.combinedSessionState, key: hotkey.keyCode),
            now: ProcessInfo.processInfo.systemUptime,
            delayMilliseconds: delay
        )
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
            if proxy == nil, let last = events.last,
               bufferedTarget != target ||
                !CGEventSource.keyState(.combinedSessionState,
                    key: UInt16(truncatingIfNeeded: last.getIntegerValueField(.keyboardEventKeycode))),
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
        if let transition = result.transition {
            DispatchQueue.main.async { self.deliver(self, transition) }
        }
    }

    private static func post(_ event: CGEvent, proxy: CGEventTapProxy?, target: pid_t?) {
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
            triggerTimer?.invalidate()
            triggerTimer = nil
            return
        }
        guard triggerTimer == nil else { return }
        let timer = Timer(timeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.triggerTimer = nil
            self.apply(self.trigger.fire(now: ProcessInfo.processInfo.systemUptime))
        }
        RunLoop.current.add(timer, forMode: .default)
        triggerTimer = timer
    }
}
