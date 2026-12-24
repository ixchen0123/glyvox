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
    @State private var showTask = false
    @FocusState private var nameFocused: Bool

    private var current: RefinementProfile {
        container.profiles.profiles.first { $0.id == profile.id } ?? profile
    }

    private var drafts: EditingDrafts { container.navigation.drafts }
    private var renaming: EditingDrafts.Name? { drafts.name?.profileID == current.id ? drafts.name : nil }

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
                if let renaming {
                    nameEditor(renaming)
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
                            .primaryButtonStyle()
                            .accessibilityIdentifier("profiles.activate")
                    }
                    Button { drafts.beginRename(current) } label: {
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
            if let problem = renaming?.problem {
                Text(problem).supportingText()
            }
            SettingsCard {
                SettingRow(
                    title: "Refine transcript",
                    subtitle: current.usesLLM ? nil : container.settings.speechConfig(for: current).withoutRefinementNote
                ) {
                    Toggle("Refine transcript", isOn: binding(\.usesLLM))
                        .labelsHidden()
                        .toggleStyle(.softSwitch)
                }
                if current.deliversToCursor(appDefault: container.settings.outputDestination) {
                    RowDivider()
                    SettingRow(title: "Review before pasting",
                               subtitle: "You choose anything doubtful before it pastes") {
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
        .onDisappear(perform: leaveName)
        .onChange(of: nameFocused) { _, focused in
            if !focused { leaveName() }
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

    @ViewBuilder private func nameEditor(_ draft: EditingDrafts.Name) -> some View {
        TextField(quiet: "Profile name", text: Binding(get: { draft.text }, set: { drafts.typeName($0) }))
            .appFont(.statistic, weight: .semibold)
            .focused($nameFocused)
            .softField(focused: nameFocused)
            .labelsHidden()
            .accessibilityLabel("Profile name")
            .accessibilityIdentifier("profiles.name")
            .onSubmit(finishRename)
            .onExitCommand { drafts.cancelRename() }
            .task {
                await Task.yield()
                nameFocused = true
            }
        if draft.problem != nil {
            Button("Cancel") { drafts.cancelRename() }
                .buttonStyle(SoftButtonStyle())
        }
        Button("Done", action: finishRename)
            .buttonStyle(SoftButtonStyle())
    }

    private func focusNameIfRequested() {
        guard nameFocusRequest == profile.id else { return }
        nameFocusRequest = nil
        drafts.beginRename(current)
    }

    /// Only this editor's name: the one that replaces it may have begun another already.
    private func leaveName() {
        if renaming != nil { drafts.commitName(in: container.profiles) }
    }

    /// Return and Done stay in the field when the name is taken.
    private func finishRename() {
        guard !drafts.commitName(in: container.profiles) else { return }
        // Return ends editing while the focus state still says focused, so ask for it again.
        nameFocused = false
        Task {
            await Task.yield()
            nameFocused = true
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
