import GlyvoxCore

/// Esc while Glyvox records or waits to send (AD-384). It is registered only then, since no other
/// app sees Esc meanwhile, and until the key that is down comes up: otherwise the app in front would
/// receive the rest of a press that was meant for Glyvox. Needs no permission and sees no other key.
@MainActor
final class EscapeKey {
    private let hotkey: CarbonHotkey
    private var isWanted = false
    var onPress: (@MainActor () -> Void)?
    var onRelease: (@MainActor () -> Void)?
    /// The press ended without anyone seeing the key come up.
    var onInterruption: (@MainActor () -> Void)?

    init(system: HotkeySystem) {
        hotkey = CarbonHotkey(system: system)
        hotkey.onPress = { [weak self] in self?.onPress?() }
        hotkey.onRelease = { [weak self] in
            self?.onRelease?()
            self?.settle()
        }
        hotkey.onInterruption = { [weak self] in
            self?.onInterruption?()
            self?.settle()
        }
    }

    /// As macOS reported it. Reading the keyboard itself may need a permission.
    var isDown: Bool { hotkey.isDown }

    func listen(_ wanted: Bool) {
        isWanted = wanted
        settle()
    }

    /// The Mac is locked, sleeps or shows another user: a key that is still down belongs to them.
    func leave() {
        isWanted = false
        hotkey.unregister()
    }

    /// Registering again would end the press that is under way.
    private func settle() {
        if isWanted { if !hotkey.isRegistered { hotkey.register(.escape) } }
        else if hotkey.isRegistered, !hotkey.isDown { hotkey.unregister() }
    }
}
