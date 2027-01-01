import GlyvoxCore
import SwiftUI
import UniformTypeIdentifiers

/// Words from another app, pasted or from a file, and what becomes of each before anything is
/// added (AD-458).
struct VocabularyImportSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    let onAdd: (EditingDrafts.AddedList) -> Void
    /// Renders begin with one, since a picture does not wait for it.
    @State var preview: VocabularyImport?
    @State private var showsSkipped = false
    @State private var isAdding = false

    private var drafts: EditingDrafts { container.navigation.drafts }
    private var list: WordList { drafts.wordList }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Import Vocabulary").appFont(.sheetTitle).accessibilityAddTraits(.isHeader)
                Text("Put one word on each line. To replace what is misheard, write “misheard → correct”.").supportingText()
            }
            VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
                // As tall before anything is pasted as after, so only the preview makes the sheet longer.
                ProfileTextEditor(title: String(localized: "Words to import"), text: Binding { list.text } set: { drafts.typeList($0) },
                                  height: 128, showsTitle: false, placeholder: String(localized: "Paste a list here"))
                    .accessibilityIdentifier("vocabulary.import.list")
                HStack(spacing: Theme.controlSpacing) {
                    Button("Choose File…", action: chooseFile).fixedSize()
                    Text(list.fileName ?? String(localized: "Text file or CSV")).supportingText().lineLimit(1).truncationMode(.middle)
                }
                if let notice { Text(notice).supportingText().textSelection(.enabled) }
            }
            if let preview, !preview.added.isEmpty || !preview.skipped.isEmpty { results(preview) }
            HStack {
                Spacer()
                Button("Cancel") {
                    drafts.discardList()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(action: add) {
                    if let count = preview?.added.count, count > 0 { Text("Add \(count) Words") } else { Text("Add") }
                }
                .keyboardShortcut(.defaultAction)
                .primaryButtonStyle()
                .disabled(isAdding || preview?.added.isEmpty != false)
                .accessibilityIdentifier("vocabulary.import.add")
            }
        }
        .buttonStyle(SoftButtonStyle())
        .padding(Theme.pagePadding)
        .frame(width: 620)
        .background { PageSurface() }
        .allowsQuitting()
        .task(id: Request(list: list, entries: container.dictionary.entries)) { await update() }
    }

    // MARK: - The preview

    private struct Request: Equatable {
        let list: WordList
        let entries: [DictionaryEntry]
    }

    /// Follows the list and the vocabulary, once for a pause in typing instead of for every letter.
    private func update() async {
        guard !list.isEmpty, !list.isJSON else { preview = nil; return }
        if preview != nil {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        let plan = await list.plan(into: container.dictionary.entries)
        guard !Task.isCancelled else { return }
        preview = plan
    }

    private var notice: String? {
        if let problem = drafts.wordListProblem { return problem }
        if list.isJSON { return String(localized: "This is not a list of words. Use one word on each line, or a CSV file.") }
        return preview.map { $0.added.isEmpty && $0.skipped.isEmpty } == true ? String(localized: "No words found.") : nil
    }

    @ViewBuilder
    private func results(_ preview: VocabularyImport) -> some View {
        let isSkipped = preview.added.isEmpty || showsSkipped && !preview.skipped.isEmpty
        let rows = isSkipped ? preview.skipped : preview.added
        let titles = [(false, String(localized: "\(preview.added.count) to add")), (true, String(localized: "\(preview.skipped.count) skipped"))]
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            if preview.added.isEmpty || preview.skipped.isEmpty {
                Text(titles[isSkipped ? 1 : 0].1).appFont(.detail, weight: .semibold).frame(height: SoftControl.height)
            } else {
                SoftSegmentedPicker("Words to import", selection: $showsSkipped, options: titles)
            }
            let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
            List(rows) { row in
                VStack(spacing: 0) {
                    if row.id != rows.first?.id { RowDivider() }
                    VocabularyImportRow(row: row)
                }
                .modelTableRow()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(0, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, 1)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: 192)
            .clipShape(shape)
            .background { SoftRaisedSurface(shape: shape, elevation: .card) }
            // The other list begins at its top.
            .id(isSkipped)
            .accessibilityIdentifier("vocabulary.import.rows")
        }
    }

    // MARK: - Actions

    private func add() {
        isAdding = true
        Task {
            defer { isAdding = false }
            guard let added = await drafts.addList(to: container.dictionary) else { return }
            onAdd(added)
            dismiss()
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText, .tabSeparatedText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let file = panel.url else { return }
            Task { await drafts.openList(file) }
        }
    }
}

private struct VocabularyImportRow: View {
    let row: VocabularyImport.Row

    var body: some View {
        HStack(spacing: Theme.controlSpacing) {
            if !row.heard.isEmpty {
                Text(shown(row.heard)).frame(maxWidth: isSkipped ? 130 : .infinity, alignment: .leading)
                Image(systemName: "arrow.forward")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            Text(shown(row.word)).appFont(.body, weight: .medium).frame(maxWidth: .infinity, alignment: .leading)
            if let reason { Text(reason).supportingText().multilineTextAlignment(.trailing) }
        }
        .appFont(.body)
        .foregroundStyle(isSkipped ? .secondary : .primary)
        .lineLimit(2)
        .padding(.horizontal, Theme.cardPadding)
        .padding(.vertical, 11)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([row.heard.isEmpty ? shown(row.word) : "\(shown(row.heard)) → \(shown(row.word))", reason].compactMap(\.self).joined(separator: ", "))
    }

    private var isSkipped: Bool { row.reason != nil }

    /// A line can be as long as the file, and two lines of it say which one it is.
    private func shown(_ text: String) -> String {
        text.count > VocabularyImport.maximumLength ? text.prefix(VocabularyImport.maximumLength) + "…" : text
    }

    private var reason: String? {
        switch row.reason {
        case nil: nil
        case .header: String(localized: "Column name")
        case .incomplete: String(localized: "No correct spelling given")
        case .tooLong: String(localized: "Longer than \(VocabularyImport.maximumLength) characters")
        case .tooShort: String(localized: "One character is never replaced")
        case .known(let word): String(localized: "“\(word)” is already in Vocabulary.").withoutLoneStop
        case .repeated: String(localized: "Already in this list")
        case .preferred(let word): String(localized: "“\(word)” is a correct spelling in Vocabulary")
        case .replaced(let word): String(localized: "Already replaced with “\(word)”")
        }
    }
}
