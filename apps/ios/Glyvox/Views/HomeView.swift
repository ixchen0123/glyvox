import AVFAudio
import GlyvoxCore
import SwiftUI

struct HomeView: View {
    let openSettings: () -> Void

    @Environment(DictationController.self) private var controller
    @Environment(MobileDictation.self) private var dictation
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileStore.self) private var profiles
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ModelDownloadStore.self) private var downloads
    @Environment(ServiceConsents.self) private var consents
    /// Measured off the view body: it reads the Keychain and model files.
    @State private var setupProblem: MobileDictation.SetupProblem?
    @AccessibilityFocusState private var recordKeyFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { page in
                SoftPage {
                    hero
                    if let recording = dictation.kept {
                        KeptRecordingCard(recording: recording)
                            .id(Self.keptCard)
                    }
                    if let result = controller.lastResult {
                        ResultCard(result: result)
                    }
                    KeyboardSessionCard()
                }
                .onChange(of: controller.keptFailures) { _, _ in showKeptRecording(in: page) }
                // On the page itself, so coming back from the one that fixes a problem checks again.
                .task(id: ReadinessKey(asr: settings.asr, llm: settings.llm, profile: profiles.activeProfileID, agreed: consents.ids,
                                       phase: dictation.phase, scene: scenePhase,
                                       downloads: downloads.jobs.filter { $0.value.progress != nil }.keys.sorted())) {
                    setupProblem = dictation.phase == .idle ? dictation.setupProblem() : nil
                }
            }
            .navigationTitle(Text(verbatim: "Glyvox"))
            .toolbar {
                // As far from Stop as the page allows, since one press is enough (AD-371).
                if dictation.phase == .recording {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { discardRecording() }
                            .accessibilityLabel(Text("Cancel Recording"))
                            .accessibilityHint(Text("Discards what you said. Nothing is transcribed or saved."))
                    }
                }
            }
        }
        .onChange(of: dictation.limitStopNotice) { _, notice in
            // Said once the microphone is closed, never into the recording.
            if let notice { AccessibilityNotification.Announcement(notice).post() }
        }
        .onChange(of: controller.interruption) { _, interruption in
            if let interruption { AccessibilityNotification.Announcement(interruption.notice).post() }
        }
    }

    private func discardRecording() {
        controller.discardRecording()
        recordKeyFocused = true
        guard let notice = controller.notice else { return }
        // Said even though the focus moves at the same time.
        var said = AttributedString(notice)
        said.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(said).post()
    }

    private static let keptCard = "kept-recording"

    /// Brings the failure and its buttons into view, and says it for VoiceOver.
    private func showKeptRecording(in page: ScrollViewProxy) {
        guard let recording = dictation.kept else { return }
        // After this update, once the card has its place; it scrolls only as far as needed.
        Task { withAnimation(reduceMotion ? nil : .default) { page.scrollTo(Self.keptCard) } }
        AccessibilityNotification.Announcement(String(localized: "Recording not transcribed") + "\n" + recording.reason).post()
    }

    private struct ReadinessKey: Equatable {
        let asr: ASRConfig
        let llm: LLMConfig
        let profile: UUID
        let agreed: [String]
        let phase: MobileDictation.Phase
        let scene: ScenePhase
        /// Downloads that run: one that ends may have brought the missing model.
        let downloads: [String]
    }

    private var hero: some View {
        SoftCard {
            AdaptiveRow(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(setupProblem == nil ? statusTitle : LocalizedStringKey("Setup needed"))
                        .font(.title3.weight(.semibold))
                    Text(statusDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                if dictation.phase == .recording, let started = dictation.recordingStartedAt {
                    RecordingTimeLabel(started: started, limit: dictation.recordingLimit, elapsedLabel: Text("Recording time"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
            LevelWell(levels: dictation.levels)
            RecordKey(mode: keyMode) { controller.toggleRecording() }
                .accessibilityFocused($recordKeyFocused)
            if let problem = setupProblem {
                Divider().opacity(0)
                SetupProblemRow(setup: problem, openSettings: openSettings)
            } else if let notice = controller.notice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ModelRetirementReminders()
        }
    }

    private var keyMode: RecordKey.Mode {
        switch dictation.phase {
        case .idle: .idle
        case .recording: .recording
        case .transcribing, .refining: .busy
        }
    }

    private var statusTitle: LocalizedStringKey {
        switch dictation.phase {
        case .idle: "Ready to dictate"
        case .recording: "Listening…"
        case .transcribing: dictation.limitStopNotice == nil ? "Transcribing…" : "Limit reached · Transcribing"
        case .refining: "Refining…"
        }
    }

    private var statusDetail: String {
        let profile = profiles.activeProfile
        let speech = profile.speechConfig(default: settings.asr).displayName
        // A profile that refines changes nothing while refinement is off.
        if profile.usesLLM, settings.llm.kind == .none { return String(localized: "No refinement") + " · " + speech }
        return "\(profile.displayName) · \(speech)"
    }
}

/// What keeps dictation from starting, with the button that leads to its fix.
private struct SetupProblemRow: View {
    let setup: MobileDictation.SetupProblem
    let openSettings: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var microphone = AVAudioApplication.shared.recordPermission

    var body: some View {
        // Beside the button, the largest text sizes or a page's name would leave one narrow column.
        let layout = textSize.isAccessibilitySize || page != nil ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            IssueNote(text: Text(problem))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            button
                .buttonStyle(.soft)
                .fixedSize(horizontal: page == nil, vertical: true)
        }
        // First-run setup asks for the microphone too, over this page.
        .onChange(of: scenePhase) { microphone = AVAudioApplication.shared.recordPermission }
    }

    /// Where the button leads, once the microphone is allowed.
    private var page: MobileDictation.SetupProblem.Page? { microphone == .granted ? setup.page : nil }

    /// The microphone comes first, so the sentence and its button always name the same problem (AD-317).
    private var problem: String {
        switch microphone {
        case .undetermined: String(localized: "Glyvox needs the microphone to dictate.")
        case .denied: RecordingPrerequisites.microphoneNotAllowed
        default: setup.message
        }
    }

    /// iOS lists the microphone in its Settings app only after Glyvox has asked once.
    @ViewBuilder private var button: some View {
        switch microphone {
        case .undetermined:
            Button("Allow Microphone") {
                Task {
                    _ = await AVAudioApplication.requestRecordPermission()
                    microphone = AVAudioApplication.shared.recordPermission
                }
            }
        case .denied:
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        default:
            switch page {
            case .speechModel: NavigationLink("Speech Model") { SpeechModelsView() }
            case .refinement: NavigationLink("Refinement") { RefinementSettingsView() }
            case .onlineServices: NavigationLink("Online Services") { OnlineServicesView() }
            case nil: Button("Settings", action: openSettings)
            }
        }
    }
}

/// The last dictation, selectable, with Copy and Share.
private struct ResultCard: View {
    let result: MobileDictationResult
    @Environment(MobileDictation.self) private var dictation
    @State private var copied = false

    var body: some View {
        SoftSection(title: "Last dictation") {
            Text(result.final)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let error = result.refinementError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let unsaved = dictation.unsaved, unsaved.id == result.id {
                Label(unsaved.reason, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SoftButtonPair {
                Button {
                    UIPasteboard.general.string = result.final
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.soft)
                ShareLink(item: result.final) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.soft)
            }
        }
        .onChange(of: result.id) { _, _ in copied = false }
    }
}

/// Starts and shows the keyboard session that lets the Glyvox keyboard record from any app.
private struct KeyboardSessionCard: View {
    @Environment(DictationController.self) private var controller
    @Environment(MobileSettings.self) private var mobile

    var body: some View {
        SoftSection(title: "Dictate in any app") {
            if let ends = controller.sessionEndsAt {
                HStack(spacing: 12) {
                    Image(systemName: "keyboard.badge.ellipsis")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keyboard session on")
                            .font(.headline)
                        Text("Ends at \(ClockTime.time(ends)). Switch to the Glyvox keyboard and tap the microphone.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button("End Session") { controller.endSession() }
                    .buttonStyle(.soft)
            } else {
                Text("Start a session, then use the Glyvox keyboard in any app. The microphone stays ready for \(mobile.sessionMinutes) minutes.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Start Keyboard Session") { controller.startSession() }
                    .buttonStyle(.softProminent)
                NavigationLink {
                    KeyboardSetupView()
                } label: {
                    Text("Set Up the Keyboard")
                }
                .buttonStyle(.soft)
            }
        }
    }
}
