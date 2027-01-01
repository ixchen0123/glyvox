#if DEBUG
import GlyvoxCore
import AppKit
import CoreAudio
import SwiftUI

/// Production views with disposable stores and fake capture. Never starts the app,
/// a microphone, provider, model load, credential operation or audio playback.
@MainActor
enum NativeUIVerification {
    private final class Monitor: MicrophoneLevelMonitoring, @unchecked Sendable {
        var levelHandler: (@Sendable (Float) -> Void)?
        var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
        private(set) var selection: MicrophonePreference?
        private(set) var cancelled = false
        func startLevelMonitoring(microphone: MicrophonePreference) throws { selection = microphone }
        func cancel() { cancelled = true }
    }
    @MainActor
    private final class AccessGate {
        var continuation: CheckedContinuation<Void, Never>?
        func wait() async { await withCheckedContinuation { continuation = $0 } }
        func release() { continuation?.resume(); continuation = nil }
    }
    private final class SilentWindow: NSWindow {
        override func noResponder(for eventSelector: Selector) {}
    }
    /// Fake capture: one second of constant non-silent samples, no microphone.
    private final class PracticeRecorder: AudioRecording, @unchecked Sendable {
        var isRecording = false
        private(set) var starts = 0
        var levelHandler: (@Sendable (Float) -> Void)?
        var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
        func start(microphone: MicrophonePreference) throws { isRecording = true; starts += 1 }
        func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.1, count: 16_000) }
        func cancel() { isRecording = false }
    }
    /// Fake speech engine: never loads the presence-marker model files.
    private struct PracticeSpeech: Transcriber {
        static let text = "Hello from the practice fixture."
        let id: String
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            Transcript(text: Self.text, engine: id, latencyMs: 0)
        }
    }

    static func run(to directory: URL) {
        setbuf(stdout, nil)
        precondition(LocalE2E.isActive && RenderMode.isActive, "Use --e2e-local with --render-window native-ui")
        precondition(ProcessInfo.processInfo.environment["GLYVOX_E2E_MODEL_ROOT"]?.hasPrefix("/") == true,
                     "Use an absolute disposable model root")
        precondition(LocalModels.root.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(
            LocalE2E.directory.standardizedFileURL.resolvingSymlinksInPath().path + "/"),
            "The UI model fixture must stay inside its disposable E2E directory")
        LegacyAccessibility.enableEnhancedUserInterface()
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "glyvox.native-ui.\(UUID())"
        let defaults = DebugScratch.defaults(suite)
        defer { DebugScratch.removeDefaults(suite) }
        let settings = AppSettings(defaults: defaults)
        settings.asr = ASRConfig(kind: .senseVoice, language: "en")
        settings.llm.select(.none)
        settings.useAppContext = false
        verifyBeforePaste(settings, directory: directory)
        let gate = AccessGate()
        let recorder = PracticeRecorder()
        let container = AppContainer(settings: settings,
            dataDirectory: LocalE2E.directory.appendingPathComponent("native-ui-\(UUID())"),
            permissions: SystemPermissions(checkAccessibility: { .full }, checkMicrophone: { .authorized },
                                           promptAccessibility: { preconditionFailure("Unexpected permission prompt") }),
            dictationBoundary: .init(recorder: recorder, transcriberBuilder: { PracticeSpeech(id: $0.engineID) },
                                     recordingPreflight: { _, _, _, _, _ in await gate.wait() },
                                     requestMicrophoneAccess: { true }))
        container.microphones.useRenderDevices([
            Microphone(id: 100, uid: "fixture-main", name: "Fixture Main", inputChannelCount: 2),
            Microphone(id: 101, uid: "fixture-secondary", name: "Fixture Secondary"),
            Microphone(id: 102, uid: "fixture-phone", name: "Fixture Phone",
                       transportType: kAudioDeviceTransportTypeContinuityCaptureWireless)
        ], systemDefaultID: 100)
        settings.microphone = MicrophonePreference(uid: "fixture-main", name: "Fixture Main", channelIndex: 1)
        if RenderMode.value("REVIEW_ONLY") == "1" {
            verifyProfileHeading(container, directory: directory)
            verifyReviewMenu(container)
            return
        }
        if RenderMode.value("PROFILE_ONLY") == "1" {
            verifyProfileHeading(container, directory: directory)
            verifyVocabularyEntry(container)
            return
        }
        verifyMicrophones(container, gate: gate, directory: directory)
        verifyReadiness(container, directory: directory)
        verifyServerKey(container)
        verifyPractice(container, directory: directory)
        verifyOnboardingFlow(container, gate: gate, recorder: recorder, directory: directory)
        verifySetupLoginItem(directory: directory)
        verifyNotices(directory: directory)
        verifyCleanupRecovery(directory: directory)
        container.dictionary.add(DictionaryEntry(term: "Glyvox", aliases: ["gly vox", "glee vox"]))
        container.dictionary.add(DictionaryEntry(term: "SwiftUI", aliases: ["swift you eye"]))
        container.navigation.page = .vocabulary
        container.navigation.sidebarCollapsed = true
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let window = show(MainWindowView().environment(container), appearance: appearance, width: Theme.windowWidth, height: 720)
            capture(window, to: directory.appendingPathComponent("vocabulary-collapsed-\(appearance == .aqua ? "light" : "dark").png"))
            close(window)
        }
        print("NATIVE_UI_PASS populated-vocabulary collapsed-shell light-dark")
    }

    /// Replaces the focused field's text and presses a key, as a person would.
    private static func type(_ text: String, key: String, code: UInt16, in window: NSWindow) {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else {
            preconditionFailure("The field for “\(text)” must have the keyboard focus")
        }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        pump()
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: code)!)
        pump()
    }

    /// Return adds a word and keeps the field, also when the word exists already.
    private static func verifyVocabularyEntry(_ container: AppContainer) {
        let words = container.dictionary, drafts = container.navigation.drafts
        container.navigation.page = .vocabulary
        let window = show(MainWindowView().environment(container), width: Theme.windowWidth, height: 640)
        defer { close(window) }
        func textFields(in view: NSView) -> [NSTextField] { [view as? NSTextField].compactMap(\.self) + view.subviews.flatMap(textFields) }
        guard let field = window.contentView.map(textFields)?.first(where: { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == String(localized: "Word or misheard phrase") }) else {
            preconditionFailure("Vocabulary has no field for a word")
        }
        window.makeFirstResponder(field)
        pump()
        type("Swiftly", key: "\r", code: 36, in: window)
        precondition(words.entries.map(\.term) == ["Swiftly"] && drafts.word.isEmpty, "Return must add the word")
        type("swiftly", key: "\r", code: 36, in: window)
        precondition(words.entries.map(\.term) == ["Swiftly"] && drafts.word == "swiftly" && drafts.wordProblem != nil,
                     "A word that exists must stay in its field with the reason")
        type("Swiftlet", key: "\r", code: 36, in: window)
        precondition(words.entries.map(\.term) == ["Swiftly", "Swiftlet"] && drafts.word.isEmpty && drafts.wordProblem == nil)
        // Several pasted lines are a list, never one long word (AD-458).
        let board = NSPasteboard(name: NSPasteboard.Name("glyvox.native-ui.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("glee vox → Glyvox\nKestrel\n", forType: .string)
        (window.firstResponder as? NSTextView)?.readSelection(from: board)
        pump()
        precondition(drafts.word.isEmpty && drafts.wordList.text == "glee vox → Glyvox\nKestrel\n", "Pasted lines must arrive in the list to import")
        precondition(window.attachedSheet != nil, "Pasted lines must open the Import window")
        drafts.discardList()
        window.attachedSheet.map(window.endSheet)
        pump()
        print("NATIVE_UI_PASS vocabulary-return duplicate-stays paste-opens-import")
    }

    /// Another server has a key of its own (AD-469). Going from its new address to the key field reads that
    /// key, and what is typed next must still arrive there.
    private static func verifyServerKey(_ container: AppContainer) {
        let settings = container.settings, before = (settings.llm, settings.asr)
        RenderMode.drawsPicture = true
        defer { RenderMode.drawsPicture = false; (settings.llm, settings.asr) = before }
        func textFields(in view: NSView) -> [NSTextField] { [view as? NSTextField].compactMap(\.self) + view.subviews.flatMap(textFields) }
        func check<V: View>(_ page: V, height: CGFloat, address: () -> String, account: () -> String) {
            var accounts: [String] = []
            let editor = CredentialEditor(read: { _, _ in
                // Long enough for the field to be drawn while it is off.
                try await Task.sleep(for: .milliseconds(60))
                return nil
            }, write: { _, _ in preconditionFailure("Nothing may be saved") })
            let window = show(page.environment(container).environment(\.credentialEditor, editor), width: Theme.windowWidth, height: height)
            defer { close(window) }
            func field(_ matches: (NSTextField) -> Bool) -> NSTextField {
                guard let found = window.contentView.map(textFields)?.first(where: matches) else { preconditionFailure("No field for a server") }
                return found
            }
            for (server, leavesWithTab) in [("http://office.example:1234/v1", true), ("http://studio.example:1234/v1", false)] {
                accounts.append(account())
                window.makeFirstResponder(field { $0.stringValue == address() })
                pump()
                if leavesWithTab {
                    type(server, key: "\t", code: 48, in: window)
                } else {
                    (window.firstResponder as? NSTextView)?.insertText(server, replacementRange: NSRange(location: 0, length: address().utf16.count))
                    window.makeFirstResponder(field { $0 is NSSecureTextField })
                }
                wait { address() == server && !editor.isBusy && (window.firstResponder as? NSTextView)?.delegate is NSSecureTextField }
                pump()
                precondition(address() == server && !accounts.contains(account()), "Another server must get a key of its own")
                guard let typing = window.firstResponder as? NSTextView, typing.delegate is NSSecureTextField else {
                    preconditionFailure("The key field must keep the keyboard when the server changes")
                }
                typing.insertText("new-key", replacementRange: NSRange(location: 0, length: 0))
                pump()
                precondition(editor.value == "new-key", "The typed key must arrive in its field")
            }
        }
        settings.llm.select(.openAICompatible)
        check(RefinementSettings(), height: 620, address: { settings.llm.baseURL }, account: { settings.llm.keyRef })
        settings.llm.select(.none)
        settings.asr = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:9000/v1", model: "speech", apiKeyRef: ASRConfig.customKeyRef)
        container.navigation.page = .models
        check(MainWindowView(), height: 1400, address: { settings.asr.baseURL }, account: { settings.asr.keyRef })
        print("NATIVE_UI_PASS server-key-focus refinement speech")
    }

    private static func verifyProfileHeading(_ container: AppContainer, directory: URL) {
        let profiles = container.profiles
        let active = profiles.activeProfileID
        let other = profiles.duplicate(id: active)!
        container.navigation.page = .profiles
        let window = show(MainWindowView(profileSelection: other.id).environment(container),
                          appearance: .darkAqua, width: Theme.windowWidth, height: 640)
        defer { close(window) }
        func edit(_ text: String, key: String, code: UInt16) { type(text, key: key, code: code, in: window) }
        precondition(profiles.activeProfileID == active)
        precondition(press(id: "profiles.reviewBeforePasting", in: window))
        precondition(profiles.profiles.first { $0.id == other.id }?.reviewBeforePasting == true)
        precondition(profiles.activeProfileID == active && !profiles.activeProfile.reviewBeforePasting)
        precondition(press(id: "profiles.reviewBeforePasting", in: window))
        precondition(profiles.profiles.first { $0.id == other.id }?.reviewBeforePasting == false)
        if RenderMode.value("REVIEW_ONLY") == "1" {
            print("NATIVE_UI_PASS inactive profile review toggled independently")
            return
        }
        capture(window, to: directory.appendingPathComponent("profile-inactive.png"))
        precondition(press(id: "profiles.rename", in: window))
        capture(window, to: directory.appendingPathComponent("profile-editing.png"))
        edit("Discard", key: "\u{1b}", code: 53)
        precondition(profiles.profiles.first { $0.id == other.id }?.name == other.name)
        precondition(press(id: "profiles.rename", in: window))
        edit(profiles.activeProfile.displayName, key: "\r", code: 36)
        precondition(profiles.profiles.first { $0.id == other.id }?.name == other.name)
        // A name another profile has stays in the field with the reason, ready to be changed.
        precondition(container.navigation.drafts.name?.problem != nil, "The reason must stay beside a name that is taken")
        capture(window, to: directory.appendingPathComponent("profile-name-taken.png"))
        edit("Review notes", key: "\r", code: 36)
        precondition(profiles.activeProfileID == active)
        precondition(press(id: "profiles.activate", in: window))
        precondition(profiles.activeProfileID == other.id && profiles.activeProfile.name == "Review notes")
        precondition(press(label: String(localized: "New Profile"), in: window))
        edit("New notes", key: "\r", code: 36)
        precondition(profiles.activeProfileID == other.id && profiles.profiles.contains { $0.name == "New notes" })
        let longName = String(repeating: "Long profile name ", count: 10).trimmingCharacters(in: .whitespaces)
        let added = profiles.profiles.first { $0.name == "New notes" }!
        profiles.rename(id: added.id, to: longName)
        pump()
        let menu = find(id: "profiles.picker", in: window)
        precondition(value(menu, "accessibilityValue") as? String == longName)
        capture(window, to: directory.appendingPathComponent("profile-long.png"))
        print("NATIVE_UI_PASS profile-selection rename-cancel rename-save activate new-profile-focus")
    }

    private static func verifyMicrophones(_ container: AppContainer, gate: AccessGate, directory: URL) {
        var monitors: [Monitor] = []
        let previews = MicrophoneLevelPreviews { let monitor = Monitor(); monitors.append(monitor); return monitor }
        // OverlayPanel intentionally hides sibling AX content while modal.
        // Each real surface gets its own window so settings remain inspectable.
        let settingsWindow = show(MicrophoneSettings().padding(24).environment(container), width: 590, height: 240)
        let window = show(MicrophoneSelectionOverlay(onClose: {}, previews: previews)
            .padding(24).environment(container), width: 390, height: 340)
        precondition(monitors.count == 2 && monitors.allSatisfy { !$0.cancelled }, "One monitor per eligible device; no unselected Continuity input")
        precondition(monitors.first?.selection?.channelIndex == 1)
        monitors.first?.levelHandler?(0.4); pump()
        precondition(previews.levels["fixture-main"] == 0.4, "An active fake level must reach the actual preview")
        precondition(text(find(label: "System Default", in: window)).contains("Input level 4 of 10"),
                     "System Default must share the physical device's level")
        precondition(press(label: "System Default", in: window))
        pump()
        precondition(container.settings.microphone.uid == nil && container.settings.microphone.channelIndex == 1,
                     "System Default alias must retain the selected physical channel")
        let saved = container.settings.microphone
        let stale = monitors.first!.levelHandler

        @MainActor func blocked(_ name: String, begin: () -> Void, end: () -> Void) {
            begin(); pump()
            precondition(container.pipeline.state == .idle && container.pipeline.isBusy, "Exercise aggregate \(name) state")
            precondition(monitors.allSatisfy(\.cancelled), "\(name) must stop every preview")
            precondition(previews.levels.isEmpty)
            stale?(0.9); pump()
            precondition(previews.levels.isEmpty, "Stopped callbacks cannot restore levels")
            precondition(!enabled(find(id: "microphone.device-picker", in: settingsWindow)))
            precondition(!enabled(find(id: "microphone.channel-picker", in: settingsWindow)))
            precondition(!press(label: "Fixture Secondary", in: window), "Busy overlay must reject selection")
            precondition(container.settings.microphone == saved)
            end(); pump()
            precondition(!container.pipeline.isBusy && monitors.suffix(2).allSatisfy { !$0.cancelled })
            precondition(enabled(find(id: "microphone.device-picker", in: settingsWindow)))
            print("NATIVE_UI_PASS microphone-\(name) inactive-preview guarded-controls stale-callback")
        }
        blocked("meeting", begin: { container.pipeline.isCapturingMeeting = true }, end: { container.pipeline.isCapturingMeeting = false })
        blocked("media", begin: { container.pipeline.isProcessingMedia = true }, end: { container.pipeline.isProcessingMedia = false })
        blocked("maintenance", begin: { try! container.pipeline.beginDataMaintenance() }, end: { container.pipeline.endDataMaintenance() })
        blocked("pending-startup", begin: {
            container.pipeline.startRecording()
            pump()
            precondition(gate.continuation != nil, "Startup must be held at preflight, before capture")
        }, end: {
            container.pipeline.cancel()
            gate.release()
        })
        precondition(press(label: "Fixture Phone", in: window))
        precondition(container.settings.microphone.uid == "fixture-phone" && container.settings.microphone.channelIndex == nil)
        precondition(monitors.filter { !$0.cancelled }.count == 3, "Only selected Continuity adds one monitor")
        precondition(press(label: "System Default", in: window))
        precondition(monitors.filter { !$0.cancelled }.count == 2 &&
                     monitors.filter { $0.selection?.uid == "fixture-phone" }.allSatisfy(\.cancelled),
                     "Deselecting Continuity must stop its preview")
        container.settings.microphone = MicrophonePreference(uid: "fixture-unavailable", name: "Disconnected Fixture", channelIndex: 3)
        pump()
        let unavailable = find(label: "Disconnected Fixture", in: window)
        precondition(!enabled(unavailable) && text(unavailable).contains("Unavailable"))
        precondition(container.settings.microphone.channelIndex == 3, "Keep unavailable selection recoverable")
        capture(window, to: directory.appendingPathComponent("microphone-unavailable.png"))
        close(window)
        precondition(monitors.allSatisfy(\.cancelled), "Closing the overlay must stop previews")
        close(settingsWindow)
        container.settings.microphone = saved
        container.navigation.page = .configuration
        let shell = show(MainWindowView().environment(container), width: Theme.windowWidth, height: 720)
        for operation in ["meeting", "media", "maintenance"] {
            if operation == "meeting" { container.pipeline.isCapturingMeeting = true }
            if operation == "media" { container.pipeline.isProcessingMedia = true }
            if operation == "maintenance" { try! container.pipeline.beginDataMaintenance() }
            pump()
            precondition(!enabled(find(id: "sidebar.microphone", in: shell)), "Sidebar must use aggregate \(operation) state")
            container.pipeline.isCapturingMeeting = false
            container.pipeline.isProcessingMedia = false
            container.pipeline.endDataMaintenance()
            pump()
            precondition(enabled(find(id: "sidebar.microphone", in: shell)))
        }
        close(shell)
        print("NATIVE_UI_PASS microphone-unavailable-channel sidebar-operation-gates")
    }

    private static func verifyReadiness(_ container: AppContainer, directory: URL) {
        var profile = container.profiles.activeProfile
        profile.speechModel = nil
        profile.usesLLM = false
        container.profiles.update(profile)
        container.settings.llm = LLMConfig(kind: .openAICompatible, model: "readiness-fixture")
        for (name, config) in [("parakeet-zh", ASRConfig(kind: .parakeet, language: "zh")),
                               ("cohere-auto", ASRConfig(kind: .cohere, language: ""))] {
            container.settings.asr = config
            container.engineStatus.setPreviewState(config.engineID, .ready)
            container.navigation.page = .home
            let window = show(HomePage().environment(container).contentIsland(), width: 604, height: 900)
            let row = find(id: "readiness.speech", in: window)
            precondition(text(row).contains("Needs attention"), "Unsupported language must never be ready")
            let expected: String
            do { _ = try SpeechLanguagePolicy.resolve(config); preconditionFailure("Fixture must be unsupported") }
            catch { expected = error.localizedDescription }
            precondition(text(row).contains(expected), "Show the same actionable policy error used by preflight")
            precondition(text(find(id: "readiness.refinement", in: window)).contains("Off · raw text"))
            precondition(text(window).contains("no refinement"), "Summary must respect profile refinement opt-out")
            precondition(press(id: "home.speech-language-action", in: window))
            precondition(container.navigation.page == .models, "Language action must reach Models")
            capture(window, to: directory.appendingPathComponent("home-\(name).png"))
            close(window)
        }
        verifyLocalReadiness(container, directory: directory)
        container.settings.asr = ASRConfig(kind: .openAICompatible, model: "fixture", language: "en")
        let ready = show(HomePage().environment(container).contentIsland(), width: 604, height: 900)
        let row = text(find(id: "readiness.speech", in: ready))
        precondition(row.contains("Ready") && row.contains("Custom endpoint") && !row.contains("Needs attention"))
        close(ready)
        print("NATIVE_UI_PASS home-language-label-tone-repair profile-refinement-opt-out valid-config")
    }

    private static func verifyLocalReadiness(_ container: AppContainer, directory: URL) {
        let config = ASRConfig(kind: .senseVoice, language: "en")
        let folder = LocalModels.folder(for: config)!
        precondition(!FileManager.default.fileExists(atPath: folder.path), "Use a fresh model root; existing files are never changed")
        container.settings.asr = config
        container.engineStatus.setPreviewState(config.engineID, .notLoaded)
        let missing = show(HomePage().environment(container).contentIsland(), width: 604, height: 900)
        let missingText = text(find(id: "readiness.speech", in: missing))
        precondition(missingText.contains("Needs attention") && missingText.contains("Model not installed"))
        precondition(press(label: "Get Model", in: missing) && container.navigation.page == .models)
        close(missing)

        // Presence markers exercise UI readiness only. No model loader is invoked,
        // and the native Load Model button is inspected but never pressed.
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["tokens.txt", "model.onnx"] {
            try! Data("UI presence fixture; never load".utf8).write(to: folder.appendingPathComponent(name))
        }
        precondition(LocalModels.isInstalled(config))
        let unloaded = show(HomePage().environment(container).contentIsland(), width: 604, height: 900)
        // Dictation loads an installed model itself, so idle unload is not a setup problem.
        let unloadedText = text(find(id: "readiness.speech", in: unloaded))
        precondition(unloadedText.contains("Ready") && unloadedText.contains("Loads when you dictate")
            && !unloadedText.contains("Needs attention"), "Installed but unloaded speech must stay ready: \(unloadedText)")
        precondition(enabled(find(label: "Load Model", in: unloaded)), "Optional preloading stays available")
        capture(unloaded, to: directory.appendingPathComponent("home-installed-unloaded.png"))
        container.engineStatus.setPreviewState(config.engineID, .failed("UI fixture load failure")); pump()
        let failedText = text(find(id: "readiness.speech", in: unloaded))
        precondition(failedText.contains("Needs attention") && failedText.contains("Load Model"), "A failed load still needs attention")
        container.engineStatus.setPreviewState(config.engineID, .ready); pump()
        let readyText = text(find(id: "readiness.speech", in: unloaded))
        precondition(readyText.contains("Ready") && !readyText.contains("Needs attention") && !readyText.contains("Load Model"))
        capture(unloaded, to: directory.appendingPathComponent("home-installed-ready.png"))
        close(unloaded)

        var profile = container.profiles.activeProfile
        let saved = profile
        var retired = ASRConfig(kind: .transcribeCpp)
        retired.model = "retired-fixture-model"
        profile.speechModel = ProfileSpeechModel(config: retired)
        container.profiles.update(profile)
        let invalid = show(HomePage().environment(container).contentIsland(), width: 604, height: 900)
        let row = find(id: "readiness.speech", in: invalid)
        precondition(text(row).contains("Needs attention") && text(row).contains(profile.speechModel!.unavailableReason!))
        guard let action = descendants(row).first(where: { value($0, "accessibilityLabel") as? String == "Profiles" }) else {
            preconditionFailure("Invalid binding must offer the Profiles repair route")
        }
        precondition(press(action) && container.navigation.page == .profiles)
        close(invalid)
        container.profiles.update(saved)
        print("NATIVE_UI_PASS home-missing-get-model installed-unloaded-ready failed-load-attention installed-ready retired-binding-profiles")
    }

    private static func verifyPractice(_ container: AppContainer, directory: URL) {
        var retired = ASRConfig(kind: .transcribeCpp)
        retired.model = "retired-fixture-model"
        var profile = container.profiles.activeProfile
        profile.speechModel = ProfileSpeechModel(config: retired)
        profile.usesLLM = true
        container.profiles.update(profile)
        let savedProfile = container.profiles.activeProfile
        let settings = container.settings
        settings.asr = ASRConfig(kind: .senseVoice, language: "en")
        let senseVoiceFolder = LocalModels.folder(for: settings.asr)!
        precondition(!FileManager.default.fileExists(atPath: senseVoiceFolder.path), "Use fresh disposable model fixtures")
        try! FileManager.default.createDirectory(at: senseVoiceFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: senseVoiceFolder) }
        for name in ["tokens.txt", "model.int8.onnx"] {
            try! Data("UI presence fixture; never load".utf8).write(to: senseVoiceFolder.appendingPathComponent(name))
        }
        precondition(LocalModels.isInstalled(settings.asr), "Practice readiness needs an installed model fixture")
        settings.onboarding.present()
        settings.onboarding.move(to: .practice)
        container.engineStatus.setPreviewState(settings.asr.engineID, .notLoaded)
        container.engineStatus.setPreviewState(retired.engineID, .ready)
        let practice = show(OnboardingView().environment(container), width: Theme.windowWidth, height: 760)
        precondition(settings.isOnboardingPractice && container.speechConfig.kind == .senseVoice)
        precondition(text(practice).contains("Load the speech model to start speaking."), "Readiness must follow selected practice engine")
        precondition(!text(practice).contains("Model is ready"), "Bound profile status must not masquerade as practice readiness")
        container.engineStatus.setPreviewState(settings.asr.engineID, .ready); pump()
        precondition(text(practice).contains("Model is ready"))
        capture(practice, to: directory.appendingPathComponent("practice-selected-engine-ready.png"))
        precondition(press(id: "onboarding.back", in: practice)); pump()
        precondition(!settings.isOnboardingPractice && settings.onboarding.step == .shortcut)
        precondition(container.speechConfig.kind == retired.kind && container.profiles.activeProfile == savedProfile)
        close(practice)

        settings.asr = ASRConfig(kind: .parakeet, language: "zh")
        let parakeetFolder = LocalModels.folder(for: settings.asr)!
        precondition(!FileManager.default.fileExists(atPath: parakeetFolder.path), "Use fresh disposable model fixtures")
        try! FileManager.default.createDirectory(at: parakeetFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parakeetFolder) }
        for name in ["tokens.txt", "encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx"] {
            try! Data("UI presence fixture; never load".utf8).write(to: parakeetFolder.appendingPathComponent(name))
        }
        precondition(LocalModels.isInstalled(settings.asr), "Distinguish unsupported language from a missing model")
        settings.onboarding.move(to: .practice)
        let invalid = show(OnboardingView().environment(container), width: Theme.windowWidth, height: 900)
        precondition(settings.isOnboardingPractice && container.speechConfig.kind == .parakeet)
        precondition(press(id: "onboarding.change-language", in: invalid)); pump()
        precondition(settings.onboarding.step == .speech && !settings.isOnboardingPractice)
        precondition(settings.asr.language == "zh", "Recovery must preserve explicit shared language")
        precondition(!enabled(find(id: "onboarding.continue", in: invalid)))
        precondition(!text(find(id: "speech-language-issue", in: invalid)).isEmpty,
                     "Speech choice must validate selected Parakeet, not the active cloud binding")
        capture(invalid, to: directory.appendingPathComponent("practice-language-recovery.png"))
        settings.asr.language = "en"; pump()
        precondition(enabled(find(id: "onboarding.continue", in: invalid)),
                     "With the same installed model, a supported explicit language must enable Continue")
        // Never press Continue: presence markers are not loadable model files.
        close(invalid)
        settings.onboarding.dismiss()
        settings.endOnboardingPractice()
        precondition(container.profiles.activeProfile == savedProfile)
        print("NATIVE_UI_PASS onboarding-selected-readiness retired-binding back installed-language-guard profile-preserved")
    }

    /// Walks the production onboarding from Welcome to Ready with injected permissions.
    /// Delivery is the pipeline's own callback; nothing records, loads or downloads.
    private static func verifyOnboardingFlow(_ container: AppContainer, gate: AccessGate, recorder: PracticeRecorder,
                                             directory: URL) {
        let settings = container.settings
        settings.asr = ASRConfig(kind: .senseVoice, language: "en")
        // A new user's, whatever the checks before this one left. Practice does not turn it off.
        settings.llm.select(.none)
        let folder = LocalModels.folder(for: settings.asr)!
        precondition(!FileManager.default.fileExists(atPath: folder.path), "Use fresh disposable model fixtures")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["tokens.txt", "model.int8.onnx"] {
            try! Data("UI presence fixture; never load".utf8).write(to: folder.appendingPathComponent(name))
        }
        settings.onboarding.dismiss()
        settings.onboarding.present()
        settings.onboarding.move(to: .welcome)
        let window = show(OnboardingView().environment(container), width: Theme.windowWidth, height: 760)
        func next(_ expected: OnboardingProgress.Step) {
            precondition(enabled(find(id: "onboarding.continue", in: window)), "Continue must be available before \(expected)")
            precondition(press(id: "onboarding.continue", in: window)); pump()
            precondition(settings.onboarding.step == expected, "Expected \(expected), found \(settings.onboarding.step)")
        }
        precondition(text(window).contains("Get Started"))
        next(.speech)
        precondition(text(window).contains("On this Mac") && text(window).contains("Downloaded"))
        next(.permissions)
        precondition(settings.onboarding.chosenSpeech == nil && LocalModels.isInstalled(settings.asr), "An installed model is used at once")
        precondition(text(window).contains("Allowed"), "Injected permissions must read as allowed")
        next(.shortcut)
        precondition(text(find(id: "onboarding.shortcut-status", in: window)).contains("Control and Option"),
                     "The shortcut must be named in words, not only symbols")
        precondition(press(id: "onboarding.customize", in: window)); pump()
        precondition(text(window).contains("Hold to cancel a recording"))
        precondition(press(id: "onboarding.customize", in: window)); pump()
        // Real key events through the window's queue reach the same local monitor as a keyboard.
        func modifiers(_ flags: NSEvent.ModifierFlags, keyCode: UInt16) {
            let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "",
                                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
            NSApp.postEvent(event, atStart: false)
            // Dequeue like the app's event loop, which is where local monitors run.
            while let queued = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05),
                                               inMode: .default, dequeue: true) {
                NSApp.sendEvent(queued)
            }
            pump()
        }
        modifiers([.control], keyCode: 59)
        precondition(!text(find(id: "onboarding.shortcut-status", in: window)).contains("That’s it"), "One key is not the shortcut")
        modifiers([.control, .option], keyCode: 58)
        capture(window, to: directory.appendingPathComponent("onboarding-shortcut-pressed.png"))
        modifiers([.option], keyCode: 59)
        modifiers([], keyCode: 58)
        precondition(text(find(id: "onboarding.shortcut-status", in: window)).contains("That’s it"),
                     "A full press must be acknowledged")
        next(.practice)
        precondition(settings.isOnboardingPractice && !container.effectiveProfile.usesLLM)
        precondition(!enabled(find(id: "onboarding.continue", in: window)), "Practice needs a real dictation")
        // Type into the real editor, as a person would without dictating.
        func textViews(_ view: NSView) -> [NSTextView] { ((view as? NSTextView).map { [$0] } ?? []) + view.subviews.flatMap(textViews) }
        guard let editor = textViews(window.contentView!).first else { preconditionFailure("Missing practice editor") }
        window.makeFirstResponder(editor)
        editor.insertText("I typed this instead", replacementRange: NSRange(location: NSNotFound, length: 0)); pump()
        precondition(editor.string.contains("I typed this instead"))
        precondition(!enabled(find(id: "onboarding.continue", in: window)), "Typed text must never complete practice")
        // The real pipeline path: practice channel at capture, fake one-second
        // capture and speech, delivery, `onOutputDelivered` and `noteDelivery`.
        // Nothing is pasted: the channel replaces target capture for practice.
        container.practiceEditor.isAppActive = { true }
        defer { container.practiceEditor.isAppActive = { NSApp.isActive } }
        precondition(container.practiceEditor.acceptsDictation, "The focused practice editor must receive practice dictation")
        let pipeline = container.pipeline
        func waitFor(_ what: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(10)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            precondition(condition(), "Timed out waiting for \(what); state \(pipeline.state)")
        }
        pipeline.startRecording()
        waitFor("held startup") { gate.continuation != nil }
        gate.release()
        waitFor("recording") { pipeline.isRecording }
        precondition(recorder.starts == 1)
        pipeline.stopAndProcess()
        waitFor("practice delivery") { !pipeline.isBusy && !pipeline.isFinishingDelivery }
        pump()
        precondition(editor.string == "I typed this instead " + PracticeSpeech.text,
                     "The dictation reaches the practice editor, found \(editor.string)")
        precondition(settings.onboarding.practiceDeliveries == 1, "Only the pipeline's delivery counts")
        let saved = (try? container.history?.recent(limit: 1).first) ?? nil
        precondition(saved?.finalText == PracticeSpeech.text && saved?.deliveryStatus == .delivered,
                     "Practice delivery is recorded as delivered in History")
        let menu = NSHostingMenu(rootView: MenuView().environment(container))
        menu.update()
        let copy = menu.items.filter { $0.title == String(localized: "Copy Last Dictation") }
        precondition(copy.count == 1 && copy[0].isEnabled, "The latest dictation must be recoverable from the menu")
        precondition(!menu.items.contains { $0.title.contains(PracticeSpeech.text) })
        print("NATIVE_UI_PASS copy-last-dictation enabled no-transcript-in-menu")
        precondition(enabled(find(id: "onboarding.continue", in: window)))
        precondition(text(find(id: "onboarding.heading", in: window)).contains("It worked"))
        precondition(text(find(id: "onboarding.script", in: window)).contains("Try a message"),
                     "A second, free-form repetition follows the scripted sentence")
        capture(window, to: directory.appendingPathComponent("onboarding-practice-delivered.png"))
        // Injected availability: the fixture never depends on this Mac's Apple Intelligence.
        setenv("GLYVOX_RENDER_APPLE_INTELLIGENCE", "available", 1)
        defer { unsetenv("GLYVOX_RENDER_APPLE_INTELLIGENCE") }
        // Injected too: this Mac's own Claude Code or Codex is never looked for or started.
        setenv("GLYVOX_RENDER_CLI_TOOLS", "claudeCode", 1)
        defer { unsetenv("GLYVOX_RENDER_CLI_TOOLS") }
        next(.done)
        precondition(settings.onboarding.isComplete && settings.onboarding.isPresented && !settings.isOnboardingPractice)
        precondition(text(find(id: "onboarding.ready-instruction", in: window)).contains("hold your shortcut"))
        capture(window, to: directory.appendingPathComponent("onboarding-ready.png"))
        precondition(settings.llm.kind == .none, "Practice leaves refinement as it was")
        precondition(text(window).contains("Or use Claude Code (installed) or an API key"), "Other ways stay one line below")
        precondition(press(id: "onboarding.use-apple-intelligence", in: window)); pump()
        precondition(settings.llm.kind == .appleIntelligence, "One click chooses on-device refinement")
        precondition(text(find(id: "onboarding.refinement", in: window)).contains("Apple Intelligence tidies your words"))
        capture(window, to: directory.appendingPathComponent("onboarding-ready-refinement.png"))
        precondition(press(id: "onboarding.refinement-off", in: window)); pump()
        precondition(settings.llm.kind == .none, "Turn Off is the same one-click setting")
        precondition(press(id: "onboarding.use-apple-intelligence", in: window)); pump()
        container.navigation.page = .history
        precondition(press(id: "onboarding.continue", in: window)); pump()
        precondition(!settings.onboarding.isPresented && container.navigation.page == .home)
        precondition(settings.onboarding.chosenSpeech == nil)
        precondition(settings.llm.kind == .appleIntelligence, "Finishing keeps the refinement choice")
        close(window)
        settings.onboarding.present()
        precondition(settings.onboarding.step == .welcome && settings.onboarding.isComplete, "Replay starts again at Welcome")
        settings.beginOnboardingPractice()
        precondition(!container.effectiveProfile.usesLLM, "Replayed practice still delivers the raw transcript")
        precondition(settings.llm.kind == .appleIntelligence, "Practice leaves the choice alone")
        settings.endOnboardingPractice()
        settings.onboarding.dismiss()
        settings.llm.select(.none)
        print("NATIVE_UI_PASS onboarding-flow six-steps named-shortcut typed-text-rejected pipeline-practice-delivery-completes ready-refinement-choice ready-finishes replay")
    }

    /// Stands in for macOS's login items, which this fixture must never reach.
    @MainActor private final class LoginStandIn {
        var state = LoginItem.State.off
        var refuses = false
        private(set) var registrations = 0
        var service: LoginItem.Service {
            .init(isSystem: false, state: { self.state }, register: {
                self.registrations += 1
                if self.refuses { throw CocoaError(.featureUnsupported) }
                self.state = .on
            }, unregister: { self.state = .off }, openSettings: {})
        }
    }

    /// AD-241: a first setup leaves Open at login off. Once turned on there, macOS is asked
    /// only when setup finishes, never from Set Up Later, and a refusal keeps setup open.
    private static func verifySetupLoginItem(directory: URL) {
        func setup(_ login: LoginStandIn, ready: Bool, check: (AppContainer, NSWindow) -> Void) {
            let suite = "glyvox.native-ui.login.\(UUID())"
            let defaults = DebugScratch.defaults(suite)
            defer { DebugScratch.removeDefaults(suite) }
            let settings = AppSettings(defaults: defaults)
            let container = AppContainer(settings: settings,
                dataDirectory: LocalE2E.directory.appendingPathComponent("native-ui-login-\(UUID())"),
                permissions: SystemPermissions(checkAccessibility: { .full }, checkMicrophone: { .authorized },
                                               promptAccessibility: { preconditionFailure("Unexpected permission prompt") }),
                loginService: login.service)
            precondition(!container.loginItem.usesSystem && settings.onboarding.isFirstSetup)
            // A provider is already chosen, so the refinement card offers Open Models.
            settings.llm.select(.openAI)
            settings.llm.model = "native-ui-model"
            settings.onboarding.present()
            if ready {
                settings.onboarding.move(to: .practice)
                settings.onboarding.noteDelivery()
                precondition(settings.onboarding.complete())
            }
            container.navigation.page = .history
            let window = show(OnboardingView().environment(container), width: Theme.windowWidth, height: 760)
            check(container, window)
            close(window)
        }

        let skipped = LoginStandIn()
        setup(skipped, ready: false) { container, window in
            precondition(press(id: "onboarding.later", in: window))
            precondition(!container.settings.onboarding.isPresented && skipped.registrations == 0, "Set Up Later registers nothing")
        }

        let untouched = LoginStandIn()
        setup(untouched, ready: true) { container, window in
            capture(window, to: directory.appendingPathComponent("onboarding-ready-login.png"))
            precondition(press(id: "onboarding.continue", in: window))
            precondition(untouched.registrations == 0 && !container.loginItem.isOn, "Off until the person turns it on")
            precondition(!container.settings.onboarding.isPresented && container.navigation.page == .home)
        }

        let accepted = LoginStandIn()
        setup(accepted, ready: true) { container, window in
            precondition(press(id: "login-item.switch", in: window))
            precondition(accepted.registrations == 0, "Turning it on registers nothing before setup finishes")
            precondition(press(id: "onboarding.continue", in: window))
            precondition(accepted.registrations == 1 && container.loginItem.isOn, "Finishing applies the choice")
            precondition(!container.settings.onboarding.isPresented && container.navigation.page == .home)
        }

        let refused = LoginStandIn()
        refused.refuses = true
        setup(refused, ready: true) { container, window in
            precondition(press(id: "login-item.switch", in: window))
            precondition(press(id: "onboarding.refinement-models", in: window))
            precondition(refused.registrations == 1 && container.loginItem.issue == .failed)
            precondition(container.settings.onboarding.isPresented && container.navigation.page == .history,
                         "A refusal keeps setup and its reason on screen")
            capture(window, to: directory.appendingPathComponent("onboarding-ready-login-refused.png"))
            precondition(press(id: "onboarding.refinement-models", in: window))
            precondition(refused.registrations == 1 && !container.loginItem.isOn, "The switch went back to off")
            precondition(!container.settings.onboarding.isPresented && container.navigation.page == .models)
        }
        print("NATIVE_UI_PASS setup-login-item later-registers-nothing off-by-default finish-applies refusal-keeps-setup-open")
    }

    private static func verifyNotices(directory: URL) {
        var loaded = 0, saved = 0
        var frames: [String: CGRect] = [:]
        let message = "A disposable operation could not finish. The diagnostic wraps beside its action, while the outer card keeps the same inset on every side."
        let root = VStack(spacing: Theme.sectionSpacing) {
            SettingsCard {
                NoticeRow(message) { Button("Retry") {} }
                    .background(measurement("row"))
            }
            .background(measurement("card"))
            StorageNotice(message: message, actionTitle: "Reload History") { loaded += 1 }
            StorageNotice(message: message) { saved += 1 }
        }.padding(Theme.pagePadding).background(Theme.islandBackground)
            .coordinateSpace(name: "notice-fixture")
            .onPreferenceChange(NoticeFrames.self) { frames = $0 }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let window = show(root, appearance: appearance, width: 540, height: 370)
            capture(window, to: directory.appendingPathComponent("notices-\(appearance == .aqua ? "light" : "dark").png"))
            guard let card = frames["card"], let row = frames["row"] else { preconditionFailure("Missing rendered notice geometry") }
            precondition([row.minX - card.minX, card.maxX - row.maxX, row.minY - card.minY, card.maxY - row.maxY]
                .allSatisfy { abs($0 - 16) < 0.5 }, "Embedded notice must have one equal 16-point inset: \(frames)")
            guard let diagnostic = descendants(window).first(where: {
                value($0, "accessibilityLabel") as? String == message || value($0, "accessibilityValue") as? String == message
            }), let textFrame = (value(diagnostic, "accessibilityFrame") as? NSValue)?.rectValue,
               let actionFrame = (value(find(label: "Retry", in: window), "accessibilityFrame") as? NSValue)?.rectValue else {
                preconditionFailure("Rendered diagnostic and action must expose their actual frames")
            }
            let font = NSFont.systemFont(ofSize: 11)
            let singleLine = ceil(font.ascender - font.descender + font.leading)
            print("NOTICE_GEOMETRY", "card", card, "row", row, "text", textFrame, "action", actionFrame)
            // The action trails the text: at its right, or its left in a right-to-left layout.
            let besideAction = NSApp.userInterfaceLayoutDirection == .rightToLeft
                ? textFrame.minX >= actionFrame.maxX : textFrame.maxX <= actionFrame.minX
            precondition(textFrame.height > singleLine * 1.5 && besideAction &&
                         abs(textFrame.midY - actionFrame.midY) <= 2,
                         "Diagnostic must wrap beside its vertically centered action")
            precondition(press(label: "Reload History", in: window))
            precondition(press(label: "Retry Saving", in: window))
            close(window)
        }
        precondition(loaded == 2 && saved == 2)
        print("NATIVE_UI_PASS notice-single-16-inset load-save-actions wrapping light-dark")
    }

    private struct NoticeFrames: PreferenceKey {
        static let defaultValue: [String: CGRect] = [:]
        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }
    private static func measurement(_ name: String) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: NoticeFrames.self, value: [name: geometry.frame(in: .named("notice-fixture"))])
        }
    }

    private static func verifyCleanupRecovery(directory: URL) {
        precondition(RenderMode.excludesCredentials)
        var finished = false
        Task { @MainActor in
            do {
                try await ArchitectureVerification.withFailedLegacyCleanup { container in
                    let references = container.cleanupRecoveryKeyReferences
                    precondition(!references.isEmpty && container.cleanup.blocksWork)
                    let window = show(DataCleanupProgress().environment(container), width: 510, height: 510)
                    @MainActor func editors() -> [NSObject] {
                        descendants(window).filter {
                            (value($0, "accessibilityIdentifier") as? String)?.hasPrefix("cleanup.provider-access.") == true
                        }
                    }
                    precondition(editors().isEmpty, "A failed journal must not mount a credential editor automatically")
                    precondition(press(id: "cleanup.repair-provider-access", in: window))
                    for reference in references {
                        let editor = find(id: "cleanup.provider-access.\(reference)", in: window)
                        let controls = descendants(editor).filter {
                            ["AXTextField", "AXButton"].contains(value($0, "accessibilityRole") as? String ?? "")
                        }
                        precondition(!controls.isEmpty && controls.allSatisfy { !enabled($0) },
                                     "Fixture may inspect disabled provider recovery UI only")
                    }
                    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                        window.appearance = NSAppearance(named: appearance); pump()
                        capture(window, to: directory.appendingPathComponent("cleanup-provider-recovery-\(appearance == .aqua ? "light" : "dark").png"))
                    }
                    precondition(container.cleanup.blocksWork, "Repair UI cannot open ordinary work during pending cleanup")
                    precondition(press(id: "cleanup.repair-provider-access", in: window))
                    precondition(editors().isEmpty)
                    close(window)
                }
                print("NATIVE_UI_PASS cleanup-recovery-explicit-open correct-references credential-controls-disabled fence-preserved")
                finished = true
            } catch { preconditionFailure("Cleanup UI fixture failed: \(error)") }
        }
        let deadline = Date().addingTimeInterval(20)
        while !finished && Date() < deadline { pump() }
        precondition(finished, "Cleanup UI fixture timed out")
    }

    private static func verifyReviewMenu(_ container: AppContainer) {
        let profiles = container.profiles
        let active = profiles.activeProfileID
        let other = RefinementProfile.summaryID
        profiles.setChoosesProfileByApp(true)
        _ = profiles.addAppRule(.app(bundleID: "fixture.review"), profileID: other)
        container.frontmostApp.override(.init(bundleID: "fixture.review", name: "Editor"))
        let menu = NSHostingMenu(rootView: MenuView().environment(container))
        menu.update()
        let selection = container.upcomingProfile
        precondition(selection.profile.id == other)
        let title = MenuTitle.profile(selection.profile.displayName, app: "Editor")
        let submenu = menu.items.first { $0.title == title }?.submenu
        submenu?.update()
        let prefix = String(localized: "Review before pasting")
        guard let submenu, let i = submenu.items.firstIndex(where: { $0.title.hasPrefix(prefix) }) else {
            preconditionFailure("Missing profile review menu control")
        }
        precondition(submenu.items[i].title == MenuTitle.fit(prefix + " · " + selection.profile.displayName))
        precondition(submenu.items.contains { $0.title == profiles.activeProfile.displayName })
        submenu.performActionForItem(at: i)
        pump()
        precondition(profiles.activeProfileID == active && !profiles.activeProfile.reviewBeforePasting)
        precondition(profiles.profiles.first { $0.id == other }?.reviewBeforePasting == true)
        print("NATIVE_UI_PASS review menu follows the displayed automatic profile")
    }

    private static func verifyBeforePaste(_ settings: AppSettings, directory: URL) {
        let width = DictationReviewView.width(scale: settings.textSize.scale)
        func key(_ window: NSWindow, _ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            if flags.contains(.command), window.performKeyEquivalent(with: event) { pump(); return }
            window.sendEvent(event)
            pump()
        }

        // Three places to check: the first is in focus as the panel opens.
        let review = ReviewSamples.review(.three, language: "en")
        precondition(review.items.count == 3, "The fixture must list three places, not \(review.items.count)")
        let session = ReviewSession(review: review)
        var decision: DictationReview.Decision?
        var played: [Int] = []
        session.onFinish = { decision = $0 }
        session.onPlay = { index, _ in played.append(index) }
        let window = show(DictationReviewView(session: session).windowAppearance(from: settings), width: width, height: 560)
        defer { close(window) }
        pump()
        precondition(session.focused == 0 && window.firstResponder === session.keyView, "The first row must open in focus")
        let labels = text(window)
        for retired in ["Confirm and Paste", "Next Change", "Use Original for All", "Text to paste", "Check before pasting"] {
            precondition(!labels.contains(String(localized: String.LocalizationValue(retired))), "\(retired) must be gone")
        }
        // 2 puts the dictated words back and moves to the next row.
        key(window, "2", code: 19)
        precondition(session.rows[0].choice == .original && session.rows[0].answered && session.focused == 1)
        precondition(session.draft.text.contains(review.items[0].original))
        capture(window, to: directory.appendingPathComponent("review-rows.png"))
        // Command-Z and Shift-Command-Z undo and redo the answer.
        key(window, "z", code: 6, flags: .command)
        precondition(session.rows[0].choice == .proposed && !session.rows[0].answered)
        key(window, "z", code: 6, flags: [.command, .shift])
        precondition(session.rows[0].choice == .original)
        // The arrows and Tab move between rows; past the last, Paste is next.
        key(window, "\u{F701}", code: 125)
        precondition(session.focused == 2)
        key(window, "\u{F700}", code: 126)
        precondition(session.focused == 1)
        key(window, "\t", code: 48)
        precondition(session.focused == 2)
        key(window, "\u{19}", code: 48, flags: .shift)
        precondition(session.focused == 1)
        // 1 keeps the proposal's words.
        key(window, "1", code: 18)
        precondition(session.rows[1].choice == .proposed && session.rows[1].answered && session.focused == 2)
        // Command-L plays the row in focus.
        key(window, "l", code: 37, flags: .command)
        precondition(played == [2], "Command-L must play the focused row")
        // Escape keeps the draft without pasting.
        key(window, "\u{1b}", code: 53)
        guard case .draft(let kept) = decision, kept == session.draft.text else { preconditionFailure("Escape must keep the draft") }
        decision = nil
        // Command-E types the row's words; Return applies them and pastes.
        key(window, "e", code: 14, flags: .command)
        wait(until: { window.firstResponder is NSTextView })
        guard let editor = window.firstResponder as? NSTextView, session.showsField(2) else {
            preconditionFailure("Command-E must open the row's field")
        }
        precondition(editor.selectedRange().length == (session.rows[2].words as NSString).length, "The field must open selected")
        editor.insertText("XYZ", replacementRange: editor.selectedRange())
        pump()
        key(window, "\r", code: 36)
        guard case .paste(let pasted) = decision, pasted.contains("XYZ"), pasted.contains(review.items[0].original)
        else { preconditionFailure("Return must apply the typed words and paste") }

        // A word the speech model was unsure of opens as a selected field: typing replaces it.
        let unsure = ReviewSamples.review(.misheard, language: "en")
        let typed = ReviewSession(review: unsure)
        var result: DictationReview.Decision?
        typed.onFinish = { result = $0 }
        let second = show(DictationReviewView(session: typed).windowAppearance(from: settings), width: width, height: 300)
        defer { close(second) }
        pump()
        pump()
        guard let field = second.firstResponder as? NSTextView else { preconditionFailure("The unsure word must open in a field") }
        precondition(field.selectedRange().length == (unsure.items[0].proposed as NSString).length)
        capture(second, to: directory.appendingPathComponent("review-misheard.png"))
        field.insertText("Maura", replacementRange: field.selectedRange())
        pump()
        key(second, "\r", code: 36)
        guard case .paste(let fixed) = result, fixed == "Send the draft to Maura before Friday." else {
            preconditionFailure("Return must paste the typed word")
        }
        print("PASS: Before-paste review opens on the first place, answers with 1 and 2, moves with the arrows and Tab, undoes, plays, types with Command-E, keeps drafts and pastes with Return")
    }

    private static func show<V: View>(_ root: V, appearance: NSAppearance.Name = .aqua,
                                      width: CGFloat, height: CGFloat) -> NSWindow {
        let window: NSWindow
        if RenderMode.value("REVIEW_ONLY") == "1" {
            window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        } else {
            window = SilentWindow(contentRect: NSRect(x: 150, y: 70, width: width, height: height),
                                  styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        }
        window.title = "Glyvox silent UI verification"
        window.appearance = NSAppearance(named: appearance)
        // Keep intrinsic hosting-size negotiation from enlarging measurement
        // fixtures, and include the native window background in bitmap evidence.
        window.contentView = NSHostingView(rootView: root.frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor)))
        if RenderMode.value("REVIEW_ONLY") == "1" { window.orderBack(nil) }
        else { window.makeKeyAndOrderFront(nil) }
        pump()
        return window
    }
    private static func close(_ window: NSWindow) { window.orderOut(nil); window.contentView = nil; pump() }
    private static func pump() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
    /// Runs the run loop until `condition` holds, or for at most ten seconds; the
    /// caller then checks it. A busy Mac may need more than one `pump`.
    private static func wait(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    private static func value(_ object: NSObject, _ key: String) -> Any? {
        object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
    }
    private static func descendants(_ object: Any) -> [NSObject] {
        guard let item = object as? NSObject else { return [] }
        return [item] + ((value(item, "accessibilityChildren") as? [Any]) ?? []).flatMap(descendants)
    }
    private static func find(id: String, in window: NSWindow) -> NSObject {
        guard let item = descendants(window).first(where: { value($0, "accessibilityIdentifier") as? String == id }) else {
            preconditionFailure("Missing actual control \(id); accessible content: \(text(window))")
        }
        return item
    }
    private static func find(label: String, in window: NSWindow) -> NSObject {
        guard let item = descendants(window).first(where: { value($0, "accessibilityLabel") as? String == label }) else {
            preconditionFailure("Missing actual control \(label); accessible content: \(text(window))")
        }
        return item
    }
    private static func enabled(_ object: NSObject) -> Bool { value(object, "isAccessibilityEnabled") as? Bool ?? true }
    private static func text(_ object: NSObject) -> String {
        descendants(object).flatMap { item in
            [value(item, "accessibilityLabel"), value(item, "accessibilityValue")].compactMap { $0 as? String }
        }.joined(separator: "\n")
    }
    private static func press(id: String, in window: NSWindow) -> Bool { press(find(id: id, in: window)) }
    private static func press(label: String, in window: NSWindow) -> Bool { press(find(label: label, in: window)) }
    private static func press(_ object: NSObject) -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        let call = unsafeBitCast(object.method(for: selector), to: (@convention(c) (NSObject, Selector) -> Bool).self)
        let result = call(object, selector)
        pump()
        return result
    }
    private static func capture(_ window: NSWindow, to url: URL) {
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: url)
    }
}
#endif
