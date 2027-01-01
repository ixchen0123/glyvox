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
        let list = WordList(text: try context.arguments.required("file"), isCSV: context.arguments.bool("csv") ?? false)
        guard list.isJSON else { return try await importList(list, policy, into: store, context) }
        let incoming = try read(list.text)
        // The whole file is checked before the dictionary changes.
        var entries = store.entries
        var outcomes: [(id: UUID, action: String)] = []
        // Older versions could save one spelling twice; the first entry counts.
        var places = Dictionary(entries.indices.map { (DictionaryStore.spellingKey(entries[$0].term), $0) }) { first, _ in first }
        for item in incoming {
            let key = DictionaryStore.spellingKey(item.term)
            guard let index = places[key] else {
                var item = item
                item.imported = true
                places[key] = entries.count
                entries.append(item)
                outcomes.append((item.id, "created"))
                continue
            }
            switch policy {
            case "error": throw alreadyThere(item.term)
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
        if let reason = store.replaceAll(with: entries) { throw notImported(reason) }
        let terms = Dictionary(entries.map { ($0.id, $0.term) }) { first, _ in first }
        return ControlResult(["imported": .array(outcomes.map { outcome in
            describe(id: outcome.id, term: terms[outcome.id], action: outcome.action,
                     reason: outcome.action == "skipped" ? "known" : nil)
        })])
    }

    /// Words from another app, read and judged as the Import window does (AD-458).
    private static func importList(_ list: WordList, _ policy: String, into store: DictionaryStore,
                                   _ context: ControlContext) async throws -> ControlResult {
        let existing: VocabularyImport.Existing = switch policy {
        case "skip", "error": .skip
        case "replace": .replace
        default: .merge
        }
        while let plan = await list.checked(against: store.entries, existing: existing)?.plan {
            try Task.checkCancellation()
            guard !plan.rows.isEmpty else { throw ControlError.invalid("The file holds no words.") }
            if policy == "error" {
                for row in plan.skipped { if case .known(let term) = row.reason { throw alreadyThere(term) } }
            }
            try context.checkDataIsOpen()
            switch store.add(plan) {
            case .outdated: continue
            case .notSaved(let reason): throw notImported(reason)
            case .added:
                return ControlResult(["imported": .array(plan.rows.map { row in
                    describe(id: row.entryID, term: row.word, action: row.change?.rawValue ?? "skipped",
                             misheard: row.heard.isEmpty ? nil : row.heard, reason: row.reason.map(code))
                })])
            }
        }
        throw CancellationError()
    }

    private static func describe(id: UUID?, term: String?, action: String, misheard: String? = nil, reason: String? = nil) -> JSONValue {
        var row: [String: JSONValue] = ["id": .optional(id?.uuidString), "term": .optional(term), "action": .string(action)]
        if let misheard { row["misheard"] = .string(misheard) }
        if let reason { row["reason"] = .string(reason) }
        return .object(row)
    }

    private static func code(_ reason: VocabularyImport.Reason) -> String {
        switch reason {
        case .header: "column_name"
        case .incomplete: "incomplete"
        case .tooLong: "too_long"
        case .tooShort: "too_short"
        case .known: "known"
        case .repeated: "repeated"
        case .preferred: "preferred_spelling"
        case .replaced: "already_replaced"
        }
    }

    private static func alreadyThere(_ term: String) -> ControlError {
        .invalid("“\(term)” is already in the dictionary. Nothing was imported.", next: "--on-conflict merge")
    }

    private static func notImported(_ reason: String) -> ControlError {
        ControlError(.internal, "Nothing was imported, because the dictionary could not be saved. \(reason)", next: "glyvox doctor")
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
