import GlyvoxCore
import SwiftUI

/// One input row: a word (or a misheard phrase) and, optionally, what to replace
/// it with. The list reads like "super whisper → Superwhisper".
struct VocabularyPage: View {
    @Environment(AppContainer.self) private var container
    @State private var removal: DictionaryStore.Removal?
    @State private var query = ""
    @FocusState private var focusWord: Bool

    var body: some View {
        PageScaffold(.vocabulary) {
            if let error = container.dictionary.persistenceError {
                SavedFileNotice(message: error, needsReload: container.dictionary.unreadableOriginal) {
                    container.dictionary.retrySave()
                } reload: { replacing in
                    let result = container.dictionary.reload(replacingChanges: replacing)
                    // Undo belongs to the words that were just replaced.
                    if result == .done { removal = nil }
                    return result
                }
            }
            if let notice = container.dictionary.setAsideNotice {
                SetAsideNotice(message: notice) { container.dictionary.dismissSetAsideNotice() }
            }
            if let removal {
                HStack {
                    Text("Vocabulary removed").appFont(.control, weight: .regular).foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") { container.dictionary.undo(removal); self.removal = nil }.buttonStyle(SoftButtonStyle())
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

            if container.dictionary.entries.isEmpty {
                EmptyNote("Add preferred spellings or replace misheard words.")
            } else if rows.isEmpty {
                EmptyNote("No matches.")
            } else {
                Card(padding: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { RowDivider() }
                        VocabularyLine(row: row) {
                            removal = if let alias = row.alias { container.dictionary.removeAlias(alias, from: row.entryID) }
                            else { container.dictionary.remove(id: row.entryID) }
                        }
                    }
                }
            }
        } accessory: {
            SearchField(text: $query, placeholder: "Search vocabulary")
        }
        .onAppear { focusWord = true }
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
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return out }
        return out.filter { $0.term.lowercased().contains(q) || ($0.alias?.lowercased().contains(q) ?? false) }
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

private struct VocabularyLine: View {
    let row: VocabularyPage.Row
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
