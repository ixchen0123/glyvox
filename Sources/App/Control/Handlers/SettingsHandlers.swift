import Foundation
import GlyvoxControl
import GlyvoxCore

/// `settings`: every stored choice without a command of its own. Values go through the
/// stores the Settings window writes, with the same limits.
@MainActor
enum SettingsHandlers {
    static let handlers: [String: ControlOperation] = [
        "settings list": list, "settings get": get, "settings set": set, "settings reset": reset, "settings describe": describe,
    ]

    /// A checked value, not yet applied.
    struct Change {
        var value: JSONValue
        var apply: @MainActor () -> Void
        /// What applying it deletes.
        var removes: [String: JSONValue]?
    }

    /// Where a key is stored.
    struct Binding {
        var get: @MainActor (AppContainer) -> JSONValue
        var prepare: @MainActor (AppContainer, JSONValue) async throws -> Change
        /// The default of a setting that follows the Mac.
        var fallback: @MainActor (AppContainer) -> JSONValue? = { _ in nil }
    }

    // MARK: Commands

    private static func find(_ text: String) throws(ControlError) -> SettingSpec {
        let wanted = ControlMatch.key(text)
        if let spec = SettingsCatalog.all.first(where: { ControlMatch.key($0.key) == wanted }) { return spec }
        let related = matching(text).map(\.key)
        throw ControlError(.notFound, "There is no setting “\(text)”.", next: "glyvox settings describe",
                           details: related.isEmpty ? [:] : ["candidates": .strings(related)])
    }

    /// Keys that start with the text, or failing that keys and descriptions that mention it.
    private static func matching(_ text: String) -> [SettingSpec] {
        let wanted = ControlMatch.key(text)
        let starting = SettingsCatalog.all.filter { $0.key.lowercased().hasPrefix(wanted) }
        return starting.isEmpty ? SettingsCatalog.all.filter { ControlMatch.key($0.key + " " + $0.summary).contains(wanted) } : starting
    }

    static func binding(_ spec: SettingSpec) throws(ControlError) -> Binding {
        guard let binding = bindings[spec.key] else { throw ControlError(.internal, "“\(spec.key)” has no store.") }
        return binding
    }

    static func defaultValue(_ spec: SettingSpec, _ container: AppContainer) -> JSONValue? {
        spec.defaultValue ?? bindings[spec.key]?.fallback(container)
    }

    private static func row(_ spec: SettingSpec, _ container: AppContainer) throws -> [String: JSONValue] {
        let value = try binding(spec).get(container), standard = defaultValue(spec, container)
        return ["key": .string(spec.key), "value": value, "default": standard ?? .null,
                "changed": .bool(standard != nil && standard != value)]
    }

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let section = context.arguments.string("section").map(ControlMatch.key)
        let specs = SettingsCatalog.all.filter { spec in section.map { spec.key.hasPrefix($0) } ?? true }
        if let section, specs.isEmpty { throw ControlError.notFound("setting section", section, next: "glyvox settings list") }
        var rows = try specs.map { try row($0, context.container) }
        if context.arguments.flag("changed") { rows = rows.filter { $0["changed"] == true } }
        let text = rows.map { "\($0["key"]?.stringValue ?? "") = \(SettingSpec.text($0["value"] ?? .null))" }
        return ControlResult(["settings": .array(rows.map(JSONValue.object))], text: text.joined(separator: "\n"))
    }

    private static func get(_ context: ControlContext) async throws -> ControlResult {
        let row = try row(find(context.arguments.required("key")), context.container)
        return ControlResult(row, text: SettingSpec.text(row["value"] ?? .null))
    }

    private static func describe(_ context: ControlContext) async throws -> ControlResult {
        let query = context.arguments.string("key")
        let specs = query.map(matching) ?? SettingsCatalog.all
        if let query, specs.isEmpty { throw ControlError.notFound("setting", query, next: "glyvox settings describe") }
        let rows = specs.map { spec -> [String: JSONValue] in
            var row: [String: JSONValue] = [
                "key": .string(spec.key), "summary": .string(spec.summary), "type": .string(spec.kind.name),
                "accepts": .string(spec.kind.accepts), "choices": .null, "minimum": .null, "maximum": .null,
                "default": defaultValue(spec, context.container) ?? .null, "writable": .bool(spec.writable),
                "restartRequired": .bool(spec.needsRestart),
            ]
            switch spec.kind {
            case .choice(let values): row["choices"] = .strings(values)
            case .integer(let range): (row["minimum"], row["maximum"]) = (.int(range.lowerBound), .int(range.upperBound))
            case .number(let range): (row["minimum"], row["maximum"]) = (.number(range.lowerBound), .number(range.upperBound))
            default: break
            }
            return row
        }
        let text = zip(specs, rows).map { spec, row in
            "\(spec.key)\n  \(spec.summary)\n  Takes \(spec.kind.accepts). Default: \(SettingSpec.text(row["default"] ?? .null))."
                + (spec.writable ? "" : " Only a person can change it, in \(ControlTarget.settingsPage).")
        }
        return ControlResult(["settings": .array(rows.map(JSONValue.object))], text: text.joined(separator: "\n"))
    }

    private static func set(_ context: ControlContext) async throws -> ControlResult {
        let spec = try find(context.arguments.required("key"))
        let value = try parse(context.arguments.required("value"), for: spec)
        let rows = try await apply([(spec, value)], context)
        return ControlResult(rows[0])
    }

    private static func reset(_ context: ControlContext) async throws -> ControlResult {
        var seen: Set<String> = []
        let specs = try context.arguments.strings("key").map(find).filter { seen.insert($0.key).inserted }
        let changes = try specs.map { spec in
            guard let value = defaultValue(spec, context.container) else {
                throw ControlError(.unsupported, "“\(spec.key)” has no default on this copy of Glyvox.")
            }
            return (spec, value)
        }
        let rows = try await apply(changes, context)
        return ControlResult(["settings": .array(rows.map(JSONValue.object))])
    }

    /// Checks every change before making the first, so a refusal changes nothing.
    private static func apply(_ wanted: [(spec: SettingSpec, value: JSONValue)], _ context: ControlContext) async throws
        -> [[String: JSONValue]] {
        let container = context.container
        var changes: [(spec: SettingSpec, change: Change)] = []
        for (spec, value) in wanted {
            guard spec.writable else {
                throw ControlError(.confirmationRequired, "Only a person can change “\(spec.key)”, in the app.",
                                   next: ControlTarget.settingsPage)
            }
            try await changes.append((spec, binding(spec).prepare(container, value)))
        }
        func rows(applied: Bool) throws -> [[String: JSONValue]] {
            try changes.map { spec, change in
                let previous = try binding(spec).get(container)
                if applied { change.apply() }
                let value = applied ? try binding(spec).get(container) : change.value
                var row: [String: JSONValue] = [
                    "key": .string(spec.key), "value": value, "previous": previous, "note": .optional(note(spec, container)),
                    "restartRequired": .bool(spec.needsRestart && (applied ? container.interfaceLanguage.needsRelaunch : value != previous)),
                ]
                if let removes = change.removes { row["removes"] = .object(removes) }
                return row
            }
        }
        if context.arguments.flag("dry-run") { return try rows(applied: false) }
        if changes.contains(where: { $0.change.removes != nil }), !context.arguments.flag("yes") {
            throw ControlError(.confirmationRequired, "This deletes saved recordings. Check the preview, then repeat the command with --yes.",
                               details: ["preview": .object(["settings": .array(try rows(applied: false).map(JSONValue.object))])])
        }
        return try rows(applied: true)
    }

    /// Settings that wait for another one, as the window hides or disables them.
    private static let needs: [String: String] = [
        "recording-window.disco-intensity": "recording-window.disco", "recording-window.timer-position": "recording-window.timer",
        "send.when-unconfirmed": "send.with-shift", "preview.source": "preview.enabled", "preview.language": "preview.enabled",
        "preview.style": "preview.enabled", "preview.lines": "preview.enabled", "preview.text-size": "preview.enabled",
        "preview.animation": "preview.enabled",
    ]

    private static func note(_ spec: SettingSpec, _ container: AppContainer) -> String? {
        let settings = container.settings
        if let other = needs[spec.key], bindings[other]?.get(container) == false { return "Takes effect once \(other) is on." }
        if spec.key.hasPrefix("recording-window."), settings.hudStyle == .none, spec.key != "recording-window.style" {
            return "Takes effect once recording-window.style is not none."
        }
        if spec.key == "output.destination", settings.outputDestination == .script, settings.outputScriptPath.isEmpty {
            return "Set output.script to the script's full path before dictating."
        }
        if spec.key == "behavior.open-at-login" {
            switch container.loginItem.issue {
            case .failed: return "macOS did not change this."
            case .needsApproval: return "Login Items in System Settings does not allow it."
            case .notInstalled, nil: return nil
            }
        }
        if spec.needsRestart, container.interfaceLanguage.needsRelaunch { return "Applies the next time Glyvox opens." }
        return nil
    }

    // MARK: Values

    static func parse(_ text: String, for spec: SettingSpec) throws(ControlError) -> JSONValue {
        let word = ControlMatch.key(text)
        func refuse() -> ControlError {
            .invalid("“\(spec.key)” takes \(spec.kind.accepts).", next: "glyvox settings describe \(spec.key)")
        }
        switch spec.kind {
        case .boolean:
            if ["on", "true", "yes", "1"].contains(word) { return true }
            if ["off", "false", "no", "0"].contains(word) { return false }
            throw refuse()
        case .choice(let values):
            guard let value = values.first(where: { ControlMatch.key($0) == word }) else { throw refuse() }
            return .string(value)
        case .integer(let range):
            guard let value = Int(word), range.contains(value) else { throw refuse() }
            return .int(value)
        case .number(let range):
            guard let value = Double(word), range.contains(value) else { throw refuse() }
            return .number(value)
        case .shortcut(let optional):
            if optional, word == "none" { return .null }
            return try .string(ShortcutText.text(ShortcutText.parse(text)))
        case .profile:
            return word == "none" ? .null : .string(text)
        case .text, .language:
            return .string(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func kebab(_ name: String) -> String {
        name.reduce(into: "") { $0 += $1.isUppercase ? "-\($1.lowercased())" : String($1) }
    }

    // MARK: Stores

    private typealias Stored<Value> = ReferenceWritableKeyPath<AppSettings, Value>

    private static func toggle(_ path: Stored<Bool>) -> Binding {
        Binding(get: { .bool($0.settings[keyPath: path]) }) { container, value in
            Change(value: value) { container.settings[keyPath: path] = value == true }
        }
    }

    private static func integer(_ path: Stored<Int>) -> Binding {
        Binding(get: { .int($0.settings[keyPath: path]) }) { container, value in
            Change(value: value) { container.settings[keyPath: path] = value.intValue ?? 0 }
        }
    }

    private static func choice<Value: CaseIterable & RawRepresentable & Equatable>(
        _ path: Stored<Value>, _ names: @escaping (Value) -> String = { kebab($0.rawValue) }
    ) -> Binding where Value.RawValue == String {
        Binding(get: { .string(names($0.settings[keyPath: path])) }) { container, value in
            guard let choice = Value.allCases.first(where: { .string(names($0)) == value }) else {
                throw ControlError(.internal, "A choice has no stored value.")
            }
            return Change(value: value) { container.settings[keyPath: path] = choice }
        }
    }

    static let bindings: [String: Binding] = {
        var all: [String: Binding] = [
            "appearance.theme": choice(\.appearance), "appearance.style": choice(\.interfaceStyle),
            "appearance.text-size": choice(\.textSize), "appearance.language": language,
            "appearance.light-icon": choice(\.appIcons.light), "appearance.dark-icon": choice(\.appIcons.dark),
            "recording-window.style": choice(\.hudStyle), "recording-window.disco": toggle(\.hudDiscoEnabled),
            "recording-window.disco-intensity": Binding(get: { .number($0.settings.hudDiscoIntensity) }) { container, value in
                Change(value: value) { container.settings.hudDiscoIntensity = value.doubleValue ?? AppSettings.defaultDiscoIntensity }
            },
            "recording-window.timer": toggle(\.hudTimer.isEnabled), "recording-window.timer-position": choice(\.hudTimer.position),
            "shortcut.dictation": shortcut("shortcut.dictation", get: { $0.hotkey }) { $0.hotkey = $1 ?? .controlOption },
            "shortcut.behavior": choice(\.hotkeyBehavior), "shortcut.delay": integer(\.triggerDelayMilliseconds),
            "shortcut.edit": shortcut("shortcut.edit", get: { $0.editHotkey }) { $0.editHotkey = $1 },
            "behavior.open-at-login": openAtLogin,
            "behavior.read-app-context": toggle(\.useAppContext),
            "behavior.vocabulary-in-speech": toggle(\.vocabularyBiasesOnDeviceSpeech),
            "behavior.maximum-recording": integer(\.maxRecordingSeconds),
            "output.destination": outputDestination, "output.script": script,
            "send.with-shift": toggle(\.sendWithShift), "send.flagged-words": choice(\.flagHandling),
            "send.hold-for-code-words": toggle(\.identifiersHoldSend), "send.when-unconfirmed": toggle(\.sendsWhenUnconfirmed),
            "send.show-flags-after-dictation": toggle(\.showsFlagsAfterDictation),
            "preview.enabled": toggle(\.livePreviewEnabled), "preview.source": choice(\.livePreviewSource),
            "preview.language": appleLocale(\.livePreviewLocale),
            "preview.style": choice(\.liveText.style) { $0 == .bare ? "text-only" : $0.rawValue },
            "preview.lines": integer(\.liveText.lines), "preview.text-size": choice(\.liveText.textSize),
            "preview.animation": choice(\.liveText.reveal),
            "speech.language": speechLanguage, "speech.apple-locale": appleLocale(\.asr.appleLocale),
            "speech.chinese-script": chineseScript,
            "models.unload-after": unloadAfter, "models.unload-refinement-on-quit": toggle(\.unloadLLMOnQuit),
            "models.show-all": toggle(\.showsAllLocalModels),
            "audio.keep": audioRetention, "transcribe.summary-template": choice(\.meetingSummaryTemplate),
            "updates.automatic-checks": automaticChecks, "updates.automatic-downloads": automaticDownloads,
            "command-line.enabled": toggle(\.commandLineEnabled), "command-line.recording": toggle(\.commandLineRecordingEnabled),
        ]
        for (slot, name) in ["shortcut.profile-one", "shortcut.profile-two"].enumerated() {
            all[name] = profileShortcut(name, slot: slot)
            all[name + "-profile"] = shortcutProfile(slot: slot)
        }
        for feature in ExperimentalFeature.allCases {
            all["experiments." + feature.rawValue] = Binding(get: { .bool($0.experiments[feature]) }) { container, value in
                Change(value: value) { container.experiments[feature] = value == true }
            }
        }
        return all
    }()

    private static let language = Binding(get: { .string($0.interfaceLanguage.selection?.code ?? "system") }) { container, value in
        Change(value: value) {
            container.interfaceLanguage.select(InterfaceLanguage.shipped.first { .string($0.code) == value })
        }
    }

    /// macOS answers registering with a notification, never a question. Where it needs the
    /// person, the command says so instead of trying.
    private static let openAtLogin = Binding(get: { container in
        container.loginItem.refresh()
        return .bool(container.loginItem.isOn)
    }) { container, value in
        let item = container.loginItem, on = value == true
        item.refresh()
        if on, !item.isOn {
            guard item.canRegister else {
                throw ControlError(.setupRequired, "Move Glyvox to Applications, then open it again.")
            }
            guard item.state != .needsApproval else {
                throw ControlError(.setupRequired, "Login Items in System Settings does not allow Glyvox to open at login.",
                                   next: "System Settings > General > Login Items")
            }
        }
        return Change(value: value) { item.set(on) }
    }

    private static let outputDestination: Binding = {
        var binding = choice(\.outputDestination)
        let prepare = binding.prepare
        binding.prepare = { container, value in
            try RefinementHandlers.checkNotPractising(container)
            return try await prepare(container, value)
        }
        return binding
    }()

    /// Only the path's form is checked: opening a file the caller names could raise a system prompt.
    private static let script = Binding(get: { .string($0.settings.outputScriptPath) }) { container, value in
        let path = NSString(string: value.stringValue ?? "").expandingTildeInPath
        guard path.isEmpty || path.hasPrefix("/") else { throw ControlError.invalid("Give the script's full path.") }
        return Change(value: .string(path)) { container.settings.outputScriptPath = path }
    }

    private static let unloadAfter = Binding(get: { container in
        container.settings.idleUnloadMinutes == 0 ? "never" : .string(String(container.settings.idleUnloadMinutes))
    }) { container, value in
        Change(value: value) { container.settings.idleUnloadMinutes = Int(value.stringValue ?? "") ?? 0 }
    }

    // MARK: Speech

    private static var systemSpeech: ASRConfig { .systemDefault(preferredLanguages: SystemLanguages.preferred) }

    private static let speechLanguage = Binding(get: { container in
        container.settings.asr.language.isEmpty ? "auto" : .string(container.settings.asr.language)
    }) { container, value in
        let language = try ModelHandlers.speechLanguage(value.stringValue ?? "")
        var config = container.speechConfig
        config.language = language
        if let problem = ModelHandlers.languageProblem(config) { throw problem }
        return Change(value: .string(language.isEmpty ? "auto" : language)) { container.settings.asr.language = language }
    }

    private static func appleLocale(_ path: Stored<String>) -> Binding {
        Binding(get: { .string($0.settings[keyPath: path]) }, prepare: { container, value in
            let wanted = value.stringValue ?? ""
            // The Mac's own choice needs no check: Apple Speech finds the nearest language it has.
            let locale = wanted == systemSpeech.appleLocale ? wanted : try await ModelHandlers.appleLocale(wanted)
            return Change(value: .string(locale)) { container.settings[keyPath: path] = locale }
        }, fallback: { _ in .string(systemSpeech.appleLocale) })
    }

    private static let chineseScript: Binding = {
        var binding = choice(\.asr.chineseScript)
        binding.fallback = { _ in .string(systemSpeech.chineseScript.rawValue) }
        return binding
    }()

    // MARK: Shortcuts

    /// Every shortcut in use, by its key. Two settings never share one.
    private static func shortcuts(_ settings: AppSettings) -> [(key: String, hotkey: Hotkey)] {
        let profiles = zip(["shortcut.profile-one", "shortcut.profile-two"], settings.profileHotkeys.map(\.hotkey))
        return ([("shortcut.dictation", settings.hotkey), ("shortcut.edit", settings.editHotkey)] + profiles)
            .compactMap { key, hotkey in hotkey.map { (key, $0) } }
    }

    private static func hotkey(_ value: JSONValue, for key: String, _ settings: AppSettings) throws(ControlError) -> Hotkey? {
        guard let text = value.stringValue else { return nil }
        let hotkey = try ShortcutText.parse(text)
        if let other = shortcuts(settings).first(where: { $0.key != key && $0.hotkey == hotkey }) {
            throw .invalid("“\(text)” is already used by \(other.key).")
        }
        return hotkey
    }

    private static func shortcut(_ key: String, get: @escaping (AppSettings) -> Hotkey?,
                                 set: @escaping (AppSettings, Hotkey?) -> Void) -> Binding {
        Binding(get: { container in get(container.settings).map { .string(ShortcutText.text($0)) } ?? .null }) { container, value in
            let hotkey = try hotkey(value, for: key, container.settings)
            return Change(value: value) { set(container.settings, hotkey) }
        }
    }

    private static func profileShortcut(_ key: String, slot: Int) -> Binding {
        func entry(_ settings: AppSettings) -> ProfileHotkey? {
            settings.profileHotkeys.indices.contains(slot) ? settings.profileHotkeys[slot] : nil
        }
        return Binding(get: { container in entry(container.settings)?.hotkey.map { .string(ShortcutText.text($0)) } ?? .null }) { container, value in
            let settings = container.settings, id = entry(settings)?.id
            guard value == .null || id != nil else {
                throw ControlError.invalid("Choose the shortcut's profile first.", next: "glyvox settings set \(key)-profile <profile>")
            }
            let hotkey = try hotkey(value, for: key, settings)
            return Change(value: value) {
                if let index = settings.profileHotkeys.firstIndex(where: { $0.id == id }) { settings.profileHotkeys[index].hotkey = hotkey }
            }
        }
    }

    private static func shortcutProfile(slot: Int) -> Binding {
        Binding(get: { container in
            let entries = container.settings.profileHotkeys
            guard entries.indices.contains(slot) else { return .null }
            let id = entries[slot].profileID
            return .string(container.profiles.profiles.first { $0.id == id }?.name ?? id.uuidString)
        }) { container, value in
            let settings = container.settings
            guard let name = value.stringValue else {
                // By identity: removing the first moves the second up.
                let id = settings.profileHotkeys.indices.contains(slot) ? settings.profileHotkeys[slot].id : nil
                return Change(value: .null) { settings.profileHotkeys.removeAll { $0.id == id } }
            }
            let profile = try ProfileHandlers.find(name, in: container)
            guard slot <= settings.profileHotkeys.count else {
                throw ControlError.invalid("Set the first shortcut profile before the second.",
                                           next: "glyvox settings set shortcut.profile-one-profile <profile>")
            }
            return Change(value: .string(profile.name)) {
                if settings.profileHotkeys.indices.contains(slot) {
                    settings.profileHotkeys[slot].profileID = profile.id
                } else {
                    settings.profileHotkeys.append(ProfileHotkey(profileID: profile.id))
                }
            }
        }
    }

    // MARK: Audio

    /// Keeping recordings for less time deletes the ones that fall outside it, as the window warns.
    private static let audioRetention: Binding = {
        var binding = choice(\.audioRetention)
        let prepare = binding.prepare
        binding.prepare = { container, value in
            var change = try await prepare(container, value)
            guard let wanted = AudioRetention.allCases.first(where: { .string($0.rawValue) == value }) else { return change }
            let cutoff = wanted.cutoff() ?? .distantFuture
            if cutoff > container.settings.audioRetention.cutoff() ?? .distantFuture {
                change.removes = try await recordings(before: cutoff, container)
            }
            return change
        }
        return binding
    }()

    private static func recordings(before cutoff: Date, _ container: AppContainer) async throws -> [String: JSONValue] {
        let history = container.history
        let expired = try await Task.detached {
            var found: [RecordingAsset] = []
            var offset: Int? = 0
            while let start = offset {
                let page = try history?.recordings(limit: 500, offset: start, source: .dictation)
                found += (page?.entries ?? []).map(\.asset).filter { $0.createdAt < cutoff }
                offset = page?.nextOffset
            }
            return found
        }.value
        return ["recordings": .int(expired.count), "seconds": .number(expired.reduce(0) { $0 + $1.duration })]
    }

    // MARK: Updates

    private static let automaticChecks = updater(
        "SUEnableAutomaticChecks", get: \.automaticallyChecksForUpdates, conflict: { _, _ in nil }) { $0.setAutomaticChecks($1) }

    private static let automaticDownloads = updater(
        "SUAutomaticallyUpdate", get: \.automaticallyDownloadsUpdates, conflict: { updates, on in
            on && !updates.automaticallyChecksForUpdates
                ? .invalid("Automatic downloads need automatic checks.", next: "glyvox settings set updates.automatic-checks on") : nil
        }) { $0.setAutomaticDownloads($1) }

    private static func updater(_ plistKey: String, get: @escaping (AppUpdater) -> Bool,
                                conflict: @escaping (AppUpdater, Bool) -> ControlError?,
                                set: @escaping (AppUpdater, Bool) -> Void) -> Binding {
        Binding(get: { .bool(get($0.updates)) }, prepare: { container, value in
            let updates = container.updates
            guard updates.isStarted else { throw ControlError(.unsupported, DeviceHandlers.unavailable) }
            if let problem = conflict(updates, value == true) { throw problem }
            return Change(value: value) { set(updates, value == true) }
        }, fallback: { container in
            container.updates.isStarted ? .bool(Bundle.main.object(forInfoDictionaryKey: plistKey) as? Bool ?? false) : nil
        })
    }
}
