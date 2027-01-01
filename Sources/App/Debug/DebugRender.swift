#if DEBUG
// Offscreen renders and self-tests use the app's permissions, so they never ship in Release.
import AppKit
import GlyvoxCore
import CoreAudio
import SwiftUI

/// Offscreen rendering of UI pieces for verification.
@MainActor
enum DebugRender {
    /// Renders the main window for one page in dark and light appearance.
    static func renderWindow(pageName: String, toDirectory dir: URL, height: CGFloat = 660) {
        guard !pageName.contains("/") else { return }
        if RenderMode.value("OFFSCREEN") == "1" { OffscreenWindows.start() }
        if pageName == "models-performance" {
            ModelsPerformanceVerification.run(to: dir)
            return
        }
        if pageName == "meeting-controls" {
            MeetingControlsVerification.run(to: dir)
            return
        }
        if pageName == "native-ui" {
            NativeUIVerification.run(to: dir)
            return
        }
        if pageName == "settings-search" {
            SettingsSearchVerification.run(to: dir)
            return
        }
        if pageName == "hud-disco-settings" {
            SettingsSearchVerification.run(to: dir, discoOnly: true)
            return
        }
        if pageName == "hud-styles" {
            SpatialHUDVerification.run(to: dir)
            return
        }
        if pageName == "a11y-audit" {
            AccessibilityAudit.run(to: dir)
            return
        }
        if pageName == "menu" {
            MenuVerification.run(to: dir)
            return
        }
        RenderMode.drawsPicture = true
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Verify CLI settings without changing the user's persisted configuration.
        let suite = "glyvox.render.\(UUID().uuidString)"
        let defaults = DebugScratch.defaults(suite)
        defer { DebugScratch.removeDefaults(suite) }
        let container: AppContainer
        let env = ProcessInfo.processInfo.environment
        let fixtureDirectory = env["GLYVOX_RENDER_HISTORY_COUNT"] == nil ? nil :
            DebugScratch.directory("history-perf")
        defer { if let fixtureDirectory { try? FileManager.default.removeItem(at: fixtureDirectory) } }
        if pageName.hasPrefix("onboarding-") {
            container = PreviewData.container
            // `-verbatim` makes the saved active profile skip refinement, like Verbatim.
            let fullState = String(pageName.dropFirst("onboarding-".count))
            let verbatim = fullState.hasSuffix("-verbatim")
            let state = verbatim ? String(fullState.dropLast("-verbatim".count)) : fullState
            if state == "speech-expanded" || state == "shortcut-expanded" {
                setenv("GLYVOX_RENDER_SETUP_EXPANDED", "1", 1)
            }
            if verbatim { container.profiles.setActive(RefinementProfile.verbatimID) }
            let step: OnboardingProgress.Step = state.hasPrefix("cloud") ? .speech
                : state.hasPrefix("shortcut") ? .shortcut
                : state.hasPrefix("permissions") ? .permissions
                : state.hasPrefix("practice") ? .practice
                : state.hasPrefix("done") ? .done
                : OnboardingProgress.Step(rawValue: state) ?? .speech
            // `cloud` has chosen everything, `cloud-model` still needs a model, `cloud-provider` a provider.
            if state == "cloud-provider" { setenv("GLYVOX_RENDER_SETUP_CLOUD", "1", 1) }
            if state == "cloud" || state == "cloud-model" { container.settings.asr.select(.groq) }
            if state == "cloud" { container.settings.asr.selectModel("whisper-large-v3-turbo") }
            if state.hasPrefix("permissions") {
                setenv("GLYVOX_RENDER_ONBOARDING_PERMISSIONS", state == "permissions-granted" ? "granted"
                       : state == "permissions-partial" ? "partial" : "missing", 1)
            }
            if step == .done {
                // Ready follows practice, which leaves a new user's refinement off. Availability is
                // injected: `done-ai-<availability>` (default available); `done-ai-on` has chosen it.
                let ai = state.hasPrefix("done-ai-") ? String(state.dropFirst("done-ai-".count)) : "available"
                precondition(ai == "on" || AppleIntelligenceRefiner.Availability(rawValue: ai) != nil,
                             "Unknown availability \(ai): the render would show this Mac's own")
                setenv("GLYVOX_RENDER_APPLE_INTELLIGENCE", ai == "on" ? "available" : ai, 1)
                container.settings.llm.select(ai == "on" ? .appleIntelligence : .none)
                // `GLYVOX_RENDER_CLI_TOOLS` and `GLYVOX_RENDER_REFINEMENT_TRIAL` add installed
                // subscription tools and a check's state; `GLYVOX_RENDER_SETUP_EXPANDED=1` opens the other ways.
                if case .confirmed(let kind) = OnboardingRefinementTrial.Phase.rendered { container.settings.llm.select(kind) }
            }
            container.settings.onboarding.present()
            container.settings.onboarding.move(to: step)
            if state == "practice-ready" || state == "practice-success" {
                container.engineStatus.setPreviewState(container.settings.asr.engineID, .ready)
            } else if state == "practice-failed" {
                container.engineStatus.setPreviewState(container.settings.asr.engineID, .failed(String(localized: "The speech model could not be loaded.")))
            }
            if state == "practice-success" {
                container.settings.onboarding.noteDelivery()
            }
            if ["speech-downloading", "practice-downloading", "permissions-downloading", "shortcut-downloading"].contains(state) {
                // Isolated preview progress for a model this fixture has not installed.
                let base = container.settings.asr
                let pending = ModelCatalogue.firstRunEntry.config(from: base)
                let model = pending.kind == .transcribeCpp ? GGUFModelCatalog.model(pending.model) : nil
                let bytes = model?.bytes ?? 1_500_000_000
                // `GLYVOX_RENDER_DOWNLOAD` shows another state of the same download.
                if let stage = env["GLYVOX_RENDER_DOWNLOAD"] {
                    previewDownload(stage, of: pending, in: container.downloads)
                } else {
                    container.downloads.setPreviewProgress(.init(fraction: 0.42, currentFile: model?.filename ?? "AudioEncoder.mlmodelc",
                        receivedBytes: bytes * 42 / 100, totalBytes: bytes), secondsRemaining: 170, for: pending)
                }
                container.settings.onboarding.chooseSpeech(pending)
            }
        } else if let fixtureDirectory {
            do { try HistoryVerification.run() }
            catch { preconditionFailure("History verification failed: \(error)") }
            container = AppContainer(settings: AppSettings(defaults: defaults), dataDirectory: fixtureDirectory)
            let count = min(10_000, max(1, Int(env["GLYVOX_RENDER_HISTORY_COUNT"] ?? "") ?? 200))
            let now = Date()
            for index in 0..<count {
                let phrase = index % 2 == 0 ? "A long dictation should scroll without blocking the interface. " :
                    "這是一段用來驗證歷史記錄捲動效能的文字，包含中文、English 與 emoji 🎙️。"
                let text = index == 0
                    ? String(repeating: "長篇逐字稿包含中文、English 與 emoji 🎙️。收合後只顯示前六行，文字不能蓋住 Show More、版本切換或下方的操作按鈕。\n\n", count: 40)
                    : String(repeating: phrase, count: [1, 4, 20, 160][index % 4])
                _ = try? container.history?.save(DictationRecord(createdAt: now.addingTimeInterval(-Double(index) * 3600),
                    appName: "Notes", mode: "Clean", family: "general", rawTranscript: "um " + text,
                    refinedText: text, finalText: text, asrEngine: "fixture", audioSeconds: 60,
                    asrMs: 100, llmMs: 100, inserted: true))
            }
        } else if env["GLYVOX_RENDER_AUDIO_HISTORY"] == "1" {
            container = PreviewData.container
            container.settings.audioRetention = .week
            container.settings.livePreviewEnabled = env["GLYVOX_RENDER_PREVIEW"] == "1"
            if env["GLYVOX_RENDER_SCRIPT"] == "1" {
                container.settings.outputDestination = .script
                container.settings.outputScriptPath = "/usr/bin/true"
            }
            _ = try? container.history?.save(DictationRecord(mode: "Clean", family: "general",
                rawTranscript: "um please send the report tomorrow", refinedText: "Please send the report tomorrow.",
                finalText: "Please send the report tomorrow.", asrEngine: "preview", audioSeconds: 2,
                asrMs: 100, llmMs: 100, inserted: true), samples: [Float](repeating: 0, count: 32_000))
            if env["GLYVOX_RENDER_DETACHED_AUDIO"] == "1" {
                try? container.history?.deleteHistoryKeepingAudio()
            }
        } else if env["GLYVOX_RENDER_SAMPLE_DATA"] == "1" {
            container = PreviewData.container
            if pageName == "vocabulary", container.dictionary.entries.isEmpty {
                container.dictionary.add(DictionaryEntry(term: "Glyvox", aliases: ["gly vox", "glee vox"]))
                container.dictionary.add(DictionaryEntry(term: "SwiftUI", aliases: ["swift you eye"]))
                container.dictionary.add(DictionaryEntry(term: "TestFlight"))
            }
            // More words than one refinement names (AD-466), with `GLYVOX_RENDER_LLM`.
            if pageName == "vocabulary", let count = env["GLYVOX_RENDER_VOCABULARY_COUNT"].flatMap({ Int($0) }), count > 0 {
                _ = container.dictionary.replaceAll(with: (1...count).map { DictionaryEntry(term: "Project \($0)") })
            }
            // Isolated preview settings; shows provider-dependent actions such as Summarize.
            if let name = env["GLYVOX_RENDER_LLM"], let kind = LLMProviderKind(rawValue: name) { container.settings.llm.select(kind) }
            if let model = env["GLYVOX_RENDER_MODEL"] { container.settings.llm.model = model }
        } else if env["GLYVOX_RENDER_LLM"] != nil || env["GLYVOX_RENDER_ASR"] != nil {
            let settings = AppSettings(defaults: defaults)
            if let name = env["GLYVOX_RENDER_LLM"], let kind = LLMProviderKind(rawValue: name) { settings.llm.select(kind) }
            if let name = env["GLYVOX_RENDER_ASR"], let kind = ASRProviderKind(rawValue: name) { settings.asr.select(kind) }
            if let model = env["GLYVOX_RENDER_ASR_MODEL"] { settings.asr.selectModel(model) }
            // A server set up earlier that gets this provider's key (AD-455), or `own` for its own: the app
            // default's with `GLYVOX_RENDER_ASR=openAICompatible`, otherwise that of a new profile.
            let serverKey = env["GLYVOX_RENDER_ASR_SERVER_KEY"].flatMap { $0 == "own" ? ASRConfig.customKeyRef : ASRProviderKind(rawValue: $0)?.preset?.keyRef }
            let server = serverKey.map { ASRConfig(kind: .openAICompatible, baseURL: "http://studio.example:9000/v1", model: "studio-speech", apiKeyRef: $0) }
            if let server, settings.asr.kind == .openAICompatible {
                (settings.asr.baseURL, settings.asr.model, settings.asr.apiKeyRef) = (server.baseURL, server.model, server.apiKeyRef)
            }
            if let language = env["GLYVOX_RENDER_LANGUAGE"] { settings.asr.language = language }
            if let model = env["GLYVOX_RENDER_MODEL"] { settings.llm.model = model }
            if let provider = env["GLYVOX_RENDER_OPENROUTER_PROVIDER"] {
                settings.llm.openRouterRouting = OpenRouterRouting(providerID: provider,
                    allowFallbacks: env["GLYVOX_RENDER_OPENROUTER_FALLBACK"] == "1")
            }
            if let effort = ProcessInfo.processInfo.environment["GLYVOX_RENDER_EFFORT"].flatMap(ThinkingEffort.init(rawValue:)) {
                settings.llm.thinkingEffort = effort
            }
            if ProcessInfo.processInfo.environment["GLYVOX_RENDER_FAST_MODE"] == "1" { settings.llm.fastMode = true }
            // `ACCESSIBILITY=someApps|none` shows that state without changing this Mac's permissions.
            let access = RenderMode.value("ACCESSIBILITY").flatMap(AccessibilityAccess.init(rawValue:)).flatMap { $0 == .full ? nil : $0 }
            // `AppContainer.shared` holds the lease of the folder itself, and a second copy there
            // could open no History.
            container = AppContainer(settings: settings, dataDirectory: LocalE2E.directory.appendingPathComponent("render"),
                                     permissions: access.map { access in SystemPermissions(checkAccessibility: { access }) })
            if let server, settings.asr.kind != .openAICompatible {
                var profile = container.profiles.addNew()
                profile.speechModel = ProfileSpeechModel(config: server)
                container.profiles.update(profile)
            }
            // Renders create no event tap; this only fills in the shortcut's status.
            if access != nil { container.hotkeys.apply(settings.hotkey) }
        } else {
            container = AppContainer.shared
        }
        // Pinned Models rows (AD-124): <id>,<preset id>/<model id>.
        if let pins = env["GLYVOX_RENDER_PINNED_MODELS"] {
            container.settings.pinnedSpeechModels = Set(pins.split(separator: ",").map(String.init))
        }
        // OpenRouter's date for `GLYVOX_RENDER_MODEL` (AD-342) and `GLYVOX_RENDER_ASR_MODEL` (AD-391), as if it had answered.
        if let day = env["GLYVOX_RENDER_OPENROUTER_DATE"] {
            guard let lastDay = try? Date.ISO8601FormatStyle.iso8601.year().month().day().parse(day) else {
                preconditionFailure("GLYVOX_RENDER_OPENROUTER_DATE takes a day such as 2030-01-15, not \(day)")
            }
            for model in [container.settings.llm.model, container.settings.asr.speechModelID] {
                container.settings.openRouterDates.setPreview(lastDay: lastDay, for: model)
            }
        }
        // Text that is not saved yet, with the reason beside it (AD-326): profiles, base-prompt,
        // language-notes and vocabulary. On models and refinement, an address that waits for Return (AD-467).
        if env["GLYVOX_RENDER_UNSAVED"] == "1" { PreviewData.leaveUnsaved(on: pageName, in: container) }
        // A misheard word that is too short to be replaced, typed but not added (AD-393).
        if pageName == "vocabulary", env["GLYVOX_RENDER_SHORT_WORD"] == "1" {
            container.navigation.drafts.word = "陳"
            container.navigation.drafts.replacement = "Chen"
        }
        // Import Vocabulary (AD-458): `vocabulary-import`, or `-empty`, `-skipped` and `-json` after it.
        let importPreview = pageName.hasPrefix("vocabulary-import") ? PreviewData.importList(on: pageName, in: container) : nil
        container.navigation.sidebarCollapsed = env["GLYVOX_RENDER_SIDEBAR_COLLAPSED"] == "1"
        if let position = env["GLYVOX_RENDER_HUD_TIMER"].flatMap(HUDTimerOptions.Position.init(rawValue:)) {
            container.settings.hudTimer = HUDTimerOptions(isEnabled: true, position: position)
        }
        if env["GLYVOX_RENDER_HUD_DISCO"] == "1" { container.settings.hudDiscoEnabled = true }
        if let intensity = env["GLYVOX_RENDER_HUD_DISCO_INTENSITY"].flatMap(Double.init) {
            container.settings.hudDiscoIntensity = intensity
        }
        if container.isolatedData, env["GLYVOX_RENDER_MEDIA_SPEAKERS"] == "1" {
            container.experiments[.speakerIdentification] = true
        }
        // Shows what Settings says about the shortcuts in the isolated settings (AD-330).
        // Practice pauses them, so none is registered.
        if container.isolatedData, env["GLYVOX_RENDER_SHORTCUTS"] == "1" {
            container.hotkeys.rehearsing = true
            container.hotkeys.applyExtras(container.extraHotkeyBindings)
            container.hotkeys.apply(container.settings.hotkey, triggerDelayMilliseconds: container.settings.triggerDelayMilliseconds)
        }
        // Settings > Updates while Glyvox works (AD-362); the updater itself never starts.
        if container.isolatedData, env["GLYVOX_RENDER_UPDATES"] == "busy" {
            container.pipeline.isProcessingMedia = true
            container.updates.preview()
        }
        // AD-137: a language chosen for the next launch shows Relaunch. Isolated
        // containers keep it in memory, never in the real per-app preference.
        if let code = env["GLYVOX_RENDER_INTERFACE_LANGUAGE"], container.isolatedData {
            container.interfaceLanguage.select(InterfaceLanguage.shipped.first { $0.code == code })
        }
        // `<model row ID>/<language>`: a download that the chosen language keeps out of use.
        if let blocked = env["GLYVOX_RENDER_LANGUAGE_BLOCK"]?.split(separator: "/"), blocked.count == 2,
           let entry = ModelCatalogue.entries.first(where: { $0.id == blocked[0] }) {
            container.languageBlockedModels = [entry.config(from: container.settings.asr).engineID]
            container.settings.asr.language = String(blocked[1])
        }
        if let stage = env["GLYVOX_RENDER_DOWNLOAD"], !pageName.hasPrefix("onboarding-") {
            for entry in ModelCatalogue.entries where entry.isDownloadable {
                let config = entry.config(from: container.settings.asr)
                // A model with a second source stays available, so Models can offer it (AD-252).
                if stage == "unreachable", ModelDownloader.backupBytes(for: config) != nil { continue }
                previewDownload(stage, of: config, in: container.downloads)
            }
        }
        // `many` overflows the list with long names, `missing` saves a device that is gone.
        if let fixture = env["GLYVOX_RENDER_MIC_DEVICES"] {
            let names = fixture == "many"
                ? ["MacBook Pro Microphone", "Studio Display Microphone", "Scarlett 2i2 4th Gen USB",
                   "AirPods Pro de Light", "Logitech BRIO Ultra HD Webcam", "Loopback Audio (Virtual)",
                   "Elgato Wave:3 Microphone"]
                : ["MacBook Pro Microphone"]
            container.microphones.useRenderDevices(
                names.enumerated().map { Microphone(id: AudioDeviceID(100 + $0.offset), uid: "render-\($0.offset)", name: $0.element) },
                systemDefaultID: 100)
            if fixture == "many" {
                container.settings.microphone = MicrophonePreference(uid: "render-2", name: names[2])
            } else if fixture == "missing" {
                container.settings.microphone = MicrophonePreference(uid: "render-gone", name: "Yeti Nano")
            }
        }
        let previewEndpoints = env["GLYVOX_RENDER_OPENROUTER_DATA"].flatMap {
            try? OpenRouterCatalog.decode(Data(contentsOf: URL(fileURLWithPath: $0)))
        }
        if env["GLYVOX_RENDER_BLOCKED"] == "1" {
            container.pipeline.startRecording()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        if let state = env["GLYVOX_RENDER_CLEANUP"] {
            var ready = false
            Task { @MainActor in
                await container.cleanup.execute(.reset, prepare: {}, steps: [
                    .init("files", title: "Files") { container.cleanup.notes.copiesLeft = await container.cloudCopies.finishForReset() },
                    // `running` stays at the step that waits for the settings file (AD-346).
                    .init("settings", title: String(localized: "Resetting preferences")) {
                        guard state == "running" else { return }
                        ready = true
                        try await Task.sleep(for: .seconds(600))
                    },
                    .init("permissions", title: "Permissions") {
                        if state == "failed" || state == "stopped" { throw PermissionResetError(message: "macOS could not reset this app’s permissions. Unlock System Settings and retry.") }
                    }
                ])
                if state == "stopped" { container.stopCleanup() }
                ready = true
            }
            while !ready { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        if env["GLYVOX_RENDER_VERIFY_CLEANUP"] == "1" {
            var result: Bool?
            Task { @MainActor in result = await DataCleanupVerification.run() }
            while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            if result != true { exit(1) }
        }
        if env["GLYVOX_RENDER_VERIFY_MEETING"] == "1" {
            var result: Bool?
            Task { @MainActor in result = await MeetingVerification.run() }
            while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            if result != true { exit(1) }
        }
        if let source = env["GLYVOX_RENDER_PREVIEW_SOURCE"].flatMap(LivePreviewSource.init(rawValue:)) {
            // AD-084: Settings > Live preview with a chosen source (isolated render settings).
            container.settings.livePreviewEnabled = true
            container.settings.livePreviewSource = source
        }
        // AD-379: `meeting-setup` and `meeting-recording` as if FaceTime were open.
        if env["GLYVOX_RENDER_CALL_APP"] == "1" { container.meeting?.readCallApps = { ["com.apple.FaceTime"] } }
        if pageName == "meeting-recording" {
            // AD-084: `text` or `issue` adds the display-only live transcript row.
            let chinese = SystemLanguages.preferred.first?.hasPrefix("zh") == true
            switch env["GLYVOX_RENDER_LIVE_TRANSCRIPT"] {
            case "text":
                container.meeting?.previewRecording(liveText: chinese
                    ? "我們下週一前完成預算審查，然後把最後的數字寄給財務團隊。接下來討論產品發表的時間表"
                    : "We will finish the budget review before Monday, then send the final numbers to the finance team. Next, the launch timeline")
            case "issue":
                container.meeting?.previewRecording(liveIssue: ModelSpeechPreview.unavailableReason(for: ASRConfig(kind: .whisperKit)))
            default:
                container.meeting?.previewRecording()
            }
        }
        let quietDocument: TranscriptDocument?
        if env["GLYVOX_RENDER_MEDIA_QUIET"] == "1", container.isolatedData, let history = container.history {
            quietDocument = try? MediaPreview.seedQuiet(history, in: container)
        } else {
            quietDocument = nil
        }
        if quietDocument == nil, env["GLYVOX_RENDER_MEDIA"] == "1", let history = container.history {
            if pageName == "meetings" {
                try? MediaPreview.seedMeetings(history)
                if RenderMode.value("UNREADABLE") == "1", container.isolatedData { try? MediaPreview.seedUnreadable(history, in: container.dataDirectory) }
            }
            else { try? MediaPreview.seed(history) }
        }
        var openDocument = quietDocument
        if container.isolatedData, RenderMode.value("UNSAVED") == "1", RenderMode.value("MEDIA") == "1", let history = container.history {
            openDocument = try? MediaPreview.leaveUnsaved(history, in: container)
        }
        // `GLYVOX_RENDER_NOTICE=<message>` on Transcribe shows why a recording ended.
        if pageName == "meetings", let notice = RenderMode.value("NOTICE") { container.meeting?.issue = notice }
        // `GLYVOX_RENDER_LANGUAGE_NOTES=edited` edits Chinese and empties English (AD-164),
        // only in isolated render data.
        if RenderMode.value("LANGUAGE_NOTES") == "edited", container.isolatedData {
            container.profiles.setLanguageNotes(["zh": "CHINESE: keep technical terms in English.", "en": ""])
        }
        // `CONFIRM=delete|reset|resetAll` on Profiles, or a cleanup scope on Settings, also saves
        // the question macOS draws as `<page>-confirm-<appearance>.png`. Nothing is answered.
        let confirms = RenderMode.value("CONFIRM") != nil
        if confirms {
            precondition(container.isolatedData, "Confirmations render from isolated data only")
            let profile = container.profiles.addNew()
            container.profiles.addAppRule(.family(.email), profileID: profile.id)
        }
        // Profiles with Choose profile by app on and sample rules (AD-080).
        if pageName == "profiles-by-app" || pageName == "home-by-app" {
            let profiles = container.profiles
            profiles.setChoosesProfileByApp(true)
            profiles.addAppRule(.family(.terminal), profileID: RefinementProfile.verbatimID)
            profiles.addAppRule(.family(.code), profileID: RefinementProfile.cleanID)
            profiles.addAppRule(.app(bundleID: "com.apple.TextEdit"), profileID: RefinementProfile.conciseID, appName: "TextEdit")
            profiles.addAppRule(.app(bundleID: "com.example.removed-editor"), profileID: RefinementProfile.summaryID,
                                appName: "Removed Editor")
            // `RULE_SPEECH=<ASRProviderKind>[:model]` binds TextEdit's profile to that
            // speech model; with the disposable model root it is not installed.
            if let value = RenderMode.value("RULE_SPEECH") {
                let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
                if let kind = ASRProviderKind(rawValue: parts[0]),
                   var concise = profiles.profiles.first(where: { $0.id == RefinementProfile.conciseID }) {
                    var config = container.settings.asr
                    config.select(kind)
                    if parts.count > 1 { config.selectModel(parts[1]) }
                    concise.speechModel = ProfileSpeechModel(config: config)
                    profiles.update(concise)
                }
            }
        }
        let pages: [Page] = pageName == "all" ? Page.allCases
            : [Page(rawValue: pageName == "history-vocabulary" ? Page.history.rawValue : pageName == "profiles-by-app" ? Page.profiles.rawValue : pageName == "home-by-app" ? Page.home.rawValue : pageName) ?? .home]
        for page in pages {
            // `GLYVOX_RENDER_CONTRAST=1` renders the Increase Contrast appearances.
            let highContrast = env["GLYVOX_RENDER_CONTRAST"] == "1"
            for (suffix, appearance) in [("dark", highContrast ? NSAppearance.Name.accessibilityHighContrastDarkAqua : .darkAqua),
                                         ("light", highContrast ? NSAppearance.Name.accessibilityHighContrastAqua : .aqua)] {
                container.navigation.page = page
                let root = Group {
                    if pageName == "meeting-recording", let meeting = container.meeting {
                        MeetingRecordingStatus(meeting: meeting).padding(Theme.pagePadding)
                    } else if pageName.hasPrefix("meeting-") {
                        MeetingSheet().ignoresSafeArea()
                    } else if pageName == "media-import" {
                        MediaImportSheet(request: .file(URL(fileURLWithPath: "/tmp/Interview.m4a")), withTimestamps: false).ignoresSafeArea()
                    } else if pageName == "media-editor" {
                        MediaDocumentEditor(initial: openDocument ?? MediaPreview.document).ignoresSafeArea()
                    } else if pageName == "model-languages" {
                        // AD-145: the model info sheet; `MODEL_LANGUAGES=<catalogue ID>` picks the model,
                        // or `<provider>/<model ID>` a cloud one (AD-269).
                        ModelInfoSheet(info: modelInfo(RenderMode.value("MODEL_LANGUAGES") ?? "qwen3:1.7b")).ignoresSafeArea()
                            .environment(\.controlActiveState, .key)
                            .background(Color(nsColor: .windowBackgroundColor))
                    } else if pageName == "base-prompt" {
                        BaseSystemPromptEditor().ignoresSafeArea()
                    } else if pageName.hasPrefix("vocabulary-import") {
                        VocabularyImportSheet(onAdd: { _ in }, checked: importPreview).ignoresSafeArea()
                    } else if pageName == "prompt-preview" {
                        ProfilePromptPreview(profile: container.profiles.activeProfile).ignoresSafeArea()
                    } else if pageName.hasPrefix("review") {
                        // AD-190: review before pasting, in the interface language:
                        // review-<number|misheard|three|overflow|removal>; `three` focuses its second
                        // row, GLYVOX_RENDER_REVIEW_FOCUS=<row> another (overflow scrolls to it).
                        let name = String(pageName.dropFirst("review".count).drop { $0 == "-" })
                        let state = ReviewSamples.State(rawValue: name) ?? .number
                        let focus = env["GLYVOX_RENDER_REVIEW_FOCUS"].flatMap(Int.init) ?? (state == .three ? 1 : nil)
                        ReviewRender(review: ReviewSamples.review(state), focus: focus)
                            .fixedSize()
                    } else if pageName == "history-review" {
                        HistoryTranscriptionReview().ignoresSafeArea()
                    } else if pageName == "language-notes" {
                        // AD-164: the language notes editor.
                        LanguageNotesEditor().ignoresSafeArea()
                            .environment(\.controlActiveState, .key)
                            .background(Color(nsColor: .windowBackgroundColor))
                    } else if pageName == "cleanup" {
                        DataCleanupProgress().ignoresSafeArea()
                            .environment(\.controlActiveState, .key)
                            .background(Color(nsColor: .windowBackgroundColor))
                    } else if pageName.hasPrefix("onboarding-") {
                        SetupWindowView()
                    } else if pageName.hasPrefix("permission-guide-") {
                        // `permission-guide-<accessibility|microphone>[-granted|-partial]`, `GUIDE_SIDE=left|inside`.
                        let state = pageName.dropFirst("permission-guide-".count)
                        PermissionGuideView(guide: .preview(state.hasPrefix("microphone") ? .microphone : .accessibility,
                                                            side: RenderMode.value("GUIDE_SIDE") == "left" ? .left
                                                                : RenderMode.value("GUIDE_SIDE") == "inside" ? .inside : .right,
                                                            granted: state.hasSuffix("-granted"),
                                                            partial: state.hasSuffix("-partial"))).ignoresSafeArea()
                    } else if pageName == "permissions" {
                        AccessibilityPermissionHelp()
                    } else if pageName == "automation" {
                        ScrollView { AutomationSettings().padding(Theme.pagePadding) }
                            .background(Color(nsColor: .windowBackgroundColor))
                    } else if pageName == "speech-preview" {
                        ScrollView { SpeechPreviewSettings().padding(Theme.pagePadding) }
                            .background(Color(nsColor: .windowBackgroundColor))
                    } else if pageName == "refinement" {
                        ScrollView {
                            PageSection("Refinement") { RefinementSettings() }
                                .padding(Theme.pagePadding)
                        }
                        .background(Color(nsColor: .windowBackgroundColor))
                    } else if pageName == "cloud-details" {
                        // Pricing and performance of every cloud speech model, without reading a key.
                        ScrollView {
                            VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
                                ForEach(EndpointPreset.asr, id: \.kind) { preset in
                                    ForEach(SpeechModelInfo.models(for: preset.kind), id: \.id) { model in
                                        Text(verbatim: model.title).appFont(.title)
                                        CloudModelDetails(preset: preset, model: model, expanded: true)
                                    }
                                }
                            }.padding(Theme.pagePadding)
                        }
                        .background(Color(nsColor: .windowBackgroundColor))
                    } else {
                        MainWindowView(previewOverlay: env["GLYVOX_RENDER_OVERLAY"] == "microphone" ? .microphone : nil,
                                       microphoneRenderLevel: env["GLYVOX_RENDER_OVERLAY"] == "microphone"
                                           ? Float(env["GLYVOX_RENDER_MIC_LEVEL"] ?? "") ?? 0.42 : nil)
                    }
                }.environment(container).environment(\.openRouterPreviewEndpoints, previewEndpoints)
                    .windowAppearance(from: container.settings)
                    // Accessibility display settings as SwiftUI sees them, without changing the system's.
                    .transformEnvironment(\._colorSchemeContrast) { if highContrast { $0 = .increased } }
                    .transformEnvironment(\._accessibilityReduceTransparency) {
                        if env["GLYVOX_RENDER_REDUCE_TRANSPARENCY"] == "1" { $0 = true }
                    }
                    .transformEnvironment(\._accessibilityReduceMotion) {
                        if env["GLYVOX_RENDER_REDUCE_MOTION"] == "1" { $0 = true }
                    }
                let host = NSHostingView(rootView: root)
                let width = Double(env["GLYVOX_RENDER_WIDTH"] ?? "") ?? Double(Theme.windowWidth)
                var frame = NSRect(x: 0, y: 0, width: width, height: Double(env["GLYVOX_RENDER_HEIGHT"] ?? "") ?? height)
                let sheet = ["cleanup", "model-languages", "media-import", "media-editor",
                             "meeting-setup", "meeting-recording", "language-notes", "base-prompt",
                             "prompt-preview", "history-review", "permissions"].contains(pageName)
                    || pageName.hasPrefix("permission-guide-") || pageName.hasPrefix("review") || pageName.hasPrefix("vocabulary-import")
                if sheet {
                    // The sheet sizes to its content; render exactly that size.
                    frame.size = host.fittingSize
                    print("SHEET_SIZE \(pageName) \(suffix) \(Int(frame.width)) x \(Int(frame.height))")
                }
                host.frame = frame
                // The main window's buttons, so their inset is checked in each layout direction.
                let mainWindow = !sheet && !["automation", "speech-preview", "refinement", "cloud-details"].contains(pageName)
                let window = NSWindow(contentRect: frame, styleMask: sheet ? [.borderless]
                                      : mainWindow ? [.titled, .closable, .miniaturizable, .fullSizeContentView] : [.titled, .fullSizeContentView],
                                      backing: .buffered, defer: false)
                window.titlebarAppearsTransparent = true
                window.appearance = NSAppearance(named: appearance)
                window.contentView = host
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(container.settings.llm.kind.isCLI && page == .models ? 3 : 0.3))
                if mainWindow { verifyWindowControls(in: window) }
                if confirms {
                    saveConfirmation(over: window, scope: RenderMode.value("CONFIRM").flatMap(DataCleanupScope.init(rawValue:)),
                                     in: container, to: dir.appendingPathComponent("\(pageName)-confirm-\(suffix).png"))
                }
                if env["GLYVOX_RENDER_SCROLL_BOTTOM"] == "1" {
                    func descendants(_ view: NSView) -> [NSScrollView] {
                        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(descendants)
                    }
                    if let scroll = descendants(host).max(by: { $0.frame.width < $1.frame.width }),
                       let document = scroll.documentView {
                        let y = document.isFlipped ? max(0, document.bounds.height - scroll.contentView.bounds.height) : 0
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                        scroll.reflectScrolledClipView(scroll.contentView)
                        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                    }
                }
                if env["GLYVOX_RENDER_IDLE_CHECK"] == "1" {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                    let start = ProcessInfo.processInfo.systemUptime
                    let cpu = clock()
                    RunLoop.main.run(until: Date().addingTimeInterval(1))
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    print("IDLE_CPU", pageName, suffix, Double(clock() - cpu) / Double(CLOCKS_PER_SEC) / elapsed * 100)
                }
                if env["GLYVOX_RENDER_LIVE"] == suffix {
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                    let liveSeconds = min(300, max(1, Double(env["GLYVOX_RENDER_LIVE_SECONDS"] ?? "") ?? 45))
                    RunLoop.main.run(until: Date().addingTimeInterval(liveSeconds))
                    window.orderOut(nil)
                }
                if env["GLYVOX_RENDER_VERIFY_NAVIGATION"] == "1", page == .history {
                    // Visibility callbacks require an onscreen window.
                    window.makeKeyAndOrderFront(nil)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                    verifyHistoryScrolling(in: host) {
                        saveWindow(host, to: dir.appendingPathComponent("history-scrolled-\(suffix).png"))
                    }
                    if env["GLYVOX_RENDER_HISTORY_COUNT"] != nil { verifyHistoryPerformance(in: host) }
                    verifyPointerFocus()
                    window.orderOut(nil)
                }
                let name = pageName == "all" ? page.rawValue : pageName
                let picture = dir.appendingPathComponent("\(name)-\(suffix).png")
                if pageName == "history-vocabulary" {
                    savePopover(over: window, to: picture) {
                        // The form opens by itself when the page comes back with a word that is not added yet.
                        container.navigation.page = .home
                        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                        Task { await PreviewData.pickWord(in: container); container.navigation.page = page }
                    }
                    container.navigation.drafts.discardCorrection()
                } else {
                    saveWindow(host, to: picture)
                }
                // Two live Settings pages would compete for the next cleanup request.
                if confirms { window.contentView = nil }
            }
        }
    }

    /// One state of a model download, without a transfer. `paused` shows in Models only.
    private static func modelInfo(_ id: String) -> ModelInfo {
        for preset in EndpointPreset.asr {
            for model in SpeechModelInfo.models(for: preset.kind) where id == "\(preset.kind.rawValue)/\(model.id)" {
                var config = ASRConfig()
                config.select(preset.kind)
                config.selectModel(model.id)
                return ModelInfo(preset: preset, model: model, languages: .make(id: id, title: model.title, config: config))
            }
        }
        return ModelInfo(entry: ModelCatalogue.entries.first { $0.id == id } ?? ModelCatalogue.entries[0])
    }

    private static func previewDownload(_ stage: String, of config: ASRConfig, in downloads: ModelDownloadStore) {
        func progress(_ fraction: Double?, _ label: String = "AudioEncoder.mlmodelc/weights/weight.bin", stalled: Bool = false,
                      seconds: Double? = nil, received: Int64? = nil) {
            downloads.setPreviewProgress(.init(fraction: fraction, currentFile: label,
                                               receivedBytes: received ?? fraction.map { Int64($0 * 1_000_000_000) },
                                               totalBytes: fraction == nil ? nil : 1_000_000_000),
                                         isStalled: stalled, secondsRemaining: seconds, for: config)
        }
        func fail(_ error: ModelDownloader.DownloadError) {
            // A failure keeps the bytes that arrived before it.
            progress(0.42)
            downloads.setPreviewFailure(error, for: config)
        }
        switch stage {
        case "paused": break
        case "preparing": progress(nil, "Preparing download…")
        case "unknown": progress(nil, "model.safetensors", received: 12_345_678)
        case "unpacking": progress(nil, "Unpacking…")
        case "stalled": progress(0.42, stalled: true)
        case "offline": fail(.offline)
        case "unreachable": fail(.unreachable)
        case "busy": fail(.busy)
        case "space": fail(.insufficientSpace(required: 1_100_000_000, missing: 410_000_000))
        case "refused": fail(.checksumMismatch)
        case "intercepted": fail(.unexpectedContent)
        default: progress(0.42, seconds: 170)
        }
    }

    /// The question is a sheet of its own, which only an ordered-in window can show.
    private static func saveConfirmation(over window: NSWindow, scope: DataCleanupScope?, in container: AppContainer, to url: URL) {
        window.orderFrontRegardless()
        if let scope { container.navigation.requestedCleanup = scope }
        let deadline = Date().addingTimeInterval(8)
        while window.attachedSheet == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard let sheet = window.attachedSheet, let view = sheet.contentView else { preconditionFailure("No confirmation opened") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        saveWindow(view, to: url)
        window.endSheet(sheet, returnCode: .cancel)
        window.orderOut(nil)
    }

    /// The page with its popover, where AppKit puts it. Past the corner of the screen it
    /// would turn around, so the page waits on the screen for it, transparent to the eye and to clicks.
    private static func savePopover(over window: NSWindow, to url: URL, open: () -> Void) {
        guard RenderMode.value("OFFSCREEN") == "1", let host = window.contentView else { preconditionFailure("This page needs GLYVOX_RENDER_OFFSCREEN=1") }
        var place: NSRect?
        OffscreenWindows.onPopover = { frame in place = place ?? frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY) }
        defer { OffscreenWindows.onPopover = nil }
        window.alphaValue = 0
        window.orderFrontRegardless()
        window.center()
        open()
        let deadline = Date().addingTimeInterval(8)
        while place == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        OffscreenWindows.moveAway(window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let place, let form = window.childWindows?.first?.contentView, let frame = form.superview,
              let page = picture(of: host), let popover = picture(of: frame) else { preconditionFailure("No popover opened") }
        // `cacheDisplay` draws its glass edge as a coloured ring.
        let rect = NSRect(x: place.minX, y: place.maxY - frame.bounds.height, width: frame.bounds.width, height: frame.bounds.height)
        // A popover may reach past the window.
        let size = NSSize(width: max(host.bounds.width, rect.maxX), height: host.bounds.height)
        guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * page.pixelsWide / Int(host.bounds.width),
                                            pixelsHigh: page.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        canvas.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        page.draw(in: host.bounds)
        popover.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        try? canvas.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }

    private static func picture(of view: NSView) -> NSBitmapImageRep? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func saveWindow(_ host: NSView, to url: URL) {
        try? picture(of: host)?.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// The inset window buttons sit 16 points from the leading edge: the left, or the right
    /// in a right-to-left titlebar, where AppKit puts Close outermost.
    private static func verifyWindowControls(in window: NSWindow) {
        guard let close = window.standardWindowButton(.closeButton),
              let minimize = window.standardWindowButton(.miniaturizeButton),
              let bar = close.superview else { preconditionFailure("The main window needs its window buttons") }
        let rightToLeft = window.windowTitlebarLayoutDirection == .rightToLeft
        let leadingInset = rightToLeft ? bar.bounds.width - close.frame.maxX : close.frame.minX
        let topInset = bar.isFlipped ? close.frame.minY : bar.bounds.height - close.frame.maxY
        precondition(abs(leadingInset - Theme.windowControlsInset) < 0.5 && abs(topInset - Theme.windowControlsInset) < 0.5,
                     "Window buttons must be inset 16 points from the leading and top edges")
        precondition(rightToLeft ? minimize.frame.maxX <= close.frame.minX : minimize.frame.minX >= close.frame.maxX,
                     "Minimize must follow Close in the titlebar's direction")
        print("PASS: window controls \(rightToLeft ? "right-to-left" : "left-to-right") close=\(Int(close.frame.minX)) minimize=\(Int(minimize.frame.minX)) width=\(Int(bar.bounds.width))")
    }

    private static func verifyHistoryPerformance(in host: NSView) {
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        let cards = scrollViews(host).max { $0.frame.width < $1.frame.width }!
        HistoryRenderMetrics.reset()
        var times: [Double] = []
        for step in 0..<180 {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                wheel1: step < 120 ? -60 : 60, wheel2: 0, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            let start = CFAbsoluteTimeGetCurrent()
            cards.scrollWheel(with: NSEvent(cgEvent: event)!)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        precondition(HistoryRenderMetrics.currentRecordID.map(HistoryRenderMetrics.timelineVisibleIDs.contains) == true,
                     "The timeline must keep the current record visible")
        let sorted = times.sorted()
        precondition(HistoryRenderMetrics.groupingPasses == 0, "Scrolling must not rebuild the history snapshot")
        precondition(HistoryRenderMetrics.cardBodies < 180, "Timeline tracking invalidated unrelated cards")
        precondition(HistoryRenderMetrics.timelineScrolls <= max(3, HistoryRenderMetrics.recordChanges / 4),
                     "The timeline must not scroll for every current-record change")
        let work = times.reduce(0, +) / Double(times.count) - 1000.0 / 120
        print("HISTORY_PERF mean_work_ms=\(String(format: "%.2f", work)) slow=\(times.filter { $0 > 1000.0 / 60 }.count) samples=\(times.count) p50_ms=\(sorted[sorted.count / 2]) p95_ms=\(sorted[sorted.count * 95 / 100]) max_ms=\(sorted.last!) grouping_passes=\(HistoryRenderMetrics.groupingPasses) grouped_records=\(HistoryRenderMetrics.groupedRecords) card_bodies=\(HistoryRenderMetrics.cardBodies) record_changes=\(HistoryRenderMetrics.recordChanges) timeline_scrolls=\(HistoryRenderMetrics.timelineScrolls)")
    }

    /// Exercise the real SwiftUI scroll views without synthetic global input or user-data writes.
    private static func verifyHistoryScrolling(in host: NSView, captureScrolled: () -> Void) {
        setbuf(stdout, nil)
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
        }
        let views = scrollViews(in: host).sorted {
            $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX
        }
        precondition(views.count == 2, "History verification needs populated history and both scroll columns")
        // The timeline leads the cards: at the left, or the right in a right-to-left layout.
        let rightToLeft = NSApp.userInterfaceLayoutDirection == .rightToLeft
        let timeline = views[rightToLeft ? 1 : 0], cards = views[rightToLeft ? 0 : 1]
        let initialTimelineIDs = HistoryRenderMetrics.timelineVisibleIDs
        precondition(!initialTimelineIDs.isEmpty, "History must expose its visible timestamps")
        func verifyReturnedTimeline() {
            let visible = HistoryRenderMetrics.timelineVisibleIDs
            precondition(!visible.isEmpty && visible.isSubset(of: initialTimelineIDs),
                         "Returning to the top must remove offscreen timestamps from accessibility")
        }
        func wheel(_ view: NSScrollView, delta: Int32) {
            // Deliver directly to the view. No global event posting or Accessibility grant.
            let cgEvent = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: delta, wheel2: 0, wheel3: 0)!
            cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            view.scrollWheel(with: NSEvent(cgEvent: cgEvent)!)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        func scroll(_ view: NSScrollView, toBottom: Bool) {
            let distance = Int32(min(1_000_000, view.documentView?.bounds.height ?? 0))
            wheel(view, delta: toBottom ? -distance : distance)
        }
        // Lazy rows refine their estimated heights after the first jump.
        scroll(cards, toBottom: true)
        scroll(cards, toBottom: true)
        precondition(cards.contentView.bounds.minY > 100, "History did not scroll down")
        precondition(timeline.contentView.bounds.minY > 0, "Timeline did not follow the lower cards")
        precondition(HistoryRenderMetrics.currentRecordID.map(HistoryRenderMetrics.timelineVisibleIDs.contains) == true,
                     "The timeline must reveal the current lower record")
        precondition(HistoryRenderMetrics.timelineVisibleIDs.isDisjoint(with: initialTimelineIDs),
                     "Lower timeline accessibility must exclude the initial timestamps")
        // Capture both moving columns against the fixed filter, before returning to the top.
        captureScrolled()
        scroll(cards, toBottom: false)
        precondition(cards.contentView.bounds.minY <= 1 && timeline.contentView.bounds.minY <= 1,
                     "Returning cards to the top must restore the timeline day heading")
        verifyReturnedTimeline()

        // The first card remains visible across this small movement. Its ID does not change.
        wheel(cards, delta: -10)
        scroll(timeline, toBottom: true)
        precondition(timeline.contentView.bounds.minY > 0, "Timeline must overflow for the edge regression")
        scroll(cards, toBottom: false)
        precondition(timeline.contentView.bounds.minY <= 1,
                     "Top-edge synchronization must work when the first record is already active")
        verifyReturnedTimeline()
        print("PASS: History bottom-to-top and unchanged-first-record synchronization")
        print("PASS: History accessibility removes evicted timeline timestamps")
    }

    private static func verifyPointerFocus() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let editor = NSTextView(frame: NSRect(x: 20, y: 20, width: 200, height: 100))
        window.contentView?.addSubview(editor)
        editor.string = "Keep this selection"
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        precondition(window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 5, length: 4))
        WindowChromeView.BackingView.dismissFocus(in: window, at: editor.convert(NSPoint(x: 30, y: 30), to: nil))
        precondition(window.firstResponder === editor && editor.selectedRange() == NSRange(location: 5, length: 4),
                     "Clicking within the editor must preserve focus and selection")
        WindowChromeView.BackingView.dismissFocus(in: window, at: NSPoint(x: 350, y: 250))
        precondition(window.firstResponder !== editor, "Clicking elsewhere must clear editor focus")
        print("PASS: Pointer focus dismissal preserves active-editor selection")
    }

    /// ImageRenderer does not inherit the application's layout direction; NSHostingView does.
    /// `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES` renders right to left.
    static var appLayoutDirection: LayoutDirection {
        NSApp.userInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }

    // Set both scales so layout uses the same pixel grid as the exported image.
    static func hudRenderer(_ content: some View, flat: Bool) -> ImageRenderer<some View> {
        let scale: CGFloat = 2
        let renderer = ImageRenderer(content: content.environment(\.usesFlatSurfaces, flat)
            .environment(\.displayScale, scale))
        renderer.scale = scale
        return renderer
    }

    static func renderHUD(to url: URL) {
        if let choice = ProcessInfo.processInfo.environment["GLYVOX_RENDER_HUD_IGNORED_PRESS"] {
            return IgnoredPressRender.render(choice, to: url)
        }
        if let choice = ProcessInfo.processInfo.environment["GLYVOX_RENDER_HUD_CANCEL"] {
            return CancelKeyRender.render(choice, to: url)
        }
        let flat = ProcessInfo.processInfo.environment["GLYVOX_RENDER_INTERFACE_STYLE"] != InterfaceStyle.neumorphism.rawValue
        var samples: [Float] = []
        for i in 0..<DictationPipeline.levelHistoryLength {
            let wave = abs(sin(Double(i) * 0.9))
            let dip: Double = (i % 5 == 0) ? 0.4 : 1.0
            // Quiet input (system input volume low): peaks around 0.25.
            samples.append(Float(0.04 + 0.21 * wave * dip))
        }
        let states: [(String, HUDSnapshot)] = [
            ("recording", HUDSnapshot(state: .recording, levels: samples, elapsed: 7.4)),
            ("loading", HUDSnapshot(state: .preparingModel, levels: samples, elapsed: 0)),
            ("transcribing", HUDSnapshot(state: .transcribing, levels: samples, elapsed: 7.4)),
            ("refining", HUDSnapshot(state: .refining, levels: samples, elapsed: 7.4)),
            ("inserting", HUDSnapshot(state: .inserting, levels: samples, elapsed: 7.4)),
            ("failed", HUDSnapshot(state: .failed("Microphone access denied"), levels: [], elapsed: 0)),
            ("failed-long", HUDSnapshot(state: .failed("Transcription failed: the server returned HTTP 429.\nThe selected speech model has reached its request limit. Please retry after 30 seconds.\nRequest ID: fixture-request-END"), levels: [], elapsed: 0)),
            ("failed-cjk", HUDSnapshot(state: .failed("聽寫失敗：無法連線至伺服器。請檢查網路後重試。\n完整原因：連線逾時，沒有收到辨識結果。"), levels: [], elapsed: 0)),
            ("notice", HUDSnapshot(state: .notice(TextInserter.copiedNotice), levels: [], elapsed: 0)),
            // AD-104: Shift-locked send, the Edit target and a held send's flag list.
            ("recording-send", HUDSnapshot(state: .recording, levels: samples, elapsed: 7.4,
                                           badge: String(localized: "Send ↩", comment: "Recording window: Return will be pressed after pasting"))),
            ("recording-edit", HUDSnapshot(state: .recording, levels: samples, elapsed: 7.4,
                                           badge: DictationPipeline.editBadge(characters: 32))),
            // AD-265: the countdown before the limit, its last ten seconds, and the stop.
            ("recording-ending", HUDSnapshot(state: .recording, levels: samples, elapsed: 576,
                                             countdown: .init(remaining: 24, lead: 30))),
            ("recording-ending-soon", HUDSnapshot(state: .recording, levels: samples, elapsed: 593,
                                                  countdown: .init(remaining: 7, lead: 30))),
            ("recording-ending-edit", HUDSnapshot(state: .recording, levels: samples, elapsed: 593,
                                                  countdown: .init(remaining: 7, lead: 30),
                                                  badge: DictationPipeline.editBadge(characters: 32))),
            // AD-378: the shortcut was pressed during processing, and the explanation that follows.
            ("processing-not-recording", HUDSnapshot(state: .transcribing, levels: samples, elapsed: 7.4, notRecording: true)),
            ("notice-not-recorded", HUDSnapshot(state: .notice(DictationPipeline.ignoredPressNotice), levels: [], elapsed: 0)),
            ("transcribing-limit", HUDSnapshot(state: .transcribing, levels: samples, elapsed: 600, stoppedAtLimit: true)),
            ("notice-limit", HUDSnapshot(state: .notice(RecordingLimitStop.setting(seconds: 600).notice), levels: [], elapsed: 0)),
            ("notice-flags", HUDSnapshot(state: .notice(DictationPipeline.heldNotice([
                DictationFlag(kind: .identifier, text: "kubectl", snippet: "…run kubectl apply -f…"),
                DictationFlag(kind: .number, text: "8080", snippet: "…port 8080 on…"),
                DictationFlag(kind: .negation, text: "not", snippet: "…should not restart…"),
            ], handling: .showAndWait)), levels: [], elapsed: 0)),
        ] + (ProcessInfo.processInfo.environment["GLYVOX_RENDER_NOTICE"].map { [("notice-given", HUDSnapshot(state: .notice($0), levels: [], elapsed: 0))] } ?? [])
        var images: [NSImage] = []
        var classicWidths: [String: CGFloat] = [:]
        for style in HUDStyle.visibleStyles {
            for (name, snap) in states {
                let measured = NSHostingView(rootView: IndicatorView(snapshot: snap, style: style)
                    .environment(\.usesFlatSurfaces, flat)).fittingSize
                if snap.state.hudMessage == nil {
                    precondition(abs(measured.height - 34) < 0.5,
                                 "HUD waveform must retain equal six-point outer insets")
                }
                if style == .classic { classicWidths[name] = measured.width }
                print("HUD \(style.rawValue) \(name): \(measured.width) x \(measured.height)")
                let content = IndicatorView(snapshot: snap, style: style)
                    .padding(12)
                    .background(Color(white: 0.93))
                    .environment(\.layoutDirection, appLayoutDirection)
                let renderer = hudRenderer(content, flat: flat)
                if let img = renderer.nsImage { images.append(img) }
            }
            // Timer position names a physical side, in every layout direction.
            for position in HUDTimerOptions.Position.allCases {
                let content = IndicatorView(snapshot: HUDSnapshot(state: .recording, levels: samples, elapsed: 7.4),
                                            style: style, timer: HUDTimerOptions(isEnabled: true, position: position))
                    .padding(12)
                    .background(Color(white: 0.93))
                    .environment(\.layoutDirection, appLayoutDirection)
                let renderer = hudRenderer(content, flat: flat)
                if let img = renderer.nsImage { images.append(img) }
            }
        }
        // Status widths follow each label in every language, never the longest one.
        let labelled = ["transcribing", "refining", "inserting"]
        func captionWidth(_ name: String) -> CGFloat {
            let caption = states.first { $0.0 == name }?.1.state.hudCaption ?? ""
            return (caption as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        }
        for name in labelled {
            precondition(classicWidths["recording"]! < classicWidths[name]!, "A status label must widen the capsule")
            for other in labelled where captionWidth(name) + 1 < captionWidth(other) {
                precondition(classicWidths[name]! < classicWidths[other]!,
                             "HUD width must fit its current status, not reserve the longest label")
            }
        }
        for style in HUDStyle.visibleStyles {
            func size(_ elapsed: Double, timer: HUDTimerOptions = HUDTimerOptions()) -> CGSize {
                NSHostingView(rootView: IndicatorView(snapshot:
                    HUDSnapshot(state: .recording, levels: samples, elapsed: elapsed),
                    style: style, timer: timer).environment(\.usesFlatSurfaces, flat)).fittingSize
            }
            precondition(size(7.4) == size(600), "Disabled timers must not reserve layout space")
            precondition(size(7.4) == CGSize(width: 94, height: 34),
                         "Every visible preset must use the same recording capsule size")
            for position in HUDTimerOptions.Position.allCases {
                let timer = HUDTimerOptions(isEnabled: true, position: position)
                precondition(size(7.4, timer: timer).width > size(7.4).width)
                precondition(size(600, timer: timer).width > size(7.4, timer: timer).width,
                             "A longer timer must grow instead of clipping")
                precondition(size(7.4, timer: timer).height == size(7.4).height)
            }
        }
        print("PASS: all presets fit their optional timer with unchanged capsule height")
        let preview = RecordingHUDView(snapshot: HUDSnapshot(state: .recording, levels: samples, elapsed: 7.4),
            style: .classic, showPreview: true,
            sampleText: "Please send the report tomorrow morning, after the team has reviewed the final numbers.")
            .environment(\.liveTextStill, true)
            .padding(12).background(Color(white: 0.93))
            .environment(\.layoutDirection, appLayoutDirection)
        let previewRenderer = hudRenderer(preview, flat: flat)
        if let rendered = previewRenderer.nsImage { images.append(rendered) }
        // AD-084: model-driven live text (CJK, committed plus provisional tail)
        // and the empty Listening state share the same glass card.
        for sample in ["我們下週一前完成預算審查，然後把最後的數字寄給財務團隊。接下來討論產品發表的時間表",
                       "Short line", nil] as [String?] {
            let view = RecordingHUDView(snapshot: HUDSnapshot(state: .recording, levels: samples, elapsed: 7.4),
                style: .classic, showPreview: true, sampleText: sample)
                .environment(\.liveTextStill, true)
                .padding(12).background(Color(white: 0.93))
                .environment(\.layoutDirection, appLayoutDirection)
            let renderer = hudRenderer(view, flat: flat)
            if let rendered = renderer.nsImage { images.append(rendered) }
        }
        // AD-108: every live-text style, then line counts and text sizes.
        let styleSample = "We finish the budget review before Monday, then send the final numbers to the finance team and plan the launch"
        let liveTextCases = LiveTextOptions.Style.allCases.map { LiveTextOptions(style: $0) }
            + [LiveTextOptions(lines: 1), LiveTextOptions(lines: 4, textSize: .large), LiveTextOptions(textSize: .small)]
        // AD-110: text far longer than the lines shown still ends with its newest
        // words on the bottom line, never an ellipsis.
        let longSample = styleSample + ", then review the hiring plan, book the venue for the offsite in March, "
            + "confirm the catering order and finally END OF THE NEWEST LINE"
        let longCases = [LiveTextOptions(lines: 2), LiveTextOptions(lines: 4)].map { ($0, longSample) }
        for (options, sample) in liveTextCases.map({ ($0, styleSample) }) + longCases {
            let view = RecordingHUDView(snapshot: HUDSnapshot(state: .recording, levels: samples, elapsed: 7.4),
                style: .classic, showPreview: true, liveText: options, sampleText: sample)
                .environment(\.liveTextStill, true)
                .padding(12)
                .background(LinearGradient(colors: [Color(white: 0.95), Color(white: 0.95), Color(white: 0.25)],
                                           startPoint: .leading, endPoint: .trailing))
                .environment(\.layoutDirection, appLayoutDirection)
            let renderer = hudRenderer(view, flat: flat)
            if let rendered = renderer.nsImage { images.append(rendered) }
        }
        // AD-110: each text animation frame by frame. "Live text" has settled; the words
        // after it arrived at time zero and are caught at five moments.
        for reveal in LiveTextOptions.Reveal.allCases where reveal != .none {
            var timeline = LiveTextRevealTimeline(reveal: reveal)
            let first = "Live text"
            let full = first + " arrives with " + reveal.title
            timeline.update(text: first, reveal: reveal, now: -10)
            timeline.update(text: full, reveal: reveal, now: 0)
            let span = max(timeline.end, 0.1)
            let frames = HStack(spacing: 6) {
                ForEach([0.12, 0.3, 0.5, 0.75, 1.05], id: \.self) { fraction in
                    LivePreviewCard.revealText(full, placeholder: full, timeline: timeline)
                        .textRenderer(LiveTextRevealRenderer(now: span * fraction, reveal: reveal, fontSize: 12.5))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background { LiveTextBackground(style: .solid) }
                }
            }
            .padding(10)
            .background(Color(white: 0.42))
            .environment(\.colorScheme, .dark)
            let renderer = hudRenderer(frames, flat: flat)
            if let rendered = renderer.nsImage { images.append(rendered) }
        }
        // A model without live text opens no card, only the brief one-line notice.
        for kind in [ASRProviderKind.qwen3, .whisperKit] {
            let notice = HUDPreviewNotice()
            notice.present(ModelSpeechPreview.recordingNotice(for: ASRConfig(kind: kind)))
            let noticeView = RecordingHUDView(snapshot: HUDSnapshot(state: .recording, levels: samples, elapsed: 7.4),
                style: .classic, showPreview: false, previewNotice: notice)
                .padding(12).background(Color(white: 0.93))
                .environment(\.layoutDirection, appLayoutDirection)
            let noticeRenderer = hudRenderer(noticeView, flat: flat)
            if let rendered = noticeRenderer.nsImage { images.append(rendered) }
        }
        let width = images.map(\.size.width).max() ?? 0
        let height = images.reduce(0) { $0 + $1.size.height }
        let sheet = NSImage(size: NSSize(width: width, height: height))
        sheet.lockFocus()
        var y = height
        for img in images {
            y -= img.size.height
            img.draw(at: NSPoint(x: 0, y: y), from: .zero, operation: .sourceOver, fraction: 1)
        }
        sheet.unlockFocus()
        guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }
}

@MainActor
enum HistoryRenderMetrics {
    static var timelineVisibleIDs: Set<String> = []
    static var currentRecordID: String?
    static var recordChanges = 0
    static var timelineScrolls = 0
    static var groupingPasses = 0
    static var groupedRecords = 0
    static var cardBodies = 0
    static func reset() { groupingPasses = 0; groupedRecords = 0; cardBodies = 0; recordChanges = 0; timelineScrolls = 0 }
}
#endif
