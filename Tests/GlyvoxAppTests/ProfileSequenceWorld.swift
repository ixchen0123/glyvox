import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import Synchronization

/// One thing a person, a command or the Mac does to what people write in Glyvox: profiles,
/// prompts, app rules, vocabulary and settings. The description is the Swift that repeats it.
struct EditStep: Equatable, Sendable, CustomStringConvertible {
    enum Kind: String, CaseIterable, Sendable {
        // Profiles
        case newProfile, duplicateProfile, chooseProfile, beginRename, typeName, finishName, cancelName
        case typeInstructions, toggleRefine, sendToCopy, bindSpeech, useProfile, resetProfile, deleteProfile, resetAllProfiles
        // The two editors
        case openBase, typeBase, restoreBase, saveBase, cancelBase, loadSavedBase
        case openNotes, typeNote, restoreNote, saveNotes, cancelNotes, loadSavedNote
        // Rules, vocabulary and settings
        case toggleRules, addRule, pointRule, removeRule
        case typeWord, typeReplacement, addWord, removeWord, undoRemoval
        case openList, typeList, addList, cancelList, undoList
        // A word picked in a dictation on History
        case pickWord, typeCorrection, addCorrection, cancelCorrection
        case enterNumber, typeNumber, finishNumber, chooseRefinement, beginPractice, endPractice
        // The `glyvox` command
        case commandCreate, commandRename, commandEdit, commandDuplicate, commandDelete, commandUse
        case commandResetProfile, commandResetAll, commandImportProfiles
        case commandSetBase, commandSetNote, commandResetPrompts, commandAddRule, commandPointRule, commandRemoveRule
        case commandAddWord, commandEditWord, commandRemoveWord, commandImportWords, commandImportList, commandSetNumber, commandRetry
        // The Mac
        case leavePage, quit, quitAnyway, crash, diskFails, diskWorks, retrySave, dismissNotices
        /// A file that is there but cannot be read, until `unblock`. `reloadAnyway` agrees to replace changes.
        case blockProfiles, blockVocabulary, unblock, reload, reloadAnyway
        case damageProfiles, damageVocabulary, newerProfiles, newerVocabulary, cleanUpHistory, reset
        case startDictation, finishDictation
    }
    /// Which profile, rule, word, language or value.
    enum Item: String, Sendable { case shown, first, last }
    enum Text: String, CaseIterable, Sendable {
        /// Different every time.
        case fresh
        case plain, shouting, wide, ano, año, taken, original, empty, spaces, lines, long
    }

    var kind: Kind
    var item = Item.shown
    var text = Text.fresh

    static func step(_ kind: Kind, _ item: Item = .shown, _ text: Text = .fresh) -> EditStep { EditStep(kind: kind, item: item, text: text) }
    var description: String { ".step(.\(kind.rawValue), .\(item.rawValue), .\(text.rawValue))" }
}

struct EditViolation: Error {
    enum Rule: String {
        case shownIsSaved = "What is shown is what is saved, or it says that it is not"
        case typedSurvives = "Typed text never disappears without a word"
        case onlyWhatWasAsked = "A step changes what was asked for and nothing else"
        case deletedStaysDeleted = "What was deleted never comes back"
        case rulesNameProfiles = "A rule always names a profile that exists"
        case namesDiffer = "No two profiles have the same name"
        case newerFieldsStay = "Fields of a newer version stay"
        case failuresTold = "What was not saved says so"
        case setAsideTold = "A file that could not be read is kept and explained"
        case blockedStays = "A file that cannot be read is never replaced, and reading it again works"
        case dictationKeepsItsSetup = "A dictation uses the setup it began with"
        case stepsEnd = "Every step ends"
    }
    let rule: Rule
    let detail: String
}

/// What people expect to see, kept apart from the code under test.
struct EditExpectation: Equatable {
    struct Profile: Equatable {
        var name: String, instructions: String
        var refines = true, copies = false, bindsSpeech = false

        init(_ profile: RefinementProfile) {
            name = profile.displayName
            instructions = profile.instructions
            refines = profile.usesLLM
            copies = profile.output == .copy
            bindsSpeech = profile.speechModel != nil
        }
    }
    struct Word: Equatable {
        var term: String; var heard: Set<String>
        /// It came with a list, and nobody has changed it since (AD-471).
        var isImported = false
    }

    var profiles: [UUID: Profile] = [:]
    var active = RefinementProfile.cleanID
    var base = PromptBuilder.defaultBaseRules
    var notes: [String: String] = [:]
    var choosesByApp = false
    /// By lowercased bundle identifier or family.
    var rules: [String: UUID] = [:]
    var words: [UUID: Word] = [:]

    @MainActor init(_ store: ProfileStore, _ dictionary: DictionaryStore) {
        for profile in store.profiles { profiles[profile.id] = Profile(profile) }
        active = store.activeProfileID
        base = store.baseRules
        for id in PromptBuilder.languageNoteIDs { notes[id] = store.languageNote(id) }
        choosesByApp = store.choosesProfileByApp
        for rule in store.appRules { rules[Self.key(rule.match)] = rule.profileID }
        for entry in dictionary.entries { words[entry.id] = Word(term: entry.term, heard: Set(entry.aliases), isImported: entry.imported == true) }
    }

    /// As on the first launch.
    mutating func forgetProfiles() {
        profiles = Dictionary(uniqueKeysWithValues: RefinementProfile.defaults.map { ($0.id, Profile($0)) })
        active = RefinementProfile.cleanID
        base = PromptBuilder.defaultBaseRules
        for id in PromptBuilder.languageNoteIDs { notes[id] = PromptBuilder.defaultLanguageNote(id) }
        choosesByApp = false
        rules = [:]
    }

    static func key(_ match: AppProfileRule.Match) -> String {
        switch match {
        case .app(let bundleID): bundleID.lowercased()
        case .family(let family): "family " + family.rawValue
        }
    }

    func profile(named name: String, except id: UUID? = nil) -> UUID? {
        profiles.first { $0.key != id && Self.nameKey($0.value.name) == Self.nameKey(name) }?.key
    }
    static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    func word(like term: String) -> UUID? { words.first { Self.wordKey($0.value.term) == Self.wordKey(term) }?.key }
    static func wordKey(_ term: String) -> String { term.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil) }

    func differences(from other: Self) -> String {
        var lines: [String] = []
        func compare<Key: Hashable, Value: Equatable>(_ name: String, _ mine: [Key: Value], _ others: [Key: Value]) {
            for key in Set(mine.keys).union(others.keys) where mine[key] != others[key] {
                lines.append("\(name) \(key): expected \(mine[key].map { "\($0)".prefix(300) } ?? "none"), found \(others[key].map { "\($0)".prefix(300) } ?? "none")")
            }
        }
        compare("profile", profiles, other.profiles)
        compare("note", notes, other.notes)
        compare("rule", rules, other.rules)
        compare("word", words, other.words)
        if active != other.active { lines.append("active: expected \(active), found \(other.active)") }
        if base != other.base { lines.append("base: expected \(base.prefix(80)), found \(other.base.prefix(80))") }
        if choosesByApp != other.choosesByApp { lines.append("by app: expected \(choosesByApp)") }
        return lines.joined(separator: "\n  ")
    }
}

/// One Mac with Glyvox on it. Pages do here what their views do; everything behind them is production code.
@MainActor
final class ProfileSequenceWorld {
    private typealias Rule = EditViolation.Rule
    private enum Page { case home, profiles, vocabulary, settings, history }
    private enum Sheet { case base, notes, list }
    private struct Typed {
        struct Prompt { let basis: String; var text: String }
        var name: (id: UUID, original: String, text: String)?
        var base: Prompt?
        var notes: [String: Prompt] = [:]
        var word = "", replacement = "", list = ""
        var number: String?
        var correction: Correction?

        struct Correction {
            let picked: String
            var word = ""
            var isTyped: Bool { !word.trimmed.isEmpty }
        }
    }

    private(set) var done: [EditStep.Kind: Int] = [:]
    private var fixture: IsolatedContainer
    private var container: AppContainer { fixture.container }
    private var profiles: ProfileStore { container.profiles }
    private var words: DictionaryStore { container.dictionary }
    private var drafts: EditingDrafts { container.navigation.drafts }
    private var folder: URL { container.dataDirectory }

    // The window
    private var page = Page.home
    private var sheet: Sheet?
    private var selection: UUID?
    private var shownID: UUID?
    private var removal: (DictionaryStore.Removal, before: EditExpectation.Word, id: UUID, heard: String?)?
    /// Only the last change can be taken back.
    private var addedList: (EditingDrafts.AddedList, ListExpectation)?
    private var number = NumberDraft(0)
    private var isEditingNumber = false
    private var seenSeconds = 0

    // What must be true
    private var expected: EditExpectation
    private var savedProfiles: EditExpectation
    private var savedWords: [UUID: EditExpectation.Word]
    private var typed = Typed()
    private var seconds: Int
    private var refinement: LLMProviderKind
    private var deleted: Set<UUID> = []
    private var newer = Newer()
    private var blockedProfiles: Blocked?, blockedWords: Blocked?
    private var profilesSetAside: Data?, wordsSetAside: Data?
    private var explainsProfiles = false, explainsWords = false
    private var diskWorks = true
    private var isReset = false
    private var isPracticing = false
    private var counter = 0
    private var dictation: Dictation?

    private struct Newer {
        var root = false
        var profiles: Set<UUID> = [], words: Set<UUID> = []
        /// The profiles named by rules this version cannot read.
        var rules: [UUID] = []
    }

    /// What a file held that cannot be read, and what must be true of it once it is.
    private struct Blocked {
        let bytes: Data
        let newer: Newer, deleted: Set<UUID>, resetIDs: Set<UUID>
        var isReadable = false
    }

    init() throws {
        fixture = IsolatedContainer(preferences: { defaults in
            let settings = AppSettings(defaults: defaults)
            settings.commandLineEnabled = true
            settings.asr = ASRConfig(kind: .senseVoice, language: "en")
            settings.llm = LLMConfig(kind: .claudeCode, model: "fixture", minWordsForLLM: 0)
        }, transcriber: { FixtureSpeech(id: $0.engineID) })
        expected = EditExpectation(fixture.container.profiles, fixture.container.dictionary)
        savedProfiles = expected
        savedWords = [:]
        seconds = fixture.container.settings.maxRecordingSeconds
        refinement = .claudeCode
        seenSeconds = seconds
        number = NumberDraft(seconds)
    }

    func close() {
        dictation?.close()
        setDisk(works: true)
        container.controlServer.stop()
        fixture.tearDown()
    }

    var state: String {
        "page \(page), sheet \(sheet.map { "\($0)" } ?? "none"), disk \(diskWorks), reset \(isReset), practice \(isPracticing)"
    }

    // MARK: - Steps

    /// Runs a step and checks every promise. A step that makes no sense now does nothing and is not counted.
    func run(_ step: EditStep) async throws {
        if try await perform(step) { done[step.kind, default: 0] += 1 }
        try refreshPage()
        try check()
    }

    /// Whatever happened, everything that was saved is there the next time.
    func finish() async throws {
        setDisk(works: true)
        if isPracticing { try endPractice() }
        try await quit(discarding: true)
        try check()
    }

    private func perform(_ step: EditStep) async throws -> Bool {
        let value = text(step.text)
        switch step.kind {
        // MARK: Profiles
        case .newProfile:
            guard try open(.profiles) else { return false }
            guard try commitName() else { return true }
            let source = expected.profiles[expected.active]
            let profile = profiles.addNew()
            try adopt(newProfile: profile.id, like: source, refines: true, copies: false)
            select(profile.id)
            drafts.beginRename(profile)
            typed.name = (profile.id, profile.displayName, profile.displayName)
        case .duplicateProfile:
            guard try open(.profiles) else { return false }
            guard try commitName() else { return true }
            let source = shown
            guard let copy = profiles.duplicate(id: source.id) else { throw broken(.onlyWhatWasAsked, "Nothing was duplicated") }
            try adopt(newProfile: copy.id, like: expected.profiles[source.id])
            select(copy.id)
        case .chooseProfile:
            guard try open(.profiles) else { return false }
            // The field covers the menu until its name is finished.
            guard try commitName() else { return true }
            guard let profile = profile(step.item) else { return false }
            select(profile.id)
        case .beginRename:
            guard try open(.profiles) else { return false }
            let profile = shown
            drafts.beginRename(profile)
            if typed.name?.id != profile.id { typed.name = (profile.id, profile.displayName, profile.displayName) }
        case .typeName:
            guard page == .profiles, sheet == nil, let name = typed.name, name.id == shown.id else { return false }
            drafts.typeName(value)
            typed.name?.text = value
        case .finishName:
            guard page == .profiles, sheet == nil, typed.name?.id == shown.id else { return false }
            _ = try commitName()
        case .cancelName:
            guard page == .profiles, sheet == nil, typed.name?.id == shown.id else { return false }
            drafts.cancelRename()
            typed.name = nil
        case .typeInstructions:
            guard try editShown({ $0.instructions = value }) else { return false }
            expected.profiles[shown.id]?.instructions = value
        case .toggleRefine:
            guard try editShown({ $0.usesLLM.toggle() }) else { return false }
            expected.profiles[shown.id]?.refines.toggle()
        case .sendToCopy:
            guard try editShown({ $0.output = $0.output == .copy ? nil : .copy }) else { return false }
            expected.profiles[shown.id]?.copies.toggle()
        case .bindSpeech:
            guard try editShown({ $0.speechModel = $0.speechModel == nil ? ProfileSpeechModel(config: ASRConfig(kind: .parakeet)) : nil }) else { return false }
            expected.profiles[shown.id]?.bindsSpeech.toggle()
        case .useProfile:
            guard try open(.profiles) else { return false }
            _ = try commitName()
            profiles.setActive(shown.id)
            expected.active = shown.id
        case .resetProfile:
            guard try open(.profiles), shown.isBuiltIn else { return false }
            cancelNameForAction()
            profiles.resetProfile(id: shown.id)
            expectReset(shown.id)
        case .deleteProfile:
            guard try open(.profiles), !shown.isBuiltIn else { return false }
            cancelNameForAction()
            let id = shown.id
            profiles.remove(id: id)
            expectDeleted(id)
            select(profiles.activeProfileID)
        case .resetAllProfiles:
            guard try open(.profiles) else { return false }
            cancelNameForAction()
            profiles.resetAll()
            expectNoProfiles()
            select(profiles.activeProfileID)

        // MARK: The two editors
        case .openBase, .openNotes:
            guard try open(.profiles) else { return false }
            _ = try commitName()
            sheet = step.kind == .openBase ? .base : .notes
        case .typeBase, .restoreBase:
            guard sheet == .base else { return false }
            let value = step.kind == .restoreBase ? PromptBuilder.defaultBaseRules : value
            drafts.type(value, for: .base, in: profiles)
            typed.base = value == expected.base ? nil : .init(basis: typed.base?.basis ?? expected.base, text: value)
        case .saveBase:
            guard sheet == .base, drafts.canSaveBase(to: profiles) else { return false }
            drafts.saveBase(to: profiles)
            if let text = typed.base?.text { expected.base = text }
            typed.base = nil
            sheet = nil
        case .cancelBase:
            guard sheet == .base else { return false }
            drafts.discard(.base)
            typed.base = nil
            sheet = nil
        case .loadSavedBase:
            guard sheet == .base, drafts.changedElsewhere(.base, in: profiles) else { return false }
            drafts.discard(.base)
            typed.base = nil
        case .typeNote, .restoreNote:
            guard sheet == .notes else { return false }
            let id = language(step.item)
            let value = step.kind == .restoreNote || step.text == .original ? PromptBuilder.defaultLanguageNote(id) ?? "" : value
            drafts.type(value, for: .note(id), in: profiles)
            typed.notes[id] = value == expected.notes[id] ? nil : .init(basis: typed.notes[id]?.basis ?? expected.notes[id] ?? "", text: value)
        case .saveNotes:
            guard sheet == .notes, drafts.editsNotes(in: profiles) else { return false }
            drafts.saveNotes(to: profiles)
            for (id, note) in typed.notes { expected.notes[id] = note.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            typed.notes = [:]
            sheet = nil
        case .cancelNotes:
            guard sheet == .notes else { return false }
            drafts.discardNotes()
            typed.notes = [:]
            sheet = nil
        case .loadSavedNote:
            guard sheet == .notes, let id = drafts.noteChangedElsewhere(shown: language(step.item), in: profiles) else { return false }
            drafts.discard(.note(id))
            typed.notes[id] = nil

        // MARK: Rules
        case .toggleRules:
            guard try open(.profiles) else { return false }
            _ = try commitName()
            profiles.setChoosesProfileByApp(!expected.choosesByApp)
            expected.choosesByApp.toggle()
        case .addRule:
            guard try open(.profiles) else { return false }
            _ = try commitName()
            let match = match(step.item)
            guard profiles.addAppRule(match, profileID: shown.id) != nil else { throw broken(.onlyWhatWasAsked, "No rule was added") }
            expected.rules[EditExpectation.key(match)] = shown.id
        case .pointRule:
            guard try open(.profiles), let rule = pick(step.item, profiles.appRules), let profile = pick(step.item, profiles.profiles) else { return false }
            _ = try commitName()
            profiles.setProfile(profile.id, forRule: rule.id)
            expected.rules[EditExpectation.key(rule.match)] = profile.id
        case .removeRule:
            guard try open(.profiles), let rule = pick(step.item, profiles.appRules) else { return false }
            _ = try commitName()
            profiles.removeAppRule(id: rule.id)
            expected.rules[EditExpectation.key(rule.match)] = nil

        // MARK: Vocabulary
        case .typeWord:
            guard try open(.vocabulary) else { return false }
            drafts.word = value
            // The page opens the window when several lines arrive.
            if drafts.moveLinesToList() {
                sheet = .list
                typed.word = ""
                typed.list = value
            } else { typed.word = value }
        case .typeReplacement:
            guard try open(.vocabulary) else { return false }
            drafts.replacement = value
            typed.replacement = value
        case .addWord:
            guard try open(.vocabulary), !line(typed.word).isEmpty else { return false }
            try addTypedWord()
        case .removeWord:
            guard try open(.vocabulary), let entry = pick(step.item, words.entries), let before = expected.words[entry.id] else { return false }
            let heard = pick(step.item, entry.aliases)
            guard let removed = heard.map({ words.removeAlias($0, from: entry.id) }) ?? words.remove(id: entry.id) else {
                throw broken(.onlyWhatWasAsked, "Nothing was removed")
            }
            removal = (removed, before, entry.id, heard)
            addedList = nil
            if let heard {
                expected.words[entry.id]?.heard.remove(heard)
                expected.words[entry.id]?.isImported = false
            } else {
                expected.words[entry.id] = nil
            }
        case .undoRemoval:
            guard page == .vocabulary, let (removed, before, id, heard) = removal else { return false }
            words.undo(removed)
            removal = nil
            let returning = heard.map { [$0] } ?? before.heard
            if let place = expected.words[id] != nil ? id : expected.word(like: before.term) {
                let term = expected.words[place]?.term
                expected.words[place]?.heard.formUnion(returning.filter { $0 != term })
                // Undo gives back the word as it was, but never takes a later change for the list's.
                if place == id, term == before.term, expected.words[id]?.heard == before.heard { expected.words[id] = before }
            } else {
                expected.words[id] = .init(term: before.term, heard: returning, isImported: before.isImported && returning == before.heard)
            }

        case .openList:
            guard sheet == nil else { return false }
            _ = try open(.vocabulary)
            guard page == .vocabulary else { return false }
            sheet = .list
        case .typeList:
            guard sheet == .list else { return false }
            let value = step.text == .empty ? "" : listText(value, step.item)
            drafts.typeList(value)
            typed.list = value
        case .addList:
            guard sheet == .list, !typed.list.isEmpty else { return false }
            try await addTypedList()
        case .cancelList:
            guard sheet == .list else { return false }
            drafts.discardList()
            typed.list = ""
            sheet = nil
        case .undoList:
            guard page == .vocabulary, sheet == nil, let (added, list) = addedList else { return false }
            words.undo(added.addition)
            addedList = nil
            for (id, word) in list.created where expected.words[id]?.term == word.term {
                expected.words[id]?.heard.subtract(word.heard)
                if expected.words[id]?.heard.isEmpty == true { expected.words[id] = nil }
            }
            for (id, heard) in list.gained { expected.words[id]?.heard.subtract(heard) }

        // MARK: Settings
        // MARK: History
        case .pickWord:
            guard try open(.history) else { return false }
            let picked = switch step.item { case .shown: VocabularyWord.picked(from: value) ?? ""; case .first: words.entries.first?.aliases.first ?? ""; case .last: "陳" }
            drafts.beginCorrection(in: "dictation", picked: picked)
            // What was typed for the same word stays.
            if let typed = typed.correction, typed.isTyped, picked.isEmpty || picked == typed.picked { break }
            typed.correction = .init(picked: picked)
        case .typeCorrection:
            guard try open(.history), let draft = drafts.correction else { return false }
            draft.word = value
            typed.correction?.word = value
        case .addCorrection:
            guard try open(.history), let draft = drafts.correction, draft.line != nil else { return false }
            try await addPickedWord(draft)
        case .cancelCorrection:
            guard try open(.history), drafts.correction != nil else { return false }
            drafts.discardCorrection()
            typed.correction = nil

        case .enterNumber:
            guard try open(.settings), !isEditingNumber else { return false }
            isEditingNumber = true
        case .typeNumber:
            guard try open(.settings) else { return false }
            let value = switch step.item { case .shown: "soon"; case .first: "45"; case .last: "9999" }
            number.type(value)
            typed.number = value
            isEditingNumber = true
        case .finishNumber:
            guard page == .settings, isEditingNumber else { return false }
            finishNumber()
        case .chooseRefinement:
            guard !isReset else { return false }
            let kind: LLMProviderKind = switch step.item { case .shown: .claudeCode; case .first: .none; case .last: .appleIntelligence }
            container.settings.llm.select(kind)
            refinement = kind
        case .beginPractice:
            guard !isPracticing, !isReset, sheet == nil else { return false }
            // Setup has its own window, and the main one closes.
            try leavePage()
            container.settings.beginOnboardingPractice()
            isPracticing = true
        case .endPractice:
            guard isPracticing else { return false }
            try endPractice()

        // MARK: The command
        case .commandCreate:
            let answer = try await command("profiles create", ["name": .string(value), "instructions": .string(text(.fresh))])
            guard answer.changed else { return true }
            var made = EditExpectation.Profile(RefinementProfile(name: value.trimmed, instructions: "\(texts)"))
            made.instructions = lastFresh
            try adopt(newProfile: nil, exactly: made)
        case .commandRename:
            guard let profile = profile(step.item) else { return false }
            if try await command("profiles rename", ["profile": .string(profile.id.uuidString), "name": .string(value)]).changed {
                expected.profiles[profile.id]?.name = value.trimmed
            }
        case .commandEdit:
            guard let profile = profile(step.item) else { return false }
            if try await command("profiles edit", ["profile": .string(profile.id.uuidString), "instructions": .string(value)]).changed {
                expected.profiles[profile.id]?.instructions = value
            }
        case .commandDuplicate:
            guard let profile = profile(step.item) else { return false }
            if try await command("profiles duplicate", ["profile": .string(profile.id.uuidString)]).changed {
                try adopt(newProfile: nil, like: expected.profiles[profile.id])
            }
        case .commandDelete:
            guard let profile = profile(step.item) else { return false }
            if try await command("profiles delete", ["profile": .strings([profile.id.uuidString]), "yes": true]).changed { expectDeleted(profile.id) }
        case .commandUse:
            guard let profile = profile(step.item) else { return false }
            if try await command("profiles use", ["profile": .string(profile.id.uuidString)]).changed { expected.active = profile.id }
        case .commandResetProfile:
            guard let profile = profile(step.item) else { return false }
            if try await command("profiles reset", ["profile": .string(profile.id.uuidString), "yes": true]).changed { expectReset(profile.id) }
        case .commandResetAll:
            if try await command("profiles reset", ["all": true, "yes": true]).changed { expectNoProfiles() }
        case .commandImportProfiles:
            let instructions = text(.fresh)
            let file: JSONValue = ["kind": "glyvox-profiles", "version": 1, "profiles": [["name": .string(value), "instructions": .string(instructions)]]]
            guard try await command("profiles import", ["file": .string(file.text(pretty: false)), "on-conflict": "replace"]).changed else { return true }
            if let id = expected.profile(named: value) {
                expected.profiles[id]?.instructions = instructions
                expected.profiles[id]?.bindsSpeech = false
                expected.profiles[id]?.copies = false
            } else {
                try adopt(newProfile: nil, exactly: .init(RefinementProfile(name: value.trimmed, instructions: instructions)))
            }
        case .commandSetBase:
            if try await command("prompts set", ["prompt": "base", "text": .string(value)]).changed { expected.base = value }
        case .commandSetNote:
            let id = language(step.item)
            if try await command("prompts set", ["prompt": .string(id), "text": .string(value)]).changed { expected.notes[id] = value.trimmed }
        case .commandResetPrompts:
            if try await command("prompts reset", ["prompt": "all", "yes": true]).changed {
                expected.base = PromptBuilder.defaultBaseRules
                for id in PromptBuilder.languageNoteIDs { expected.notes[id] = PromptBuilder.defaultLanguageNote(id) }
            }
        case .commandAddRule:
            guard let profile = profile(step.item) else { return false }
            let match = match(step.item)
            let target: (String, JSONValue) = if case .app(let bundleID) = match { ("app", .string(bundleID)) } else { ("family", "terminal") }
            if try await command("rules add", [target.0: target.1, "profile": .string(profile.id.uuidString)]).changed {
                expected.rules[EditExpectation.key(match)] = profile.id
            }
        case .commandPointRule:
            guard let rule = pick(step.item, profiles.appRules), let profile = profile(step.item) else { return false }
            if try await command("rules set", ["rule": .string(rule.id.uuidString), "profile": .string(profile.id.uuidString)]).changed {
                expected.rules[EditExpectation.key(rule.match)] = profile.id
            }
        case .commandRemoveRule:
            guard let rule = pick(step.item, profiles.appRules) else { return false }
            if try await command("rules remove", ["rule": .string(rule.id.uuidString), "yes": true]).changed {
                expected.rules[EditExpectation.key(rule.match)] = nil
            }
        case .commandAddWord:
            let heard = text(.fresh)
            if try await command("dictionary add", ["term": .string(value), "misheard": .strings([heard])]).changed {
                try adoptWord(.init(term: value.trimmed, heard: [heard]))
            }
        case .commandEditWord:
            guard let entry = pick(step.item, words.entries) else { return false }
            if try await command("dictionary edit", ["entry": .string(entry.id.uuidString), "term": .string(value)]).changed, expected.words[entry.id]?.term != value.trimmed {
                expected.words[entry.id]?.term = value.trimmed
                expected.words[entry.id]?.isImported = false
            }
        case .commandRemoveWord:
            guard let entry = pick(step.item, words.entries) else { return false }
            if try await command("dictionary remove", ["entry": .strings([entry.id.uuidString]), "yes": true]).changed { expected.words[entry.id] = nil }
        case .commandImportWords:
            let heard = text(.fresh)
            let file: JSONValue = ["kind": "glyvox-dictionary", "version": 1, "entries": [["term": .string(value), "misheard": .strings([heard])]]]
            guard try await command("dictionary import", ["file": .string(file.text(pretty: false))]).succeeded else { return true }
            if let id = expected.word(like: value.trimmed) { expected.words[id]?.heard.insert(heard) } else {
                try adoptWord(.init(term: value.trimmed, heard: [heard], isImported: true))
            }
        case .commandImportList:
            let list = expectList(listText(value, step.item))
            guard try await command("dictionary import", ["file": .string(list.text)]).succeeded else { return true }
            _ = try adopt(list)
        case .commandSetNumber:
            let value = step.item == .first ? 120 : 300
            if try await command("settings set", ["key": "behavior.maximum-recording", "value": .string(String(value))]).changed { seconds = value }
        case .commandRetry:
            // It reads a file again, but nobody could agree to replace a change there.
            let readsProfiles = blockedProfiles?.isReadable == true && !profiles.hasUnsavedChanges
            let readsWords = blockedWords?.isReadable == true && !words.hasUnsavedChanges
            _ = try await command("doctor", ["retry": true])
            guard !isReset else { break }
            if readsProfiles { expectReloaded(profiles: true) }
            if readsWords { expectReloaded(profiles: false) }

        // MARK: The Mac
        case .leavePage:
            guard page != .home else { return false }
            try leavePage()
        case .quit: try await quit(discarding: false)
        case .quitAnyway: try await quit(discarding: true)
        case .crash:
            typed = Typed()
            try relaunch()
        case .diskFails, .diskWorks:
            guard !isReset, diskWorks != (step.kind == .diskWorks) else { return false }
            setDisk(works: step.kind == .diskWorks)
        case .retrySave:
            // After a reset the sheet that asks to quit covers both pages.
            // A file that cannot be read has another button.
            let savesProfiles = profiles.persistenceError != nil && !profiles.unreadableOriginal, savesWords = words.persistenceError != nil && !words.unreadableOriginal
            guard !isReset, savesProfiles || savesWords else { return false }
            if savesProfiles { profiles.retrySave() }
            if savesWords { words.retrySave() }
            if diskWorks, savesProfiles && profiles.persistenceError != nil || savesWords && words.persistenceError != nil { throw broken(.failuresTold, "Trying again did not save") }
        case .dismissNotices:
            guard !isReset, explainsProfiles || explainsWords else { return false }
            profiles.dismissSetAsideNotice()
            words.dismissSetAsideNotice()
            explainsProfiles = false
            explainsWords = false
        case .blockProfiles, .blockVocabulary:
            let isProfiles = step.kind == .blockProfiles
            guard !isReset, (isProfiles ? blockedProfiles : blockedWords) == nil else { return false }
            try await quit(discarding: true)
            // So that there is a file.
            if isProfiles { profiles.retrySave() } else { words.retrySave() }
            let bytes = try Data(contentsOf: folder.appendingPathComponent(Self.file(profiles: isProfiles)))
            let blocked = Blocked(bytes: bytes, newer: newer, deleted: deleted, resetIDs: resetIDs)
            if isProfiles { blockedProfiles = blocked } else { blockedWords = blocked }
            try relaunch()
            if isProfiles ? profiles.hasUnsavedChanges : words.hasUnsavedChanges { throw broken(.typedSurvives, "Nothing was changed, but Glyvox says that something is not saved") }
        case .unblock:
            guard !isReset, blockedProfiles?.isReadable == false || blockedWords?.isReadable == false else { return false }
            try setPermissions(0o644)
            blockedProfiles?.isReadable = true
            blockedWords?.isReadable = true
        case .reload, .reloadAnyway:
            var isDone = false
            if blockedProfiles != nil, try open(.profiles) {
                _ = try commitName()
                try reload(profiles: true, agrees: step.kind == .reloadAnyway)
                isDone = true
            }
            if blockedWords != nil, try open(.vocabulary) {
                try reload(profiles: false, agrees: step.kind == .reloadAnyway)
                isDone = true
            }
            return isDone
        case .damageProfiles, .damageVocabulary:
            guard !isReset, (step.kind == .damageProfiles ? blockedProfiles : blockedWords) == nil else { return false }
            try await quit(discarding: true)
            let isProfiles = step.kind == .damageProfiles
            let bytes = Data("{\"damaged\": \"\(text(.fresh))\"".utf8)
            if isProfiles {
                savedProfiles.forgetProfiles()
                newer.root = false; newer.profiles = []; newer.rules = []
                profilesSetAside = bytes
            } else {
                savedWords = [:]
                newer.words = []
                wordsSetAside = bytes
            }
            try relaunch { try bytes.write(to: $0.appendingPathComponent(isProfiles ? "profiles.json" : "dictionary.json")) }
            if isProfiles { explainsProfiles = true } else { explainsWords = true }
        case .newerProfiles, .newerVocabulary:
            guard !isReset, (step.kind == .newerProfiles ? blockedProfiles : blockedWords) == nil else { return false }
            try await quit(discarding: true)
            // So that there is a file for the newer version to write.
            if step.kind == .newerProfiles { profiles.retrySave() } else { words.retrySave() }
            try useNewerVersion(profiles: step.kind == .newerProfiles)
        case .cleanUpHistory:
            guard !isReset, diskWorks else { return false }
            await container.performCleanup(.historyAndAudio)
            if container.cleanup.error != nil { throw broken(.stepsEnd, "Cleanup stopped: \(container.cleanup.error ?? "")") }
            // It quotes a dictation that is gone.
            typed.correction = nil
        case .reset:
            guard !isReset, diskWorks, !isPracticing, sheet == nil else { return false }
            try leavePage()
            await container.performCleanup(.reset)
            if container.cleanup.finishedScope != .reset { throw broken(.stepsEnd, "Reset stopped: \(container.cleanup.error ?? "")") }
            isReset = true
            expectNoProfiles()
            expected.words = [:]
            savedProfiles = expected
            savedWords = [:]
            typed = Typed()
            newer = Newer()
            blockedProfiles = nil; blockedWords = nil
            profilesSetAside = nil; wordsSetAside = nil
            explainsProfiles = false; explainsWords = false

        // MARK: Dictation
        case .startDictation:
            guard dictation == nil, !isReset, !isPracticing else { return false }
            dictation = try await Dictation(container, app: bundleID(step.item), expected: expected, refinement: refinement)
        case .finishDictation:
            guard let dictation else { return false }
            self.dictation = nil
            defer { dictation.close() }
            if let problem = try await dictation.finish() { throw broken(.dictationKeepsItsSetup, problem) }
        }
        return true
    }

    // MARK: - The window

    private var shown: RefinementProfile { ProfilesPage.shown(selection, in: profiles) }

    /// Goes to a page if nothing covers it. Profiles comes back to what was still being typed.
    private func open(_ wanted: Page) throws -> Bool {
        guard !isReset, !isPracticing, sheet == nil else { return false }
        guard page != wanted else { return true }
        try leavePage()
        page = wanted
        switch wanted {
        case .profiles:
            selection = drafts.name?.profileID ?? profiles.activeProfileID
            shownID = shown.id
            // The field that appears gets the focus and reports its text again.
            if let name = drafts.name {
                drafts.typeName(name.text)
                if drafts.name?.problem != name.problem { throw broken(.typedSurvives, "“\(name.text)” is still taken, but nothing says so any more") }
            }
            sheet = switch drafts.reopenEditor(in: profiles) { case .basePrompt: .base; case .languageNotes: .notes; default: nil }
            // The same text was saved by a command meanwhile.
            if typed.base?.text == expected.base { typed.base = nil }
            typed.notes = typed.notes.filter { $0.value.text != expected.notes[$0.key] }
        case .settings:
            number = NumberDraft(container.settings.maxRecordingSeconds)
            isEditingNumber = false
        case .vocabulary:
            if !drafts.wordList.isEmpty { sheet = .list }
        case .home, .history: break
        }
        return sheet == nil
    }

    private func leavePage() throws {
        if page == .profiles { _ = try commitName() }
        if page == .settings { finishNumber() }
        if page == .history {
            if let draft = drafts.correction { drafts.closeCorrection(draft) }
            if typed.correction?.isTyped == false { typed.correction = nil }
        }
        page = .home
        sheet = nil
        removal = nil
        addedList = nil
    }

    private func select(_ id: UUID) {
        selection = id
        shownID = id
    }

    /// SwiftUI replaces the editor when another profile is shown, as after a command deleted this one.
    private func refreshPage() throws {
        let saved = container.settings.maxRecordingSeconds
        if saved != seenSeconds {
            if typed.number == String(seenSeconds) || !isEditingNumber { typed.number = nil }
            number.follow(from: seenSeconds, to: saved, isEditing: isEditingNumber)
            seenSeconds = saved
        }
        guard page == .profiles, shown.id != shownID else { return }
        _ = try commitName()
        shownID = shown.id
    }

    private func editShown(_ change: (inout RefinementProfile) -> Void) throws -> Bool {
        guard try open(.profiles) else { return false }
        _ = try commitName()
        var profile = shown
        change(&profile)
        profiles.update(profile)
        return true
    }

    /// False when the name is taken: the field stays, with the reason.
    private func commitName() throws -> Bool {
        let committed = drafts.commitName(in: profiles)
        guard let name = typed.name else { return committed }
        let new = name.text.trimmed
        if let profile = expected.profiles[name.id], new != name.original, !new.isEmpty, new != profile.name {
            if expected.profile(named: new, except: name.id) != nil {
                if committed || drafts.name?.problem == nil { throw broken(.typedSurvives, "“\(new)” is taken, but nothing says so") }
                return false
            }
            expected.profiles[name.id]?.name = new
        }
        typed.name = nil
        if !committed { throw broken(.typedSurvives, "“\(new)” was refused although it is free: \(drafts.name?.problem ?? "")") }
        return true
    }

    /// The Reload button, and the answer to its question.
    private func reload(profiles isProfiles: Bool, agrees: Bool) throws {
        func press(_ replacing: Bool) -> FileReload { isProfiles ? profiles.reload(replacingChanges: replacing) : words.reload(replacingChanges: replacing) }
        let isReadable = (isProfiles ? blockedProfiles : blockedWords)?.isReadable == true
        let hasChanges = isProfiles ? profiles.hasUnsavedChanges : words.hasUnsavedChanges
        var result = press(false)
        let wanted: FileReload = !isReadable ? .stillUnreadable : hasChanges ? .wouldReplaceChanges : .done
        if result != wanted { throw broken(.blockedStays, "Reload answered \(result), not \(wanted)") }
        if agrees, result == .wouldReplaceChanges {
            result = press(true)
            if result != .done { throw broken(.blockedStays, "Reload answered \(result) after the question") }
        }
        let error = isProfiles ? profiles.persistenceError : words.persistenceError
        if result == .stillUnreadable, error?.contains("still") != true { throw broken(.failuresTold, "Reload did nothing that anyone can see") }
        if result == .done { expectReloaded(profiles: isProfiles) }
    }

    private func cancelNameForAction() {
        drafts.cancelRename()
        typed.name = nil
    }

    private func finishNumber() {
        guard isEditingNumber else { return }
        isEditingNumber = false
        let range = SpeechInputLimits.recordingSecondsRange
        if let value = typed.number.flatMap({ Int($0) }) { seconds = min(max(value, range.lowerBound), range.upperBound) }
        typed.number = nil
        if let value = number.commit(over: container.settings.maxRecordingSeconds, in: range) { container.settings.maxRecordingSeconds = value }
    }

    private func endPractice() throws {
        container.settings.endOnboardingPractice()
        isPracticing = false
        if container.settings.llm.kind != refinement {
            throw broken(.onlyWhatWasAsked, "Refinement is \(container.settings.llm.kind) after practice, not \(refinement)")
        }
    }

    private func addTypedWord() throws {
        let replaces = !line(typed.replacement).isEmpty
        let term = line(replaces ? typed.replacement : typed.word)
        let heard = Set(replaces ? [line(typed.word)] : []).subtracting([term])
        let added = drafts.addWord(to: words)
        if let id = expected.word(like: term) {
            let new = heard.subtracting(expected.words[id]?.heard ?? [])
            guard expected.words[id]?.term == term, !new.isEmpty else {
                if added || drafts.wordProblem == nil { throw broken(.typedSurvives, "“\(term)” exists already, but nothing says so") }
                return
            }
            expected.words[id]?.heard.formUnion(new)
            expected.words[id]?.isImported = false
        } else {
            try adoptWord(.init(term: term, heard: heard))
        }
        if !added { throw broken(.typedSurvives, "“\(term)” was not added") }
        typed.word = ""
        typed.replacement = ""
    }

    // MARK: - A list of words

    /// What a list adds, worked out line by line.
    private struct ListExpectation {
        let text: String
        var words: [UUID: EditExpectation.Word]
        /// Their IDs are made up until the real ones are known.
        var created: [UUID: EditExpectation.Word] = [:]
        var gained: [UUID: Set<String>] = [:]
        var added = 0, skipped = 0
    }

    /// A new misheard form, one that the list or the vocabulary may know, one that is never replaced and a plain word.
    private func listText(_ value: String, _ item: EditStep.Item) -> String {
        let word = line(value), arrow = switch item { case .shown: " → "; case .first: " -> "; case .last: "=>" }
        return "\(text(.fresh))\(arrow)\(word)\n\nGlyvox notes\(arrow)\(text(.fresh))\r\n陳 → 陳先生\n\(text(.fresh))"
    }

    private func expectList(_ text: String) -> ListExpectation {
        var list = ListExpectation(text: text, words: expected.words)
        // The entry that comes first wins when two claim the same words.
        let places = Dictionary(uniqueKeysWithValues: words.entries.enumerated().map { ($1.id, $0) })
        for row in text.split(whereSeparator: \.isNewline).map({ String($0).trimmed }) where !row.isEmpty {
            let arrow = ["→", "->", "=>"].compactMap { row.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
            let word = (arrow.map { String(row[$0.upperBound...]) } ?? row).trimmed, heard = (arrow.map { String(row[..<$0.lowerBound]) } ?? "").trimmed
            let place = list.words.first { EditExpectation.wordKey($0.value.term) == EditExpectation.wordKey(word) }?.key
            var after = list.words
            after[place ?? UUID(), default: .init(term: word, heard: [], isImported: true)].heard.formUnion(heard.isEmpty ? [] : [heard])
            let isKnown = place.flatMap { list.words[$0] }.map { heard.isEmpty || heard == $0.term || $0.heard.contains(heard) } ?? false
            let entries = after.sorted { places[$0.key] ?? .max < places[$1.key] ?? .max }.map { DictionaryEntry(id: $0, term: $1.term, aliases: Array($1.heard)) }
            let isReplaced = heard.isEmpty || DictionaryPostProcessor.apply(heard, entries: entries) == place.flatMap { list.words[$0]?.term } ?? word
            guard !word.isEmpty, max(word.count, heard.count) <= 100, !isKnown, isReplaced else { list.skipped += 1; continue }
            list.added += 1
            let id = place ?? after.keys.first { list.words[$0] == nil }!
            if expected.words[id] == nil { list.created[id] = after[id] } else { list.gained[id, default: []].insert(heard) }
            list.words = after
        }
        return list
    }

    /// The same with the IDs that the new words really have.
    private func adopt(_ list: ListExpectation) throws -> ListExpectation {
        var list = list
        for entry in words.entries where expected.words[entry.id] == nil {
            guard let (id, word) = list.created.first(where: { $0.value.term == entry.term }) else { throw broken(.onlyWhatWasAsked, "“\(entry.term)” was added too") }
            list.created[id] = nil
            list.words[id] = nil
            list.created[entry.id] = word
            list.words[entry.id] = word
        }
        expected.words = list.words
        return list
    }

    private func addTypedList() async throws {
        let list = expectList(typed.list)
        let canSave = diskWorks && blockedWords == nil
        guard let checked = await drafts.wordList.checked(against: words.entries), let added = drafts.addList(checked, to: words) else {
            if canSave, list.added > 0 { throw broken(.typedSurvives, "The list was not added: \(drafts.wordListProblem ?? "")") }
            if list.added > 0, drafts.wordListProblem == nil { throw broken(.failuresTold, "The list was not added, but nothing says so") }
            return
        }
        if added.added != list.added || added.skipped != list.skipped {
            throw broken(.onlyWhatWasAsked, "It says \(added.added) added and \(added.skipped) skipped, not \(list.added) and \(list.skipped)")
        }
        addedList = (added, try adopt(list))
        removal = nil
        typed.list = ""
        sheet = nil
    }

    /// A picked word, by the rules of a list of one line, but as the person's own.
    private func addPickedWord(_ draft: CorrectionDraft) async throws {
        let heard = line(draft.heard), word = line(draft.word)
        // The same word twice is only a correct spelling.
        let list = expectList(heard.isEmpty || heard == word ? word : word.isEmpty ? heard : "\(heard) → \(word)")
        guard await drafts.addCorrection(draft, to: words) else {
            if diskWorks, blockedWords == nil, list.added > 0 { throw broken(.typedSurvives, "“\(word)” was not added: \(draft.explanation ?? "")") }
            if draft.explanation == nil { throw broken(.failuresTold, "The picked word was not added, but nothing says so") }
            return
        }
        if list.added != 1 { throw broken(.onlyWhatWasAsked, "“\(word)” was added although it is refused") }
        let added = try adopt(list)
        for id in Array(added.created.keys) + added.gained.keys { expected.words[id]?.isImported = false }
        typed.correction = nil
    }

    // MARK: - Expectations

    private func adopt(newProfile id: UUID?, like source: EditExpectation.Profile?, refines: Bool? = nil, copies: Bool? = nil) throws {
        guard var copy = source else { throw broken(.onlyWhatWasAsked, "There is nothing to copy") }
        if let refines { copy.refines = refines }
        if let copies { copy.copies = copies }
        let new = id ?? profiles.profiles.first { expected.profiles[$0.id] == nil }?.id
        // Glyvox names a copy; that the name is free is checked after every step.
        copy.name = profiles.profiles.first { $0.id == new }?.displayName ?? ""
        try adopt(newProfile: new, exactly: copy)
    }

    private func adopt(newProfile id: UUID?, exactly profile: EditExpectation.Profile) throws {
        guard let id = id ?? profiles.profiles.first(where: { expected.profiles[$0.id] == nil })?.id else {
            throw broken(.onlyWhatWasAsked, "No profile was made")
        }
        expected.profiles[id] = profile
    }

    private func adoptWord(_ word: EditExpectation.Word) throws {
        guard let entry = words.entries.last(where: { expected.words[$0.id] == nil }) else { throw broken(.onlyWhatWasAsked, "No word was added") }
        expected.words[entry.id] = word
    }

    private func expectDeleted(_ id: UUID) {
        expected.profiles[id] = nil
        expected.rules = expected.rules.filter { $0.value != id }
        if expected.active == id { expected.active = RefinementProfile.cleanID }
        deleted.insert(id)
        newer.profiles.remove(id)
        newer.rules.removeAll { $0 == id }
    }

    private func expectReset(_ id: UUID) {
        guard let original = RefinementProfile.defaultProfile(id: id).map(EditExpectation.Profile.init) else { return }
        // Only a change that was made can be undone, so an untouched profile keeps everything.
        guard expected.profiles[id] != original || newer.profiles.contains(id) else { return }
        var profile = original
        if expected.profile(named: original.name, except: id) != nil { profile.name = expected.profiles[id]?.name ?? original.name }
        expected.profiles[id] = profile
        resetIDs.insert(id)
    }
    /// Reset may drop a newer version's fields, and may leave them when there was nothing to reset.
    /// Kept until the reset is on disk: without room there, that is a later step.
    private var resetIDs: Set<UUID> = []

    /// The file is in use again, as it was before it could not be read.
    private func expectReloaded(profiles isProfiles: Bool) {
        if isProfiles, let blocked = blockedProfiles {
            let words = expected.words
            expected = savedProfiles
            expected.words = words
            (newer.root, newer.profiles, newer.rules) = (blocked.newer.root, blocked.newer.profiles, blocked.newer.rules)
            (deleted, resetIDs) = (blocked.deleted, blocked.resetIDs)
            blockedProfiles = nil
        } else if !isProfiles, let blocked = blockedWords {
            expected.words = savedWords
            newer.words = blocked.newer.words
            removal = nil
            addedList = nil
            blockedWords = nil
        }
    }

    private func expectNoProfiles() {
        deleted.formUnion(expected.profiles.keys.filter { RefinementProfile.defaultProfile(id: $0) == nil })
        expected.forgetProfiles()
        newer.root = false
        newer.profiles = []
        newer.rules = []
    }

    // MARK: - Leaving the app

    private func quit(discarding: Bool) async throws {
        if !isReset {
            if page == .settings { finishNumber() }
            _ = try commitQuitName()
            try refreshPage()
        } else {
            QuitReview.finishEditing(in: container)
        }
        let asks = !QuitReview.pending(in: container).isEmpty
        // A file that cannot be read is nobody's change.
        let unsaved = !isReset && (profiles.hasUnsavedChanges || words.hasUnsavedChanges)
        let holdsText = typed.name != nil && typed.name?.text != typed.name?.original
            || typed.base.map { $0.text != expected.base } ?? false
            || typed.notes.contains { $0.value.text != expected.notes[$0.key] }
            || !line(typed.word).isEmpty || !line(typed.replacement).isEmpty || !line(typed.list).isEmpty
            || typed.correction?.isTyped == true
        if asks != (unsaved || holdsText) {
            throw broken(.typedSurvives, asks ? "Quitting asks about nothing" : "Quitting loses unsaved text without asking")
        }
        guard !asks || discarding else { return }
        // What was typed is saved before Glyvox closes, or the check after this step misses it.
        try check()
        typed = Typed()
        try relaunch()
    }

    private func commitQuitName() throws -> Bool {
        // The same as leaving the field, through the function that quitting uses.
        guard let name = typed.name else { QuitReview.finishEditing(in: container); return true }
        let new = name.text.trimmed
        QuitReview.finishEditing(in: container)
        let refused = drafts.name != nil
        if let profile = expected.profiles[name.id], new != name.original, !new.isEmpty, new != profile.name {
            if expected.profile(named: new, except: name.id) != nil {
                if !refused { throw broken(.typedSurvives, "“\(new)” is taken, but nothing says so") }
                return false
            }
            expected.profiles[name.id]?.name = new
        }
        typed.name = nil
        if refused { throw broken(.typedSurvives, "“\(new)” was refused although it is free") }
        return true
    }

    /// Opens Glyvox again on a copy of what is on disk, as after a crash or a quit.
    private func relaunch(changing change: (URL) throws -> Void = { _ in }) throws {
        dictation?.close()
        dictation = nil
        setDisk(works: true)
        // A file that can be read by now is read at launch.
        if blockedProfiles?.isReadable == true { expectReloaded(profiles: true) }
        if blockedWords?.isReadable == true { expectReloaded(profiles: false) }
        try setPermissions(0o644)
        let old = fixture
        let files = try jsonFiles(in: folder)
        let kept = old.defaults.dictionaryRepresentation().filter { key, _ in
            ["settings.", "onboarding.", "refinement.", "speech."].contains { key.hasPrefix($0) }
        }
        old.container.controlServer.stop()
        fixture = IsolatedContainer(seed: { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in files { try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent)) }
            try change(folder)
            try self.setPermissions(0, in: folder)
        }, preferences: { defaults in for (key, value) in kept { defaults.set(value, forKey: key) } },
           transcriber: { FixtureSpeech(id: $0.engineID) })
        old.tearDown()

        // Only what was saved comes back.
        let words = savedWords
        expected = savedProfiles
        expected.words = words
        newer.words.formIntersection(words.keys)
        newer.profiles.formIntersection(expected.profiles.keys)
        if blockedProfiles != nil {
            expected.forgetProfiles()
            newer.root = false; newer.profiles = []; newer.rules = []
        }
        if blockedWords != nil {
            expected.words = [:]
            newer.words = []
        }
        explainsProfiles = explainsProfiles && !files.contains { $0.lastPathComponent == "profiles.json" }
        explainsWords = explainsWords && !files.contains { $0.lastPathComponent == "dictionary.json" }
        page = .home
        sheet = nil
        selection = nil
        shownID = nil
        removal = nil
        addedList = nil
        isReset = false
        isPracticing = false
        isEditingNumber = false
        seenSeconds = container.settings.maxRecordingSeconds
        number = NumberDraft(seenSeconds)
    }

    private func jsonFiles(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("profiles.") || $0.lastPathComponent.hasPrefix("dictionary.") }
    }

    private static func file(profiles isProfiles: Bool) -> String { isProfiles ? "profiles.json" : "dictionary.json" }

    /// Of the files that cannot be read at the moment.
    private func setPermissions(_ mode: Int, in folder: URL? = nil) throws {
        for (blocked, isProfiles) in [(blockedProfiles, true), (blockedWords, false)] where blocked?.isReadable == false {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: (folder ?? self.folder).appendingPathComponent(Self.file(profiles: isProfiles)).path)
        }
    }

    private func setDisk(works: Bool) {
        try? FileManager.default.setAttributes([.posixPermissions: works ? 0o700 : 0o500], ofItemAtPath: folder.path)
        diskWorks = works
    }

    /// A newer version adds fields of its own, and a rule this one cannot read.
    private func useNewerVersion(profiles isProfiles: Bool) throws {
        let target = expected.profiles.keys.max { $0.uuidString < $1.uuidString } ?? expected.active
        if isProfiles {
            newer.root = true
            newer.profiles = Set(expected.profiles.keys)
            newer.rules.append(target)
        } else {
            newer.words = Set(expected.words.keys)
        }
        try relaunch { folder in
            let file = folder.appendingPathComponent(isProfiles ? "profiles.json" : "dictionary.json")
            let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
            func marked(_ list: Any?) -> [[String: Any]] {
                (list as? [[String: Any]] ?? []).map { $0.merging(["laterField": "kept"]) { $1 } }
            }
            var result: Any = marked(saved)
            if var object = saved as? [String: Any] {
                object["laterField"] = "kept"
                object["profiles"] = marked(object["profiles"])
                object["appRules"] = (object["appRules"] as? [Any] ?? []) + [["id": UUID().uuidString, "match": ["window": "later"], "profileID": target.uuidString] as [String: Any]]
                result = object
            }
            try JSONSerialization.data(withJSONObject: result).write(to: file)
        }
    }

    // MARK: - The command

    private struct Answer {
        /// The change is in use, saved or not.
        let changed: Bool
        /// The command did everything it was asked to.
        let succeeded: Bool
    }

    private func command(_ id: String, _ arguments: [String: JSONValue]) async throws -> Answer {
        let staging = ControlStaging(directory: ControlPaths(dataDirectory: container.dataDirectory).staging)
        let reply = await ControlRouter(container: container, staging: staging)
            .perform(ControlRequest(v: ControlProtocol.version, command: id, args: arguments), cancellation: ControlCancellation()) { _ in }
        let unsaved = profiles.persistenceError != nil || words.persistenceError != nil
        switch reply {
        case .event: throw broken(.stepsEnd, "An event is not a reply")
        case .result:
            if isReset, id != "doctor" { throw broken(.deletedStaysDeleted, "“\(id)” ran after a reset") }
            let file = id.hasPrefix("dictionary") ? words.persistenceError : id.hasPrefix("settings") || id == "doctor" ? nil : profiles.persistenceError
            if file != nil { throw broken(.failuresTold, "“\(id)” said nothing about a change that is not saved") }
            return Answer(changed: true, succeeded: true)
        case .failure(let error):
            // Anything else was refused, and the check after this step finds what changed anyway.
            return Answer(changed: error.code == .internal && unsaved, succeeded: false)
        }
    }

    // MARK: - Checks

    private func broken(_ rule: Rule, _ detail: String) -> EditViolation { EditViolation(rule: rule, detail: "\(detail)\n  \(state)") }

    private func check() throws {
        guard !isReset else {
            let left = try jsonFiles(in: folder).map(\.lastPathComponent)
            if !left.isEmpty { throw broken(.deletedStaysDeleted, "After a reset there is \(left)") }
            return
        }
        try checkShown()
        try checkFiles()
        try checkTyped()
        try checkSettings()
    }

    private func checkShown() throws {
        if page == .profiles, !profiles.profiles.contains(where: { $0.id == shown.id }) {
            throw broken(.shownIsSaved, "Profiles shows a profile that does not exist")
        }
        let found = EditExpectation(profiles, words)
        if let back = found.profiles.keys.first(where: { expected.profiles[$0] == nil && deleted.contains($0) }) {
            throw broken(.deletedStaysDeleted, "Profile \(back) is back")
        }
        if let rule = profiles.appRules.first(where: { rule in !profiles.profiles.contains { $0.id == rule.profileID } }) {
            throw broken(.rulesNameProfiles, "\(rule)")
        }
        if Set(profiles.profiles.map { EditExpectation.nameKey($0.displayName) }).count != profiles.profiles.count {
            throw broken(.namesDiffer, "\(profiles.profiles.map(\.displayName))")
        }
        if Set(profiles.appRules.map { EditExpectation.key($0.match) }).count != profiles.appRules.count {
            throw broken(.onlyWhatWasAsked, "Two rules for one app: \(profiles.appRules.map(\.match))")
        }
        if found != expected { throw broken(.onlyWhatWasAsked, expected.differences(from: found)) }
    }

    /// Reads the files as the next launch would.
    private func checkFiles() throws {
        // The test may look into a file that Glyvox cannot read.
        try setPermissions(0o644)
        defer { try? setPermissions(0) }
        for (blocked, isProfiles) in [(blockedProfiles, true), (blockedWords, false)] {
            guard let blocked else { continue }
            if try Data(contentsOf: folder.appendingPathComponent(Self.file(profiles: isProfiles))) != blocked.bytes { throw broken(.blockedStays, "The file was replaced") }
            guard isProfiles ? profiles.unreadableOriginal && profiles.persistenceError != nil : words.unreadableOriginal && words.persistenceError != nil else {
                throw broken(.failuresTold, "Nothing says that the file could not be read")
            }
        }
        let isDefault = { var defaults = self.expected; defaults.forgetProfiles(); return defaults == self.expected }()
        for (needsReload, error, unsaved, differs) in [(profiles.unreadableOriginal, profiles.persistenceError, profiles.hasUnsavedChanges, !isDefault),
                                                       (words.unreadableOriginal, words.persistenceError, words.hasUnsavedChanges, !expected.words.isEmpty)] {
            if needsReload ? differs && !unsaved : unsaved != (error != nil) { throw broken(.failuresTold, "Unsaved changes: \(unsaved), error: \(error ?? "none")") }
        }
        let copy = fixture.root.appendingPathComponent("check")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        for name in ["profiles.json", "dictionary.json"] where FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        }
        let onDisk = EditExpectation(ProfileStore(directory: copy), DictionaryStore(directory: copy))
        if words.persistenceError == nil {
            if onDisk.words != expected.words { throw broken(.shownIsSaved, expected.differences(from: onDisk)) }
            savedWords = expected.words
            try checkNewerWords(copy)
        }
        if profiles.persistenceError == nil {
            var shown = expected
            shown.words = onDisk.words
            if onDisk != shown { throw broken(.shownIsSaved, shown.differences(from: onDisk)) }
            savedProfiles = expected
            try checkNewerProfiles(copy)
            resetIDs = []
        }
        if explainsProfiles, profiles.setAsideNotice == nil { throw broken(.setAsideTold, "Nothing says where the old profiles are") }
        if explainsWords, words.setAsideNotice == nil { throw broken(.setAsideTold, "Nothing says where the old vocabulary is") }
        for bytes in [profilesSetAside, wordsSetAside].compactMap(\.self) where try !jsonFiles(in: folder).contains(where: { try Data(contentsOf: $0) == bytes }) {
            throw broken(.setAsideTold, "The file that could not be read is gone")
        }
    }

    private func checkNewerProfiles(_ folder: URL) throws {
        guard newer.root || !newer.profiles.isEmpty else { return }
        guard let file = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("profiles.json"))) as? [String: Any],
              let list = file["profiles"] as? [[String: Any]] else { throw broken(.newerFieldsStay, "There is no file") }
        if newer.root, file["laterField"] == nil { throw broken(.newerFieldsStay, "The file lost a field") }
        let marked = Set(list.filter { $0["laterField"] != nil }.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
        newer.profiles.subtract(resetIDs.subtracting(marked))
        if !newer.profiles.isSubset(of: marked) { throw broken(.newerFieldsStay, "A profile lost a field: \(newer.profiles.subtracting(marked))") }
        let rules = (file["appRules"] as? [[String: Any]] ?? []).filter { ($0["match"] as? [String: Any])?["window"] != nil }
        if rules.count != newer.rules.count { throw broken(.newerFieldsStay, "\(newer.rules.count) rules became \(rules.count)") }
    }

    private func checkNewerWords(_ folder: URL) throws {
        let ids = newer.words.intersection(expected.words.keys)
        guard !ids.isEmpty else { return }
        let list = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("dictionary.json"))) as? [[String: Any]] ?? []
        let marked = Set(list.filter { $0["laterField"] != nil }.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
        if !ids.isSubset(of: marked) { throw broken(.newerFieldsStay, "A word lost a field") }
    }

    private func checkTyped() throws {
        if drafts.name?.profileID != typed.name?.id || drafts.name?.text != typed.name?.text {
            throw broken(.typedSurvives, "The name field holds \(drafts.name?.text ?? "nothing"), not \(typed.name?.text ?? "nothing")")
        }
        if drafts.text(.base, in: profiles) != typed.base?.text ?? expected.base { throw broken(.typedSurvives, "The base prompt editor shows another text") }
        for id in PromptBuilder.languageNoteIDs where drafts.text(.note(id), in: profiles) != typed.notes[id]?.text ?? expected.notes[id] {
            throw broken(.typedSurvives, "The editor shows another note for \(id)")
        }
        if drafts.word != typed.word || drafts.replacement != typed.replacement { throw broken(.typedSurvives, "The vocabulary row holds another text") }
        if drafts.wordList.text != typed.list { throw broken(.typedSurvives, "The list to import holds another text") }
        if drafts.correction?.heard != typed.correction?.picked || drafts.correction?.word != typed.correction?.word {
            throw broken(.typedSurvives, "History holds “\(drafts.correction?.word ?? "nothing")” for a picked word, not “\(typed.correction?.word ?? "nothing")”")
        }
        if page == .vocabulary, sheet == nil, !line(typed.list).isEmpty { throw broken(.typedSurvives, "Vocabulary hides a list that is not added") }
        if page == .settings, number.text != typed.number ?? String(seconds) {
            throw broken(.typedSurvives, "The number field shows \(number.text), not \(typed.number ?? String(seconds))")
        }
        // Saving would replace a change made elsewhere, so that must be on screen.
        if let base = typed.base, expected.base != base.basis, expected.base != base.text, !drafts.changedElsewhere(.base, in: profiles) {
            throw broken(.failuresTold, "Nothing says that the saved base prompt changed")
        }
        for (id, note) in typed.notes where expected.notes[id] != note.basis && expected.notes[id] != note.text && !drafts.changedElsewhere(.note(id), in: profiles) {
            throw broken(.failuresTold, "Nothing says that the saved note for \(id) changed")
        }
        // Unsaved text is always in view on its own page.
        let hasPrompt = typed.base.map { $0.text != expected.base } ?? false || typed.notes.contains { $0.value.text != expected.notes[$0.key] }
        if page == .profiles, sheet == nil, hasPrompt { throw broken(.typedSurvives, "Profiles hides an unfinished editor") }
    }

    private func checkSettings() throws {
        let settings = container.settings
        if settings.maxRecordingSeconds != seconds { throw broken(.onlyWhatWasAsked, "The limit is \(settings.maxRecordingSeconds), not \(seconds)") }
        let stored = fixture.defaults.data(forKey: "settings.maxRecordingSeconds").flatMap { try? JSONDecoder().decode(Int.self, from: $0) }
        if stored ?? SpeechInputLimits.defaultRecordingSeconds != seconds { throw broken(.shownIsSaved, "The saved limit is \(stored ?? 0), not \(seconds)") }
        if settings.llm.kind != refinement { throw broken(.onlyWhatWasAsked, "Refinement is \(settings.llm.kind), not \(refinement)") }
    }

    // MARK: - Values

    private var texts = 0
    private var lastFresh = ""

    private func text(_ text: EditStep.Text) -> String {
        switch text {
        case .fresh:
            texts += 1
            lastFresh = "Field notes \(texts)"
            return lastFresh
        case .plain: return "Glyvox notes"
        case .shouting: return "GLYVOX NOTES"
        case .wide: return "Ｇｌｙｖｏｘ notes"
        case .ano: return "ano"
        case .año: return "año"
        case .taken: return "clean"
        case .original: return PromptBuilder.defaultBaseRules
        case .empty: return ""
        case .spaces: return "  Spaced out  "
        case .lines: return "First line\nsecond line"
        case .long: return String(repeating: "Quite a long text ", count: 400) + "that ends here"
        }
    }

    private func line(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    private func language(_ item: EditStep.Item) -> String { switch item { case .shown: "en"; case .first: "zh"; case .last: "ja" } }
    private func bundleID(_ item: EditStep.Item) -> String {
        switch item { case .shown: "com.apple.Terminal"; case .first: "com.apple.TextEdit"; case .last: "com.apple.textedit" }
    }
    private func match(_ item: EditStep.Item) -> AppProfileRule.Match { item == .shown ? .family(.terminal) : .app(bundleID: bundleID(item)) }
    private func profile(_ item: EditStep.Item) -> RefinementProfile? { item == .shown ? shown : pick(item, profiles.profiles) }
    private func pick<Value>(_ item: EditStep.Item, _ values: [Value]) -> Value? {
        switch item { case .shown: values.isEmpty ? nil : values[values.count / 2]; case .first: values.first; case .last: values.last }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Dictation

/// Glyvox gets the chosen model ready by itself after a launch or a cleanup.
private struct FixtureSpeech: Transcriber {
    let id: String
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { Transcript(text: Dictation.spoken, engine: id, latencyMs: 0) }
}

/// A dictation through the production pipeline on the same stores, with fake sound, speech and refinement.
@MainActor
private final class Dictation {
    private let pipeline: DictationPipeline
    private let history: HistoryStore
    private let refiner = Refinement()
    private let name: String
    private let instructions: String?
    private let engine: String
    private let base: String
    private let notes: [String: String]
    private let entries: [DictionaryEntry]
    fileprivate nonisolated static let spoken = "We read the field notes and the glyvox notes once more before lunch today"

    init(_ container: AppContainer, app: String, expected: EditExpectation, refinement: LLMProviderKind) async throws {
        let id = expected.choosesByApp ? expected.rules[app.lowercased()] ?? (app == "com.apple.Terminal" ? expected.rules["family terminal"] : nil) : nil
        guard let profile = expected.profiles[id ?? expected.active] else { throw EditViolation(rule: .dictationKeepsItsSetup, detail: "No profile") }
        name = profile.name
        instructions = profile.refines && refinement != .none ? profile.instructions : nil
        engine = (profile.bindsSpeech ? ASRConfig(kind: .parakeet) : container.settings.asr).engineID
        base = expected.base
        notes = expected.notes
        entries = container.dictionary.entries
        history = try HistoryStore(inMemory: true)
        let refiner = refiner
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                    transcriberBuilder: { FixtureSpeech(id: $0.engineID) }, refinerBuilder: { $0.kind == .none ? nil : refiner })
        pipeline = DictationPipeline(settings: container.settings, dictionary: container.dictionary, profiles: container.profiles,
                                     history: history, factory: factory, recorder: Recorder(),
                                     recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        pipeline.insertionEnabled = false
        pipeline.frontmostBundleID = { app }
        pipeline.applicationName = { _ in nil }
        // The grace after a release passes at once; the recording limit does not.
        pipeline.clock.sleep = { seconds in try? await Task.sleep(for: seconds < 5 ? .milliseconds(1) : .seconds(seconds)) }
        try await pipeline.startFromAutomation()
    }

    /// What was used instead of the setup at the start, if anything.
    func finish() async throws -> String? {
        try pipeline.stopFromAutomation()
        while pipeline.isBusy || pipeline.isFinishingDelivery { try await Task.sleep(for: .milliseconds(1)) }
        guard let record = try history.recent().first else { return "The dictation is not in History: \(pipeline.lastIssue ?? "")" }
        if record.mode != name { return "It used \(record.mode), not \(name)" }
        if record.asrEngine != engine { return "It used \(record.asrEngine), not \(engine)" }
        if record.finalText != DictionaryPostProcessor.apply(Self.spoken, entries: entries) { return "It used another vocabulary: \(record.finalText)" }
        guard let request = refiner.request.withLock(\.self) else { return instructions == nil ? nil : "It was not refined: \(pipeline.lastIssue ?? "")" }
        guard let instructions else { return "It was refined" }
        if request.profile.instructions != instructions { return "It used other instructions" }
        if request.baseRules != base { return "It used another base prompt" }
        for (id, note) in notes where request.languageNoteOverrides[id] ?? PromptBuilder.defaultLanguageNote(id) != note { return "It used another note for \(id)" }
        return request.dictionary == entries ? nil : "It sent another vocabulary"
    }

    func close() {
        pipeline.cancel()
        try? history.close()
    }

    private final class Refinement: Refiner {
        let id = "fixture"
        let request = Mutex<RefineRequest?>(nil)
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            self.request.withLock { $0 = request }
            return RefineResult(text: request.transcript, engine: id, latencyMs: 0, promptVersion: "fixture")
        }
    }
    /// Unchecked: only the pipeline touches it, on the main actor.
    private final class Recorder: AudioRecording, @unchecked Sendable {
        var isRecording = false
        var levelHandler: (@Sendable (Float) -> Void)?
        var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
        func start(microphone: MicrophonePreference) throws { isRecording = true }
        func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.1, count: 48_000) }
        func cancel() { isRecording = false }
    }
}
