import GlyvoxCore
import SwiftUI

struct ProfilesPage: View {
    @Environment(AppContainer.self) private var container
    @State private var selection: UUID?
    @State private var nameFocusRequest: UUID?
    @State private var presentedSheet: ProfileSheet?
    @State private var confirmation: ProfileConfirmation?
    @State private var editWarning: ProfileSheet?

    init(selection: UUID? = nil) {
        _selection = State(initialValue: selection)
    }

    var body: some View {
        PageScaffold(.profiles) {
            if let error = container.profiles.persistenceError {
                SavedFileNotice(message: error, needsReload: container.profiles.unreadableOriginal) {
                    container.profiles.retrySave()
                } reload: { container.profiles.reload(replacingChanges: $0) }
            }
            if let notice = container.profiles.setAsideNotice {
                SetAsideNotice(message: notice) { container.profiles.dismissSetAsideNotice() }
            }
            ProfileEditor(profile: selectedProfile, nameFocusRequest: $nameFocusRequest) { selection = $0 }
                .id(selectedProfile.id)
            ProfileAppRules(selectedProfileID: selectedProfile.id)
            PageSection("Base system prompt") {
                SettingsCard {
                    SettingRow(
                        title: container.profiles.baseRulesAreDefault ? "Default prompt" : "Custom prompt",
                        subtitle: "Shared by all AI refinement profiles"
                    ) {
                        Button("Edit…") { editWarning = .basePrompt }
                            .buttonStyle(SoftButtonStyle())
                            .accessibilityLabel("Edit base system prompt")
                            .accessibilityIdentifier("profiles.editBasePrompt")
                    }
                    RowDivider()
                    SettingRow(
                        title: container.profiles.languageNotesAreDefault
                            ? LocalizedStringResource("Default language notes")
                            : LocalizedStringResource("Edited language notes"),
                        subtitle: "Added for the languages you speak"
                    ) {
                        Button("Edit…") { editWarning = .languageNotes }
                            .buttonStyle(SoftButtonStyle())
                            .accessibilityLabel("Edit language notes")
                            .accessibilityIdentifier("profiles.editLanguageNotes")
                    }
                }
            }
        } accessory: {
            HStack(spacing: Theme.sectionTitleSpacing) {
                Button {
                    // A name that is taken stays open with its reason first.
                    guard drafts.commitName(in: container.profiles) else { return }
                    let newProfile = container.profiles.addNew()
                    selection = newProfile.id
                    nameFocusRequest = newProfile.id
                } label: {
                    Label("New Profile", systemImage: "plus")
                }
                .primaryButtonStyle()
                .accessibilityIdentifier("profiles.new")
                Menu {
                    profileActions(for: selectedProfile)
                    Divider()
                    Button("Reset All Profiles…", role: .destructive) { confirmation = .resetAll }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 16)
                        .accessibilityLabel("Profile actions")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .softControlSurface()
                .help("Profile actions")
            }
        }
        .onAppear {
            // Back to what was still being typed when the page went away.
            if let renamed = drafts.name?.profileID { selection = renamed }
            if selection == nil { selection = container.profiles.activeProfileID }
            if presentedSheet == nil { presentedSheet = drafts.reopenEditor(in: container.profiles) }
            if let name = RenderMode.value("CONFIRM") { confirmation = .rendered(name, in: container.profiles) }
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .basePrompt: BaseSystemPromptEditor()
            case .languageNotes: LanguageNotesEditor()
            case .prompt(let profile): ProfilePromptPreview(profile: profile)
            }
        }
        .alert(
            editWarning == .languageNotes ? Text("Edit the language notes?") : Text("Edit the base system prompt?"),
            isPresented: Binding(get: { editWarning != nil }, set: { if !$0 { editWarning = nil } }),
            presenting: editWarning
        ) { sheet in
            Button("Cancel", role: .cancel) {}
            Button("Continue Editing") { presentedSheet = sheet }
        } message: { _ in
            Text("Affects all AI profiles. Removing rules may reduce accuracy or make AI answer your dictation. Defaults can be restored.")
        }
        .confirmationDialog(
            confirmation?.title ?? "",
            isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let confirmation {
                Button(confirmation.actionTitle, role: .destructive) {
                    perform(confirmation)
                }
            }
        } message: {
            Text(confirmation?.message(in: container.profiles) ?? "")
        }
    }

    @ViewBuilder
    private func profileActions(for profile: RefinementProfile) -> some View {
        Button("Rename Profile") { nameFocusRequest = profile.id }
        Button("Duplicate Profile") {
            guard drafts.commitName(in: container.profiles) else { return }
            selection = container.profiles.duplicate(id: profile.id)?.id
        }
        Button("Preview Prompt…") { presentedSheet = .prompt(profile) }
            .disabled(!profile.usesLLM)
        if profile.isBuiltIn {
            Button("Reset Profile…") { confirmation = .reset(profile) }
                .disabled(container.profiles.isDefault(profile))
        } else {
            Button("Delete Profile…", role: .destructive) { confirmation = .delete(profile) }
        }
    }

    private var drafts: EditingDrafts { container.navigation.drafts }

    private var selectedProfile: RefinementProfile { Self.shown(selection, in: container.profiles) }

    /// The profile in use when the chosen one was deleted, here or by a command.
    static func shown(_ selection: UUID?, in store: ProfileStore) -> RefinementProfile {
        store.profiles.first { $0.id == selection } ?? store.activeProfile
    }

    private func perform(_ action: ProfileConfirmation) {
        drafts.cancelRename()
        switch action {
        case .reset(let profile):
            container.profiles.resetProfile(id: profile.id)
        case .delete(let profile):
            container.profiles.remove(id: profile.id)
            selection = container.profiles.activeProfileID
        case .resetAll:
            container.profiles.resetAll()
            selection = container.profiles.activeProfileID
        }
        confirmation = nil
    }
}

enum ProfileSheet: Identifiable, Equatable {
    case basePrompt
    case languageNotes
    case prompt(RefinementProfile)

    var id: String {
        switch self {
        case .basePrompt: "base-prompt"
        case .languageNotes: "language-notes"
        case .prompt(let profile): "prompt-\(profile.id)"
        }
    }
}

private enum ProfileConfirmation {
    case reset(RefinementProfile)
    case delete(RefinementProfile)
    case resetAll

    /// `GLYVOX_RENDER_CONFIRM=delete|reset|resetAll` opens that question in a render.
    @MainActor static func rendered(_ name: String, in store: ProfileStore) -> Self? {
        switch name {
        case "delete": store.profiles.last { !$0.isBuiltIn }.map(Self.delete)
        case "reset": store.profiles.first(where: \.isBuiltIn).map(Self.reset)
        case "resetAll": .resetAll
        default: nil
        }
    }

    var title: String {
        switch self {
        case .reset(let profile): String(localized: "Reset “\(profile.displayName)” to its default?")
        case .delete(let profile): String(localized: "Delete “\(profile.displayName)”?")
        case .resetAll: String(localized: "Reset all profiles?")
        }
    }

    var actionTitle: String {
        switch self {
        case .reset: String(localized: "Reset Profile")
        case .delete: String(localized: "Delete Profile")
        case .resetAll: String(localized: "Reset All Profiles")
        }
    }

    @MainActor func message(in store: ProfileStore) -> String {
        switch self {
        case .reset: String(localized: "Your changes to this built-in profile will be replaced.")
        case .delete(let profile):
            store.appRules.contains { $0.profileID == profile.id }
                ? String(localized: "Its app rules are removed too. This cannot be undone.")
                : String(localized: "This cannot be undone.")
        case .resetAll: String(localized: "Restores built-in profiles, the base system prompt and the language notes, and removes app rules. Profiles you created will be deleted.")
        }
    }
}
