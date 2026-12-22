import GlyvoxCore
import SwiftUI

struct BaseSystemPromptEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionSpacing) {
            Text("Base system prompt").appFont(.sheetTitle)
            Text("Shared across AI profiles; profile instructions are added automatically.")
                .supportingText()
            ProfileTextEditor(title: String(localized: "Base system prompt"), text: $draft, height: 320, showsTitle: false)
            HStack {
                Button("Restore Defaults") { draft = PromptBuilder.defaultBaseRules }
                    .disabled(draft == PromptBuilder.defaultBaseRules)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    container.profiles.setBaseRules(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .primaryButtonStyle()
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .buttonStyle(SoftButtonStyle())
        }
        .padding(Theme.pagePadding)
        .frame(width: 620)
        .background { PageSurface() }
        .onAppear { draft = container.profiles.baseRules }
    }
}

/// The writing notes the prompt adds after the base rules for each language the
/// user speaks (AD-164): edit, empty to send none, or restore one language's default.
struct LanguageNotesEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [String: String] = [:]
    @State private var selection = "en"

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
            HStack {
                Button("Restore Default") { drafts[selection] = PromptBuilder.defaultLanguageNote(selection) ?? "" }
                    .disabled(drafts[selection] == PromptBuilder.defaultLanguageNote(selection))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    container.profiles.setLanguageNotes(drafts)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .primaryButtonStyle()
                .disabled(!hasChanges)
            }
            .buttonStyle(SoftButtonStyle())
        }
        .padding(Theme.pagePadding)
        .frame(width: 620)
        .background { PageSurface() }
        .onAppear {
            drafts = Dictionary(uniqueKeysWithValues: PromptBuilder.languageNoteIDs.map { ($0, container.profiles.languageNote($0)) })
            selection = inUse.first ?? "en"
        }
    }

    private var draft: Binding<String> {
        Binding(get: { drafts[selection] ?? "" }, set: { drafts[selection] = $0 })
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

    private var hasChanges: Bool {
        PromptBuilder.languageNoteIDs.contains { id in
            (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) != container.profiles.languageNote(id)
        }
    }

    /// The Chinese note covers Mandarin and Cantonese, so it is named for the language.
    private func name(_ id: String) -> String {
        id == "zh" ? String(localized: "Chinese", comment: "Language notes: the note for Mandarin and Cantonese") : SpeechLanguagePolicy.languageLabel(id)
    }

    private func choiceLabel(_ id: String) -> String {
        let text = drafts[id].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if text == "" { return String(localized: "\(name(id)) (off)", comment: "Language notes: a language whose note was emptied") }
        if let text, text != PromptBuilder.defaultLanguageNote(id) {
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
    }

    private var prompt: String {
        PromptBuilder.systemPrompt(for: RefineRequest(
            transcript: "<transcription>", profile: profile,
            baseRules: container.profiles.baseRules, context: .empty, family: .general,
            dictionary: container.dictionary.entries,
            chineseScript: container.settings.asr.effectiveChineseScript,
            speechLanguages: container.settings.asr.refinementLanguages(),
            languageNoteOverrides: container.profiles.languageNotes
        ))
    }
}
