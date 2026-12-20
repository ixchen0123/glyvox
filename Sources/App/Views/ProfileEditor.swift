import GlyvoxCore
import SwiftUI

/// Viewing a profile and using it for dictation are independent choices.
struct ProfileEditor: View {
    @Environment(AppContainer.self) private var container
    let profile: RefinementProfile
    /// Set to this profile's id to focus its name field, then cleared.
    @Binding var nameFocusRequest: UUID?
    let select: (UUID) -> Void
    @State private var hoveringName = false
    @State private var isRenaming = false
    @State private var nameDraft = ""
    @State private var nameError: String?
    @State private var showTask = false
    @FocusState private var nameFocused: Bool

    private var current: RefinementProfile {
        container.profiles.profiles.first { $0.id == profile.id } ?? profile
    }

    private var isActive: Bool { current.id == container.profiles.activeProfileID }

    private func binding<T>(_ keyPath: WritableKeyPath<RefinementProfile, T>) -> Binding<T> {
        Binding(get: { current[keyPath: keyPath] }, set: { value in
            var updated = current
            updated[keyPath: keyPath] = value
            container.profiles.update(updated)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            HStack(spacing: Theme.controlSpacing) {
                if isRenaming {
                    nameEditor
                } else {
                    profilePicker
                    if isActive {
                        HStack(spacing: 6) {
                            StatusDot(.ok)
                            Text("In Use").supportingText()
                        }
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Current dictation profile")
                        .accessibilityAddTraits(.isStaticText)
                    }
                    Spacer(minLength: 0)
                    if !isActive {
                        Button("Use Profile") { container.profiles.setActive(current.id) }
                            .buttonStyle(SoftButtonStyle())
                            .accessibilityIdentifier("profiles.activate")
                    }
                    Button(action: beginRename) {
                        Image(systemName: "pencil")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: SoftControl.height, height: SoftControl.height)
                    }
                    .buttonStyle(SoftIconButtonStyle())
                    .help("Rename Profile")
                    .accessibilityLabel("Rename Profile")
                    .accessibilityIdentifier("profiles.rename")
                }
            }
            .frame(minHeight: Theme.sectionTitleMinHeight)
            if let nameError {
                Text(nameError).supportingText()
            }
            SettingsCard {
                SettingRow(
                    title: "Refine transcript",
                    subtitle: current.usesLLM ? nil : "Vocabulary and script conversion still apply"
                ) {
                    Toggle("Refine transcript", isOn: binding(\.usesLLM))
                        .labelsHidden()
                        .toggleStyle(.softSwitch)
                }
                if current.deliversToCursor(appDefault: container.settings.outputDestination) {
                    RowDivider()
                    SettingRow(title: "Review before pasting",
                               subtitle: "Check uncertain words before pasting. Reviewed text is never sent automatically.") {
                        Toggle("Review before pasting", isOn: binding(\.reviewBeforePasting))
                            .labelsHidden().toggleStyle(.softSwitch)
                            .accessibilityIdentifier("profiles.reviewBeforePasting")
                    }
                }
            }
        }
        .onAppear {
            showTask = !current.task.isEmpty
            focusNameIfRequested()
        }
        .onDisappear(perform: commitName)
        .onChange(of: nameFocused) { _, focused in
            if !focused { commitName() }
        }
        .onChange(of: current.task) { _, task in
            if !task.isEmpty { showTask = true }
        }
        .onChange(of: nameFocusRequest) { _, _ in focusNameIfRequested() }

        ProfileSpeechSettings(selection: binding(\.speechModel))

        ProfileOutputSettings(output: binding(\.output), sendsAutomatically: binding(\.sendsAutomatically))

        if current.usesLLM {
            PageSection("Instructions") {
                ProfileTextEditor(title: String(localized: "Profile instructions"), text: binding(\.instructions), height: 180, showsTitle: false)
                DisclosureGroup("Task", isExpanded: $showTask) {
                    ProfileTextEditor(
                        title: String(localized: "Task"), text: binding(\.task), height: 90,
                        showsTitle: false,
                        placeholder: String(localized: "Optional: summarize, translate, or set another task.")
                    )
                    .padding(.top, Theme.sectionTitleSpacing)
                }
                .settingsDisclosure()
            }
        }
    }

    private func title(for choice: RefinementProfile) -> String {
        choice.name.isEmpty ? String(localized: "Untitled profile") : choice.displayName
    }

    private var profilePicker: some View {
        let name = title(for: current)
        return Menu {
            Picker("Profile", selection: Binding(get: { current.id }, set: { select($0) })) {
                ForEach(container.profiles.profiles) { choice in
                    Text(title(for: choice)).tag(choice.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(name)
                    .appFont(.statistic, weight: .semibold)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.sectionTitleLeadingInset)
            .frame(minHeight: SoftControl.height)
            .contentShape(SoftControl.shape)
            .background {
                if hoveringName { SoftRaisedSurface(shape: SoftControl.shape) }
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .onHover { hoveringName = $0 }
        .help(name)
        .accessibilityLabel("Profile")
        .accessibilityValue(name)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("profiles.picker")
    }

    @ViewBuilder private var nameEditor: some View {
        TextField("Profile name", text: $nameDraft)
            .appFont(.statistic, weight: .semibold)
            .focused($nameFocused)
            .softField(focused: nameFocused)
            .labelsHidden()
            .accessibilityLabel("Profile name")
            .accessibilityIdentifier("profiles.name")
            .onSubmit(commitName)
            .onExitCommand { isRenaming = false }
            .task {
                await Task.yield()
                nameFocused = true
            }
        Button("Done", action: commitName)
            .buttonStyle(SoftButtonStyle())
    }

    private func focusNameIfRequested() {
        guard nameFocusRequest == profile.id else { return }
        nameFocusRequest = nil
        beginRename()
    }

    private func beginRename() {
        nameError = nil
        nameDraft = current.displayName
        isRenaming = true
    }

    /// An empty draft restores the saved name rather than leaving the profile untitled.
    /// An unedited built-in name stays stored in English and shown localized; a typed
    /// name is shown as typed. A name another profile uses is refused with a reason.
    private func commitName() {
        guard isRenaming else { return }
        isRenaming = false
        if case .duplicate(let other) = container.profiles.rename(id: current.id, to: nameDraft) {
            nameError = String(localized: "“\(other)” is already used by another profile.")
        }
    }
}

struct ProfileTextEditor: View {
    let title: String
    @Binding var text: String
    let height: CGFloat
    var showsTitle = true
    var placeholder = String(localized: "Describe the wording, tone, or format you want.")
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            if showsTitle {
                Text(title).appFont(.body, weight: .medium)
            }
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .appFont(.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 17)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextEditor(text: $text)
                    .appFont(.body)
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .focused($focused)
                    .accessibilityLabel(title)
            }
            .foregroundStyle(.primary)
            .frame(height: height)
            .background { SoftRaisedSurface(shape: SoftControl.shape) }
            .overlay {
                SoftControl.shape
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    .opacity(focused ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
    }
}
