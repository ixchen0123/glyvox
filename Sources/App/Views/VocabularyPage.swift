import GlyvoxCore
import SwiftUI

/// One input row: a word (or a misheard phrase) and, optionally, what to replace
/// it with. The list reads like "super whisper → Superwhisper".
struct VocabularyPage: View {
    @Environment(AppContainer.self) private var container
    @State private var undo: Undo?
    @State private var query = ""
    @State private var isImporting = false
    @FocusState private var focusWord: Bool

    /// The last change that can be taken back.
    private enum Undo {
        case removal(DictionaryStore.Removal)
        case list(EditingDrafts.AddedList)
    }

    var body: some View {
        PageScaffold(.vocabulary) {
            if let error = container.dictionary.persistenceError {
                SavedFileNotice(message: error, needsReload: container.dictionary.unreadableOriginal) {
                    container.dictionary.retrySave()
                } reload: { replacing in
                    let result = container.dictionary.reload(replacingChanges: replacing)
                    // Undo belongs to the words that were just replaced.
                    if result == .done { undo = nil }
                    return result
                }
            }
            if let notice = container.dictionary.setAsideNotice {
                SetAsideNotice(message: notice) { container.dictionary.dismissSetAsideNotice() }
            }
            if let undo {
                HStack {
                    Text(summary(undo)).appFont(.control, weight: .regular).foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") { takeBack(undo) }.buttonStyle(SoftButtonStyle())
                }
            }
            @Bindable var drafts = drafts
            Card {
                VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
                    HStack(spacing: 10) {
                        TextField("Word or misheard phrase", text: $drafts.word)
                            .accessibilityLabel("Word or misheard phrase")
                            .focused($focusWord)
                            .softField(focused: focusWord)
                            .onSubmit(add)
                        TextField("Replace with…", text: $drafts.replacement)
                            .accessibilityLabel("Replace with")
                            .softField()
                            .fieldWidth(220, yielding: 44)
                            .onSubmit(add)
                        Button("Add", action: add)
                            .buttonStyle(SoftButtonStyle())
                            .disabled(drafts.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help("Add (Return)")
                    }
                    if let problem = drafts.wordProblem {
                        Text(problem).supportingText()
                    } else if !drafts.replacement.isEmpty, DictionaryPostProcessor.isTooShort(drafts.word) {
                        Text("One Chinese, Japanese or Korean character is never replaced").supportingText()
                    }
                }
            }

            VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
                VocabularyLimitNote()
                VocabularyEntries(query: query) { undo = $0.map(Undo.removal) }.equatable()
            }
        } accessory: {
            HStack(spacing: Theme.sectionTitleSpacing) {
                Button("Import…") { isImporting = true }
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityLabel("Import Vocabulary")
                    .accessibilityIdentifier("vocabulary.import")
                SearchField(text: $query, placeholder: "Search vocabulary")
            }
        }
        .onAppear {
            focusWord = true
            // A list that is not added yet opens again with the page.
            isImporting = !drafts.wordList.isEmpty
        }
        .onChange(of: drafts.word) { if drafts.moveLinesToList() { isImporting = true } }
        .sheet(isPresented: $isImporting) { VocabularyImportSheet(onAdd: { undo = .list($0) }) }
    }

    private func summary(_ undo: Undo) -> String {
        switch undo {
        case .removal: String(localized: "Vocabulary removed")
        case .list(let list):
            [String(localized: "Added \(list.added) words"), list.skipped > 0 ? String(localized: "\(list.skipped) skipped") : nil]
                .compactMap(\.self).joined(separator: " · ")
        }
    }

    private func takeBack(_ undo: Undo) {
        switch undo {
        case .removal(let removal): container.dictionary.undo(removal)
        case .list(let list): container.dictionary.undo(list.addition)
        }
        self.undo = nil
    }

    private var drafts: EditingDrafts { container.navigation.drafts }

    private func add() {
        drafts.addWord(to: container.dictionary)
        // Return ends editing while the focus state still says focused, so ask for it again.
        focusWord = false
        Task {
            await Task.yield()
            focusWord = true
        }
    }
}

/// Says so when a refinement request cannot name every word (AD-466). Apart from the page, as the entries are.
private struct VocabularyLimitNote: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        if let limit = PromptVocabulary.exceededLimit(container.dictionary.entries, for: container.settings.llm.kind) {
            Text("Each refinement uses up to \(limit) words, the ones that sound closest to what you said. Replacements always apply.")
                .supportingText()
                .padding(.leading, Theme.sectionTitleLeadingInset)
        }
    }
}

/// Apart from the page, so that typing a word does not go through thousands of others.
private struct VocabularyEntries: View, Equatable {
    @Environment(AppContainer.self) private var container
    let query: String
    let onRemove: (DictionaryStore.Removal?) -> Void

    nonisolated static func == (first: Self, second: Self) -> Bool { first.query == second.query }

    var body: some View {
        let rows = rows
        if container.dictionary.entries.isEmpty {
            EmptyNote("Add preferred spellings or replace misheard words.")
        } else if rows.isEmpty {
            EmptyNote("No matches.")
        } else {
            Card(padding: 0) {
                // An imported list can hold thousands.
                if rows.count > 200 { LazyVStack(spacing: 0) { lines(rows) } } else { lines(rows) }
            }
        }
    }

    private func lines(_ rows: [Row]) -> some View {
        ForEach(rows) { row in
            VStack(spacing: 0) {
                if row.id != rows.first?.id { RowDivider() }
                VocabularyLine(row: row) {
                    onRemove(row.alias.map { container.dictionary.removeAlias($0, from: row.entryID) } ?? container.dictionary.remove(id: row.entryID))
                }
            }
        }
    }

    struct Row: Identifiable {
        let id: String
        let entryID: UUID
        let alias: String?
        let term: String
        let caseSensitive: Bool
    }

    private var rows: [Row] {
        var out: [Row] = []
        for e in container.dictionary.entries {
            if e.aliases.isEmpty {
                out.append(Row(id: e.id.uuidString, entryID: e.id, alias: nil, term: e.term, caseSensitive: e.caseSensitive))
            } else {
                for a in e.aliases {
                    out.append(Row(id: e.id.uuidString + "|" + a, entryID: e.id, alias: a, term: e.term, caseSensitive: e.caseSensitive))
                }
            }
        }
        guard let search = TextSearch(query) else { return out }
        return out.filter { search.matches($0.term) || $0.alias.map(search.matches) == true }
    }
}

private struct VocabularyLine: View {
    let row: VocabularyEntries.Row
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            if let alias = row.alias {
                Text(alias).appFont(.heading, weight: .regular).frame(width: 220, alignment: .leading)
                Image(systemName: "arrow.forward")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                Text(row.term).appFont(.heading, weight: .medium)
            } else {
                Text(row.term).appFont(.heading, weight: .medium)
            }
            Spacer()
            Button(action: onDelete) { Image(systemName: "trash").font(.system(size: 13)) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Remove")
                .accessibilityLabel("Remove \(row.alias.map { "\($0) → " } ?? "")\(row.term)")
        }
        .padding(Theme.cardPadding)
        .background(hovering ? Color.primary.opacity(0.03) : .clear)
        .onHover { hovering = $0 }
        .contextMenu { Button("Remove", role: .destructive, action: onDelete) }
    }
}
