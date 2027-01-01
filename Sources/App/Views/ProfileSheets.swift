import GlyvoxCore
import SwiftUI

struct BaseSystemPromptEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss

    private var store: ProfileStore { container.profiles }
    private var drafts: EditingDrafts { container.navigation.drafts }
    private var draft: Binding<String> {
        Binding(get: { drafts.text(.base, in: store) }, set: { drafts.type($0, for: .base, in: store) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
            Text("Base system prompt").appFont(.sheetTitle)
            Text("Shared across AI profiles; profile instructions are added automatically.")
                .supportingText()
            ProfileTextEditor(title: String(localized: "Base system prompt"), text: draft, height: 320, showsTitle: false)
            if drafts.changedElsewhere(.base, in: store) {
                ChangedElsewhereNotice(name: String(localized: "Base system prompt")) { drafts.discard(.base) }
            }
            HStack {
                Button("Restore Default") { draft.wrappedValue = PromptBuilder.defaultBaseRules }
                    .disabled(draft.wrappedValue == PromptBuilder.defaultBaseRules)
                Spacer()
                Button("Cancel") {
                    drafts.discard(.base)
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    drafts.saveBase(to: store)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .primaryButtonStyle()
                .disabled(!drafts.canSaveBase(to: store))
            }
            .buttonStyle(SoftButtonStyle())
        }
        .padding(Theme.pagePadding)
        .frame(width: 620)
        .background { PageSurface() }
        .allowsQuitting()
    }
}

/// Another window or the `glyvox` command saved a different text meanwhile.
private struct ChangedElsewhereNotice: View {
    let name: String
    let load: () -> Void

    var body: some View {
        NoticeRow("The saved version of “\(name)” changed while you were editing. Saving replaces it.") {
            Button("Load Saved Version", action: load)
        }
    }
}

/// The writing notes the prompt adds after the base rules for each language the
/// user speaks (AD-164): edit, empty to send none, or restore one language's default.
struct LanguageNotesEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var selection = "en"

    private var store: ProfileStore { container.profiles }
    private var drafts: EditingDrafts { container.navigation.drafts }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
            Text("Language notes").appFont(.sheetTitle)
            Text("Added after the base system prompt for the languages you speak. Leave a note empty to send none.")
                .supportingText()
            HStack(spacing: Theme.sectionTitleSpacing) {
                SoftPicker("Language", selection: $selection,
                           width: SoftPickerWidth.fitting(noteIDs.map(choiceLabel), minimum: 180, maximum: 300)) {
                    ForEach(noteIDs, id: \.self) { id in
                        Text(verbatim: choiceLabel(id)).tag(id)
                    }
                }
                .accessibilityIdentifier("languageNotes.language")
                Text(inUse.contains(selection)
                     ? LocalizedStringResource("Used for your speech language")
                     : LocalizedStringResource("Not used for your speech language"))
                    .supportingText()
                Spacer(minLength: 0)
            }
            ProfileTextEditor(title: String(localized: "Language note"), text: draft, height: 300, showsTitle: false,
                              placeholder: String(localized: "No note is sent for this language."))
                .accessibilityIdentifier("languageNotes.editor")
            if let changed = drafts.noteChangedElsewhere(shown: selection, in: store) {
                ChangedElsewhereNotice(name: name(changed)) { drafts.discard(.note(changed)) }
            }
            HStack {
                Button("Restore Default") { draft.wrappedValue = PromptBuilder.defaultLanguageNote(selection) ?? "" }
                    .disabled(draft.wrappedValue == PromptBuilder.defaultLanguageNote(selection))
                Spacer()
                Button("Cancel") {
                    drafts.discardNotes()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    drafts.saveNotes(to: store)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .primaryButtonStyle()
                .disabled(!drafts.editsNotes(in: store))
            }
            .buttonStyle(SoftButtonStyle())
        }
        .padding(Theme.pagePadding)
        .frame(width: 620)
        .background { PageSurface() }
        .allowsQuitting()
        .onAppear {
            // Unsaved text opens first when the editor comes back.
            selection = noteIDs.first { drafts.isEdited(.note($0), in: store) } ?? inUse.first ?? "en"
        }
    }

    private var draft: Binding<String> {
        Binding(get: { drafts.text(.note(selection), in: store) }, set: { drafts.type($0, for: .note(selection), in: store) })
    }

    /// Notes the next dictation adds, in the order the prompt adds them.
    private var inUse: [String] {
        var ids: [String] = []
        for language in container.speechConfig.refinementLanguages() {
            if let id = PromptBuilder.languageNoteID(for: language), !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    /// Notes in use first, then every other language by name.
    private var noteIDs: [String] {
        inUse + PromptBuilder.languageNoteIDs.filter { !inUse.contains($0) }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }

    /// The Chinese note covers Mandarin and Cantonese, so it is named for the language.
    private func name(_ id: String) -> String {
        id == "zh" ? String(localized: "Chinese", comment: "Language notes: the note for Mandarin and Cantonese") : SpeechLanguagePolicy.languageLabel(id)
    }

    private func choiceLabel(_ id: String) -> String {
        let text = drafts.text(.note(id), in: store).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return String(localized: "\(name(id)) (off)", comment: "Language notes: a language whose note was emptied") }
        if text != PromptBuilder.defaultLanguageNote(id) {
            return String(localized: "\(name(id)) (edited)", comment: "Language notes: a language whose note differs from the default")
        }
        return name(id)
    }
}

struct ProfilePromptPreview: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    let profile: RefinementProfile

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
            Text("Prompt for \(profile.displayName)").appFont(.title)
            ScrollView {
                Text(prompt)
                    .appFont(.detail, design: .monospaced)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(SoftButtonStyle())
            }
        }
        .padding(Theme.pagePadding)
        .frame(width: 620, height: 500)
        .background { PageSurface() }
        .allowsQuitting()
    }

    private var prompt: String {
        PromptBuilder.systemPrompt(for: PromptVocabulary.preview(RefineRequest(
            transcript: "<transcription>", profile: profile,
            baseRules: container.profiles.baseRules, context: .empty, family: .general,
            dictionary: container.dictionary.entries,
            chineseScript: container.settings.asr.effectiveChineseScript,
            speechLanguages: container.settings.asr.refinementLanguages(),
            languageNoteOverrides: container.profiles.languageNotes
        ), by: container.settings.llm.kind))
    }
}
