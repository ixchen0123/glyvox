import AppKit
import Carbon.HIToolbox
import Foundation
import GlyvoxCore
import os

/// Key-combination hotkeys via Carbon `RegisterEventHotKey`. Needs no
/// permission, delivers both press and release, and swallows the combo.
/// Cannot express modifier-only keys or fn; those use the event tap.
/// Main-actor only: Carbon delivers hot-key events on the main event target.
@MainActor
final class CarbonHotkey {
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "hotkey")
    private static var registry: [UInt32: CarbonHotkey] = [:]
    private static var nextID: UInt32 = 1
    private static var handlerInstalled = false

    private let id: UInt32
    private var registration: HotkeySystem.Cancel?
    private let system: HotkeySystem
    private(set) var isDown = false
    var isRegistered: Bool { registration != nil }
    private var departureObservers: [NSObjectProtocol] = []
    var onPress: (@MainActor () -> Void)?
    var onRelease: (@MainActor () -> Void)?
    /// The hold ended without a release that macOS reported. Counts as a release when nobody asks.
    var onInterruption: (@MainActor () -> Void)?

    init(system: HotkeySystem = .live) {
        self.system = system
        id = CarbonHotkey.nextID
        CarbonHotkey.nextID += 1
    }

    isolated deinit { unregister() }

    nonisolated static func canRegister(_ hotkey: Hotkey) -> Bool {
        !hotkey.isModifierOnly && hotkey.modifiers & Hotkey.maskSecondaryFn == 0
    }

    @discardableResult
    func register(_ hotkey: Hotkey) -> Bool {
        unregister()
        guard CarbonHotkey.canRegister(hotkey), let registration = system.registerHotKey(hotkey, id) else { return false }
        self.registration = registration
        CarbonHotkey.registry[id] = self
        departureObservers = HotkeySystem.departures.map { name in
            system.notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endHold() }
            }
        }
        CarbonHotkey.log.notice("Carbon hotkey registered: \(hotkey.displayString, privacy: .public)")
        return true
    }

    static func registerWithSystem(_ hotkey: Hotkey, id: UInt32) -> HotkeySystem.Cancel? {
        installHandlerIfNeeded()

        var mods: UInt32 = 0
        if hotkey.modifiers & Hotkey.maskCommand != 0 { mods |= UInt32(cmdKey) }
        if hotkey.modifiers & Hotkey.maskAlternate != 0 { mods |= UInt32(optionKey) }
        if hotkey.modifiers & Hotkey.maskControl != 0 { mods |= UInt32(controlKey) }
        if hotkey.modifiers & Hotkey.maskShift != 0 { mods |= UInt32(shiftKey) }

        let hotKeyID = EventHotKeyID(signature: 0x5452_5342, id: id) // 'TRSB'
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(hotkey.keyCode), mods, hotKeyID, GetEventDispatcherTarget(), 0, &newRef)
        guard status == noErr, let newRef else {
            CarbonHotkey.log.error("RegisterEventHotKey failed status=\(status) hotkey=\(hotkey.displayString)")
            return nil
        }
        return { UnregisterEventHotKey(newRef) }
    }

    func unregister() {
        registration?()
        registration = nil
        CarbonHotkey.registry[id] = nil
        for observer in departureObservers { system.notifications.removeObserver(observer) }
        departureObservers = []
        endHold()
    }

    /// macOS reports no release once the shortcut is unregistered, the Mac sleeps or another
    /// user takes over.
    private func endHold(isReleased: Bool = false) {
        guard isDown else { return }
        isDown = false
        if !isReleased, let onInterruption { onInterruption() } else { onRelease?() }
    }

    static func receive(id: UInt32, pressed: Bool) {
        guard let instance = registry[id] else { return }
        log.notice("hotkey \(pressed ? "pressed" : "released", privacy: .public)")
        // Also before a new press: one that is still held means that its release never came.
        instance.endHold(isReleased: !pressed)
        // Ending the hold can also end the registration, after which no release would come.
        guard pressed, instance.isRegistered else { return }
        instance.isDown = true
        instance.onPress?()
    }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ -> OSStatus in
            guard let event else { return noErr }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            let kind = GetEventKind(event)
            // The event dispatcher target delivers on the main thread.
            MainActor.assumeIsolated {
                switch kind {
                case UInt32(kEventHotKeyPressed): CarbonHotkey.receive(id: hotKeyID.id, pressed: true)
                case UInt32(kEventHotKeyReleased): CarbonHotkey.receive(id: hotKeyID.id, pressed: false)
                default: break
                }
            }
            return noErr
        }, types.count, &types, nil, nil)
        handlerInstalled = status == noErr
        if status != noErr { log.error("InstallEventHandler failed status=\(status)") }
    }
}
