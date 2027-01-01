import GlyvoxCore
import SwiftUI
import UniformTypeIdentifiers

/// Words from another app, pasted or from a file, and what becomes of each before anything is
/// added (AD-458).
struct VocabularyImportSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    let onAdd: (EditingDrafts.AddedList) -> Void
    /// The last list that was checked. Renders begin with one, since a picture does not wait for it.
    @State var checked: WordList.Checked?
    @State private var showsSkipped = false
    /// What goes on, only once it takes long enough to wonder why nothing happens.
    @State private var progress: String?

    private var drafts: EditingDrafts { container.navigation.drafts }
    private var list: WordList { drafts.wordList }
    private var preview: VocabularyImport? { checked?.plan }
    /// Only what is shown is added.
    private var canAdd: Bool { checked.map { $0.list == list && $0.plan.fits(container.dictionary.entries) && !$0.plan.added.isEmpty } ?? false }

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
            HStack(spacing: Theme.controlSpacing) {
                if let progress {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(progress).supportingText()
                }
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
                .disabled(!canAdd)
                .accessibilityIdentifier("vocabulary.import.add")
            }
        }
        .buttonStyle(SoftButtonStyle())
        .padding(Theme.pagePadding)
        .frame(width: 620)
        .background { PageSurface() }
        .allowsQuitting()
        .onDisappear { drafts.closeList() }
        .task(id: Request(list: list, entries: container.dictionary.entries, reading: drafts.listBeingRead)) { await update() }
    }

    // MARK: - The preview

    private struct Request: Equatable {
        let list: WordList
        let entries: [DictionaryEntry]
        let reading: UUID?
    }

    /// Follows the list and the vocabulary, once for a pause in typing instead of for every letter.
    /// Another change cancels this one.
    private func update() async {
        progress = nil
        // Its words come soon and need not wait for a check of the ones before.
        if drafts.listBeingRead != nil {
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            progress = String(localized: "Reading the file…")
            return
        }
        guard !list.isEmpty, !list.isJSON else { checked = nil; return }
        if checked != nil {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        let long = Task {
            try await Task.sleep(for: .seconds(1))
            // The list may be done just now.
            try Task.checkCancellation()
            progress = String(localized: "Checking the list…")
        }
        // Also at once when this one is cancelled, or it would speak for a list that is gone.
        let result = await withTaskCancellationHandler { await list.checked(against: container.dictionary.entries) } onCancel: { long.cancel() }
        long.cancel()
        guard !Task.isCancelled else { return }
        progress = nil
        checked = result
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
        guard let checked, let added = drafts.addList(checked, to: container.dictionary) else { return }
        onAdd(added)
        dismiss()
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText, .tabSeparatedText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let id = drafts.wordListID
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let file = panel.url else { return }
            Task { await drafts.openList(file, for: id) }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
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
        .accessibilityAddTraits(.isStaticText)
    }

    private var isSkipped: Bool { row.reason != nil }

    /// A line can be as long as the file, and two lines of it say which one it is.
    private func shown(_ text: String) -> String {
        text.count > VocabularyImport.maximumLength ? text.prefix(VocabularyImport.maximumLength) + "…" : text
    }

    private var reason: String? { row.reason?.text }
}

extension VocabularyImport.Reason {
    /// Why a word is left out, in Import Vocabulary and for a word picked in History.
    var text: String {
        switch self {
        case .header: String(localized: "Column name")
        case .incomplete: String(localized: "No correct spelling given")
        case .tooLong: String(localized: "Longer than \(VocabularyImport.maximumLength) characters")
        case .tooShort: String(localized: "One character is never replaced")
        case .known(let word): String(localized: "“\(word)” is already in Vocabulary.").withoutLoneStop
        case .repeated: String(localized: "Already in this list")
        case .preferred(let word): String(localized: "“\(word)” is a correct spelling and is never replaced")
        case .replaced(let word): String(localized: "Already replaced with “\(word)”")
        }
    }
}
