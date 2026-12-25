import Foundation
import UIKit

/// What the field being written in takes, read from its keyboard type and never from its text.
enum KeyboardField {
    case text
    /// Email addresses, web addresses and ASCII fields take no full-width marks.
    case latin
    /// Number fields: the same marks, and the keyboard opens on its digits.
    case digits

    init(_ type: UIKeyboardType) {
        self = switch type {
        case .numberPad, .decimalPad, .asciiCapableNumberPad: .digits
        case .asciiCapable, .emailAddress, .URL: .latin
        default: .text
        }
    }
}

/// One row of punctuation keys. A key types exactly what it shows.
struct KeyboardMarkRow: Equatable {
    /// Draws each mark in this language's own form, also inside another interface language.
    let language: String
    let marks: [String]
}

/// The punctuation each interface language offers (AD-368, `DESIGN.md`).
enum KeyboardMarks {
    static let digits = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]

    /// Two rows for each language; the first two marks also stand beside the space key.
    static let rows: [String: [[String]]] = [
        "en": [[",", ".", "?", "!", "'", "\"", ":", "-", "@"],
               [";", "(", ")", "/", "&", "%", "$", "#", "+"]],
        "es": [[",", ".", "¿", "?", "¡", "!", ":", "\"", "-"],
               [";", "(", ")", "/", "@", "%", "€", "$", "&"]],
        "ja": [["、", "。", "？", "！", "「", "」", "・", "〜", "."],
               ["：", "（", "）", "『", "』", "…", "/", "%", "¥"]],
        "zh-Hans": [["，", "。", "、", "？", "！", "：", "“", "”", "."],
                    ["；", "（", "）", "《", "》", "……", "——", "/", "%"]],
        "zh-Hant": [["，", "。", "、", "？", "！", "：", "「", "」", "."],
                    ["；", "（", "）", "《", "》", "……", "——", "/", "%"]],
    ]

    /// The rows a field gets, in the order the More Punctuation key shows them. A third row serves
    /// people who write another language than their interface: English beside Chinese and Japanese,
    /// otherwise the first language of the iPhone's list that has marks of its own.
    static func rows(interface: String, preferred: [String], field: KeyboardField) -> [KeyboardMarkRow] {
        let language = field == .text ? shipped(interface) ?? "en" : "en"
        var result = (rows[language] ?? []).map { KeyboardMarkRow(language: language, marks: $0) }
        guard field == .text else { return result }
        let other = language == "en" || language == "es"
            ? preferred.lazy.compactMap(shipped).first { $0 != language && $0 != "en" } : "en"
        if let other, let first = rows[other]?.first { result.append(KeyboardMarkRow(language: other, marks: first)) }
        return result
    }

    /// The language with marks here that a language identifier stands for, or nil.
    private static func shipped(_ identifier: String) -> String? {
        guard let match = Bundle.preferredLocalizations(from: rows.keys.sorted(), forPreferences: [identifier]).first,
              Locale.Language(identifier: match).languageCode == Locale.Language(identifier: identifier).languageCode
        else { return nil }
        return match
    }

    /// The iPhone's own list. A language chosen for Glyvox alone would narrow `Locale.preferredLanguages`
    /// to that one; Core's `SystemLanguages` reads it the same way, but the keyboard does not link Core.
    static var preferredLanguages: [String] {
        let key = "AppleLanguages"
        // A launch argument, as screenshots use, stands in for the iPhone's languages.
        guard UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key] == nil,
              let list = CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication,
                                                kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String],
              !list.isEmpty else { return Locale.preferredLanguages }
        return list
    }

    /// What VoiceOver calls a mark. The interface language's own form has the plain name; only the
    /// other width says so, which is why each language words these for itself.
    static func name(of mark: String) -> String {
        names[mark].map { String(localized: $0) } ?? mark
    }

    static let names: [String: LocalizedStringResource] = [
        ",": "Comma",
        ".": "Period",
        "?": "Question Mark",
        "!": "Exclamation Mark",
        "¿": "Inverted Question Mark",
        "¡": "Inverted Exclamation Mark",
        "'": "Apostrophe",
        "\"": "Quotation Mark",
        ":": "Colon",
        ";": "Semicolon",
        "-": "Hyphen",
        "@": "At Sign",
        "(": "Left Parenthesis",
        ")": "Right Parenthesis",
        "/": "Slash",
        "&": "Ampersand",
        "%": "Percent Sign",
        "$": "Dollar Sign",
        "#": "Number Sign",
        "+": "Plus Sign",
        "€": "Euro Sign",
        "¥": "Yen Sign",
        "，": "Full-Width Comma",
        "。": "Full-Width Period",
        "、": "Ideographic Comma",
        "？": "Full-Width Question Mark",
        "！": "Full-Width Exclamation Mark",
        "：": "Full-Width Colon",
        "；": "Full-Width Semicolon",
        "「": "Left Corner Bracket",
        "」": "Right Corner Bracket",
        "『": "Left Double Corner Bracket",
        "』": "Right Double Corner Bracket",
        "“": "Left Double Quotation Mark",
        "”": "Right Double Quotation Mark",
        "（": "Full-Width Left Parenthesis",
        "）": "Full-Width Right Parenthesis",
        "《": "Left Double Angle Bracket",
        "》": "Right Double Angle Bracket",
        "……": "Double Ellipsis",
        "…": "Ellipsis",
        "——": "Double Dash",
        "・": "Middle Dot",
        "〜": "Wave Dash",
    ]
}
