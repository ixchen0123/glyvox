import Foundation
import GlyvoxControl
import GlyvoxCore

/// Shortcuts as the command line writes them: `control+option+space`, `right-option`, `fn`.
enum ShortcutText {
    private static let modifiers: [(name: String, flag: UInt64)] = [
        ("fn", Hotkey.maskSecondaryFn), ("control", Hotkey.maskControl), ("option", Hotkey.maskAlternate),
        ("shift", Hotkey.maskShift), ("command", Hotkey.maskCommand),
    ]
    private static let aliases = [
        "ctrl": "control", "opt": "option", "alt": "option", "cmd": "command", "⌃": "control", "⌥": "option", "⇧": "shift",
        "⌘": "command", "enter": "return", "esc": "escape", "backspace": "delete",
    ]
    private static let sides: [(name: String, code: UInt16)] = [
        ("right-command", 54), ("left-command", 55), ("left-option", 58), ("right-option", 61), ("left-control", 59),
        ("right-control", 62), ("left-shift", 56), ("right-shift", 60), ("fn", 63),
    ]
    private static let names: [String: String] = [
        "Space": "space", "↩": "return", "⇥": "tab", "⎋": "escape", "⌫": "delete", "⌦": "forward-delete",
        "←": "left", "→": "right", "↓": "down", "↑": "up", "PgUp": "page-up", "PgDn": "page-down",
    ]
    private static let codes: [String: UInt16] = Dictionary(
        (0...127).map { (name(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
    /// macOS reports fn with these keys, so the recorder stores it too.
    private static let functionKeys: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 115, 116, 117, 119, 121, 123, 124, 125, 126,
    ]

    private static func name(of code: UInt16) -> String {
        let cap = Hotkey.keyName(code)
        return names[cap] ?? cap.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    static func text(_ hotkey: Hotkey) -> String {
        if hotkey.isModifierOnly, hotkey.modifiers == 0 {
            return sides.first { $0.code == hotkey.keyCode }?.name ?? name(of: hotkey.keyCode)
        }
        let implied = !hotkey.isModifierOnly && functionKeys.contains(hotkey.keyCode) ? Hotkey.maskSecondaryFn : 0
        let held = modifiers.filter { hotkey.modifiers & ~implied & $0.flag != 0 }.map(\.name)
        return (held + (hotkey.isModifierOnly ? [] : [name(of: hotkey.keyCode)])).joined(separator: "+")
    }

    static func parse(_ text: String) throws(ControlError) -> Hotkey {
        let words = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { part in
            let word = part.trimmingCharacters(in: .whitespaces)
            return aliases[word] ?? word
        }
        if words.count == 1, let side = sides.first(where: { $0.name == words[0] }) {
            return Hotkey(keyCode: side.code, isModifierOnly: true)
        }
        var flags: UInt64 = 0
        var key: UInt16?
        for word in words {
            if let modifier = modifiers.first(where: { $0.name == word }) {
                flags |= modifier.flag
            } else if key == nil, let code = codes[word] {
                key = code
            } else {
                throw .invalid("“\(text)” is not a shortcut. Join the keys with plus signs, such as control+option+space or right-option.")
            }
        }
        guard let key else {
            guard flags.nonzeroBitCount > 1 else {
                throw .invalid("Say which \(words[0]) key, such as left-\(words[0]), or add another key.")
            }
            return Hotkey(keyCode: 0, modifiers: flags, isModifierOnly: true)
        }
        if functionKeys.contains(key) { flags |= Hotkey.maskSecondaryFn }
        guard flags & ~Hotkey.maskShift != 0 else {
            throw .invalid(key == Hotkey.escape.keyCode && flags == 0 ? "Holding Escape cancels a recording."
                           : "“\(text)” would stop that key from typing. Add control, option or command.")
        }
        return Hotkey(keyCode: key, modifiers: flags)
    }
}
