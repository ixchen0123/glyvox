import GlyvoxCore
import XCTest

/// How Home's setup card, hero and sidebar footer map in-memory state to rows.
/// Facts are never measured here: unmeasured local files read as Checking.
@MainActor
final class SetupReadinessTests: XCTestCase {
    /// Runs `body` with a fresh isolated container and removes its data afterwards.
    private func withContainer(_ body: (AppContainer) throws -> Void) rethrows {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        try body(isolated.container)
    }

    /// Each row with a fresh container: refinement off is inactive, an unmeasured local model is
    /// Checking, cloud speech without a key needs attention, the microphone needs its device and
    /// channel, and cursor output follows Accessibility while scripts wait for their check.
    func testReadinessRowsForRefinementSpeechMicrophoneAndOutput() {
        withContainer { container in
            container.settings.llm.select(.none)
            let readiness = container.readiness
            XCTAssertEqual(readiness.refinementTone, .inactive)
            XCTAssertEqual(readiness.refinementDetail, "Off · raw text")
            XCTAssertFalse(readiness.refinementNeedsKey)
        }

        withContainer { container in
            XCTAssertEqual(container.settings.llm.kind, .none, "A new setup starts with refinement off")
            container.settings.llm.select(.openAICompatible)
            XCTAssertTrue(container.readiness.refinementNeedsModel)
            XCTAssertEqual(container.readiness.refinementTone, .attention)
            XCTAssertTrue(container.readiness.refinementDetail.contains("Model needed"), container.readiness.refinementDetail)
            container.profiles.setActive(RefinementProfile.verbatimID)
            XCTAssertFalse(container.readiness.refinementNeedsModel, "Verbatim uses no model")
        }

        withContainer { container in
            container.settings.asr = ASRConfig(kind: .senseVoice, language: "en")
            let readiness = container.readiness
            XCTAssertEqual(readiness.speechTone, .busy)
            XCTAssertEqual(readiness.speechDetail, "Checking model files…")
            XCTAssertFalse(readiness.speechInstalled)
        }

        withContainer { container in
            container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
            XCTAssertNotNil(ASRProviderKind.openAI.preset)
            let readiness = container.readiness
            XCTAssertFalse(readiness.speechKeyPresent, "presence is never read in tests")
            XCTAssertEqual(readiness.speechTone, .attention)
            XCTAssertEqual(readiness.speechDetail, "API key missing or locked")
        }

        withContainer { container in
            let readiness = { container.readiness }
            container.settings.microphone = MicrophonePreference(uid: "fixture-main", name: "Fixture Main", channelIndex: 1)
            XCTAssertTrue(readiness().microphoneReady)
            XCTAssertEqual(readiness().microphoneDetail, "Fixture Main")

            container.settings.microphone = MicrophonePreference(uid: "fixture-main", name: "Fixture Main", channelIndex: 2)
            XCTAssertFalse(readiness().microphoneReady)
            XCTAssertEqual(readiness().microphoneDetail, "Selected input channel is unavailable")

            container.settings.microphone = MicrophonePreference(uid: "unplugged", name: "Unplugged")
            XCTAssertFalse(readiness().microphoneReady)
            XCTAssertEqual(readiness().microphoneDetail, "Selected microphone is unavailable")
        }

        withContainer { container in
            container.settings.outputDestination = .cursor
            XCTAssertTrue(container.readiness.outputReady)
            container.settings.outputDestination = .script
            container.settings.outputScriptPath = "/tmp/glyvox-app-tests/deliver.sh"
            let readiness = container.readiness
            XCTAssertEqual(readiness.scriptTone, .busy)
            XCTAssertEqual(readiness.scriptDetail, "Checking script…")
            // A script still being checked is not counted as a setup step.
            XCTAssertTrue(readiness.outputReady)
        }

        for access in [AccessibilityAccess.none, .someApps] {
            let isolated = IsolatedContainer(accessibility: access)
            defer { isolated.tearDown() }
            isolated.container.settings.outputDestination = .cursor
            XCTAssertFalse(isolated.container.readiness.outputReady)
            XCTAssertEqual(isolated.container.missingSetupStep == nil, false)
        }
    }

    /// A download of the model dictation uses reads as in progress, never as ready: nothing can
    /// be dictated until it ends. A failure names its reason; stopping is not a failure.
    func testAnUnfinishedSpeechDownloadStaysASetupStep() {
        typealias Failure = ModelDownloader.DownloadError
        withContainer { container in
            let asr = ASRConfig(kind: .senseVoice, language: "en")
            container.settings.asr = asr
            container.settings.llm.select(.none)
            container.settings.outputDestination = .cursor
            container.settings.microphone = MicrophonePreference(uid: "fixture-main", name: "Fixture Main", channelIndex: 0)
            let readiness = { container.readiness }
            // Only the shortcut, which an unstarted container never registers.
            XCTAssertEqual(readiness().setupIssueCount, 1)
            XCTAssertNil(readiness().speechDownload)

            container.downloads.setPreviewProgress(.init(fraction: 0.42, currentFile: "weights"), secondsRemaining: 170, for: asr)
            XCTAssertEqual(readiness().speechTone, .busy)
            XCTAssertEqual(readiness().speechDetail, "Downloading, 42.0% · About 3 min left")
            XCTAssertEqual(readiness().setupIssueCount, 2)
            XCTAssertEqual(ReadinessChecks(container: container).all.first { $0.id == "speech" }?.state, .problem)

            container.downloads.setPreviewFailure(Failure.busy, for: asr)
            XCTAssertEqual(readiness().speechTone, .attention)
            XCTAssertEqual(readiness().speechDetail, Failure.busy.localizedDescription)
            XCTAssertEqual(readiness().speechDownload, .failed(Failure.busy.localizedDescription, canRetry: true))
            XCTAssertEqual(readiness().setupIssueCount, 2)

            container.downloads.setPreviewFailure(CancellationError(), for: asr)
            XCTAssertNil(readiness().speechDownload)

            // Another model's failure never blocks dictation.
            container.downloads.setPreviewFailure(Failure.busy, for: ASRConfig(kind: .parakeet))
            XCTAssertEqual(readiness().setupIssueCount, 1)
        }
    }

    /// Without kept recordings there are no pipeline blockers; the summary and footer count setup steps.
    func testNoBlockersWithoutKeptRecordingsAndSummaryAndFooterCountSetupSteps() {
        withContainer { container in
            let readiness = container.readiness
            XCTAssertTrue(readiness.blockers.isEmpty)
            XCTAssertFalse(readiness.recordingsBlocked)
        }

        withContainer { container in
            container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
            container.settings.llm.select(.none)
            container.settings.outputDestination = .cursor
            container.settings.microphone = MicrophonePreference(uid: "fixture-main", name: "Fixture Main", channelIndex: 0)
            let readiness = container.readiness
            // The container is never started, so the shortcut is inactive; the cloud key is missing.
            XCTAssertFalse(container.hotkeys.isActive)
            XCTAssertEqual(readiness.setupIssueCount, 2)
            XCTAssertEqual(readiness.issueCount, 2)
            XCTAssertEqual(readiness.summary, "2 setup steps need attention")
            XCTAssertEqual(String(localized: readiness.footerTitle), "Finish Setup")
        }
    }

    /// Home offers the guide only for what the guide can fix: the app's speech model or key, and
    /// the two permissions.
    func testHomeOffersTheGuideOnlyForWhatItCanFix() {
        func measured(_ container: AppContainer, installed: Bool) {
            var values = SetupFacts.Values()
            values.speechInstalled = installed
            container.setupFacts.setPreview(values, for: container.setupFactsInputs)
        }

        withContainer { container in
            let asr = ASRConfig(kind: .senseVoice, language: "en")
            container.settings.asr = asr
            container.settings.outputDestination = .cursor
            XCTAssertNil(container.readiness.guidedStep, "Files still being checked are not missing")
            measured(container, installed: true)
            // The shortcut is off and the microphone is unplugged, which the guide cannot change.
            container.settings.microphone = MicrophonePreference(uid: "unplugged", name: "Unplugged")
            XCTAssertGreaterThan(container.readiness.setupIssueCount, 0)
            XCTAssertNil(container.readiness.guidedStep)

            measured(container, installed: false)
            XCTAssertEqual(container.readiness.guidedStep, .speech)
            container.downloads.setPreviewProgress(.init(fraction: 0.4, currentFile: "weights"), secondsRemaining: 60, for: asr)
            XCTAssertNil(container.readiness.guidedStep, "The model is on its way")
            container.downloads.setPreviewFailure(ModelDownloader.DownloadError.busy, for: asr)
            XCTAssertEqual(container.readiness.guidedStep, .speech)

            // Setup changes the app's model, never the one a profile chose for itself.
            var profile = container.profiles.activeProfile
            profile.speechModel = ProfileSpeechModel(config: ASRConfig(kind: .parakeet, language: "en"))
            container.profiles.update(profile)
            measured(container, installed: false)
            XCTAssertEqual(container.readiness.speechTone, .attention)
            XCTAssertNil(container.readiness.guidedStep)
        }

        withContainer { container in
            container.settings.asr = ASRConfig(kind: .groq, model: "whisper-large-v3", language: "en")
            XCTAssertNil(container.readiness.guidedStep, "The key has not been looked for yet")
            container.credentialPresence.setPreview(.missing, for: container.speechConfig.keyRef)
            XCTAssertEqual(container.readiness.guidedStep, .speech)
            container.credentialPresence.setPreview(.unavailable, for: container.speechConfig.keyRef)
            XCTAssertNil(container.readiness.guidedStep, "A locked key is not missing")
            container.credentialPresence.setPreview(speech: true, refinement: false, for: container)
            container.settings.llm.select(.openAI)
            XCTAssertEqual(container.readiness.refinementTone, .attention)
            XCTAssertNil(container.readiness.guidedStep, "Refinement is set up in Models")
        }

        for (microphone, access) in [(false, AccessibilityAccess.full), (true, .none), (true, .someApps)] {
            let isolated = IsolatedContainer(microphoneAllowed: microphone, accessibility: access)
            defer { isolated.tearDown() }
            let container = isolated.container
            container.settings.asr = ASRConfig(kind: .senseVoice, language: "en")
            container.settings.outputDestination = .cursor
            measured(container, installed: true)
            XCTAssertEqual(container.readiness.guidedStep, .permissions)
            container.settings.outputDestination = .script
            measured(container, installed: true)
            XCTAssertEqual(container.readiness.guidedStep, microphone ? nil : .permissions, "A script needs no Accessibility")
        }
    }

    /// Finish Setup resumes the guide, or opens a finished one where something is missing. The
    /// answer Set Up Later gave still keeps later launches quiet.
    func testFinishSetupOpensTheMissingStepAndKeepsLaunchesQuiet() {
        for (left, expected) in [(OnboardingProgress.Step.welcome, OnboardingProgress.Step.welcome),
                                 (.speech, .speech), (.permissions, .permissions), (.practice, .permissions), (.done, .permissions)] {
            let isolated = IsolatedContainer(accessibility: .none)
            defer { isolated.tearDown() }
            let container = isolated.container, progress = container.settings.onboarding
            container.settings.asr = ASRConfig(kind: .senseVoice, language: "en")
            container.settings.outputDestination = .cursor
            var values = SetupFacts.Values()
            values.speechInstalled = true
            container.setupFacts.setPreview(values, for: container.setupFactsInputs)
            progress.present()
            progress.move(to: left)
            progress.dismiss(missingEssentials: true)
            XCTAssertFalse(progress.isPresented)

            XCTAssertTrue(container.resumeSetup())
            XCTAssertTrue(progress.isPresented)
            XCTAssertEqual(progress.step, expected, "left at \(left)")
            // Closing the window instead of choosing Set Up Later leaves no new answer.
            XCTAssertFalse(progress.shouldPresentOnLaunch(missingEssentials: true))
        }

        withContainer { container in
            container.settings.asr = ASRConfig(kind: .senseVoice, language: "en")
            XCTAssertFalse(container.resumeSetup(), "Nothing the guide could fix")
            XCTAssertFalse(container.settings.onboarding.isPresented)
        }
    }
}
