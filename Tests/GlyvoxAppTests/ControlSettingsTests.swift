import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// `SettingsCatalog` against the stores: every stored choice has a key or a reason.
@MainActor
final class ControlSettingsTests: ControlTestCase {
    /// Stored values by path. Nested options expand, so a new field inside one counts too.
    private func stored() -> [String: String] {
        let nested: Set = ["asr", "llm", "appIcons", "hudTimer", "liveText"]
        var values: [String: String] = [:]
        for child in Mirror(reflecting: container.settings).children {
            guard let label = child.label?.drop(while: { $0 == "_" }), !["defaults", "$observationRegistrar"].contains(label) else { continue }
            guard nested.contains(String(label)) else {
                values[String(label)] = String(describing: child.value)
                continue
            }
            for field in Mirror(reflecting: child.value).children {
                values["\(label).\(field.label ?? "")"] = String(describing: field.value)
            }
        }
        values["interfaceLanguage"] = String(describing: container.interfaceLanguage.selection)
        values["loginItem"] = String(describing: container.loginItem.state)
        for feature in ExperimentalFeature.allCases { values["experiments." + feature.rawValue] = "\(container.experiments[feature])" }
        return values
    }

    /// Another valid value for a key, as a person would type it.
    private func sample(_ spec: SettingSpec, _ current: JSONValue) async -> String? {
        switch spec.kind {
        case .boolean: return current == true ? "off" : "on"
        case .choice(let values): return values.first { .string($0) != current && $0 != "none" }
        case .integer(let range): return String(current == .int(range.upperBound) ? range.lowerBound : range.upperBound)
        case .number: return "0.25"
        case .text: return "/bin/cat"
        case .profile: return "Concise"
        case .shortcut:
            let keys = ["shortcut.dictation": "right-option", "shortcut.edit": "control+option+e",
                        "shortcut.profile-one": "f5", "shortcut.profile-two": "command+shift+2"]
            return keys[spec.key]
        case .language:
            if spec.key == "speech.language" { return "en" }
            let locales = await AppleSpeechTranscriber.supportedLocaleIdentifiers()
            return locales.map { $0.replacingOccurrences(of: "_", with: "-") }.first { .string($0) != current }
        }
    }

    func testEveryStoredSettingHasAKeyOrAReason() async throws {
        XCTAssertEqual(Set(SettingsHandlers.bindings.keys), Set(SettingsCatalog.all.map(\.key)))
        let original = stored()
        var mapped: Set<String> = ["commandLineEnabled", "commandLineRecordingEnabled"]
        // Profiles come before their shortcuts.
        let order = SettingsCatalog.all.sorted { $0.key.hasSuffix("-profile") && !$1.key.hasSuffix("-profile") }
        var changed: [String] = []
        for spec in order where spec.writable && !spec.key.hasPrefix("updates.") {
            let before = stored()
            let current = try await data("settings get", ["key": .string(spec.key)])
            XCTAssertEqual(current["changed"], false, spec.key)
            guard let text = await sample(spec, current["value"] ?? .null) else {
                XCTAssertTrue(spec.key.hasSuffix("locale") || spec.key == "preview.language", spec.key)
                mapped.insert(spec.key == "preview.language" ? "livePreviewLocale" : "asr.appleLocale")
                continue
            }
            let set = try await data("settings set", ["key": .string(spec.key), "value": .string(text)])
            XCTAssertEqual(set["previous"], current["value"], spec.key)
            XCTAssertNotEqual(set["value"], current["value"], spec.key)
            let after = stored()
            let paths = after.keys.filter { after[$0] != before[$0] }
            XCTAssertEqual(paths.count, 1, "\(spec.key) changed \(paths)")
            mapped.formUnion(paths)
            changed.append(spec.key)
        }
        let paths = Set(original.keys)
        XCTAssertEqual(paths.subtracting(mapped).subtracting(SettingsCatalog.excluded.keys), [], "Add a key or a reason")
        XCTAssertEqual(Set(SettingsCatalog.excluded.keys).subtracting(paths), [], "Excluded but not stored")
        XCTAssertEqual(mapped.intersection(SettingsCatalog.excluded.keys), [], "Excluded but mapped")

        let listed = try await data("settings list", ["changed": true])
        XCTAssertEqual(Set(listed["settings"]?.arrayValue?.compactMap { $0["key"]?.stringValue } ?? []),
                       Set(changed + ["command-line.enabled"]))
        _ = try await data("settings reset", ["key": .strings(changed), "yes": true])
        let final = stored()
        XCTAssertEqual(final.filter { original[$0.key] != $0.value }, [:])
    }

    func testValuesAreCheckedLikeTheWindows() async throws {
        for (key, value) in [("appearance.theme", "blue"), ("behavior.maximum-recording", "601"), ("shortcut.delay", "-1"),
                             ("preview.enabled", "maybe"), ("recording-window.disco-intensity", "nan"), ("output.script", "run.sh"),
                             ("speech.language", "nonsense"), ("shortcut.dictation", "none"), ("shortcut.dictation", "a"),
                             ("shortcut.edit", "escape"), ("shortcut.edit", "control"), ("shortcut.edit", "option+control"),
                             ("shortcut.profile-one", "f5"), ("shortcut.profile-two-profile", "Clean")] {
            let refusal = await error("settings set", ["key": .string(key), "value": .string(value)])
            XCTAssertEqual(refusal?.code, .invalidArgument, "\(key) \(value)")
        }
        XCTAssertNil(container.settings.editHotkey)
        let unknown = await error("settings get", ["key": "theme"])
        XCTAssertEqual(unknown?.code, .notFound)
        XCTAssertEqual(unknown?.details["candidates"], ["appearance.theme"])
        let described = try await data("settings describe", ["key": "recording time"])
        XCTAssertEqual(described["settings"]?.arrayValue?.compactMap { $0["key"]?.stringValue },
                       ["recording-window.timer", "recording-window.timer-position"])
    }

    /// Isolated containers hold the login item in memory, so the command never reaches macOS.
    func testOpenAtLoginFollowsTheLoginItem() async throws {
        XCTAssertFalse(container.loginItem.usesSystem)
        let on = try await data("settings set", ["key": "behavior.open-at-login", "value": "on"])
        XCTAssertEqual(on["value"], true)
        XCTAssertTrue(container.loginItem.isOn)
        container.loginItem.set(false)
        let off = try await data("settings get", ["key": "behavior.open-at-login"])
        XCTAssertEqual(off["value"], false)
        let preview = try await data("settings set", ["key": "behavior.open-at-login", "value": "on", "dry-run": true])
        XCTAssertEqual(preview["value"], true)
        XCTAssertFalse(container.loginItem.isOn, "A preview registers nothing")
    }

    func testOnlyAPersonChangesTheSwitches() async {
        for key in ["command-line.enabled", "command-line.recording"] {
            let set = await error("settings set", ["key": .string(key), "value": "on", "yes": true])
            XCTAssertEqual(set?.code, .confirmationRequired, key)
            let reset = await error("settings reset", ["key": [.string(key)], "yes": true])
            XCTAssertEqual(reset?.code, .confirmationRequired, key)
        }
        XCTAssertTrue(container.settings.commandLineEnabled)
        XCTAssertFalse(container.settings.commandLineRecordingEnabled)
    }

    func testAShorterAudioRetentionCountsAsDeleting() async throws {
        let history = try XCTUnwrap(container.history)
        container.settings.audioRetention = .forever
        let old = DictationRecord(createdAt: Date(timeIntervalSinceNow: -20 * 86_400), mode: "Clean", family: "other",
                                  rawTranscript: "old", refinedText: "old", finalText: "old", asrEngine: "fixture",
                                  audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true)
        _ = try history.save(old, samples: [Float](repeating: 0.1, count: 16_000))

        let refusal = await error("settings set", ["key": "audio.keep", "value": "week"])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        XCTAssertEqual(refusal?.details["preview"]?["settings"]?[0]?["removes"]?["recordings"], 1)
        let reset = await error("settings reset", ["key": ["appearance.theme", "audio.keep"]])
        XCTAssertEqual(reset?.code, .confirmationRequired)
        let preview = try await data("settings set", ["key": "audio.keep", "value": "month", "dry-run": true])
        XCTAssertEqual(preview["removes"]?["recordings"], 0)
        XCTAssertEqual(container.settings.audioRetention, .forever)

        _ = try await data("settings set", ["key": "audio.keep", "value": "week", "yes": true])
        XCTAssertEqual(container.settings.audioRetention, .week)
        // Keeping them longer deletes nothing.
        _ = try await data("settings set", ["key": "audio.keep", "value": "forever"])
        XCTAssertEqual(container.settings.audioRetention, .forever)
    }

    /// Without History nobody knows what a shorter retention deletes, and zero would say nothing.
    func testAnUncountedRetentionChangeStillAsks() async throws {
        fixture.tearDown()
        fixture = IsolatedContainer(seed: { data in
            try FileManager.default.createDirectory(at: data.appendingPathComponent("history.sqlite"), withIntermediateDirectories: true)
        })
        container.settings.commandLineEnabled = true
        XCTAssertNil(container.history)
        container.settings.audioRetention = .forever
        let refusal = await error("settings set", ["key": "audio.keep", "value": "week"])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        let removes = refusal?.details["preview"]?["settings"]?[0]?["removes"]
        XCTAssertEqual(removes?["recordings"], .null)
        XCTAssertNotNil(removes?["notice"]?.stringValue)
        XCTAssertEqual(container.settings.audioRetention, .forever)

        // Reset App counts what it can and says that the rest is unknown.
        let preview = try await data("cleanup preview", ["scope": "reset-app"])
        XCTAssertEqual(preview["countsAvailable"], false)
        XCTAssertNotNil(preview["notice"]?.stringValue)
        let items = preview["items"]?.arrayValue ?? []
        XCTAssertEqual(items.compactMap { $0["kind"] }, ["history", "audio", "app-data"])
        XCTAssertEqual(items.first?["count"], .null)
    }

    /// AD-319: recordings without a saved choice are kept, so choosing Off is what deletes them.
    func testChoosingOffWithoutASavedChoiceCountsAsDeleting() async throws {
        let history = try XCTUnwrap(container.history)
        XCTAssertEqual(container.settings.audioRetention, .off)
        XCTAssertEqual(container.settings.savedAudioCutoff(), .distantPast)
        let preview = try await data("settings set", ["key": "audio.keep", "value": "off", "dry-run": true])
        XCTAssertNil(preview["removes"], "Without recordings there is nothing to confirm")

        let record = DictationRecord(createdAt: Date(), mode: "Clean", family: "other", rawTranscript: "kept", refinedText: "kept",
                                     finalText: "kept", asrEngine: "fixture", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true)
        _ = try history.save(record, samples: [Float](repeating: 0.1, count: 16_000))
        for (command, arguments) in [("settings set", ["key": "audio.keep", "value": "off"]),
                                     ("settings reset", ["key": ["audio.keep"]])] as [(String, [String: JSONValue])] {
            let refusal = await error(command, arguments)
            XCTAssertEqual(refusal?.code, .confirmationRequired, command)
            XCTAssertEqual(refusal?.details["preview"]?["settings"]?[0]?["removes"]?["recordings"], 1, command)
        }
        XCTAssertEqual(container.settings.savedAudioCutoff(), .distantPast, "A refusal saves nothing")

        _ = try await data("settings set", ["key": "audio.keep", "value": "off", "yes": true])
        XCTAssertNil(container.settings.savedAudioCutoff(), "The same value is still saved as a choice")
    }

    func testTheInterfaceLanguageWaitsForTheNextLaunch() async throws {
        let code = container.interfaceLanguage.launchLanguage == "ja" ? "es" : "ja"
        let set = try await data("settings set", ["key": "appearance.language", "value": .string(code)])
        XCTAssertEqual(set["restartRequired"], true)
        XCTAssertNotNil(set["note"]?.stringValue)
    }

    func testShortcutsReadAndWriteTheSameWay() throws {
        for text in ["control+option", "control+option+space", "right-option", "fn", "f5", "control+left", "shift+command+2", "command+,"] {
            XCTAssertEqual(ShortcutText.text(try ShortcutText.parse(text)), text)
        }
        XCTAssertEqual(try ShortcutText.parse("ctrl + alt"), .controlOption)
        XCTAssertEqual(try ShortcutText.parse("⌥+space"), .optionSpace)
        // As the recorder stores it: macOS reports fn with function keys.
        XCTAssertEqual(try ShortcutText.parse("f5"), Hotkey(keyCode: 96, modifiers: Hotkey.maskSecondaryFn))
    }
}
