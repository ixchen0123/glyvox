import Foundation
import Observation

/// JSON-backed profile list plus the shared base rules, the user's edited
/// language notes and the active selection. Built-in profiles are always present; a reset restores
/// their default text without touching user-created profiles unless
/// `resetAll` is used.
@MainActor
@Observable
public final class ProfileStore {
    public private(set) var profiles: [RefinementProfile] = RefinementProfile.defaults
    public private(set) var baseRules: String = PromptBuilder.defaultBaseRules
    /// The user's edited language notes by note ID (AD-164). A missing ID uses
    /// the default note; an empty text sends no note for that language. IDs this
    /// version has no note for are kept unchanged.
    public private(set) var languageNotes: [String: String] = [:]
    public private(set) var activeProfileID: UUID = RefinementProfile.cleanID
    /// Choose profile by app (AD-080). Off by default; rules are kept while off.
    public private(set) var choosesProfileByApp = false
    /// At most one rule per app or family, in the order they were added.
    public private(set) var appRules: [AppProfileRule] = []
    /// Rules a newer version wrote that this one cannot read, kept unchanged so
    /// saving here never deletes them. Deleting their profile or Reset All drops them.
    private var unreadableAppRules: [RawJSON] = []
    private var newerFields = NewerFields()

    /// What is shown here is not on disk.
    public private(set) var persistenceError: String?
    /// The saved file could not be read and is kept under another name. Saving again does not
    /// hide this: it stays until the person dismisses it (AD-326).
    public private(set) var setAsideNotice: String?
    /// The saved file could not be read or moved, so nothing is written over it (AD-358).
    /// `reload` reads it again; saving again cannot help.
    public private(set) var unreadableOriginal = false
    /// Something was changed since, or a save failed: quitting now would lose it.
    public private(set) var hasUnsavedChanges = false
    private let fileURL: URL

    private struct Persisted: Codable {
        var version: Int
        var baseRules: String
        var profiles: [RefinementProfile]
        var activeProfileID: UUID
        // Added in 0.12; older files omit both and older versions ignore them.
        var choosesProfileByApp: Bool?
        var appRules: LossyAppProfileRules?
        // Added in 0.22; older files omit it and older versions ignore it.
        var languageNotes: [String: String]?
    }

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("profiles.json")
        load()
    }

    public var activeProfile: RefinementProfile {
        profiles.first { $0.id == activeProfileID } ?? profiles.first ?? RefinementProfile.defaults[0]
    }

    /// The profile a dictation into `bundleID` uses: an app's own rule, then its
    /// family's rule, then the manually chosen profile. Only the bundle ID is used.
    public func selection(forApp bundleID: String?) -> ProfileSelection {
        guard choosesProfileByApp,
              let rule = AppProfileRule.rule(for: bundleID, in: appRules),
              let profile = profiles.first(where: { $0.id == rule.profileID }) else {
            return ProfileSelection(profile: activeProfile, rule: nil)
        }
        return ProfileSelection(profile: profile, rule: rule)
    }

    public var baseRulesAreDefault: Bool { baseRules == PromptBuilder.defaultBaseRules }

    /// The note the prompt uses for `id`: the user's text or the default.
    public func languageNote(_ id: String) -> String {
        languageNotes[id] ?? PromptBuilder.defaultLanguageNote(id) ?? ""
    }

    /// True when no shipped language's note is edited or emptied.
    public var languageNotesAreDefault: Bool {
        PromptBuilder.languageNoteIDs.allSatisfy { languageNotes[$0] == nil }
    }

    public func isDefault(_ profile: RefinementProfile) -> Bool {
        guard let d = RefinementProfile.defaultProfile(id: profile.id) else { return false }
        return d == profile
    }

    // MARK: - Mutations

    public func setActive(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        save()
    }

    // MARK: - App rules

    public func setChoosesProfileByApp(_ enabled: Bool) {
        guard choosesProfileByApp != enabled else { return }
        choosesProfileByApp = enabled
        save()
    }

    /// Adds a rule, or points an existing rule for the same app or family at `profileID`.
    @discardableResult
    public func addAppRule(_ match: AppProfileRule.Match, profileID: UUID, appName: String? = nil) -> AppProfileRule? {
        guard profiles.contains(where: { $0.id == profileID }) else { return nil }
        if case .family(.general) = match { return nil }
        if let index = appRules.firstIndex(where: { $0.match.covers(match) }) {
            appRules[index].profileID = profileID
            if let appName { appRules[index].appName = appName }
            save()
            return appRules[index]
        }
        let rule = AppProfileRule(match: match, profileID: profileID, appName: appName)
        appRules.append(rule)
        save()
        return rule
    }

    public func setProfile(_ profileID: UUID, forRule id: UUID) {
        guard profiles.contains(where: { $0.id == profileID }),
              let index = appRules.firstIndex(where: { $0.id == id }),
              appRules[index].profileID != profileID else { return }
        appRules[index].profileID = profileID
        save()
    }

    public func removeAppRule(id: UUID) {
        guard appRules.contains(where: { $0.id == id }) else { return }
        appRules.removeAll { $0.id == id }
        save()
    }

    @discardableResult
    public func add(_ profile: RefinementProfile) -> RefinementProfile {
        var p = profile
        p.isBuiltIn = false
        profiles.append(p)
        save()
        return p
    }

    @discardableResult
    public func addNew() -> RefinementProfile {
        let base = activeProfile
        let name = uniqueName(base.usesLLM ? Self.copyName(base) : String(localized: "New profile", bundle: .module))
        return add(RefinementProfile(
            name: name,
            symbol: base.symbol,
            usesLLM: true,
            task: base.task,
            instructions: base.instructions,
            speechModel: base.speechModel
        ))
    }

    /// Copy the selected profile, including raw-transcript behavior, without activating it.
    @discardableResult
    public func duplicate(id: UUID) -> RefinementProfile? {
        guard let source = profiles.first(where: { $0.id == id }) else { return nil }
        var copy = RefinementProfile(
            name: uniqueName(Self.copyName(source)), symbol: source.symbol,
            usesLLM: source.usesLLM, task: source.task, instructions: source.instructions,
            speechModel: source.speechModel
        )
        copy.output = source.output
        copy.sendsAutomatically = source.sendsAutomatically
        return add(copy)
    }

    public func update(_ profile: RefinementProfile) {
        guard let idx = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        var p = profile
        p.isBuiltIn = profiles[idx].isBuiltIn
        profiles[idx] = p
        save()
    }

    public enum RenameResult: Equatable {
        case renamed, unchanged, empty
        /// Another profile already shows or stores this name (its display name).
        case duplicate(String)
        /// The profile was deleted meanwhile.
        case missing
    }

    /// Renames to what the user typed, shown as typed from now on (AD-079). A name
    /// another profile already shows or stores is refused, so two profiles never
    /// look the same, in either interface language.
    @discardableResult
    public func rename(id: UUID, to typed: String) -> RenameResult {
        rename(id: id, to: typed, localizingBuiltIn: RefinementProfile.localizedBuiltInName)
    }

    func rename(id: UUID, to typed: String, localizingBuiltIn localize: (UUID) -> String?) -> RenameResult {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return .missing }
        guard !name.isEmpty else { return .empty }
        guard name != profiles[index].displayName(localizingBuiltIn: localize) else { return .unchanged }
        if let other = profile(named: name, except: id, localizingBuiltIn: localize) {
            return .duplicate(other.displayName(localizingBuiltIn: localize))
        }
        profiles[index].name = name
        profiles[index].nameIsCustom = true
        save()
        return .renamed
    }

    /// Case-, width- and diacritic-insensitive match against stored and shown names.
    private func profile(named name: String, except id: UUID?,
                         localizingBuiltIn localize: (UUID) -> String? = RefinementProfile.localizedBuiltInName) -> RefinementProfile? {
        let key = Self.nameKey(name)
        return profiles.first { $0.id != id && (Self.nameKey($0.name) == key || Self.nameKey($0.displayName(localizingBuiltIn: localize)) == key) }
    }

    private static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Built-ins cannot be removed; use `resetProfile` instead.
    public func remove(id: UUID) {
        guard let p = profiles.first(where: { $0.id == id }), !p.isBuiltIn else { return }
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = RefinementProfile.cleanID }
        // A rule never falls back to another profile silently; it is removed.
        appRules.removeAll { $0.profileID == id }
        unreadableAppRules.removeAll { $0.ruleProfileID == id }
        newerFields.forget(id)
        save()
    }

    public func resetProfile(id: UUID) {
        guard var d = RefinementProfile.defaultProfile(id: id),
              let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        // Another profile may have taken its name meanwhile. Two profiles never look the same.
        if profile(named: d.name, except: id) != nil || profile(named: d.displayName, except: id) != nil {
            d.name = profiles[idx].name
            d.nameIsCustom = true
        }
        profiles[idx] = d
        newerFields.forget(id)
        save()
    }

    public func setBaseRules(_ text: String) {
        baseRules = text
        save()
    }

    public func resetBaseRules() {
        baseRules = PromptBuilder.defaultBaseRules
        save()
    }

    /// Saves edited notes by note ID. Text equal to the default (ignoring
    /// surrounding whitespace) is stored as unedited, so it follows later
    /// defaults; empty text turns that language's note off.
    public func setLanguageNotes(_ notes: [String: String]) {
        for (id, text) in notes {
            guard let original = PromptBuilder.defaultLanguageNote(id) else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            languageNotes[id] = trimmed == original ? nil : trimmed
        }
        save()
    }

    /// Restores every built-in profile, the base rules and the language notes, and
    /// removes user profiles and app rules.
    public func resetAll() {
        profiles = RefinementProfile.defaults
        baseRules = PromptBuilder.defaultBaseRules
        languageNotes = [:]
        activeProfileID = RefinementProfile.cleanID
        choosesProfileByApp = false
        appRules = []
        unreadableAppRules = []
        newerFields = NewerFields()
        save()
    }

    // MARK: - Persistence

    public func dismissSetAsideNotice() { setAsideNotice = nil }

    private static func setAsideText(_ copy: URL) -> String {
        String(localized: "Profiles could not be read. The original is preserved as \(copy.lastPathComponent) in the data folder. Defaults are shown until you restore your file.", bundle: .module)
    }

    private static var blockedText: String {
        String(localized: "Profiles could not be read or backed up. Saving is blocked to protect the original. Check the data folder permissions, then choose Reload.", bundle: .module)
    }

    private static func decode(_ data: Data) -> Persisted? { try? JSONDecoder().decode(Persisted.self, from: data) }

    private func load() {
        guard !UnreadableFile.isMissing(fileURL) else {
            // Nothing was saved since the file was set aside, so the defaults still need an explanation.
            setAsideNotice = UnreadableFile.newestCopy(of: fileURL).map(Self.setAsideText)
            return
        }
        let data = try? Data(contentsOf: fileURL)
        guard let data, let p = Self.decode(data) else {
            // A file that could not be opened may be intact, so it stays where it is.
            if data != nil, let backup = UnreadableFile.setAside(fileURL) {
                setAsideNotice = Self.setAsideText(backup)
            } else {
                unreadableOriginal = true
                persistenceError = Self.blockedText
            }
            return
        }
        use(p, from: data)
    }

    /// Reads a file again that could not be read before. Changes made meanwhile are replaced only
    /// when the person has agreed; without such changes there is nothing to ask.
    @discardableResult
    public func reload(replacingChanges: Bool = false) -> FileReload {
        guard unreadableOriginal else { return .done }
        if !UnreadableFile.isMissing(fileURL) {
            let data = try? Data(contentsOf: fileURL)
            if let data, let saved = Self.decode(data) {
                guard replacingChanges || !hasUnsavedChanges else { return .wouldReplaceChanges }
                use(saved, from: data)
                hasUnsavedChanges = false
                persistenceError = nil
                unreadableOriginal = false
                return .done
            }
            guard data != nil, let copy = UnreadableFile.setAside(fileURL) else {
                persistenceError = FailureText.sentences(UnreadableFile.stillUnreadable, Self.blockedText)
                return .stillUnreadable
            }
            setAsideNotice = Self.setAsideText(copy)
        }
        // Nothing is left to protect, so what is shown can be saved.
        unreadableOriginal = false
        persistenceError = nil
        if hasUnsavedChanges { save() }
        return .done
    }

    private func use(_ p: Persisted, from data: Data) {
        if let understood = try? JSONEncoder().encode(p) { newerFields = NewerFields(saved: data, understood: understood) }
        var loaded = p.profiles
        // Built-ins added in later versions appear even in older files.
        for d in RefinementProfile.defaults where !loaded.contains(where: { $0.id == d.id }) {
            loaded.append(d)
        }
        profiles = loaded
        // An unedited copy of an older default follows the current default.
        baseRules = p.baseRules.isEmpty || PromptBuilder.isRetiredDefault(p.baseRules) ? PromptBuilder.defaultBaseRules : p.baseRules
        languageNotes = p.languageNotes ?? [:]
        activeProfileID = loaded.contains(where: { $0.id == p.activeProfileID }) ? p.activeProfileID : RefinementProfile.cleanID
        choosesProfileByApp = p.choosesProfileByApp ?? false
        // Keep one rule per app or family, each naming a profile that exists.
        var seen: [AppProfileRule.Match] = []
        appRules = (p.appRules?.rules ?? []).filter { rule in
            guard loaded.contains(where: { $0.id == rule.profileID }), rule.match != .family(.general) else { return false }
            guard !seen.contains(where: { $0.covers(rule.match) }) else { return false }
            seen.append(rule.match)
            return true
        }
        // Unreadable rules naming a profile that no longer exists are dropped too.
        unreadableAppRules = (p.appRules?.unreadable ?? []).filter { raw in
            raw.ruleProfileID.map { id in loaded.contains { $0.id == id } } ?? true
        }
    }

    /// A blocked file is read again instead, and changes made meanwhile stay until `reload` may replace them.
    public func retrySave() {
        if unreadableOriginal { reload() } else { save() }
    }

    @discardableResult
    private func save() -> Bool {
        hasUnsavedChanges = true
        guard !unreadableOriginal else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let p = Persisted(version: 1, baseRules: baseRules, profiles: profiles, activeProfileID: activeProfileID,
                          choosesProfileByApp: choosesProfileByApp, appRules: LossyAppProfileRules(appRules, unreadable: unreadableAppRules),
                          languageNotes: languageNotes.isEmpty ? nil : languageNotes)
        do {
            let data = try newerFields.adding(to: encoder.encode(p))
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            persistenceError = nil
            hasUnsavedChanges = false
            return true
        } catch {
            persistenceError = FailureText.sentences(String(localized: "Changes are not saved. Keep Glyvox open and retry after checking storage.", bundle: .module), error.localizedDescription)
            return false
        }
    }

    /// A new profile's name is the user's own text, so it starts in the interface language.
    private static func copyName(_ source: RefinementProfile) -> String {
        String(localized: "\(source.displayName) copy", bundle: .module, comment: "Name of a duplicated profile")
    }

    private func uniqueName(_ base: String) -> String {
        var name = base
        var n = 2
        while profile(named: name, except: nil) != nil {
            name = "\(base) \(n)"
            n += 1
        }
        return name
    }
}
