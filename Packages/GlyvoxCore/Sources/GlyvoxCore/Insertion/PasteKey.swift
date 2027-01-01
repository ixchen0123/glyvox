#if os(macOS)
// The key for a synthetic paste; macOS only.

import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// The key that means ⌘V on a keyboard layout. Apps read a shortcut from the character that the layout
/// gives the key while ⌘ is held. The key for V on a US keyboard is ⌘K in Dvorak, ⌘, in Dvorak for the
/// right hand and ⌘C in Turkish F, while "Dvorak – QWERTY ⌘" keeps it.
@MainActor
enum PasteKey {
    /// The US key, right for almost every layout, and the only guess where no key types a "v".
    private static let usual = CGKeyCode(kVK_ANSI_V)

    /// The layout in use, also under an input method.
    static var currentLayout: TISInputSource? { TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() }

    static func code(on layout: TISInputSource?) -> CGKeyCode {
        // The literal is `kTISPropertyUnicodeKeyLayoutData`, a global variable that Swift 6 refuses.
        guard let layout, let property = TISGetInputSourceProperty(layout, "TISPropertyUnicodeKeyLayoutData" as CFString),
              let bytes = CFDataGetBytePtr(Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()) else { return usual }
        let keys = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let keyboard = UInt32(LMGetKbdType())
        return code { key in
            var deadKey: UInt32 = 0, length = 0
            var characters: [UniChar] = [0, 0, 0, 0]
            let status = UCKeyTranslate(keys, key, UInt16(kUCKeyActionDisplay), UInt32(cmdKey >> 8), keyboard,
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, characters.count, &length, &characters)
            return status == noErr ? String(utf16CodeUnits: characters, count: length) : nil
        }
    }

    /// `character` answers what a key types while ⌘ is held.
    static func code(character: (CGKeyCode) -> String?) -> CGKeyCode {
        if character(usual) == "v" { return usual }
        return (0..<128).first { character($0) == "v" } ?? usual
    }
}

#endif
