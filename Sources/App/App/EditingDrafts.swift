import Foundation
import GlyvoxCore
import Observation

/// What was typed on Profiles, Vocabulary and Transcribe and is not saved yet (AD-326). It belongs to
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
    /// Their transcripts were deleted, and the text goes with them.
    func forgetTranscripts() { for id in transcripts.keys { discardTranscript(id) } }

    private func keep(_ draft: TranscriptDraft) {
        let id = draft.saved.id
        guard draft.isEdited else { return discardTranscript(id) }
        transcripts[id] = draft
        if !editedTranscripts.contains(id) { editedTranscripts.insert(id) }
    }

    // MARK: - Leaving

    /// Something typed on Profiles or Vocabulary would be lost by quitting now.
    func hasUnsavedText(in store: ProfileStore) -> Bool {
        let renames = name.map { draft in store.profiles.contains { $0.id == draft.profileID } && draft.text != draft.original } ?? false
        return renames || unfinishedEditor(in: store) != nil || !(word + replacement).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum TranscriptDraftError: LocalizedError, Equatable {
    case deleted
    var errorDescription: String? { String(localized: "This transcript was deleted. Copy the text to keep your changes.") }
}
