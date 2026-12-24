import GlyvoxCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MobileSettings.self) private var mobile
    @Environment(ProfileStore.self) private var profiles
    @Environment(DictionaryStore.self) private var dictionary
    @Environment(MobileContainer.self) private var container

    @State private var path: [Destination] = []
    /// A shorter limit waits for a yes, since it deletes audio at once.
    @State private var pendingRetention: AudioRetention?

    enum Destination: Hashable { case speech, refinement, keyboardSetup }

    var body: some View {
        @Bindable var settings = settings
        @Bindable var mobile = mobile
        NavigationStack(path: $path) {
            SoftPage {
                SoftSection(title: "Speech") {
                    NavigationLink(value: Destination.speech) {
                        SettingLink(title: "Speech model", value: settings.asr.displayName)
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                    NavigationLink { SpeechLanguageView() } label: {
                        SettingLink(title: "Language", value: SpeechLanguageView.label(for: settings.asr.language))
                    }
                    .buttonStyle(.plain)
                }
                SoftSection(title: "Refinement") {
                    NavigationLink(value: Destination.refinement) {
                        SettingLink(title: "Refinement", value: settings.llm.kind == .none ? String(localized: "Off") : settings.llm.displayName)
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                    NavigationLink { ProfilesView() } label: {
                        SettingLink(title: "Profile", value: profiles.activeProfile.displayName)
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                    NavigationLink { VocabularyView() } label: {
                        SettingLink(title: "Vocabulary", value: String(localized: "\(dictionary.entries.count) terms"))
                    }
                    .buttonStyle(.plain)
                }
                SoftSection(title: "Keyboard") {
                    NavigationLink(value: Destination.keyboardSetup) {
                        SettingLink(title: "Set up the Glyvox keyboard", value: "")
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                    SettingPickerRow(title: "Session length", detail: "How long the microphone stays ready for the keyboard.") {
                        Picker("Session length", selection: $mobile.sessionMinutes) {
                            ForEach(MobileSettings.sessionChoices, id: \.self) { minutes in
                                Text(Duration.seconds(minutes * 60), format: .units(allowed: [.hours, .minutes], width: .wide)).tag(minutes)
                            }
                        }
                    }
                }
                SoftSection(title: "Recording") {
                    Toggle(isOn: $mobile.copiesResult) {
                        SettingLabel(title: "Copy each dictation", detail: "Dictations made in Glyvox go to the clipboard.")
                    }
                    .frame(minHeight: MobileTheme.touchTarget)
                    RowDivider()
                    SettingPickerRow(title: "Recording limit", detail: nil) {
                        Picker("Recording limit", selection: $settings.maxRecordingSeconds) {
                            ForEach([60, 120, 300, 600], id: \.self) { seconds in
                                Text(Duration.seconds(seconds), format: .units(allowed: [.minutes], width: .wide)).tag(seconds)
                            }
                        }
                    }
                    RowDivider()
                    SettingPickerRow(title: "Keep recordings", detail: "Saved audio stays on this iPhone.") {
                        Picker("Keep recordings", selection: Binding(get: { settings.audioRetention }, set: choose)) {
                            ForEach(AudioRetention.allCases) { retention in
                                Text(retention.title).tag(retention)
                            }
                        }
                    }
                    if let issue = container.audioCleanupIssue {
                        Text(issue)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    UnusedRecordingsRow()
                }
                SoftSection(title: "About") {
                    NavigationLink { AboutView() } label: {
                        SettingLink(title: "About Glyvox", value: Bundle.main.shortVersion)
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Remove older saved dictation audio?", isPresented: Binding(
                get: { pendingRetention != nil }, set: { if !$0 { pendingRetention = nil } }),
                titleVisibility: .visible, presenting: pendingRetention) { retention in
                Button("Change Retention", role: .destructive) { settings.audioRetention = retention }
            } message: { retention in
                Text("Choosing \(retention.title) removes dictation audio outside that limit. Text and exported files stay. Deleted audio cannot be restored.")
            }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .speech: SpeechModelsView()
                case .refinement: RefinementSettingsView()
                case .keyboardSetup: KeyboardSetupView()
                }
            }
        }
        #if DEBUG
        .onAppear {
            switch DebugLaunch.screen {
            case "speech": path = [.speech]
            case "refinement": path = [.refinement]
            case "keyboard-setup": path = [.keyboardSetup]
            default: break
            }
        }
        #endif
    }

    private func choose(_ retention: AudioRetention) {
        let old = settings.audioRetention.cutoff() ?? .distantFuture, new = retention.cutoff() ?? .distantFuture
        if new > old { pendingRetention = retention } else { settings.audioRetention = retention }
    }
}

/// Recordings whose transcript was deleted before recordings went with it (AD-320). They are never
/// deleted by themselves; without any, the row is not there.
private struct UnusedRecordingsRow: View {
    @Environment(TranscribeController.self) private var transcribe
    @State private var confirmsDelete = false
    @State private var issue: String?

    var body: some View {
        let unused = transcribe.unusedRecordings
        // The task needs a view to run on while there is nothing to show.
        VStack(alignment: .leading, spacing: 12) {
            if !unused.ids.isEmpty {
                RowDivider()
                AdaptiveRow {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingLabel(title: "Recordings without a transcript", detail: nil)
                        let size = ByteCountFormatter.string(fromByteCount: unused.bytes, countStyle: .file)
                        Text(verbatim: String(localized: "\(unused.ids.count) recordings") + " · " + size)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } trailing: {
                    Button("Delete", role: .destructive) { confirmsDelete = true }
                        .buttonStyle(.softCompact)
                        .accessibilityLabel(Text("Delete recordings without a transcript"))
                }
                .frame(minHeight: MobileTheme.touchTarget)
            }
        }
        .task { await transcribe.measureUnusedRecordings() }
        .onChange(of: transcribe.documents.count) { Task { await transcribe.measureUnusedRecordings() } }
        .confirmationDialog("Delete recordings without a transcript?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Recordings", role: .destructive) {
                Task { issue = await transcribe.deleteUnusedRecordings(unused) }
            }
        } message: {
            Text("Nothing in Glyvox uses them. You can’t undo this.")
        }
        .failureAlert("Some recordings could not be deleted.", reason: $issue)
        #if DEBUG
        .task { confirmsDelete = DebugLaunch.confirms && DebugLaunch.screen == "settings" }
        #endif
    }
}

/// A navigation row: title on the leading edge, current value and chevron trailing.
struct SettingLink: View {
    let title: LocalizedStringKey
    let value: String
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 8) {
            AdaptiveRow {
                Text(title)
                    .foregroundStyle(.primary)
            } trailing: {
                if !value.isEmpty {
                    Text(value)
                        .foregroundStyle(.secondary)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
                }
            }
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: MobileTheme.touchTarget)
        .contentShape(Rectangle())
    }
}

/// A setting with its menu picker at the trailing edge.
struct SettingPickerRow<Picker: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?
    @ViewBuilder var picker: Picker
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        AdaptiveRow {
            SettingLabel(title: title, detail: detail)
        } trailing: {
            picker
                .pickerStyle(.menu)
                .labelsHidden()
                // A long choice wraps in its own row instead of leaving the screen.
                .fixedSize(horizontal: !textSize.isAccessibilitySize, vertical: true)
        }
        .frame(minHeight: MobileTheme.touchTarget)
    }
}

/// A setting's title with an optional one-phrase description below it.
struct SettingLabel: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension Bundle {
    var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

struct AboutView: View {
    var body: some View {
        SoftPage {
            SoftCard {
                Text("Glyvox turns your voice into text. Recordings and transcripts stay on this iPhone unless you choose an online speech or refinement service, which receives the audio or text it processes.")
                    .fixedSize(horizontal: false, vertical: true)
                RowDivider()
                HStack {
                    Text("Version")
                    Spacer()
                    Text(Bundle.main.shortVersion).foregroundStyle(.secondary)
                }
            }
            if let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt") {
                NavigationLink { AcknowledgementsView(url: url) } label: {
                    SettingLink(title: "Acknowledgements", value: "")
                }
                .padding(.horizontal, MobileTheme.cardPadding)
                .background { MobileRaisedSurface(shape: MobileTheme.cardShape, elevation: .card) }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AcknowledgementsView: View {
    let url: URL
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding()
        }
        .background(MobileTheme.background.ignoresSafeArea())
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let url = self.url
            text = await Task.detached { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }.value
        }
    }
}
