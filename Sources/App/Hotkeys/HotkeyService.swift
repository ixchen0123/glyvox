import AppKit
import Foundation
import Observation
import GlyvoxCore
import os

/// Picks the right backend for the configured hotkey:
/// - immediate key combinations: Carbon (no permission needed)
/// - delayed shortcuts, modifier-only keys and fn: CGEventTap (needs Accessibility)
@MainActor
@Observable
final class HotkeyService {
    enum Backend: Equatable { case none, carbon, eventTap }

    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "hotkey")

    private(set) var backend: Backend = .none
    private(set) var isActive = false
    /// Human-readable state for the menu and settings.
    private(set) var statusText = String(localized: "Not started")

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// Profile and Edit shortcuts (AD-104), each with its own backend.
    var onExtraPress: ((HotkeyAction) -> Void)?
    var onExtraRelease: ((HotkeyAction) -> Void)?
    /// `heldShortcut` changed. On a release this comes before `onRelease`.
    var onHoldChange: (() -> Void)?
    private var extras: [ExtraChannel] = []
    /// The shortcut whose press was acted on and whose release is still due. Shortcuts can share
    /// keys (⌃⌥ and ⌃⌥E), so until then every other press belongs to the same hold.
    @ObservationIgnored private var holder: Holder?
    private enum Holder: Equatable { case dictation, extra(HotkeyAction) }
    @ObservationIgnored private let group = HotkeyInputGroup()
    private var extraBindings: [HotkeyBinding] = []
    /// Every press of the dictation shortcut that arrived from the system.
    @ObservationIgnored private(set) var deliveredPresses = 0
    /// Access is granted, yet macOS gives this process no working monitor.
    var needsReopen: Bool { backend == .eventTap && !isActive && permissions.accessibilityGranted }
    /// Extra shortcuts that could not be registered, for Settings.
    private(set) var extraIssues: [HotkeyAction: String] = [:]
    /// Stop/cancel actions bypass the start threshold.
    var shouldDelayPress: () -> Bool = { true }
    private(set) var triggerDelayMilliseconds = 0
    var suspended = false {
        didSet { if suspended != oldValue { suspensionChanged() } }
    }
    /// Onboarding's shortcut practice pauses dictation independently of the
    /// recorder and cleanup, so neither can resume it early.
    var rehearsing = false {
        didSet { if rehearsing != oldValue { suspensionChanged() } }
    }
    private var isSuspended: Bool { suspended || rehearsing }

    private func suspensionChanged() {
        // Carbon consumes registered shortcuts before the recorder's local
        // monitor receives them. Unregister both backends while recording.
        apply(hotkey, triggerDelayMilliseconds: triggerDelayMilliseconds)
    }

    private let carbon: CarbonHotkey
    private let eventTap: EventTapHotkey
    private let createsEventTaps: Bool
    private let system: HotkeySystem
    private let permissions: SystemPermissions
    private(set) var hotkey: Hotkey = .controlOption

    /// Whether the dictation shortcut's event tap runs or keeps being tried.
    var isMonitoring: Bool { eventTap.isStarted }

    /// Fixtures pass false for `createsEventTaps`, so they never listen to the keyboard.
    init(permissions: SystemPermissions, createsEventTaps: Bool = true, system: HotkeySystem = .live) {
        self.permissions = permissions
        self.system = system
        carbon = CarbonHotkey(system: system)
        eventTap = EventTapHotkey(createsTap: createsEventTaps, system: system, group: group)
        self.createsEventTaps = createsEventTaps
        carbon.onPress = { [weak self] in self?.press() }
        carbon.onRelease = { [weak self] in self?.release() }
        eventTap.onPress = { [weak self] in self?.press() }
        eventTap.onRelease = { [weak self] in self?.release() }
        eventTap.shouldDelayPress = { [weak self] in self?.shouldDelayPress() ?? true }
        // The permission monitor's timer also checks the event tap's health.
        permissions.didRefresh = { [weak self] in self?.refreshEventTapStatus() }
    }

    func apply(_ hotkey: Hotkey, triggerDelayMilliseconds: Int = 0) {
        self.hotkey = hotkey
        self.triggerDelayMilliseconds = HotkeyTriggerState.clampedDelay(triggerDelayMilliseconds)
        carbon.unregister()
        eventTap.stop()
        applyExtras()

        guard !isSuspended else {
            backend = .none
            isActive = false
            statusText = rehearsing ? String(localized: "Paused while practicing the shortcut") : String(localized: "Paused while recording a shortcut")
            return
        }

        if self.triggerDelayMilliseconds == 0, CarbonHotkey.canRegister(hotkey) {
            let ok = carbon.register(hotkey)
            backend = ok ? .carbon : .none
            isActive = ok
            statusText = ok ? String(localized: "Active (\(hotkey.localizedDisplayString))") : String(localized: "Could not register \(hotkey.localizedDisplayString); another app may own it.")
            Self.log.notice("hotkey backend=carbon active=\(ok, privacy: .public) key=\(hotkey.displayString, privacy: .public)")
            return
        }

        eventTap.hotkey = hotkey
        eventTap.triggerDelayMilliseconds = self.triggerDelayMilliseconds
        startEventTap()
        backend = .eventTap
        refreshEventTapStatus()
    }

    var needsAccessibility: Bool {
        (backend == .eventTap || extras.contains { $0.usesEventTap }) && !permissions.accessibilityGranted
    }

    /// Registers profile and Edit shortcuts beside the dictation shortcut. A
    /// binding equal to another shortcut is skipped and reported.
    func applyExtras(_ bindings: [HotkeyBinding]) {
        extraBindings = bindings
        applyExtras()
    }

    private func applyExtras() {
        for channel in extras { channel.stop() }
        extras = []
        extraIssues = [:]
        guard !isSuspended else { return }
        var used: Set<Hotkey> = [hotkey]
        for binding in extraBindings {
            guard used.insert(binding.hotkey).inserted else {
                extraIssues[binding.action] = String(localized: "This shortcut is already used by another shortcut.")
                continue
            }
            let channel = ExtraChannel(action: binding.action, createsTap: createsEventTaps, system: system, group: group)
            channel.onPress = { [weak self] action in
                guard let self, self.begins(.extra(action)) else { return }
                Self.log.notice("press extra \(binding.hotkey.displayString, privacy: .public)")
                self.onExtraPress?(action)
            }
            channel.onRelease = { [weak self] action in
                guard let self, self.ends(.extra(action)) else { return }
                self.onExtraRelease?(action)
            }
            channel.shouldDelayPress = { [weak self] in self?.shouldDelayPress() ?? true }
            if let issue = channel.start(binding.hotkey, triggerDelayMilliseconds: triggerDelayMilliseconds,
                                         access: permissions.accessibility) {
                extraIssues[binding.action] = issue
            }
            extras.append(channel)
        }
    }

    /// Says that pressing the keys of `action`, or of Dictation for nil, starts another shortcut
    /// first (AD-330). With a trigger delay the longer one wins.
    func overlap(for action: HotkeyAction?) -> String? {
        guard triggerDelayMilliseconds == 0,
              let keys = action == nil ? hotkey : extraBindings.first(where: { $0.action == action })?.hotkey else { return nil }
        if action != nil, keys.includes(hotkey) {
            return String(localized: "Pressing \(hotkey.localizedDisplayString) starts Dictation first. Choose other keys or set Trigger Delay.")
        }
        guard let other = extraBindings.first(where: { $0.action != action && keys.includes($0.hotkey) }) else { return nil }
        return String(localized: "Pressing \(other.hotkey.localizedDisplayString) starts another shortcut first. Choose other keys or set Trigger Delay.")
    }

    /// The shortcut whose press was acted on, until it is let go.
    var heldShortcut: Hotkey? {
        switch holder {
        case .dictation: hotkey
        case .extra(let action): extraBindings.first { $0.action == action }?.hotkey
        case nil: nil
        }
    }

    /// What Esc arrives as while `shortcut` is held, or nil when Glyvox leaves it alone (AD-399).
    /// `shortcuts` are the person's own, which come first.
    func cancelKey(whileHolding shortcut: Hotkey, among shortcuts: [Hotkey]) -> Hotkey? {
        let key = shortcut.cancelKey(beside: shortcuts)
        // VoiceOver jumps to the top of the app with it.
        if key == Self.voiceOverTop, system.voiceOverIsOn() { return nil }
        return key
    }
    private static let voiceOverTop = Hotkey(keyCode: Hotkey.escape.keyCode,
                                             modifiers: Hotkey.maskControl | Hotkey.maskAlternate | Hotkey.maskShift)

    func updateDelay(cancelPending: Bool = false) {
        eventTap.updateDelay(cancelPending: cancelPending)
        for channel in extras { channel.updateDelay(cancelPending: cancelPending) }
    }

    /// The Mac is locked, sleeps or shows another user, so nobody may see the keys come up. A shortcut
    /// that stayed held would take the next press for the same one (AD-446).
    func endHolds() {
        carbon.endHold()
        eventTap.endHold()
        for channel in extras { channel.endHold() }
    }

    func refreshPermissionState() {
        if extras.contains(where: \.usesEventTap) { applyExtras() }
        guard backend == .eventTap else { return }
        // A tap made with other access can stay deaf, so every change builds a new one.
        eventTap.stop()
        startEventTap()
        refreshEventTapStatus()
    }

    /// With access to only some apps the tap usually hears nothing, but it costs nothing to
    /// try; the status still says what macOS allows.
    private func startEventTap() {
        if permissions.accessibility != .none { eventTap.start() }
    }

    private func refreshEventTapStatus() {
        for channel in extras where channel.usesEventTap && permissions.accessibility != .none {
            channel.refresh()
        }
        guard backend == .eventTap else { return }
        if permissions.accessibility != .none { eventTap.refresh() }
        let active = eventTap.isActive && permissions.accessibilityGranted
        if active != isActive {
            Self.log.notice("event tap active=\(active) key=\(self.hotkey.displayString)")
            isActive = active
        }
        let status = active
            ? String(localized: "Active (\(hotkey.localizedDisplayString))")
            : permissions.accessibilityGranted
                ? String(localized: "Allowed, but the shortcut doesn’t respond. Reopen Glyvox.")
                : Self.missingAccess(permissions.accessibility, for: hotkey)
        if statusText != status { statusText = status }
    }

    /// Why a shortcut that needs the event tap cannot work yet.
    static func missingAccess(_ access: AccessibilityAccess, for hotkey: Hotkey) -> String {
        access == .someApps
            ? String(localized: "Some apps only. This shortcut doesn’t respond.")
            : String(localized: "Shortcut needs full access (\(hotkey.localizedDisplayString))")
    }

    private func begins(_ shortcut: Holder) -> Bool {
        guard !isSuspended, holder == nil else { return false }
        holder = shortcut
        onHoldChange?()
        return true
    }

    private func ends(_ shortcut: Holder) -> Bool {
        guard holder == shortcut else { return false }
        holder = nil
        onHoldChange?()
        return true
    }

    private func press() {
        guard !isSuspended else { return }
        deliveredPresses += 1
        guard begins(.dictation) else { return }
        Self.log.notice("press \(self.hotkey.displayString, privacy: .public)")
        onPress?()
    }

    private func release() {
        guard ends(.dictation) else { return }
        Self.log.notice("release \(self.hotkey.displayString, privacy: .public)")
        onRelease?()
    }
}

/// What a profile or Edit shortcut does (AD-104).
enum HotkeyAction: Hashable {
    case profile(UUID)
    case edit
}

struct HotkeyBinding: Equatable {
    var action: HotkeyAction
    var hotkey: Hotkey
}

/// One extra shortcut with the same backend rules as dictation's: Carbon for an
/// immediate key combination, the event tap for modifier-only keys, fn and a
/// trigger delay.
@MainActor
private final class ExtraChannel {
    let action: HotkeyAction
    var onPress: ((HotkeyAction) -> Void)?
    var onRelease: ((HotkeyAction) -> Void)?
    var shouldDelayPress: () -> Bool = { true }
    private let carbon: CarbonHotkey
    private let eventTap: EventTapHotkey
    private(set) var usesEventTap = false

    init(action: HotkeyAction, createsTap: Bool, system: HotkeySystem, group: HotkeyInputGroup) {
        self.action = action
        carbon = CarbonHotkey(system: system)
        eventTap = EventTapHotkey(createsTap: createsTap, system: system, group: group)
        carbon.onPress = { [weak self] in self?.press() }
        carbon.onRelease = { [weak self] in self?.release() }
        eventTap.onPress = { [weak self] in self?.press() }
        eventTap.onRelease = { [weak self] in self?.release() }
        eventTap.shouldDelayPress = { [weak self] in self?.shouldDelayPress() ?? true }
    }

    /// Returns why the shortcut cannot work now, or nil.
    func start(_ hotkey: Hotkey, triggerDelayMilliseconds: Int, access: AccessibilityAccess) -> String? {
        if triggerDelayMilliseconds == 0, CarbonHotkey.canRegister(hotkey) {
            return carbon.register(hotkey) ? nil
                : String(localized: "Could not register \(hotkey.localizedDisplayString); another app may own it.")
        }
        usesEventTap = true
        eventTap.hotkey = hotkey
        eventTap.triggerDelayMilliseconds = triggerDelayMilliseconds
        if access != .none { eventTap.start() }
        return access == .full ? nil : HotkeyService.missingAccess(access, for: hotkey)
    }

    func stop() {
        carbon.unregister()
        eventTap.stop()
    }

    func endHold() {
        carbon.endHold()
        eventTap.endHold()
    }

    func updateDelay(cancelPending: Bool) { eventTap.updateDelay(cancelPending: cancelPending) }
    func refresh() { eventTap.refresh() }

    private func press() { onPress?(action) }
    private func release() { onRelease?(action) }
}
