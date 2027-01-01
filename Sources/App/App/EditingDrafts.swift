import Foundation
import GlyvoxControl
import GlyvoxCore
import Observation

/// What was typed on Profiles, Vocabulary, Transcribe and Models and is not saved yet (AD-326). It belongs to
/// `Navigation` instead of a page, so a blocked dictation, a menu command or a closed window
/// that takes the page away never takes the words with it.
@MainActor
@Observable
final class EditingDrafts {
    // MARK: - Profile name

    struct Name: Equatable {
        let profileID: UUID
        /// The shown name when renaming began. Text left like this renames nothing.
        let original: String
        var text: String
        var problem: String?
    }
    private(set) var name: Name?

    /// A name still being typed for this profile stays.
    func beginRename(_ profile: RefinementProfile) {
        guard name?.profileID != profile.id else { return }
        name = Name(profileID: profile.id, original: profile.displayName, text: profile.displayName)
    }

    /// A field that gets the focus reports its text again, which must not take the reason away.
    func typeName(_ text: String) {
        guard name?.text != text else { return }
        name?.text = text
        name?.problem = nil
    }

    func cancelRename() { name = nil }

    /// Saves the typed name; an empty or untouched one keeps the saved name. False when the name
    /// is taken: the field then stays open with the typed text and the reason.
    @discardableResult
    func commitName(in store: ProfileStore) -> Bool {
        guard let draft = name else { return true }
        let typed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed != draft.original, case .duplicate(let other) = store.rename(id: draft.profileID, to: typed) {
            name?.problem = String(localized: "“\(other)” is already used by another profile.")
            return false
        }
        name = nil
        return true
    }

    // MARK: - Shared prompts

    enum Prompt: Hashable {
        case base
        /// By language note ID.
        case note(String)
    }
    private struct Edit: Equatable {
        /// The saved text when typing began.
        let basis: String
        var text: String
    }
    private var prompts: [Prompt: Edit] = [:]

    static func saved(_ prompt: Prompt, in store: ProfileStore) -> String {
        switch prompt {
        case .base: store.baseRules
        case .note(let id): store.languageNote(id)
        }
    }

    /// The typed text, or the saved one, which an untouched editor follows.
    func text(_ prompt: Prompt, in store: ProfileStore) -> String {
        prompts[prompt]?.text ?? Self.saved(prompt, in: store)
    }

    func type(_ text: String, for prompt: Prompt, in store: ProfileStore) {
        let saved = Self.saved(prompt, in: store)
        guard text != saved else { prompts[prompt] = nil; return }
        prompts[prompt] = Edit(basis: prompts[prompt]?.basis ?? saved, text: text)
    }

    /// Typed text that differs from what is saved now.
    func isEdited(_ prompt: Prompt, in store: ProfileStore) -> Bool {
        prompts[prompt].map { $0.text != Self.saved(prompt, in: store) } ?? false
    }

    func editsNotes(in store: ProfileStore) -> Bool {
        prompts.keys.contains { $0 != .base && isEdited($0, in: store) }
    }

    /// The saved text changed while this one was being typed, as the `glyvox` command can do.
    /// Saving replaces that change, so the editor says so first.
    func changedElsewhere(_ prompt: Prompt, in store: ProfileStore) -> Bool {
        guard let edit = prompts[prompt] else { return false }
        let saved = Self.saved(prompt, in: store)
        return saved != edit.basis && saved != edit.text
    }

    /// A note whose saved text changed meanwhile, `shown` first.
    func noteChangedElsewhere(shown: String, in store: ProfileStore) -> String? {
        ([shown] + PromptBuilder.languageNoteIDs).first { changedElsewhere(.note($0), in: store) }
    }

    func discard(_ prompt: Prompt) { prompts[prompt] = nil }
    func discardNotes() { prompts = prompts.filter { $0.key == .base } }

    /// The base prompt cannot be empty, unlike a language note.
    func canSaveBase(to store: ProfileStore) -> Bool {
        isEdited(.base, in: store) && !text(.base, in: store).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func saveBase(to store: ProfileStore) {
        guard let edit = prompts[.base] else { return }
        store.setBaseRules(edit.text)
        discard(.base)
    }

    /// Only the notes that were typed in; the others may have changed meanwhile.
    func saveNotes(to store: ProfileStore) {
        var typed: [String: String] = [:]
        for case (.note(let id), let edit) in prompts { typed[id] = edit.text }
        guard !typed.isEmpty else { return }
        store.setLanguageNotes(typed)
        discardNotes()
    }

    /// The editor to open again when Profiles comes back with unsaved text. Text that was saved
    /// meanwhile, as by a command, is finished: kept, it would turn up again after the next change.
    func reopenEditor(in store: ProfileStore) -> ProfileSheet? {
        prompts = prompts.filter { isEdited($0.key, in: store) }
        return unfinishedEditor(in: store)
    }

    private func unfinishedEditor(in store: ProfileStore) -> ProfileSheet? {
        isEdited(.base, in: store) ? .basePrompt : editsNotes(in: store) ? .languageNotes : nil
    }

    // MARK: - Vocabulary

    var word = "" { didSet { if word != oldValue { wordProblem = nil } } }
    var replacement = "" { didSet { if replacement != oldValue { wordProblem = nil } } }
    private(set) var wordProblem: String?

    /// Adds the typed row. False when nothing was added: the text stays, with the reason.
    @discardableResult
    func addWord(to store: DictionaryStore) -> Bool {
        let replaces = !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch replaces ? store.add(spelling: replacement, misheardAs: [word]) : store.add(spelling: word) {
        case .saved:
            word = ""
            replacement = ""
            return true
        case .exists(let term):
            wordProblem = String(localized: "“\(term)” is already in Vocabulary.")
            return false
        case .empty, .missing: return false
        }
    }

    /// Several lines pasted into the row are a list. A line break after a single word is not.
    func moveLinesToList() -> Bool {
        guard word.split(whereSeparator: \.isNewline).count(where: { $0.contains { !$0.isWhitespace } }) > 1 else { return false }
        wordList = WordList(text: word)
        word = ""
        return true
    }

    /// A list to import that is not added yet (AD-458).
    private(set) var wordList = WordList()
    private(set) var wordListProblem: String?
    /// Another one once the list was added or cancelled or its window closed. A file still being read
    /// belongs to the one before, and would come back where nobody sees it.
    private(set) var wordListID = UUID()
    /// The file being read, which takes a while when iCloud still has to download it.
    private(set) var listBeingRead: UUID?

    /// An emptied editor has nothing left of the file.
    func typeList(_ text: String) {
        guard text != wordList.text else { return }
        if text.isEmpty { wordList = WordList() } else { wordList.text = text }
        (wordListProblem, listBeingRead) = (nil, nil)
    }

    /// Takes the place of what the editor held, unless the file cannot be read, its window is closed, or
    /// something was typed or another file chosen while it was read.
    func openList(_ file: URL, for id: UUID) async {
        guard id == wordListID else { return }
        let reading = UUID()
        (wordListProblem, listBeingRead) = (nil, reading)
        do {
            let list = try await WordList(contentsOf: file)
            if reading == listBeingRead { (wordList, listBeingRead) = (list, nil) }
        } catch {
            if reading == listBeingRead { (wordListProblem, listBeingRead) = (FailureText.reason(error), nil) }
        }
    }

    func discardList() {
        wordList = WordList()
        wordListProblem = nil
        closeList()
    }

    /// The text stays for the next time.
    func closeList() { (wordListID, listBeingRead) = (UUID(), nil) }

    struct AddedList: Equatable {
        let addition: DictionaryStore.Addition
        let added: Int, skipped: Int
    }

    /// Adds what was shown for the list. Nil when nothing was added: the text stays, with the reason
    /// unless the list or Vocabulary changed since, which shows something else first.
    func addList(_ checked: WordList.Checked, to store: DictionaryStore) -> AddedList? {
        wordListProblem = nil
        guard checked.list == wordList, !checked.plan.added.isEmpty else { return nil }
        switch store.add(checked.plan) {
        case .added(let addition):
            discardList()
            return AddedList(addition: addition, added: checked.plan.added.count, skipped: checked.plan.skipped.count)
        case .outdated: return nil
        case .notSaved(let reason):
            wordListProblem = FailureText.sentences(String(localized: "Nothing was added."), reason)
            return nil
        }
    }

    // MARK: - Words picked in History

    /// A word picked in History that is not in Vocabulary yet (AD-461). It has nothing to do with the
    /// row on Vocabulary, where another word may be waiting.
    private(set) var correction: CorrectionDraft?

    /// What was typed for the same dictation stays, unless another word was picked there.
    @discardableResult
    func beginCorrection(in entryID: String, picked: String = "") -> CorrectionDraft {
        if let correction, correction.entryID == entryID, correction.isTyped, picked.isEmpty || picked == correction.picked { return correction }
        let draft = CorrectionDraft(entryID: entryID, picked: picked)
        correction = draft
        return draft
    }

    /// Closed without an answer. What was typed stays for the next time. Another form may already be open.
    func closeCorrection(_ draft: CorrectionDraft) { if correction === draft, !draft.isTyped { correction = nil } }
    func discardCorrection() { correction = nil }

    /// Adds the word as the person's own. False when nothing was added: the text stays, with the reason.
    @discardableResult
    func addCorrection(_ draft: CorrectionDraft, to store: DictionaryStore) async -> Bool {
        let line = draft.line
        var entries: [DictionaryEntry]
        repeat {
            entries = store.entries
            await draft.check(against: entries)
            // Another Return, or something typed meanwhile, which shows what comes of it first.
            guard correction === draft, draft.line == line else { return false }
        } while entries != store.entries
        guard let row = draft.checked, row.reason == nil else { return false }
        if let place = entries.firstIndex(where: { $0.id == row.entryID }) {
            entries[place].aliases.append(row.heard)
            // A person changed it, so it no longer counts as imported (AD-471).
            entries[place].imported = nil
        } else {
            entries.append(DictionaryEntry(term: row.word, aliases: row.heard.isEmpty ? [] : [row.heard]))
        }
        // All or nothing, so the same word can be added again after a failure.
        if let reason = store.replaceAll(with: entries) {
            draft.failed(FailureText.sentences(String(localized: "Nothing was added."), reason))
            return false
        }
        correction = nil
        return true
    }

    // MARK: - Transcripts

    /// Changed transcript versions by ID. Several can wait: another one may be opened meanwhile.
    private(set) var transcripts: [String: TranscriptDraft] = [:]
    /// Their IDs, apart: the cards behind the editor must not redraw for every letter typed in it.
    private var editedTranscripts: Set<String> = []

    var hasUnsavedTranscripts: Bool { !editedTranscripts.isEmpty }
    /// The `glyvox` command keeps off a version with unsaved changes (AD-359).
    func isEdited(transcript id: String) -> Bool { editedTranscripts.contains(id) }

    /// Changes what the editor shows. `saved` is the saved version it was opened with.
    func changeTranscript(_ saved: TranscriptDocument, _ change: (inout TranscriptDocument, inout SpeakerReassignment?) -> Void) {
        var draft = transcripts[saved.id] ?? TranscriptDraft(saved)
        draft.change(change)
        keep(draft)
    }

    /// The saved version was read again.
    func followTranscript(_ saved: TranscriptDocument) {
        guard var draft = transcripts[saved.id], draft.saved != saved else { return }
        draft.follow(saved)
        keep(draft)
    }

    /// Gives up the changes that would replace a change made elsewhere, and keeps the others.
    func loadSavedTranscript(_ id: String) {
        guard var draft = transcripts[id] else { return }
        draft.loadSaved()
        keep(draft)
    }

    /// Saves only what was changed, on top of the version saved now. Nil when that version holds
    /// a change that saving would replace and the person has not been told about yet.
    func saveTranscript(_ id: String, to history: HistoryStore) throws -> TranscriptDocument? {
        guard let told = transcripts[id]?.conflicts else { return nil }
        guard let latest = try history.document(id: id) else { throw TranscriptDraftError.deleted }
        followTranscript(latest)
        // The same changes were saved elsewhere.
        guard let draft = transcripts[id] else { return latest }
        guard Set(draft.conflicts).isSubset(of: told) else { return nil }
        let saved = try history.updateDocument(draft.document)
        discardTranscript(id)
        return saved
    }

    func discardTranscript(_ id: String) {
        guard transcripts[id] != nil else { return }
        transcripts[id] = nil
        editedTranscripts.remove(id)
    }
    /// History was deleted, and what was typed about it goes with it.
    func forgetTranscripts() {
        for id in transcripts.keys { discardTranscript(id) }
        correction = nil
    }

    private func keep(_ draft: TranscriptDraft) {
        let id = draft.saved.id
        guard draft.isEdited else { return discardTranscript(id) }
        transcripts[id] = draft
        if !editedTranscripts.contains(id) { editedTranscripts.insert(id) }
    }

    // MARK: - Servers and models

    /// The address of a server or the ID of a model. Much of the app contacts the server in the settings
    /// as soon as they change, so they get an address or a model only when typing ends (AD-467).
    enum ServerField: Hashable, CaseIterable {
        case speechAddress, speechModel, refinementAddress, refinementModel

        /// The server this belongs to.
        var address: Self { [.speechAddress, .speechModel].contains(self) ? .speechAddress : .refinementAddress }
        var model: Self { address == .speechAddress ? .speechModel : .refinementModel }
    }
    private struct ServerEdit {
        /// What was saved when typing began. Another server or model chosen meanwhile, as by a command, wins.
        let basis: [String]
        var text: String
        /// An address that was unfinished when another app came forward. The person may have gone to copy
        /// the rest of it, so leaving the field no longer uses it.
        var needsReturn = false
    }
    private var servers: [ServerField: ServerEdit] = [:]
    /// The keys of speech servers in use, also in profiles, so that the address typed here gets the same one.
    @ObservationIgnored var knownSpeechServers: @MainActor () -> [String: String] = { [:] }

    private static func saved(_ field: ServerField, in settings: AppSettings) -> String {
        switch field {
        case .speechModel: settings.asr.model
        case .speechAddress: settings.asr.baseURL
        case .refinementModel: settings.llm.model
        case .refinementAddress: settings.llm.baseURL
        }
    }

    private static func basis(_ field: ServerField, in settings: AppSettings) -> [String] {
        switch field {
        case .speechModel: [settings.asr.kind.rawValue, settings.asr.baseURL, settings.asr.model]
        case .speechAddress: [settings.asr.kind.rawValue, settings.asr.baseURL]
        case .refinementModel: [settings.llm.kind.rawValue, settings.llm.baseURL, settings.llm.model]
        case .refinementAddress: [settings.llm.kind.rawValue, settings.llm.baseURL]
        }
    }

    private func typed(_ field: ServerField, in settings: AppSettings) -> String? {
        servers[field].flatMap { $0.basis == Self.basis(field, in: settings) ? $0.text : nil }
    }

    /// The typed text, or the saved one.
    func text(_ field: ServerField, in settings: AppSettings) -> String {
        typed(field, in: settings) ?? Self.saved(field, in: settings)
    }

    func type(_ text: String, for field: ServerField, in settings: AppSettings) {
        // A field that gets the focus reports its text again.
        guard text != self.text(field, in: settings) else { return }
        servers[field] = text == Self.saved(field, in: settings) ? nil
            : ServerEdit(basis: Self.basis(field, in: settings), text: text)
    }

    /// The field shows something that is not used yet.
    func isTyping(_ field: ServerField, in settings: AppSettings) -> Bool { typed(field, in: settings) != nil }

    /// Return, Reload and quitting use what was typed.
    func finish(_ field: ServerField, in settings: AppSettings) {
        // A model typed beside an unfinished address is for that server and waits for it.
        guard field == field.address || !isTyping(field.address, in: settings) else { return }
        let address = take(field.address, in: settings), model = take(field.model, in: settings)
        var speech = settings.asr, refinement = settings.llm
        if field.address == .speechAddress {
            if let model { speech.model = model }
            if let address { speech.changeServer(to: address, known: knownSpeechServers()) }
        } else {
            if let model { refinement.model = model }
            if let address { refinement.changeServer(to: address) }
        }
        if speech != settings.asr { settings.asr = speech }
        if refinement != settings.llm { settings.llm = refinement }
    }

    private func take(_ field: ServerField, in settings: AppSettings) -> String? {
        guard servers[field] != nil else { return nil }
        defer { servers[field] = nil }
        return typed(field, in: settings)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func finishServers(in settings: AppSettings) {
        finish(.speechAddress, in: settings)
        finish(.refinementAddress, in: settings)
    }

    /// The field lost the focus or its page went away. What is not used then stays in the field.
    func leave(_ field: ServerField, in settings: AppSettings) {
        if servers[field]?.needsReturn != true { finish(field, in: settings) }
    }

    /// Another app comes forward. A model goes only to the server in use, so a dictation there can
    /// already use it; half an address would get the key.
    func switchApp(_ field: ServerField, in settings: AppSettings) {
        if field == field.model { finish(field, in: settings) } else { servers[field]?.needsReturn = true }
    }

    // MARK: - Leaving

    /// Something typed on Profiles or Vocabulary would be lost by quitting now.
    func hasUnsavedText(in store: ProfileStore) -> Bool {
        let renames = name.map { draft in store.profiles.contains { $0.id == draft.profileID } && draft.text != draft.original } ?? false
        return renames || unfinishedEditor(in: store) != nil || !wordList.isEmpty || correction?.isTyped == true || !(word + replacement).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// A word picked in a dictation, and what to write instead (AD-461). An object of its own: the cards
/// behind the form must not redraw for every letter typed in it.
@MainActor
@Observable
final class CorrectionDraft: Identifiable {
    let entryID: String
    let picked: String
    var heard: String { didSet { if heard != oldValue { problem = nil } } }
    var word = "" { didSet { if word != oldValue { problem = nil } } }
    /// What would come of adding it, by the same rules as an imported list. The last answer stays until the next one.
    private(set) var checked: VocabularyImport.Row?
    private var problem: String?

    init(entryID: String, picked: String) {
        (self.entryID, self.picked, heard) = (entryID, picked, picked)
    }

    /// The word alone says nothing that the dictation does not.
    var isTyped: Bool {
        let (heard, word) = trimmed
        return !word.isEmpty || !heard.isEmpty && heard != picked
    }

    private var trimmed: (heard: String, word: String) {
        (heard.trimmingCharacters(in: .whitespacesAndNewlines), word.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A word without the other one is the correct spelling, as on Vocabulary. Nil when both are empty.
    var line: VocabularyList.Line? {
        let (heard, word) = trimmed
        guard !heard.isEmpty || !word.isEmpty else { return nil }
        return word.isEmpty ? .init(word: heard) : .init(heard: heard, word: word)
    }

    /// Apart from the main thread: thousands of words take a moment.
    func check(against entries: [DictionaryEntry]) async {
        guard let line else { checked = nil; return }
        let row = await Task.detached(priority: .userInitiated) { try? VocabularyImport([line], into: entries).rows.first }.value
        if line == self.line { checked = row }
    }

    fileprivate func failed(_ reason: String) { problem = reason }

    /// What happens next, or why nothing would. It promises no replacement in every dictation:
    /// refinement comes first and may already have written the word differently.
    var explanation: String? {
        if let problem { return problem }
        guard let checked else { return nil }
        return switch checked.reason {
        case nil where checked.heard.isEmpty: String(localized: "“\(checked.word)” will be added as the correct spelling")
        case nil: String(localized: "When “\(checked.heard)” appears in later dictations, it becomes “\(checked.word)”")
        // Only a list has these.
        case .header, .incomplete, .repeated: nil
        case .tooLong: String(localized: "Longer than \(VocabularyImport.maximumLength) characters")
        case .tooShort: String(localized: "One character is never replaced")
        case .known(let word): String(localized: "“\(word)” is already in Vocabulary.").withoutLoneStop
        case .preferred(let word): String(localized: "“\(word)” is a correct spelling and is never replaced")
        case .replaced(let word): String(localized: "Already replaced with “\(word)”")
        }
    }
}

/// Words from another app as they stand in the editor (AD-458).
struct WordList: Equatable, Sendable {
    var text = ""
    var fileName: String?
    /// Commas separate its columns, as in the file it came from.
    var isCSV = false

    var isEmpty: Bool { !text.contains { !$0.isWhitespace } }
    var isJSON: Bool { VocabularyList.isJSON(text) }

    /// What would become of each line. Nil for JSON, which is no list of words, and when the task is cancelled.
    func checked(against entries: [DictionaryEntry], existing: VocabularyImport.Existing = .merge) async -> Checked? {
        guard !isJSON else { return nil }
        return try? await Checker.shared.check(self, against: entries, existing: existing)
    }

    struct Checked: Equatable, Sendable {
        let list: WordList
        let plan: VocabularyImport
    }

    /// Works on one list at a time, apart from the main thread: a long one can take seconds.
    private actor Checker {
        static let shared = Checker()

        func check(_ list: WordList, against entries: [DictionaryEntry], existing: VocabularyImport.Existing) throws -> Checked {
            try Task.checkCancellation()
            let lines = VocabularyList.lines(in: list.text, isCSV: list.isCSV)
            return Checked(list: list, plan: try VocabularyImport(lines, into: entries, existing: existing))
        }
    }
}

extension WordList {
    init(contentsOf file: URL) async throws {
        let name = file.lastPathComponent
        guard let data = await VocabularyList.data(in: file) else { throw WordListError.unreadable(name) }
        guard data.count <= VocabularyList.maximumBytes else { throw WordListError.tooLarge(name) }
        guard let text = TextFile.text(in: data) else { throw WordListError.notText(name) }
        self.init(text: text, fileName: name, isCSV: file.pathExtension.lowercased() == "csv")
    }
}

enum WordListError: LocalizedError, Equatable {
    case tooLarge(String), unreadable(String), notText(String)
    var errorDescription: String? {
        switch self {
        case .tooLarge(let name):
            String(localized: "“\(name)” is larger than \(ByteCountFormatter.string(fromByteCount: Int64(VocabularyList.maximumBytes), countStyle: .file)). Choose a smaller list.")
        case .unreadable(let name): String(localized: "“\(name)” could not be opened. Check that you can open it, then choose it again.")
        case .notText(let name): String(localized: "“\(name)” cannot be read as text. Save it as UTF-8, then choose it again.")
        }
    }
}

enum TranscriptDraftError: LocalizedError, Equatable {
    case deleted
    var errorDescription: String? { String(localized: "This transcript was deleted. Copy the text to keep your changes.") }
}
