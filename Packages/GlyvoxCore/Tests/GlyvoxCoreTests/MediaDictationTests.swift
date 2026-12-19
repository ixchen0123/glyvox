#if os(macOS)
import XCTest
@testable import GlyvoxCore

@MainActor
final class MediaDictationTests: XCTestCase {
    private struct Speech: Transcriber {
        let id = "media-dictation"
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            XCTAssertEqual(samples.count, 32 * 16_000, "Use one dictation, not the 25-second media decoder")
            XCTAssertNil(hints.language, "Parakeet detects the language automatically")
            XCTAssertTrue(hints.vocabulary.contains("Glyvox"))
            return Transcript(text: "Please check glide vox today", engine: id, latencyMs: 1)
        }
    }

    private struct Cleanup: Refiner {
        let id = "media-cleanup"
        func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            XCTAssertEqual(request.transcript, "Please check glide vox today")
            XCTAssertTrue(request.context.recentDictations.isEmpty)
            return RefineResult(text: request.transcript + ".", engine: id, latencyMs: 1, promptVersion: "test")
        }
    }

    private func wait(_ runner: MediaJobRunner, seconds: Double = 5) async throws -> TranscriptDocument {
        let deadline = Date().addingTimeInterval(seconds)
        while runner.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        if runner.isBusy { runner.cancel(); XCTFail("Timeout"); throw MediaError.busy }
        return try XCTUnwrap(runner.document, runner.issue ?? "")
    }

    private func fixture() throws -> (URL, AppSettings, HistoryStore) {
        let suite = "media-dictation-\(UUID())"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let history = try HistoryStore(directory: directory)
        addTeardownBlock {
            try history.close()
            try FileManager.default.removeItem(at: directory)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.useAppContext = true
        settings.asr = ASRConfig(kind: .parakeet, language: "en")
        settings.llm = LLMConfig(kind: .openAI)
        return (directory, settings, history)
    }

    func testFileAndRecordingShareDictationWithoutDeliveryOrSpeakerWork() async throws {
        let (root, settings, history) = try fixture()
        let dictionary = DictionaryStore(directory: root)
        dictionary.add(.init(term: "Glyvox", aliases: ["glide vox"]))
        let profiles = ProfileStore(directory: root)
        profiles.setActive(profiles.add(.init(name: "Review", instructions: "Keep the words.")).id)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil },
            transcriberBuilder: { _ in Speech() }, refinerBuilder: { _ in Cleanup() })
        let pipeline = DictationPipeline(settings: settings, dictionary: dictionary, profiles: profiles,
            history: history, factory: factory, insertText: { _, _, _ in XCTFail(); return .init(method: .accessibility, notice: nil) },
            requestMicrophoneAccess: { XCTFail(); return false })
        let runner = MediaJobRunner(history: history, directory: root, factory: factory,
            windowDecoder: { _, _, _ in XCTFail(); return [] }, speakerDecoder: { _, _ in XCTFail(); return [] })
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32 * 16_000), source: .imported)
        let url = try XCTUnwrap(history.audioURL(for: asset))
        let plain = pipeline.mediaDictation(refine: false)
        XCTAssertEqual(plain.selection.engineID, settings.asr.engineID)
        runner.importFile(url, configuration: .init(), dictation: plain)
        let first = try await wait(runner)
        XCTAssertEqual(first.stage, .completed, runner.issue ?? "")
        XCTAssertEqual(first.originalText, "Please check glide vox today")
        XCTAssertEqual(first.text, "Please check Glyvox today")
        XCTAssertEqual(first.completedSeconds, 32)
        XCTAssertFalse(first.configuration.identifySpeakers)
        XCTAssertFalse(first.configuration.usesSegmentTiming)
        XCTAssertNil(first.configuration.dictation?.refinement)
        XCTAssertEqual(try TranscriptExport.data(first, format: .txt), Data(first.text.utf8))
        XCTAssertEqual(try TranscriptExport.data(first, format: .txt, original: true), Data(first.originalText.utf8))
        XCTAssertThrowsError(try TranscriptExport.data(first, format: .srt))
        XCTAssertFalse(MeetingSummaryPrompt.sections(for: first).joined().contains("Unknown speaker"))
        XCTAssertEqual(try history.document(id: first.id)?.configuration.dictation, plain.selection)

        let refined = pipeline.mediaDictation(refine: true)
        XCTAssertNotNil(refined.selection.refinement)
        runner.transcribeRecording(asset, configuration: .init(), dictation: refined)
        let second = try await wait(runner)
        XCTAssertEqual(second.text, "Please check Glyvox today.", runner.issue ?? "")
        XCTAssertEqual(second.originalText, first.originalText)
        XCTAssertEqual(try history.count(), 0)
        XCTAssertNil(pipeline.lastOutcome)
        XCTAssertNil(pipeline.reviewOutcome)
        XCTAssertFalse(pipeline.isBusy)
    }

    func testResumeCannotSilentlyChangeModelOrUseTimedPath() async throws {
        let (root, settings, history) = try fixture()
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil })
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: root),
            profiles: ProfileStore(directory: root), history: nil, factory: factory)
        let asset = try history.saveRecording(samples: Array(repeating: 0, count: 16_000), source: .imported)
        var config = MediaConfiguration(identifySpeakers: false)
        let original = pipeline.mediaDictation(refine: false)
        config.dictation = original.selection
        let doc = try history.createDocument(asset: asset, title: "Pause", configuration: config)
        let runner = MediaJobRunner(history: history, directory: root, factory: factory,
            windowDecoder: { _, _, _ in XCTFail(); return [] })
        settings.asr = ASRConfig(kind: .openAI)
        let other = pipeline.mediaDictation(refine: false)
        XCTAssertTrue(other.selection.uploadsAudio)
        for selection in [nil, other] {
            runner.resume(id: doc.id, dictation: selection)
            let deadline = Date().addingTimeInterval(5)
            while runner.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(runner.issue, MediaProcessingCopy.changed)
            XCTAssertEqual(try history.document(id: doc.id), doc)
        }
        runner.resume(id: doc.id, dictation: original)
        let empty = try await wait(runner)
        XCTAssertEqual(empty.stage, .completed)
        XCTAssertTrue(empty.text.isEmpty)
    }

    func testPauseDuringSecondDictationResumesOnlyUnfinishedSamples() async throws {
        let (root, settings, history) = try fixture()
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil })
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: root),
            profiles: ProfileStore(directory: root), history: nil, factory: factory)
        let count = 601 * 16_000
        let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: count), source: .imported)
        let selection = pipeline.mediaDictation(refine: false).selection
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        let first = MediaDictationRequest(selection: selection) { samples, onRefining in
            if samples.count < 30 * 16_000 {
                onRefining()
                // Remain suspended until the runner cancels. The test checks the signal, not elapsed time.
                try await Task.sleep(for: .seconds(15))
                XCTFail("Cancelled section must not finish")
            }
            return .init(raw: "First", final: "First.", notice: nil)
        }
        runner.transcribeRecording(asset, configuration: .init(), dictation: first)
        let deadline = Date().addingTimeInterval(8)
        while runner.isBusy && !runner.isRefining && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(runner.isRefining)
        runner.cancel()
        let partial = try await wait(runner)
        XCTAssertEqual(partial.stage, .paused)
        XCTAssertTrue((590...598).contains(partial.completedSeconds))
        XCTAssertEqual(partial.text, "First.")
        let remaining = count - Int((partial.completedSeconds * 16_000).rounded())
        let second = MediaDictationRequest(selection: selection) { samples, _ in
            XCTAssertEqual(samples.count, remaining)
            return .init(raw: "Second", final: "Second.", notice: nil)
        }
        runner.resume(id: partial.id, dictation: second)
        let completed = try await wait(runner)
        XCTAssertEqual(completed.stage, .completed)
        XCTAssertEqual(completed.completedSeconds, 601)
        XCTAssertEqual(completed.originalText, "First\nSecond")
        XCTAssertEqual(completed.text, "First.\nSecond.")
    }

    func testOfflineNanoDictationImport() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["GLYVOX_MEDIA_DICTATION_WAV"], env["GLYVOX_E2E_MODEL_ROOT"]?.hasPrefix("/") == true else {
            throw XCTSkip("Requires an isolated model root and a speech fixture")
        }
        let (root, settings, history) = try fixture()
        settings.asr = ASRConfig(kind: .transcribeCpp, model: "cohere-transcribe-2.0-nano")
        settings.llm = LLMConfig(kind: .none)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil })
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: root),
            profiles: ProfileStore(directory: root), history: nil, factory: factory)
        try await factory.prepare(settings.asr)
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        let start = Date()
        runner.importFile(URL(fileURLWithPath: file), configuration: .init(), dictation: pipeline.mediaDictation(refine: false))
        let result = try await wait(runner, seconds: 180)
        print("NANO seconds=\(result.completedSeconds) elapsed=\(Date().timeIntervalSince(start)) characters=\(result.text.count)")
        XCTAssertEqual(result.stage, .completed)
        XCTAssertFalse(result.text.isEmpty)
        XCTAssertEqual(try history.count(), 0)
        await factory.unloadAll()
    }
}
#endif
