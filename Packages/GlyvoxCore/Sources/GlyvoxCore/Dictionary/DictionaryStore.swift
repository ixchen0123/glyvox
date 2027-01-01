import Foundation
import Observation

/// JSON-backed dictionary. Lives on the main actor so SwiftUI can edit it
/// directly; the pipeline reads a snapshot before each run.
@MainActor
@Observable
public final class DictionaryStore {
    public private(set) var entries: [DictionaryEntry] = []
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
    private var newerFields = NewerFields()
    let fileURL: URL

    public init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("dictionary.json")
        load()
    }

    // MARK: - Typed changes

    /// What saving a typed spelling did.
    public enum Outcome: Equatable, Sendable {
        case saved, empty
        /// Vocabulary already has this spelling, written like this.
        case exists(String)
        /// The entry was deleted meanwhile.
        case missing
    }

    /// Two entries whose spelling differs only in case or width would keep rewriting each other.
    /// An accent can make another word, as in año and ano.
    public static func isSameSpelling(_ first: String, _ second: String) -> Bool { spellingKey(first) == spellingKey(second) }
    /// Equal for two spellings that are the same.
    public nonisolated static func spellingKey(_ text: String) -> String { text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil) }

    /// Adds a spelling, or new misheard forms to the entry that already has exactly this one.
    @discardableResult
    public func add(spelling: String, misheardAs heard: [String] = []) -> Outcome {
        let term = Self.line(spelling)
        guard !term.isEmpty else { return .empty }
        let aliases = Self.aliases(heard, for: term)
        guard let index = entries.firstIndex(where: { Self.isSameSpelling($0.term, term) }) else {
            add(DictionaryEntry(term: term, aliases: aliases))
            return .saved
        }
        let new = aliases.filter { !entries[index].aliases.contains($0) }
        guard entries[index].term == term, !new.isEmpty else { return .exists(entries[index].term) }
        change(index) { $0.aliases += new }
        return .saved
    }

    @discardableResult
    public func edit(id: UUID, spelling: String, misheardAs heard: [String]) -> Outcome {
        let term = Self.line(spelling)
        guard !term.isEmpty else { return .empty }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return .missing }
        // Older versions could save one spelling twice; such an entry can still be edited.
        if !Self.isSameSpelling(entries[index].term, term),
           let other = entries.first(where: { Self.isSameSpelling($0.term, term) }) { return .exists(other.term) }
        change(index) {
            $0.term = term
            $0.aliases = Self.aliases(heard, for: term)
        }
        return .saved
    }

    /// An imported word that a person changes is their own from then on (AD-471).
    private func change(_ index: Int, _ change: (inout DictionaryEntry) -> Void) {
        var entry = entries[index]
        change(&entry)
        if entry != entries[index] { entry.imported = nil }
        entries[index] = entry
        save()
    }

    /// Several misheard forms typed in one field, separated the way each keyboard does it.
    /// `add` and `edit` trim them and drop repeats.
    public nonisolated static func misheardForms(in text: String) -> [String] {
        text.split { $0.isNewline || ",，、;；".contains($0) }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Pasted text can hold line breaks; an entry is one line.
    nonisolated static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func aliases(_ heard: [String], for term: String) -> [String] {
        var seen: Set<String> = [term]
        return heard.map(line).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: - Removing

    /// What was removed, so Undo brings back that and nothing else.
    public struct Removal: Equatable, Sendable {
        /// The entry as it was before.
        let entry: DictionaryEntry
        /// The misheard form that was removed; nil when the whole entry was.
        let alias: String?
    }

    @discardableResult
    public func remove(id: UUID) -> Removal? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let removal = Removal(entry: entries.remove(at: index), alias: nil)
        save()
        return removal
    }

    @discardableResult
    public func removeAlias(_ alias: String, from id: UUID) -> Removal? {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].aliases.contains(alias) else { return nil }
        let removal = Removal(entry: entries[index], alias: alias)
        change(index) { $0.aliases.removeAll { $0 == alias } }
        return removal
    }

    /// Edits made since the removal stay as they are.
    public func undo(_ removal: Removal) {
        let before = removal.entry
        let returning = removal.alias.map { [$0] } ?? before.aliases
        if let index = entries.firstIndex(where: { $0.id == before.id })
            ?? entries.firstIndex(where: { Self.isSameSpelling($0.term, before.term) }) {
            for alias in returning where !entries[index].aliases.contains(alias) && alias != entries[index].term {
                let place = before.aliases.firstIndex(of: alias) ?? .max
                entries[index].aliases.insert(alias, at: min(place, entries[index].aliases.count))
            }
            var same = entries[index]
            same.imported = before.imported
            if same == before { entries[index] = same }
        } else {
            var entry = before
            entry.aliases = returning
            if entry != before { entry.imported = nil }
            entries.append(entry)
        }
        save()
    }

    // MARK: - Importing

    /// What an import added, so Undo takes back that and nothing else.
    public struct Addition: Equatable, Sendable {
        /// New entries as they were added.
        fileprivate let created: [UUID: DictionaryEntry]
        /// Misheard forms that older entries gained.
        fileprivate let gained: [UUID: Set<String>]
    }

    public enum ImportOutcome: Equatable, Sendable {
        case added(Addition)
        /// Vocabulary changed since the import was worked out, so it has to be worked out again.
        case outdated
        /// Nothing was added, with the reason.
        case notSaved(String)
    }

    /// Adds a whole list and saves once, or adds nothing (AD-458).
    public func add(_ list: VocabularyImport) -> ImportOutcome {
        guard entries == list.before else { return .outdated }
        let old = Dictionary(list.before.map { ($0.id, $0) }) { first, _ in first }
        var created: [UUID: DictionaryEntry] = [:], gained: [UUID: Set<String>] = [:]
        for entry in list.after {
            guard let before = old[entry.id] else { created[entry.id] = entry; continue }
            let new = Set(entry.aliases).subtracting(before.aliases)
            if !new.isEmpty { gained[entry.id] = new }
        }
        if let reason = replaceAll(with: list.after) { return .notSaved(reason) }
        return .added(Addition(created: created, gained: gained))
    }

    /// Takes back what the import added. An entry whose spelling was edited since belongs to the
    /// person, and so does every form added to it by hand.
    public func undo(_ addition: Addition) {
        let left = entries.compactMap { entry -> DictionaryEntry? in
            var entry = entry
            if let original = addition.created[entry.id] {
                guard entry.term == original.term, entry.caseSensitive == original.caseSensitive else { return entry }
                entry.aliases.removeAll(where: original.aliases.contains)
                return entry.aliases.isEmpty ? nil : entry
            }
            if let forms = addition.gained[entry.id] { entry.aliases.removeAll(where: forms.contains) }
            return entry
        }
        guard left != entries else { return }
        entries = left
        save()
    }

    /// Saves every entry at once. When that fails, everything stays as it was, and the reason comes back.
    public func replaceAll(with new: [DictionaryEntry]) -> String? {
        // What is there already may not be saved yet.
        guard new != entries || persistenceError != nil else { return nil }
        let before = (entries, persistenceError, hasUnsavedChanges)
        entries = new
        guard !save() else { return nil }
        defer { (entries, persistenceError, hasUnsavedChanges) = before }
        return persistenceError ?? Self.blockedText
    }

    // MARK: - Whole entries

    public func add(_ entry: DictionaryEntry) {
        entries.append(entry)
        save()
    }

    public func update(_ entry: DictionaryEntry) {
        guard let idx = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        change(idx) { $0 = entry }
    }

    // MARK: - Persistence

    public func dismissSetAsideNotice() { setAsideNotice = nil }

    private static func setAsideText(_ copy: URL) -> String {
        String(localized: "Vocabulary could not be read. The original is preserved as \(copy.lastPathComponent) in the data folder. Recover that file before replacing it with an empty vocabulary.", bundle: .module)
    }

    private static var blockedText: String {
        String(localized: "Vocabulary could not be read or backed up. Saving is blocked to protect the original. Check the data folder permissions, then choose Reload.", bundle: .module)
    }

    private static func decode(_ data: Data) -> [DictionaryEntry]? { try? JSONDecoder().decode([DictionaryEntry].self, from: data) }

    private func load() {
        guard !UnreadableFile.isMissing(fileURL) else {
            // Nothing was saved since the file was set aside, so the empty list still needs an explanation.
            setAsideNotice = UnreadableFile.newestCopy(of: fileURL).map(Self.setAsideText)
            return
        }
        let data = try? Data(contentsOf: fileURL)
        if let data, let saved = Self.decode(data) {
            use(saved, from: data)
        } else {
            // A file that could not be opened may be intact, so it stays where it is.
            if data != nil, let backup = UnreadableFile.setAside(fileURL) {
                setAsideNotice = Self.setAsideText(backup)
            } else {
                unreadableOriginal = true
                persistenceError = Self.blockedText
            }
        }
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

    private func use(_ saved: [DictionaryEntry], from data: Data) {
        entries = saved
        if let understood = try? JSONEncoder().encode(saved) { newerFields = NewerFields(saved: data, understood: understood) }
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
        do {
            let data = try newerFields.adding(to: encoder.encode(entries))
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
}
