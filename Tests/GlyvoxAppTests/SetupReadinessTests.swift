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
            XCTAssertEqual(readiness.refinementDetail, "Off · original transcript")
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
}
