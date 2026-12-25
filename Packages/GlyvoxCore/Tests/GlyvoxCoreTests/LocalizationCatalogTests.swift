import Foundation
import XCTest
@testable import GlyvoxCore

/// Every interface string ships in each language of `Config/languages.json`. New or
/// changed English copy fails here until `scripts/localization.py sync` adds it and it
/// is translated into all of them.
final class LocalizationCatalogTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    /// Shipped interface languages besides the English source (`Config/languages.json`).
    private static let languages: [String] = {
        let url = repository.appendingPathComponent("Config/languages.json")
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
        return ((config["languages"] as? [[String: Any]]) ?? []).compactMap { $0["code"] as? String }
    }()
    private static let catalogs = [
        "Sources/App/Localizable.xcstrings",
        "Sources/App/InfoPlist.xcstrings",
        "Sources/App/AppShortcuts.xcstrings",
        "Packages/GlyvoxCore/Sources/GlyvoxCore/Resources/Localizable.xcstrings",
    ]

    func testEveryCatalogKeyHasCurrentTranslations() throws {
        var problems: [String] = []
        for path in Self.catalogs {
            let url = Self.repository.appendingPathComponent(path)
            let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], path)
            XCTAssertEqual(catalog["sourceLanguage"] as? String, "en", path)
            let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]], path)
            XCTAssertFalse(strings.isEmpty, path)
            for (key, entry) in strings where entry["shouldTranslate"] as? Bool != false
                && !key.trimmingCharacters(in: .whitespaces).isEmpty {
                if entry["extractionState"] as? String == "stale" {
                    problems.append("\(path): stale \(key)")
                    continue
                }
                let localizations = entry["localizations"] as? [String: Any]
                let source = (((localizations?["en"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String) ?? key
                for language in Self.languages {
                    let localization = localizations?[language] as? [String: Any]
                    let units = Self.units(localization)
                    guard !units.isEmpty, units.allSatisfy({ $0.state == "translated"
                        && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }) else {
                        problems.append("\(path): missing \(language) \(key)")
                        continue
                    }
                    // A plural form may spell out its number ("one day"); `other` keeps every argument.
                    let expected = Self.placeholders(source)
                    for unit in units where unit.category == nil || unit.category == "other" {
                        if Self.placeholders(unit.value) != expected {
                            problems.append("\(path): \(language) placeholders differ for \(key) -> \(unit.value)")
                        }
                    }
                    for unit in units where unit.category != nil && unit.category != "other" {
                        if !Set(Self.placeholders(unit.value)).isSubset(of: expected) {
                            problems.append("\(path): \(language) plural form adds a placeholder for \(key) -> \(unit.value)")
                        }
                    }
                }
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.sorted().joined(separator: "\n"))
    }

    /// A model's details leave out a strength that only repeats its languages (AD-345). The strength
    /// is Core's text and the languages the app's, so both must translate the count the same way.
    func testBothCatalogsCountLanguagesTheSameWay() throws {
        var forms: [NSDictionary] = []
        for path in Self.catalogs where path.hasSuffix("/Localizable.xcstrings") {
            let url = Self.repository.appendingPathComponent(path)
            let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], path)
            let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]], path)
            forms.append(try XCTUnwrap(strings["%lld languages"]?["localizations"] as? NSDictionary, path))
        }
        XCTAssertEqual(forms.count, 2)
        XCTAssertEqual(forms.first, forms.last)
    }

    /// A price, percentage or decimal typed into a sentence keeps one region's format in every
    /// region (AD-305). Pass the number in through `NumberText` instead.
    func testNumbersInCopyAreArguments() throws {
        let typed = try NSRegularExpression(pattern: #"[$€]\s?\d|\d[.,]\d+\s?(%|USD|美元|US\$)|\d\s?%(?!\d*\$?l*[@d])"#)
        func isTyped(_ text: String) -> Bool { typed.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        for sample in ["$0.27 per hour", "10,3\u{00A0}% de error", "42.0%", "0.0045 美元", "12% word error"] { XCTAssertTrue(isTyped(sample), sample) }
        for sample in ["%1$lld%% of %2$lld", "GPT-4.1", "Qwen3-ASR 1.7B", "%@ word error"] { XCTAssertFalse(isTyped(sample), sample) }
        var problems: [String] = []
        for path in Self.catalogs {
            let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.repository.appendingPathComponent(path))) as? [String: Any])
            for (key, entry) in try XCTUnwrap(catalog["strings"] as? [String: [String: Any]], path) {
                let values = (entry["localizations"] as? [String: [String: Any]] ?? [:]).values.flatMap { Self.units($0).map(\.value) }
                problems += ([key] + values).filter(isTyped).map { "\(path): \($0)" }
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.sorted().joined(separator: "\n"))
    }

    /// AD-370: a file set aside is out of reach on iPhone, so its app says what it did instead of where
    /// to restore the file. The Mac's words stay as they were, and the pages where the iPhone app offers
    /// its own Reload leave no second form behind.
    func testUnreadableFilesAreExplainedForEachApp() throws {
        let mac: [[String: String]] = [
            [
                "en": "Profiles could not be read or backed up. Saving is blocked to protect the original. Check the data folder permissions, then choose Reload.",
                "es": "No se pudieron leer los perfiles ni hacer una copia de seguridad. Se bloqueó el guardado para proteger el original. Revisa los permisos de la carpeta de datos y elige “Volver a cargar”.",
                "ja": "モードを読み込むこともバックアップすることもできませんでした。元のファイルを保護するため、保存を停止しています。データフォルダの権限を確認してから「再読み込み」を選択してください。",
                "zh-Hans": "无法读取或备份模式。为保护原始文件，已暂停保存。请检查数据文件夹权限，然后选择“重新加载”。",
                "zh-Hant": "無法讀取或備份模式。為保護原始檔案，已暫停儲存。請檢查 Glyvox 資料夾的權限，再選擇「重新載入」。",
            ],
            [
                "en": "Profiles could not be read. The original is preserved as %@ in the data folder. Defaults are shown until you restore your file.",
                "es": "No se pudieron leer los perfiles. El original se conserva como %@ en la carpeta de datos. Se muestran los valores predeterminados hasta que restaures tu archivo.",
                "ja": "モードを読み込めませんでした。元のファイルはデータフォルダに %@ として保存されています。ファイルを復元するまではデフォルトが表示されます。",
                "zh-Hans": "无法读取模式。原始文件已在数据文件夹中保留为 %@。在你恢复该文件之前，会先显示默认设置。",
                "zh-Hant": "無法讀取模式。原始檔案已在 Glyvox 的資料夾中保留為 %@。在你復原該檔案前，會先顯示預設值。",
            ],
            [
                "en": "Vocabulary could not be read or backed up. Saving is blocked to protect the original. Check the data folder permissions, then choose Reload.",
                "es": "No se pudo leer el vocabulario ni hacer una copia de seguridad. Se bloqueó el guardado para proteger el original. Revisa los permisos de la carpeta de datos y elige “Volver a cargar”.",
                "ja": "語彙を読み込むこともバックアップすることもできませんでした。元のファイルを保護するため、保存を停止しています。データフォルダの権限を確認してから「再読み込み」を選択してください。",
                "zh-Hans": "无法读取或备份词汇。为保护原始文件，已暂停保存。请检查数据文件夹权限，然后选择“重新加载”。",
                "zh-Hant": "無法讀取或備份詞彙。為保護原始檔案，已暫停儲存。請檢查 Glyvox 資料夾的權限，再選擇「重新載入」。",
            ],
            [
                "en": "Vocabulary could not be read. The original is preserved as %@ in the data folder. Recover that file before replacing it with an empty vocabulary.",
                "es": "No se pudo leer el vocabulario. El original se conserva como %@ en la carpeta de datos. Recupera ese archivo antes de reemplazarlo por un vocabulario vacío.",
                "ja": "語彙を読み込めませんでした。元のファイルはデータフォルダに %@ として保存されています。空の語彙で置き換える前に、そのファイルを復元してください。",
                "zh-Hans": "无法读取词汇。原始文件已在数据文件夹中保留为 %@。请先恢复该文件，再用空白词汇替换。",
                "zh-Hant": "無法讀取詞彙。原始檔案已在 Glyvox 的資料夾中保留為 %@。請先復原該檔案，再以空白詞彙取代。",
            ],
        ]
        let path = "Packages/GlyvoxCore/Sources/GlyvoxCore/Resources/Localizable.xcstrings"
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.repository.appendingPathComponent(path))) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
        for sentences in mac {
            let key = try XCTUnwrap(sentences["en"]), setAside = key.contains("%@")
            let localizations = try XCTUnwrap(strings[key]?["localizations"] as? [String: [String: Any]], key)
            XCTAssertEqual(sentences.keys.sorted(), (["en"] + Self.languages).sorted())
            for (language, sentence) in sentences {
                let devices = (localizations[language]?["variations"] as? [String: [String: [String: Any]]])?["device"]
                // English without forms is its key.
                let other = Self.units(devices?["other"] ?? localizations[language]).first?.value ?? (language == "en" ? key : nil)
                XCTAssertEqual(other, sentence, language)
                let phone = Self.units(devices?["iphone"]).first?.value
                XCTAssertEqual(phone != nil, setAside, "\(language): \(key)")
                for place in ["data folder", "carpeta", "フォルダ", "文件夹", "資料夾"] {
                    XCTAssertFalse(phone?.contains(place) == true, phone ?? "")
                }
            }
        }
    }

    /// Core's sentences serve both apps (AD-312). One that names a page or setting only the Mac
    /// has needs an `iphone` device variation in English and every language, unless the iPhone
    /// app never shows it: then its start is listed here.
    func testSentencesNamingMacPagesHaveAnIPhoneForm() throws {
        let macOnly = [
            "Allow Microphone and Screen", "Apple Speech does not support this preview", "Apple Speech live preview",
            "Can’t read Codex", "Check your refinement key or sign-in", "Claude Code or Codex", "Glyvox can control",
            "In System Settings, allow Glyvox to insert", "Install %@ in Models", "Install Apple Speech for", "Live text",
            "Live transcript", "Microphone access denied", "Qwen3-ASR does not support", "Refining the text on this Mac",
            "Selected text unchanged", "Some app files are still", "Some of Glyvox’s settings are still", "The app list", "The Edit shortcut", "The refinement model may have been retired",
        ]
        let macWords = try NSRegularExpression(pattern: #"\b(in|on|from|the|Open) Models\b|\b[Tt]his Mac\b|System Settings|Allow Access\b"#)
        func namesMac(_ text: String) -> Bool { macWords.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        let path = "Packages/GlyvoxCore/Sources/GlyvoxCore/Resources/Localizable.xcstrings"
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.repository.appendingPathComponent(path))) as? [String: Any])
        var problems: [String] = [], forms = 0
        for (key, entry) in try XCTUnwrap(catalog["strings"] as? [String: [String: Any]]) {
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            func form(_ language: String, _ device: String) -> String? {
                let devices = (localizations[language]?["variations"] as? [String: [String: [String: Any]]])?["device"]
                return (devices?[device]?["stringUnit"] as? [String: Any])?["value"] as? String
            }
            let phone = (["en"] + Self.languages).map { form($0, "iphone") }
            if phone.contains(where: { $0 != nil }) {
                forms += 1
                if phone.contains(where: { $0 == nil }) { problems.append("no iPhone form in every language: \(key)") }
                if namesMac(phone[0] ?? "") { problems.append("the iPhone form names the Mac: \(phone[0] ?? "")") }
                // The Mac keeps its own sentence, in English and in translation.
                if Self.placeholders(form("en", "other") ?? "") != Self.placeholders(key) { problems.append("no Mac form: \(key)") }
            } else if namesMac(key), !macOnly.contains(where: key.hasPrefix) {
                problems.append("names a Mac page without an iPhone form: \(key)")
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.sorted().joined(separator: "\n"))
        XCTAssertGreaterThan(forms, 0)
        #if os(macOS)
        XCTAssertEqual(RecordingPrerequisites.missingSpeechModel, "Choose a speech model in Models.")
        #endif
    }

    /// Siri and Shortcuts reject an App Shortcut phrase without the app name, in any language.
    func testAppShortcutPhrasesKeepTheApplicationName() throws {
        let url = Self.repository.appendingPathComponent("Sources/App/AppShortcuts.xcstrings")
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
        XCTAssertEqual(Set(strings.keys), ["Start dictation in ${applicationName}", "Stop dictation in ${applicationName}",
                                           "Cancel dictation in ${applicationName}"])
        for (key, entry) in strings {
            XCTAssertTrue(key.contains("${applicationName}"), key)
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: [String: Any]], key)
            XCTAssertTrue(Set(Self.languages).isSubset(of: localizations.keys), "\(key): \(localizations.keys.sorted())")
            for (language, localization) in localizations {
                let value = (localization["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
                XCTAssertEqual(value.components(separatedBy: "${applicationName}").count, 2, "\(language): \(value)")
            }
        }
    }

    func testShippedLanguagesMatchTheBundleAndCoreBundleResolvesEachLanguage() throws {
        // Shipped languages match the bundle localizations.
        do {
            XCTAssertFalse(Self.languages.isEmpty, "Config/languages.json lists no languages")
            let project = try String(contentsOf: Self.repository.appendingPathComponent("project.yml"), encoding: .utf8)
            let line = try XCTUnwrap(project.split(separator: "\n").first { $0.contains("CFBundleLocalizations:") })
            let listed = line.split(separator: "[").last?.split(separator: "]").first?
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
            XCTAssertEqual(Set(listed), Set(Self.languages + ["en"]))
            for language in Self.languages {
                XCTAssertTrue(Bundle.module.localizations.contains(language), "Core bundle lacks \(language): \(Bundle.module.localizations)")
            }
        }

        // Settings > Appearance > Language lists the same languages and names (AD-137).
        do {
            let url = Self.repository.appendingPathComponent("Config/languages.json")
            let config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let listed = try XCTUnwrap(config["languages"] as? [[String: Any]]).compactMap { entry -> InterfaceLanguage? in
                guard let code = entry["code"] as? String, let name = entry["name"] as? String else { return nil }
                return InterfaceLanguage(code: code, name: name)
            }
            XCTAssertEqual(InterfaceLanguage.shipped, [InterfaceLanguage(code: "en", name: "English")] + listed)
        }

        // The Core bundle resolves Traditional Chinese.
        do {
            XCTAssertTrue(Bundle.module.localizations.contains("zh-Hant"), "\(Bundle.module.localizations)")
            let path = try XCTUnwrap(Bundle.module.path(forResource: "zh-Hant", ofType: "lproj"))
            let chinese = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(chinese.localizedString(forKey: "Off", value: nil, table: nil), "關閉")
            XCTAssertEqual(chinese.localizedString(forKey: "Dictation copied", value: nil, table: nil), "聽寫內容已拷貝")
            // Built-in profile names and a modifier key's side are shown in the interface language.
            XCTAssertEqual(chinese.localizedString(forKey: "Clean", value: nil, table: nil), "整理")
            XCTAssertEqual(chinese.localizedString(forKey: "Verbatim", value: nil, table: nil), "逐字")
            XCTAssertEqual(chinese.localizedString(forKey: "Right %@", value: nil, table: nil), "右 %@")
            // The test process runs in English: Core copy keeps its exact source wording.
            XCTAssertEqual(AppearanceMode.light.title, "Light")
        }

        // The Core bundle resolves Simplified Chinese.
        do {
            XCTAssertTrue(Bundle.module.localizations.contains("zh-Hans"), "\(Bundle.module.localizations)")
            let path = try XCTUnwrap(Bundle.module.path(forResource: "zh-Hans", ofType: "lproj"))
            let chinese = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(chinese.localizedString(forKey: "Off", value: nil, table: nil), "关闭")
            XCTAssertEqual(chinese.localizedString(forKey: "Dictation copied", value: nil, table: nil), "听写内容已复制")
            // Built-in profile names and a modifier key's side are shown in the interface language.
            XCTAssertEqual(chinese.localizedString(forKey: "Clean", value: nil, table: nil), "整理")
            XCTAssertEqual(chinese.localizedString(forKey: "Verbatim", value: nil, table: nil), "逐字")
            XCTAssertEqual(chinese.localizedString(forKey: "Right %@", value: nil, table: nil), "右 %@")
            XCTAssertEqual(chinese.localizedString(forKey: "Microphone", value: nil, table: nil), "麦克风")
        }

        // The Core bundle resolves Spanish and Japanese.
        do {
            let expected: [String: [String: String]] = [
                "es": ["Off": "Desactivado", "Dictation copied": "Dictado copiado", "Clean": "Limpio",
                       "Verbatim": "Literal", "Right %@": "%@ derecha", "Microphone": "Micrófono"],
                "ja": ["Off": "オフ", "Dictation copied": "音声入力をコピーしました", "Clean": "クリーン",
                       "Verbatim": "逐語", "Right %@": "右 %@", "Microphone": "マイク"],
            ]
            for (language, values) in expected {
                XCTAssertTrue(Bundle.module.localizations.contains(language), "\(Bundle.module.localizations)")
                let path = try XCTUnwrap(Bundle.module.path(forResource: language, ofType: "lproj"), language)
                let bundle = try XCTUnwrap(Bundle(path: path))
                for (key, value) in values {
                    XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), value, "\(language): \(key)")
                }
            }
        }
    }

    private struct Unit {
        let category: String?
        let state: String
        let value: String
    }

    /// The plain string unit, or every plural form of a language's localization.
    /// Every value of one language, through its device and plural variations.
    private static func units(_ localization: [String: Any]?, category: String? = nil) -> [Unit] {
        guard let localization else { return [] }
        if let unit = localization["stringUnit"] as? [String: Any] {
            return [Unit(category: category, state: unit["state"] as? String ?? "", value: unit["value"] as? String ?? "")]
        }
        let variations = localization["variations"] as? [String: [String: [String: Any]]] ?? [:]
        return (variations["device"] ?? [:]).values.flatMap { units($0) }
            + (variations["plural"] ?? [:]).flatMap { units($0.value, category: $0.key) }
    }

    /// Argument types in order, ignoring positional reordering such as %2$@ before %1$@.
    private static func placeholders(_ text: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: #"%(?:(\d+)\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?([@dDuUxXoOfeEgGcCsSpaAF%])"#)
        var found: [Int: String] = [:]
        var position = 0
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let kind = String(text[Range(match.range(at: 2), in: text)!])
            guard kind != "%" else { continue }
            position += 1
            let index = Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) } ?? position
            found[index] = "dioux".contains(kind.lowercased()) ? "d" : kind.lowercased()
        }
        return found.keys.sorted().map { found[$0]! }
    }
}
