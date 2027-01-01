import GlyvoxCore
import XCTest

/// AD-288: Transcribe on a recording starts at once unless the setup sheet has something to ask.
@MainActor
final class QuickTranscriptionTests: XCTestCase {
    private struct Speech: Transcriber {
        let id = "quick-transcription"
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            Transcript(text: "Send the notes on Friday", engine: id, latencyMs: 1)
        }
    }

    private func fixture() throws -> (IsolatedContainer, AppContainer, RecordingAsset) {
        let isolated = IsolatedContainer(transcriber: { _ in Speech() })
        addTeardownBlock { @MainActor in isolated.tearDown() }
        let container = isolated.container
        container.settings.asr = ASRConfig(kind: .parakeet, language: "en")
        let asset = try XCTUnwrap(container.history).saveRecording(samples: Array(repeating: 0.125, count: 32_000), source: .meeting)
        return (isolated, container, asset)
    }

    func testALocalModelStartsTextOnlyWithoutRefinement() async throws {
        let (_, container, asset) = try fixture()
        container.settings.llm = LLMConfig(kind: .openAI, model: "fixture")
        XCTAssertFalse(container.transcriptionAsksFirst)
        let awake = AwakeCount()
        container.keepAwake = { awake.hold() }
        let started = await container.startTranscription(of: asset, isReady: { _ in true })
        XCTAssertTrue(started)
        XCTAssertEqual(awake.holds, 1, "Leaving the Mac does not stop the work")
        let media = try XCTUnwrap(container.media)
        await media.finished()
        XCTAssertEqual([awake.holds, awake.started], [0, 1])
        let document = try XCTUnwrap(try container.history?.documents().first)
        XCTAssertEqual(document.stage, .completed, media.issue ?? "")
        XCTAssertEqual(document.recordingID, asset.id)
        XCTAssertEqual(document.textForCopy(original: false), "Send the notes on Friday")
        XCTAssertNotNil(document.configuration.dictation, "Text only")
        XCTAssertNil(document.configuration.dictation?.refinement)
        XCTAssertFalse(container.settings.transcribesWithTimestamps)
    }

    func testTheSheetAsksBeforeUploadsDownloadsTimestampsAndUnusableSetups() async throws {
        let (_, container, asset) = try fixture()
        func starts(ready: Bool = true) async -> Bool { await container.startTranscription(of: asset, isReady: { _ in ready }) }

        let missing = await starts(ready: false)
        XCTAssertFalse(missing, "The model is not downloaded")
        container.settings.transcribesWithTimestamps = true
        XCTAssertTrue(container.transcriptionAsksFirst)
        let timed = await starts()
        XCTAssertFalse(timed)
        container.settings.transcribesWithTimestamps = false

        for config in [ASRConfig(kind: .soniox, model: "stt-async-v6"), ASRConfig(kind: .parakeet, language: "zh"),
                       ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:8000/v1", model: "")] {
            container.settings.asr = config
            XCTAssertTrue(container.transcriptionAsksFirst, config.kind.rawValue)
            let started = await starts()
            XCTAssertFalse(started, config.kind.rawValue)
        }
        // The profile's own model decides, as it does for dictation.
        container.settings.asr = ASRConfig(kind: .parakeet, language: "en")
        XCTAssertFalse(container.transcriptionAsksFirst)
        let changed = await container.startTranscription(of: asset, isReady: { _ in
            await MainActor.run { container.settings.asr = ASRConfig(kind: .parakeet, language: "fr") }
            return true
        })
        XCTAssertFalse(changed, "The setup changed while the files were checked")
        XCTAssertEqual(try container.history?.documents().count, 0)
        XCTAssertEqual(container.media?.isBusy, false)
    }

    func testTheProgressLineAddsOnlyAMeasuredTime() {
        XCTAssertEqual(TranscriptionProgressText.line("Transcribing…", secondsRemaining: nil), "Transcribing…")
        XCTAssertEqual(TranscriptionProgressText.line("Transcribing…", secondsRemaining: 170), "Transcribing… · About 3 min left")
        XCTAssertEqual(TranscriptionProgressText.line("Transcribing…", secondsRemaining: 25), "Transcribing… · Less than a minute left")
    }
}
