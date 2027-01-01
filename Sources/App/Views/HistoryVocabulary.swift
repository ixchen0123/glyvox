import GlyvoxCore
import SwiftUI

/// A misheard word goes from a dictation in History straight into Vocabulary (AD-461).
enum VocabularyWord {
    /// In UTF-16 units. More than this is no word, and a long transcript is not read to find that out.
    static let maximumSelection = 1_000

    /// Marks that come along when a word is selected. Those inside it stay, and so do the signs of C# and .NET.
    private static let marks = CharacterSet(charactersIn: ",;:!?\"“”‘’「」『』《》〈〉()（）[]【】，、。；：！？…—·").union(.whitespaces)

    /// The selected word, or nil when the selection is none.
    static func picked(from selection: String) -> String? {
        var word = selection.trimmingCharacters(in: marks)
        // The end of a sentence, but not the beginning of .NET.
        while word.hasSuffix(".") { word = String(word.dropLast()).trimmingCharacters(in: marks) }
        guard !word.isEmpty, word.count <= VocabularyImport.maximumLength, !word.contains(where: \.isNewline) else { return nil }
        return word
    }
}

/// What was misheard, what to write instead, and what will come of it. Return adds it.
struct HistoryVocabularyForm: View {
    @Environment(AppContainer.self) private var container
    @Bindable var draft: CorrectionDraft
    let close: () -> Void
    let onAdd: () -> Void
    @FocusState private var focus: Field?
    private enum Field { case heard, word }

    private var drafts: EditingDrafts { container.navigation.drafts }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.controlSpacing) {
            Text("Add to Vocabulary").appFont(.body, weight: .semibold).accessibilityAddTraits(.isHeader)
            HStack(spacing: Theme.sectionTitleSpacing) {
                TextField("Word or misheard phrase", text: $draft.heard)
                    .accessibilityLabel("Word or misheard phrase")
                    .accessibilityIdentifier("history.vocabulary.heard")
                    .focused($focus, equals: .heard)
                    .softField(focused: focus == .heard)
                    .onSubmit(add)
                Image(systemName: "arrow.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Replace with…", text: $draft.word)
                    .accessibilityLabel("Replace with")
                    .accessibilityIdentifier("history.vocabulary.word")
                    .focused($focus, equals: .word)
                    .softField(focused: focus == .word)
                    .onSubmit(add)
            }
            // Keeps its line while it is empty, so the buttons stay where they are.
            Text(draft.explanation ?? " ").supportingText().accessibilityHidden(true, isEnabled: draft.explanation == nil)
            HStack(spacing: Theme.controlSpacing) {
                Spacer()
                Button("Cancel") {
                    drafts.discardCorrection()
                    close()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(SoftButtonStyle())
                Button("Add", action: add)
                    .primaryButtonStyle()
                    .disabled(draft.line == nil)
                    .accessibilityIdentifier("history.vocabulary.add")
            }
        }
        .padding(Theme.cardPadding)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            // The popover starts in its first field, where the picked word already is.
            await Task.yield()
            focus = draft.heard.isEmpty ? .heard : .word
        }
        .task(id: Request(line: draft.line, entries: container.dictionary.entries)) { await draft.check(against: container.dictionary.entries) }
    }

    private struct Request: Equatable {
        let line: VocabularyList.Line?
        let entries: [DictionaryEntry]
    }

    private func add() {
        Task {
            let added = await drafts.addCorrection(draft, to: container.dictionary)
            // What happens from now on, or why nothing was added.
            if let explanation = draft.explanation { AccessibilityNotification.Announcement(explanation).post() }
            if added { onAdd() }
        }
    }
}
