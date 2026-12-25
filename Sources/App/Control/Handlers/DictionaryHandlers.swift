import Foundation
import GlyvoxControl
import GlyvoxCore

/// Vocabulary: preferred spellings and what they are misheard as.
@MainActor
enum DictionaryHandlers {
    static let handlers: [String: ControlOperation] = [
        "dictionary list": list, "dictionary add": add, "dictionary edit": edit, "dictionary remove": remove,
        "dictionary export": export, "dictionary import": importEntries,
    ]

    private static let kind = "glyvox-dictionary"

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let search = ControlMatch.key(context.arguments.string("search") ?? "")
        let entries = context.container.dictionary.entries.filter { entry in
            search.isEmpty || ([entry.term] + entry.aliases).contains { ControlMatch.key($0).contains(search) }
        }
        return ControlResult(["entries": .array(entries.map(describe))])
    }

    private static func add(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.dictionary
        let term = try line(try context.arguments.required("term"), "term")
        if let existing = store.entries.first(where: { same($0.term, term) }) {
            throw ControlError.invalid("“\(existing.term)” is already in the dictionary.", next: "glyvox dictionary edit \"\(existing.term)\"")
        }
        let entry = DictionaryEntry(term: term, aliases: try aliases(context.arguments.strings("misheard"), for: term),
                                    caseSensitive: context.arguments.flag("case-sensitive"))
        store.add(entry)
        try checkSaved(store)
        return ControlResult(["entry": describe(entry)])
    }

    private static func edit(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.dictionary
        var entry = try find(try context.arguments.required("entry"), in: store)
        if let term = context.arguments.string("term") {
            let term = try line(term, "term")
            if let other = store.entries.first(where: { $0.id != entry.id && same($0.term, term) }) {
                throw ControlError.invalid("“\(other.term)” is already in the dictionary.")
            }
            entry.term = term
        }
        if context.arguments.has("misheard") { entry.aliases = try aliases(context.arguments.strings("misheard"), for: entry.term) }
        if let caseSensitive = context.arguments.bool("case-sensitive") { entry.caseSensitive = caseSensitive }
        store.update(entry)
        try checkSaved(store)
        return ControlResult(["entry": describe(entry)])
    }

    private static func remove(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.dictionary
        var entries: [DictionaryEntry] = []
        for query in context.arguments.strings("entry") {
            let entry = try find(query, in: store)
            if !entries.contains(where: { $0.id == entry.id }) { entries.append(entry) }
        }
        if !context.isDryRun {
            for entry in entries { store.remove(id: entry.id) }
            try checkSaved(store)
        }
        return ControlResult(["removed": .array(entries.map { ["id": .string($0.id.uuidString), "term": .string($0.term)] })])
    }

    private static func export(_ context: ControlContext) async throws -> ControlResult {
        let entries = JSONValue.array(context.container.dictionary.entries.map(describe))
        let file: JSONValue = ["kind": .string(kind), "version": 1, "entries": entries]
        return ControlResult(["entries": entries], artifacts: [ControlArtifact(name: "dictionary.json", text: file.text(pretty: true) + "\n")])
    }

    // MARK: - Import

    private static func importEntries(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.dictionary
        let policy = context.arguments.string("on-conflict") ?? "merge"
        let incoming = try read(try context.arguments.required("file"))
        // The whole file is checked before the dictionary changes.
        var entries = store.entries
        var outcomes: [(id: UUID, action: String)] = []
        for item in incoming {
            guard let index = entries.firstIndex(where: { same($0.term, item.term) }) else {
                entries.append(item)
                outcomes.append((item.id, "created"))
                continue
            }
            switch policy {
            case "error": throw ControlError.invalid("“\(item.term)” is already in the dictionary. Nothing was imported.",
                                                     next: "--on-conflict merge")
            case "skip": outcomes.append((entries[index].id, "skipped"))
            case "replace":
                entries[index].term = item.term
                entries[index].aliases = item.aliases
                entries[index].caseSensitive = item.caseSensitive
                outcomes.append((entries[index].id, "replaced"))
            default:
                let known = entries[index].aliases
                entries[index].aliases += item.aliases.filter { alias in !known.contains(alias) && alias != entries[index].term }
                outcomes.append((entries[index].id, "merged"))
            }
        }
        for entry in entries {
            guard let existing = store.entries.first(where: { $0.id == entry.id }) else { store.add(entry); continue }
            if existing != entry { store.update(entry) }
        }
        try checkSaved(store)
        return ControlResult(["imported": .array(outcomes.map { outcome in
            ["id": .string(outcome.id.uuidString), "term": .optional(entries.first { $0.id == outcome.id }?.term), "action": .string(outcome.action)]
        })])
    }

    private static func read(_ text: String) throws -> [DictionaryEntry] {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              let items = value.objectValue?["entries"]?.arrayValue else {
            throw ControlError.invalid("The file is not a dictionary exported by Glyvox.", next: "glyvox dictionary export")
        }
        if let found = value.objectValue?["kind"]?.stringValue, found != kind {
            throw ControlError.invalid("The file holds “\(found)”, not a dictionary.")
        }
        return try items.enumerated().map { index, item in
            guard let object = item.objectValue, let name = object["term"]?.stringValue else {
                throw ControlError.invalid("Entry \(index + 1) has no term.")
            }
            let term = try line(name, "term")
            return DictionaryEntry(term: term, aliases: try aliases(object["misheard"]?.stringsValue ?? [], for: term),
                                   caseSensitive: object["caseSensitive"]?.boolValue ?? false)
        }
    }

    // MARK: - Rules

    private static func find(_ query: String, in store: DictionaryStore) throws -> DictionaryEntry {
        if let exact = store.entries.first(where: { $0.term == query }) { return exact }
        return try ControlMatch.one(query, in: store.entries, kind: "dictionary entry", next: "glyvox dictionary list", id: \.id.uuidString,
                             names: { [$0.term] }, describe: describe)
    }

    private static func line(_ text: String, _ name: String) throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isNewline) else { throw ControlError.invalid("A \(name) is one line of text.") }
        return text
    }

    private static func aliases(_ values: [String], for term: String) throws -> [String] {
        var seen: Set<String> = [term]
        return try values.map { try line($0, "misheard spelling") }.filter { seen.insert($0).inserted }
    }

    /// An accent makes another word: año is not ano.
    private static func same(_ first: String, _ second: String) -> Bool { DictionaryStore.isSameSpelling(first, second) }

    private static func checkSaved(_ store: DictionaryStore) throws {
        guard store.persistenceError != nil else { return }
        throw ControlError(.internal, "The change is in use but could not be saved to disk. Check free space and folder access.",
                           next: "glyvox doctor --retry")
    }

    nonisolated private static func describe(_ entry: DictionaryEntry) -> JSONValue {
        ["id": .string(entry.id.uuidString), "term": .string(entry.term), "misheard": .strings(entry.aliases),
         "caseSensitive": .bool(entry.caseSensitive)]
    }
}
