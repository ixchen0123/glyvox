import Foundation

/// A global hotkey: a key plus modifiers, a single modifier, or a modifier combination.
public struct Hotkey: Codable, Sendable, Equatable, Hashable {
    /// Virtual key code (kVK_*). Ignored for modifier combinations.
    public var keyCode: UInt16
    /// CGEventFlags masked to ⌘ ⌥ ⌃ ⇧ fn. Zero for a single modifier-only key.
    public var modifiers: UInt64
    public var isModifierOnly: Bool

    public init(keyCode: UInt16, modifiers: UInt64 = 0, isModifierOnly: Bool = false) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Hotkey.relevantModifierMask
        self.isModifierOnly = isModifierOnly
    }

    /// ⌃ ⌥, the default. Either side of each modifier works; requires Accessibility.
    public static let controlOption = Hotkey(
        keyCode: 0, modifiers: maskControl | maskAlternate, isModifierOnly: true)
    /// ⌥ Space remains available as a custom shortcut.
    public static let optionSpace = Hotkey(keyCode: 49, modifiers: Hotkey.maskAlternate)
    public static let escape = Hotkey(keyCode: 53)

    // Device-independent CGEventFlags bits (identical to NSEvent.ModifierFlags).
    public static let maskShift: UInt64 = 1 << 17
    public static let maskControl: UInt64 = 1 << 18
    public static let maskAlternate: UInt64 = 1 << 19
    public static let maskCommand: UInt64 = 1 << 20
    public static let maskSecondaryFn: UInt64 = 1 << 23
    public static let relevantModifierMask: UInt64 = maskShift | maskControl | maskAlternate | maskCommand | maskSecondaryFn

    /// Shift is part of this shortcut, so it cannot also lock a send (AD-104).
    public var usesShift: Bool {
        modifiers & Self.maskShift != 0 || (isModifierOnly && Self.modifierFlag(for: keyCode) == Self.maskShift)
    }

    /// macOS reports fn with these keys, held or not, so it is saved with them too.
    public static let functionKeys: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 115, 116, 117, 119, 121, 123, 124, 125, 126,
    ]

    /// What Esc arrives as while this shortcut is held (AD-399): its modifiers stay down. Nil when
    /// Glyvox cannot take Esc then: fn cannot be registered, ⌘ with Esc belongs to macOS (Force
    /// Quit), Esc may be part of the shortcut itself, and `others` can use the same keys.
    public func cancelKey(beside others: [Hotkey] = []) -> Hotkey? {
        var held = modifiers
        if isModifierOnly {
            if held == 0 { held = Self.modifierFlag(for: keyCode) ?? 0 }
        } else {
            if Self.functionKeys.contains(keyCode) { held &= ~Self.maskSecondaryFn }
            if keyCode == Self.escape.keyCode { return nil }
        }
        guard held & (Self.maskCommand | Self.maskSecondaryFn) == 0 else { return nil }
        let key = Hotkey(keyCode: Self.escape.keyCode, modifiers: held)
        return others.contains(key) ? nil : key
    }

    /// Pressing these keys can complete `shorter` on the way, which then starts first (AD-330):
    /// ⌃⌥E holds ⌃⌥ before E goes down. Only ⇧⌃⌥ begun with ⇧ gets past ⌃⌥. A key on one side,
    /// such as Right ⌥, is left out, since the other side does not start it.
    public func includes(_ shorter: Hotkey) -> Bool {
        guard shorter.isModifierOnly, self != shorter else { return false }
        let needed = shorter.modifiers != 0 ? shorter.modifiers
            : Self.modifierFlag(for: shorter.keyCode) == Self.maskSecondaryFn ? Self.maskSecondaryFn : 0
        return needed != 0 && modifiers & needed == needed
    }

    /// The flag bit toggled by a modifier key code, or nil for non-modifier keys.
    public static func modifierFlag(for keyCode: UInt16) -> UInt64? {
        switch keyCode {
        case 54, 55: return maskCommand
        case 58, 61: return maskAlternate
        case 59, 62: return maskControl
        case 56, 60: return maskShift
        case 63: return maskSecondaryFn
        default: return nil
        }
    }

    /// One label per key cap, modifiers first: ["⌥", "Space"] or ["Right ⌥"].
    public var keyCaps: [String] {
        if isModifierOnly && modifiers == 0 { return [Hotkey.modifierKeyName(keyCode)] }
        var caps: [String] = []
        if modifiers & Hotkey.maskSecondaryFn != 0 { caps.append("fn") }
        if modifiers & Hotkey.maskControl != 0 { caps.append("⌃") }
        if modifiers & Hotkey.maskAlternate != 0 { caps.append("⌥") }
        if modifiers & Hotkey.maskShift != 0 { caps.append("⇧") }
        if modifiers & Hotkey.maskCommand != 0 { caps.append("⌘") }
        if !isModifierOnly { caps.append(Hotkey.keyName(keyCode)) }
        return caps
    }

    /// English cap labels for logs and matching; the interface uses `displayCaps`.
    public var displayString: String { keyCaps.joined(separator: " ") }

    /// Cap labels for the interface: a modifier-only key's side word is localized
    /// ("右 ⌥"); the key symbols and names stay as printed on Mac keyboards.
    public var displayCaps: [String] { keyCaps.map(Hotkey.displayCap) }

    /// The caps as one string for sentences and menus. A left-to-right isolate keeps the
    /// modifiers ahead of the key inside right-to-left text (U+2066 … U+2069), and each
    /// cap's own first-strong isolate lets a localized side word read in its script.
    public var localizedDisplayString: String {
        "\u{2066}" + displayCaps.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " ") + "\u{2069}"
    }

    public static func displayCap(_ cap: String) -> String {
        if cap.hasPrefix("Left ") {
            let key = String(cap.dropFirst(5))
            return String(localized: "Left \(key)", bundle: .module, comment: "A modifier key on the left side of the keyboard, e.g. Left ⌥")
        }
        if cap.hasPrefix("Right ") {
            let key = String(cap.dropFirst(6))
            return String(localized: "Right \(key)", bundle: .module, comment: "A modifier key on the right side of the keyboard, e.g. Right ⌥")
        }
        return cap
    }

    public static func modifierKeyName(_ code: UInt16) -> String {
        switch code {
        case 54: return "Right ⌘"
        case 55: return "Left ⌘"
        case 58: return "Left ⌥"
        case 61: return "Right ⌥"
        case 59: return "Left ⌃"
        case 62: return "Right ⌃"
        case 56: return "Left ⇧"
        case 60: return "Right ⇧"
        case 63: return "fn"
        default: return "Key \(code)"
        }
    }

    public static func keyName(_ code: UInt16) -> String {
        if let n = keyNames[code] { return n }
        return "Key \(code)"
    }

    private static let keyNames: [UInt16: String] = [
        49: "Space", 36: "↩", 48: "⇥", 53: "⎋", 51: "⌫", 117: "⌦",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "Home", 119: "End", 116: "PgUp", 121: "PgDn",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J",
        40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T",
        32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`",
    ]
}
