import GlyvoxCore

/// Esc while Glyvox records or waits to send (AD-384). It is registered only then, since no other
/// app sees Esc meanwhile, and until the key that is down comes up: otherwise the app in front would
/// receive the rest of a press that was meant for Glyvox. Needs no permission and sees no other key.
///
/// Someone who holds the shortcut to talk presses its modifiers together with Esc, which macOS treats
/// as other keys. While a recording goes on, those are registered beside Esc alone (AD-399). Both are
/// the same key on the keyboard, so together they make one press.
@MainActor
final class EscapeKey {
    private let alone: CarbonHotkey
    private let withShortcut: CarbonHotkey
    private var isWanted = false, isRecording = false
    /// Esc with the modifiers of the shortcut that is held, and what of it is registered.
    private var combination: Hotkey?, registered: Hotkey?
    /// The one that began the press under way.
    private var pressed: CarbonHotkey?
    var onPress: (@MainActor () -> Void)?
    var onRelease: (@MainActor () -> Void)?
    /// The press ended without anyone seeing the key come up.
    var onInterruption: (@MainActor () -> Void)?

    init(system: HotkeySystem) {
        alone = CarbonHotkey(system: system)
        withShortcut = CarbonHotkey(system: system)
        for key in [alone, withShortcut] {
            key.onPress = { [weak self, weak key] in
                // Letting go of the shortcut can make macOS report the same press once more.
                guard let self, let key, pressed == nil else { return }
                pressed = key
                onPress?()
            }
            // The key came up, whichever of the two hears of it.
            key.onRelease = { [weak self] in self?.end { $0.onRelease?() } }
            key.onInterruption = { [weak self, weak key] in
                guard let self, let key, pressed === key else { return }
                end { $0.onInterruption?() }
            }
        }
    }

    /// As macOS reported it. Reading the keyboard itself may need a permission.
    var isDown: Bool { pressed != nil }

    func listen(_ wanted: Bool, isRecording: Bool = false) {
        isWanted = wanted
        self.isRecording = isRecording
        settle()
    }

    /// The shortcut that is held to talk changes what Esc arrives as; nil for no such shortcut.
    /// One without modifiers, such as F5, leaves it Esc alone.
    func hold(_ combination: Hotkey?) {
        self.combination = combination == .escape ? nil : combination
        settle()
    }

    /// Someone chose these keys for a shortcut of their own, which comes first.
    func yield(to shortcuts: [Hotkey]) {
        if let combination, shortcuts.contains(combination) { self.combination = nil }
        if let registered, shortcuts.contains(registered) { unregisterCombination() }
    }

    /// The Mac is locked, sleeps or shows another user: a key that is still down belongs to them.
    func leave() {
        isWanted = false
        alone.unregister()
        unregisterCombination()
    }

    private func end(_ report: (EscapeKey) -> Void) {
        guard pressed != nil else { return }
        pressed = nil
        report(self)
        settle()
    }

    /// Registering again would end the press that is under way.
    private func settle() {
        guard !isDown else { return }
        if !isWanted { alone.unregister() } else if !alone.isRegistered { alone.register(.escape) }
        let wanted = isWanted && isRecording ? combination : nil
        guard wanted != registered else { return }
        unregisterCombination()
        // macOS may refuse it. `CarbonHotkey` logs that, and Esc alone still works.
        if let wanted, withShortcut.register(wanted) { registered = wanted }
    }

    private func unregisterCombination() {
        registered = nil
        withShortcut.unregister()
    }
}
