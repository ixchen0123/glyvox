import AppKit
@testable import GlyvoxCore
import XCTest

/// The menu-bar warning (AD-276) shows only while dictation really cannot start.
@MainActor
final class DictationAttentionTests: XCTestCase {
    /// A container that can dictate, except for speech, which each test chooses. The
    /// paused shortcut stands in for a working one: tests never register a real one.
    private func withContainer(microphoneAllowed: Bool = true, accessibility: AccessibilityAccess = .full,
                               _ body: (AppContainer) throws -> Void) rethrows {
        let isolated = IsolatedContainer(microphoneAllowed: microphoneAllowed, accessibility: accessibility)
        defer { isolated.tearDown() }
        let container = isolated.container
        container.hotkeys.suspended = true
        container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
        container.settings.llm.select(.none)
        container.settings.outputDestination = .cursor
        container.settings.microphone = MicrophonePreference(uid: "fixture-main", name: "Fixture Main", channelIndex: 0)
        container.credentialPresence.setPreview(speech: true, refinement: true, for: container)
        try body(container)
    }

    func testPermissionsMicrophoneShortcutAndOutput() {
        withContainer { XCTAssertNil($0.readiness.attention) }
        withContainer(accessibility: .none) { container in
            XCTAssertEqual(container.readiness.attention, .accessibility)
            XCTAssertEqual(container.readiness.attention?.title, "Text insertion isn’t allowed")
            // Copy Only pastes nothing, so it needs no access.
            var profile = container.profiles.activeProfile
            profile.output = ProfileOutput(kind: .copy)
            container.profiles.update(profile)
            XCTAssertNil(container.readiness.attention)
        }
        // Recording is not refused while macOS allows some apps.
        withContainer(accessibility: .someApps) { XCTAssertNil($0.readiness.attention) }
        withContainer(microphoneAllowed: false) { XCTAssertEqual($0.readiness.attention, .microphonePermission) }
        withContainer { container in
            container.settings.microphone = MicrophonePreference(uid: "unplugged", name: "Unplugged")
            XCTAssertEqual(container.readiness.attention, .microphone)
        }
        let unstarted = IsolatedContainer()
        defer { unstarted.tearDown() }
        XCTAssertEqual(unstarted.container.readiness.attention, .shortcut)
    }

    /// Practice pastes into Try It whatever Output says, so a broken script is no reason to warn
    /// then, and missing access is (AD-347).
    func testPracticeIsJudgedByWhereItReallyDelivers() {
        for accessibility in [AccessibilityAccess.full, .none] {
            withContainer(accessibility: accessibility) { container in
                container.settings.outputDestination = .script
                container.settings.outputScriptPath = "/tmp/glyvox-app-tests/deliver.sh"
                measured(container) { $0.scriptIssue = "The script is missing" }
                XCTAssertEqual(container.readiness.attention, .script)
                container.settings.beginOnboardingPractice()
                measured(container) { $0.scriptIssue = "The script is missing" }
                XCTAssertEqual(container.readiness.attention, accessibility == .none ? .accessibility : nil)
                container.settings.endOnboardingPractice()
                XCTAssertEqual(container.readiness.attention, .script)
            }
        }
    }

    func testFactsStillBeingCheckedNeverWarn() {
        withContainer { container in
            // Another provider's key has not been looked for yet.
            container.settings.asr = ASRConfig(kind: .groq, model: "whisper-large-v3", language: "en")
            XCTAssertNil(container.readiness.attention)
            container.credentialPresence.setPreview(speech: false, refinement: true, for: container)
            XCTAssertEqual(container.readiness.attention, .speechKey)

            container.settings.asr = ASRConfig(kind: .senseVoice, language: "en")
            XCTAssertEqual(container.readiness.speechTone, .busy)
            XCTAssertNil(container.readiness.attention)

            container.settings.outputDestination = .script
            container.settings.outputScriptPath = "/tmp/glyvox-app-tests/deliver.sh"
            XCTAssertNil(container.readiness.attention)
        }
    }

    /// States what the background check found for the current settings.
    private func measured(_ container: AppContainer, installed: Bool = true, _ change: (inout SetupFacts.Values) -> Void = { _ in }) {
        var values = SetupFacts.Values()
        values.speechInstalled = installed
        change(&values)
        container.setupFacts.setPreview(values, for: container.setupFactsInputs)
    }

    func testSpeechModelStates() {
        withContainer { container in
            let asr = ASRConfig(kind: .senseVoice, language: "en")
            container.settings.asr = asr
            measured(container, installed: false)
            XCTAssertEqual(container.readiness.attention, .speechModelMissing)
            container.downloads.setPreviewProgress(.init(fraction: 0.4, currentFile: "weights"), secondsRemaining: 60, for: asr)
            XCTAssertEqual(container.readiness.attention, .speechDownloading)
            container.downloads.setPreviewFailure(ModelDownloader.DownloadError.busy, for: asr)
            XCTAssertEqual(container.readiness.attention, .speechModelMissing)
            measured(container)
            XCTAssertNil(container.readiness.attention)

            // The next press loads the model again, so Home reports the failure and the icon does not.
            container.engineStatus.setPreviewState(asr.engineID, .failed("Timed out"))
            XCTAssertEqual(container.readiness.speechTone, .attention)
            XCTAssertNil(container.readiness.attention)

            var retired = container.profiles.activeProfile
            retired.speechModel = ProfileSpeechModel(config: ASRConfig(kind: .transcribeCpp, model: "retired-model"))
            container.profiles.update(retired)
            XCTAssertEqual(container.readiness.attention, .speechModelUnavailable)
        }
        withContainer { container in
            container.settings.asr = ASRConfig(kind: .whisperKit, whisperModel: WhisperModelVariant.allCases.first(where: \.isEnglishOnly)!.rawValue,
                                               language: "zh")
            XCTAssertEqual(container.readiness.attention, .speechLanguage)
        }
    }

    func testCloudModelsKeysAndAddresses() {
        withContainer { container in
            container.credentialPresence.setPreview(.unavailable, for: container.speechConfig.keyRef)
            XCTAssertEqual(container.readiness.attention, .speechKey, "a locked key refuses too")

            // A custom server's key is optional, but its address and model are not.
            container.credentialPresence.setPreview(.missing, for: container.speechConfig.keyRef)
            XCTAssertEqual(container.readiness.attention, .speechKey)
            container.settings.asr = ASRConfig(kind: .openAICompatible, model: "m", language: "en")
            XCTAssertNil(container.readiness.attention)
            container.settings.asr.baseURL = "not a server"
            XCTAssertEqual(container.readiness.attention, .speechEndpoint)
            XCTAssertEqual(container.readiness.speechTone, .attention)
            container.settings.asr.model = " "
            XCTAssertEqual(container.readiness.attention, .speechModelUnchosen)
            XCTAssertEqual(container.readiness.speechDetail, "Model needed")
            XCTAssertEqual(container.readiness.detail(of: .speechModelUnchosen), RecordingPrerequisites.missingSpeechModel)
            // A provider used for the first time says so before it asks for a key (AD-289).
            container.settings.asr = ASRConfig(kind: .groq, language: "en")
            container.credentialPresence.setPreview(.missing, for: container.speechConfig.keyRef)
            XCTAssertEqual(container.readiness.attention, .speechModelUnchosen)
        }
    }

    /// Dictation goes on with the raw transcript when a server does not answer, but
    /// refuses to record without a key, tool, valid address or available system model.
    func testRefinementWarnsOnlyWhenItRefusesRecording() {
        withContainer { container in
            container.settings.llm.select(.openAICompatible)
            XCTAssertEqual(container.readiness.attention, .refinement, "no model is chosen (AD-284)")
            XCTAssertEqual(container.readiness.detail(of: .refinement), RecordingPrerequisites.missingRefinementModel)
            container.settings.llm.model = "fixture-model"
            container.models.llmStatus.set(.unreachable)
            XCTAssertEqual(container.readiness.refinementTone, .attention)
            XCTAssertNil(container.readiness.attention)
            container.settings.llm = LLMConfig(kind: .openAICompatible, baseURL: "not a server")
            XCTAssertEqual(container.readiness.attention, .refinement)

            container.settings.llm.select(.groq)
            container.settings.llm.model = "fixture-model"
            XCTAssertNil(container.readiness.attention, "the key has not been looked for yet")
            container.credentialPresence.setPreview(speech: true, refinement: false, for: container)
            XCTAssertEqual(container.readiness.attention, .refinement)
            container.credentialPresence.setPreview(speech: true, refinement: true, for: container)
            XCTAssertNil(container.readiness.attention)

            container.settings.llm.select(.codex)
            XCTAssertNil(container.readiness.attention, "the tool has not been looked for yet")
            measured(container) { $0.cliMissing = true }
            XCTAssertEqual(container.readiness.attention, .refinement)
            measured(container)
            XCTAssertNil(container.readiness.attention)

            container.settings.llm.select(.appleIntelligence)
            measured(container) { $0.appleIntelligenceIssue = "Turned off." }
            XCTAssertEqual(container.readiness.attention, .refinement)
            XCTAssertEqual(container.readiness.detail(of: .refinement), "Turned off.")
            // A profile that keeps exact words needs none of it.
            container.profiles.setActive(RefinementProfile.verbatimID)
            XCTAssertNil(container.readiness.attention)
        }
    }

    func testOutputsAndKeptRecordings() {
        withContainer { container in
            container.settings.outputDestination = .script
            container.settings.outputScriptPath = "/tmp/glyvox-app-tests/deliver.sh"
            measured(container) { $0.scriptIssue = "Not executable." }
            XCTAssertEqual(container.readiness.attention, .script)
            measured(container)
            XCTAssertNil(container.readiness.attention)

            var profile = container.profiles.activeProfile
            let path = "/tmp/glyvox-app-tests/missing/notes.txt"
            profile.output = ProfileOutput(kind: .file, filePath: path)
            container.profiles.update(profile)
            XCTAssertNil(container.readiness.attention, "the file has not been checked yet")
            measured(container) { $0.files = [.init(path: path, issue: "The folder is missing.")] }
            XCTAssertEqual(container.readiness.attention, .outputFile)
            XCTAssertEqual(container.readiness.detail(of: .outputFile), "The folder is missing.")
            measured(container) { $0.files = [.init(path: path, issue: nil)] }
            XCTAssertNil(container.readiness.attention)

            let output = DictationPipeline.OutputSnapshot(destination: .cursor, scriptPath: "", insertionMethod: container.settings.insertionMethod,
                                                          profileOutput: profile.output)
            for index in 1...DictationPipeline.maximumPendingRecordings {
                XCTAssertNil(container.readiness.attention, "\(index - 1) kept recordings leave room")
                container.pipeline.retain([Float](repeating: 0.1, count: 16_000), context: .empty, target: nil, output: output, issue: "Fixture")
            }
            XCTAssertEqual(container.readiness.attention, .recordings)
        }
    }

    func testAnInactiveShortcutSaysWhatItNeeds() {
        XCTAssertEqual(DictationAttention(inactiveShortcut: .eventTap, accessGranted: false), .partialAccessibility)
        XCTAssertEqual(DictationAttention(inactiveShortcut: .eventTap, accessGranted: true), .reopen)
        XCTAssertEqual(DictationAttention(inactiveShortcut: .carbon, accessGranted: true), .shortcut)
        XCTAssertEqual(DictationAttention(inactiveShortcut: .none, accessGranted: false), .shortcut)
    }

    /// With Choose profile by app on, the app in front decides, as when recording starts.
    func testTheAppInFrontChoosesTheProfile() {
        let mail = FrontmostApplication.App(bundleID: "com.apple.mail", name: "Mail")
        let notes = FrontmostApplication.App(bundleID: "com.apple.Notes", name: "Notes")
        withContainer { container in
            // The chosen profile refines without a key; Mail's keeps exact words.
            container.settings.llm.select(.groq)
            container.settings.llm.model = "fixture-model"
            container.credentialPresence.setPreview(speech: true, refinement: false, for: container)
            container.profiles.addAppRule(.app(bundleID: mail.bundleID), profileID: RefinementProfile.verbatimID, appName: mail.name)
            container.frontmostApp.override(mail)
            XCTAssertEqual(container.readiness.attention, .refinement, "rules are off")
            container.profiles.setChoosesProfileByApp(true)
            XCTAssertNil(container.readiness.attention)
            container.frontmostApp.override(notes)
            XCTAssertEqual(container.readiness.attention, .refinement)
        }
        withContainer { container in
            // The chosen profile works; Mail's needs a missing model and a missing folder.
            let path = "/tmp/glyvox-app-tests/missing/mail.txt"
            var profile = container.profiles.profiles.first { $0.id == RefinementProfile.summaryID }!
            profile.speechModel = ProfileSpeechModel(config: ASRConfig(kind: .senseVoice, language: "en"))
            profile.output = ProfileOutput(kind: .file, filePath: path)
            container.profiles.update(profile)
            container.profiles.addAppRule(.app(bundleID: mail.bundleID), profileID: profile.id, appName: mail.name)
            container.profiles.setChoosesProfileByApp(true)
            container.frontmostApp.override(notes)
            let inputs = container.setupFactsInputs
            XCTAssertEqual(inputs.files, [path], "measured before Mail comes to the front")
            XCTAssertNil(container.readiness.attention)
            container.frontmostApp.override(mail)
            XCTAssertEqual(container.setupFactsInputs, inputs, "switching apps measures nothing new")
            XCTAssertNil(container.readiness.attention, "nothing has been measured yet")
            let speech = container.settings.speechConfig(for: profile)
            measured(container) {
                $0.files = [.init(path: path, issue: nil)]
                $0.ruleSpeech = [.init(config: speech, installed: false)]
            }
            XCTAssertEqual(container.readiness.attention, .speechModelMissing)
            measured(container) {
                $0.files = [.init(path: path, issue: "The folder is missing.")]
                $0.ruleSpeech = [.init(config: speech, installed: true)]
            }
            XCTAssertEqual(container.readiness.attention, .outputFile)
            container.frontmostApp.override(notes)
            XCTAssertNil(container.readiness.attention)
        }
    }

    /// The menu measures the real file rule off the main actor, like the script's.
    func testMeasuringAMissingFolder() {
        let missing = TestScratch.directory.appendingPathComponent(UUID().uuidString).appendingPathComponent("notes.txt").path
        XCTAssertNotNil(SetupFacts.measure(.init(speech: ASRConfig(kind: .openAI), llm: LLMConfig(kind: .openAI), files: [missing])).files.first?.issue)
        let present = TestScratch.directory.appendingPathComponent("notes.txt").path
        XCTAssertNil(SetupFacts.measure(.init(speech: ASRConfig(kind: .openAI), llm: LLMConfig(kind: .openAI), files: [present])).files.first?.issue)
    }

    func testAProblemMustLastBeforeItShowsAndLeavesAtOnce() async {
        let (stream, settled) = AsyncStream.makeStream(of: Void.self)
        let monitor = DictationAttentionMonitor(settle: {
            for await _ in stream { return }
            throw CancellationError()
        })
        monitor.update(.microphone)
        await Task.yield()
        XCTAssertNil(monitor.shown)
        // The latest reason shows, without starting the wait again.
        monitor.update(.speechKey)
        settled.yield()
        for _ in 0..<1_000 where monitor.shown == nil { await Task.yield() }
        XCTAssertEqual(monitor.shown, .speechKey)
        monitor.update(.shortcut)
        XCTAssertEqual(monitor.shown, .shortcut)
        monitor.update(nil)
        XCTAssertNil(monitor.shown)

        // A blip that ends during the wait never shows.
        monitor.update(.microphone)
        monitor.update(nil)
        settled.yield()
        for _ in 0..<100 { await Task.yield() }
        XCTAssertNil(monitor.shown)
    }

    func testTheIconNamesTheReasonAndStaysATemplate() async {
        for attention in DictationAttention.allCases {
            XCTAssertTrue(MenuTitle.fits(attention.title), attention.title)
        }
        let icon = MenuBarIcon.attention(label: "Glyvox, needs attention.")
        XCTAssertTrue(icon.isTemplate)
        XCTAssertEqual(icon.accessibilityDescription, "Glyvox, needs attention.")
        XCTAssertLessThanOrEqual(icon.size.height, 18, "fits a 22-point menu bar")
        XCTAssertLessThanOrEqual(icon.size.width, 20)
        withContainer { XCTAssertEqual($0.menuBarImage.accessibilityDescription, "Glyvox") }
    }
}
