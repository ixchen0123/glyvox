import GlyvoxCore
import SwiftUI

/// Chooses the profile dictation uses. Profiles are shared with the Mac app's
/// model: built-ins keep their stable IDs and their localized names.
struct ProfilesView: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(AppSettings.self) private var settings
    @Environment(MobileDictation.self) private var dictation

    var body: some View {
        SoftPage {
            if settings.llm.kind == .none {
                SoftCard {
                    AdaptiveRow {
                        SettingLabel(title: "Refinement is off", detail: "Every profile keeps your exact words.")
                    } trailing: {
                        NavigationLink("Set Up Refinement") { RefinementSettingsView() }
                            .buttonStyle(.softCompact)
                    }
                }
            }
            if profiles.unreadableOriginal {
                SoftCard { StorageNotice(message: PhoneFailure.profilesUnreadable.text(keepsRecording: dictation.kept != nil)) }
            } else if let error = profiles.persistenceError {
                SoftCard { StorageNotice(message: error, retry: profiles.retrySave) }
            }
            if let notice = profiles.setAsideNotice {
                SoftCard { StorageNotice(message: notice, action: "OK", retry: profiles.dismissSetAsideNotice) }
            }
            SoftSection(title: "Profile") {
                ForEach(Array(profiles.profiles.enumerated()), id: \.element.id) { index, profile in
                    if index > 0 { RowDivider() }
                    Button {
                        profiles.setActive(profile.id)
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.displayName)
                                    .foregroundStyle(.primary)
                                Text(profile.usesLLM ? String(localized: "Refines the transcript") : String(localized: "Keeps your exact words"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if profiles.activeProfileID == profile.id {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: MobileTheme.touchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(profiles.activeProfileID == profile.id ? .isSelected : [])
                }
            }
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Preferred spellings and the misheard forms to replace. The dictionary is
/// applied last, after refinement, as on the Mac.
struct VocabularyView: View {
    @Environment(DictionaryStore.self) private var dictionary
    @Environment(MobileDictation.self) private var dictation
    @State private var editing: DictionaryEntry?
    @State private var adding = false

    var body: some View {
        List {
            if dictionary.unreadableOriginal {
                Section { StorageNotice(message: PhoneFailure.vocabularyUnreadable.text(keepsRecording: dictation.kept != nil)) }
            } else if let error = dictionary.persistenceError {
                Section { StorageNotice(message: error, retry: dictionary.retrySave) }
            }
            if let notice = dictionary.setAsideNotice {
                Section { StorageNotice(message: notice, action: "OK", retry: dictionary.dismissSetAsideNotice) }
            }
            Section {
                ForEach(dictionary.entries) { entry in
                    Button { editing = entry } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.term).foregroundStyle(.primary)
                            if !entry.aliases.isEmpty {
                                Text(entry.aliases.joined(separator: ", "))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    for index in offsets { dictionary.remove(id: dictionary.entries[index].id) }
                }
            } footer: {
                Text("Names and terms Glyvox should always spell your way.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(MobileTheme.background.ignoresSafeArea())
        .overlay {
            if dictionary.entries.isEmpty {
                ContentUnavailableView("No Terms", systemImage: "character.book.closed",
                                       description: Text("Add names and terms Glyvox should always spell your way."))
            }
        }
        .navigationTitle("Vocabulary")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { adding = true } label: { Label("Add Term", systemImage: "plus") }
        }
        #if DEBUG
        .onAppear {
            guard DebugLaunch.screen == "vocabulary-exists" else { return }
            dictionary.add(spelling: "Glyvox", misheardAs: ["gly vox"])
            adding = true
        }
        #endif
        .sheet(isPresented: $adding) {
            TermEditor(entry: nil) { dictionary.add(spelling: $0, misheardAs: $1) }
        }
        .sheet(item: $editing) { entry in
            TermEditor(entry: entry) { dictionary.edit(id: entry.id, spelling: $0, misheardAs: $1) }
        }
    }
}

/// What could not be saved or read, with the one thing to do about it.
private struct StorageNotice: View {
    let message: String
    var action: LocalizedStringKey = "Retry Saving"
    /// Nil when nothing on this page can change it.
    var retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(.footnote).foregroundStyle(.secondary)
            if let retry { Button(action, action: retry).frame(minHeight: MobileTheme.touchTarget) }
        }
    }
}

private struct TermEditor: View {
    let entry: DictionaryEntry?
    /// The spelling and the misheard forms.
    let save: (String, [String]) -> DictionaryStore.Outcome

    @Environment(\.dismiss) private var dismiss
    @State private var term = ""
    @State private var aliases = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Spelling", text: $term, prompt: Text("e.g. \(Self.exampleTerm)"))
                        .autocorrectionDisabled()
                } header: {
                    Text("Spelling")
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(.primary)
                    } else {
                        Text("How the word should appear.")
                    }
                }
                Section {
                    // Grows with the list, and a pasted list keeps its line breaks.
                    TextField("Misheard as", text: $aliases, prompt: Text("e.g. \(Self.exampleMisheard)"), axis: .vertical)
                        .autocorrectionDisabled()
                } header: {
                    Text("Misheard as")
                } footer: {
                    Text("Optional. Separate several with commas.")
                }
            }
            .navigationTitle(entry == nil ? "Add Term" : "Edit Term")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: finish)
                        .disabled(term.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .onChange(of: term) { problem = nil }
        // Swiping the sheet away would lose what was typed without a word; Cancel says so.
        .interactiveDismissDisabled(term != savedTerm || aliases != savedAliases)
        .onAppear {
            term = savedTerm
            aliases = savedAliases
        }
        #if DEBUG
        .task {
            guard DebugLaunch.screen == "vocabulary-exists" else { return }
            term = "glyvox"
            await Task.yield()
            finish()
        }
        #endif
    }

    private static let exampleTerm = "GitHub"
    private static let exampleMisheard = "get hub, git hop"

    private var savedTerm: String { entry?.term ?? "" }
    private var savedAliases: String { entry?.aliases.joined(separator: ", ") ?? "" }

    /// A refused term stays in the field with the reason.
    private func finish() {
        if case .exists(let other) = save(term, DictionaryStore.misheardForms(in: aliases)) {
            problem = String(localized: "“\(other)” is already in Vocabulary.")
        } else {
            dismiss()
        }
    }
}
