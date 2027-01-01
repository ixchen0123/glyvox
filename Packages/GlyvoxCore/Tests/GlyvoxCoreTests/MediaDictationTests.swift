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

    private func waitUntilIdle(_ runner: MediaJobRunner, seconds: Double = 20) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while runner.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        if runner.isBusy { runner.cancel(); XCTFail("Still transcribing after \(Int(seconds)) seconds"); throw MediaError.busy }
    }

    private func wait(_ runner: MediaJobRunner, seconds: Double = 20) async throws -> TranscriptDocument {
        try await waitUntilIdle(runner, seconds: seconds)
        return try XCTUnwrap(runner.document, runner.issue ?? "")
    }

    private func fixture() throws -> (URL, AppSettings, HistoryStore) {
        let suite = "media-dictation-\(UUID())"
        let directory = TestScratch.directory.appendingPathComponent(suite)
        let history = try HistoryStore(directory: directory)
        addTeardownBlock {
            try history.close()
            try FileManager.default.removeItem(at: directory)
            TestScratch.removeDefaults(suite)
        }
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.useAppContext = true
        settings.asr = ASRConfig(kind: .parakeet, language: "en")
        settings.llm = LLMConfig(kind: .openAI, model: "fixture-model")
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

    func testCancelImportBeforeDocumentCreationDoesNotAdvertiseResume() async throws {
        let (root, _, history) = try fixture()
        let source = root.appendingPathComponent("source.wav")
        try WAVEncoder.encode(samples: Array(repeating: 0.125, count: 16_000)).write(to: source)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil })
        let runner = MediaJobRunner(history: history, directory: root, factory: factory,
            credentialReader: { _ in XCTFail(); return nil },
            windowDecoder: { _, _, _ in XCTFail("Cancelled import reached ASR"); return [] },
            speakerDecoder: { _, _ in XCTFail("Cancelled import reached speaker detection"); return [] })

        // Both calls run on the main actor before the import task can create a checkpoint.
        runner.importFile(source, configuration: .init())
        XCTAssertFalse(runner.canPause, "Nothing of the file is kept yet")
        runner.cancel()
        try await waitUntilIdle(runner)
        XCTAssertNil(runner.document)
        XCTAssertNil(runner.issue)
        XCTAssertTrue(try history.documents().isEmpty)
        XCTAssertTrue(try history.recordings(source: .imported).entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testTheAppsTimedTranscriptsUseItsChineseScript() async throws {
        let (root, _, history) = try fixture()
        var script = ChineseScript.traditional
        let runner = MediaJobRunner(history: history, directory: root,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil }),
            credentialReader: { _ in XCTFail(); return nil },
            windowDecoder: { _, offset, _ in [.init(start: offset, end: offset + 1, text: "这个")] },
            speakerDecoder: { _, _ in [] }, chineseScript: { script })
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32_000), source: .meeting)
        runner.transcribeRecording(asset, configuration: .init(identifySpeakers: false), title: "Meeting")
        // A change after the start belongs to the next transcription.
        script = .simplified
        try await waitUntilIdle(runner)
        XCTAssertNil(runner.issue)
        let saved = try XCTUnwrap(history.documents().first)
        XCTAssertEqual(saved.configuration.chineseScript, .traditional)
        XCTAssertEqual(saved.text, "這個")
        XCTAssertEqual(saved.originalText, "这个")
    }

    /// AD-394: names saved in Vocabulary were right in dictation and wrong in subtitles.
    func testTimedTranscriptsUseVocabularyAndKeepTheOriginal() async throws {
        let (root, _, history) = try fixture()
        var entries = [DictionaryEntry(term: "Glyvox", aliases: ["glide vox"]), DictionaryEntry(term: "數據庫", aliases: ["數據褲"])]
        let runner = MediaJobRunner(history: history, directory: root,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil }),
            credentialReader: { _ in XCTFail(); return nil },
            windowDecoder: { _, offset, _ in
                // The name is split over two words, and the Chinese one only fits once it is converted.
                return [.init(start: offset, end: offset + 1, text: "glide"), .init(start: offset + 1, end: offset + 2, text: " vox 数据裤")]
            }, speakerDecoder: { _, _ in [] }, chineseScript: { .traditional }, dictionary: { entries })
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 40 * 16_000), source: .meeting)
        runner.transcribeRecording(asset, configuration: .init(identifySpeakers: false), title: "Meeting")
        // A change after the start belongs to the next transcription.
        entries = []
        let first = try await wait(runner)
        XCTAssertNil(runner.issue)
        func trimmed(_ texts: [String]) -> [String] { texts.map { $0.trimmingCharacters(in: .whitespaces) } }
        XCTAssertEqual(trimmed(first.turns.map(\.text)), ["Glyvox 數據庫", "Glyvox 數據庫"])
        XCTAssertEqual(trimmed(first.turns.map(\.originalText)), ["glide vox 数据裤", "glide vox 数据裤"])
        XCTAssertEqual(first.words.map(\.text).joined(), first.turns.map(\.originalText).joined())
        for format in [TranscriptExport.Format.txt, .srt, .vtt] {
            let edited = String(decoding: try TranscriptExport.data(first, format: format), as: UTF8.self)
            XCTAssertTrue(edited.contains("Glyvox 數據庫"), edited)
            XCTAssertFalse(edited.contains("glide"), edited)
            let original = String(decoding: try TranscriptExport.data(first, format: format, original: true), as: UTF8.self)
            XCTAssertTrue(original.contains("glide vox 数据裤"), original)
        }
        XCTAssertTrue(first.textForCopy(original: false).contains("Glyvox"))
        XCTAssertTrue(MeetingSummaryPrompt.sections(for: first).joined().contains("Glyvox"))

        // The next one has no vocabulary, and the finished one stays as it was.
        runner.transcribeRecording(asset, configuration: .init(identifySpeakers: false), title: "Meeting")
        let second = try await wait(runner)
        XCTAssertEqual(trimmed(second.turns.map(\.text)), ["glide vox 數據褲", "glide vox 數據褲"])
        XCTAssertEqual(try history.document(id: first.id), first)
    }

    /// Reading the file takes a while, and Vocabulary can change meanwhile.
    func testAnImportedFileUsesTheVocabularyOfItsStart() async throws {
        let (root, _, history) = try fixture()
        let source = root.appendingPathComponent("source.wav")
        try WAVEncoder.encode(samples: Array(repeating: 0.125, count: 2 * 16_000)).write(to: source)
        let entries = Locked([DictionaryEntry(term: "Glyvox", aliases: ["glide vox"])])
        let runner = MediaJobRunner(history: history, directory: root,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil }),
            credentialReader: { _ in XCTFail(); return nil },
            windowDecoder: { _, offset, _ in [.init(start: offset, end: offset + 1, text: "glide vox")] },
            speakerDecoder: { _, _ in [] }, dictionary: { entries.value })
        runner.importFile(source, configuration: .init(identifySpeakers: false))
        XCTAssertTrue(runner.isImporting)
        entries.value = []
        let first = try await wait(runner)
        XCTAssertEqual(first.text.trimmingCharacters(in: .whitespaces), "Glyvox", runner.issue ?? "")
        XCTAssertEqual(first.originalText.trimmingCharacters(in: .whitespaces), "glide vox")

        // Nothing of the last job is left for the next one.
        runner.importFile(source, configuration: .init(identifySpeakers: false))
        entries.value = [DictionaryEntry(term: "Glyvox", aliases: ["glide vox"])]
        let second = try await wait(runner)
        XCTAssertEqual(second.text.trimmingCharacters(in: .whitespaces), "glide vox", runner.issue ?? "")
    }

    func testAResumedTranscriptUsesTheVocabularyOfNowThroughout() async throws {
        let (root, _, history) = try fixture()
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 3 * 16_000), source: .meeting)
        // It paused while Vocabulary had another spelling.
        var paused = try history.createDocument(asset: asset, title: "Meeting", configuration: .init(identifySpeakers: false))
        paused.stage = .paused
        paused.completedSeconds = 1
        paused.words = [.init(start: 0, end: 1, text: "Ask glide vox")]
        paused.rebuildTurns()
        paused.turns[0].editedText = "Ask Glidevox"
        paused = try history.updateDocument(paused)
        let entries = Locked([DictionaryEntry(term: "Glyvox", aliases: ["glide vox"])])
        let runner = MediaJobRunner(history: history, directory: root,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil }),
            windowDecoder: { _, _, _ in [.init(start: 2.8, end: 3, text: "glide vox again")] },
            speakerDecoder: { _, _ in [] }, dictionary: { entries.value })
        runner.resume(id: paused.id)
        entries.value = []
        let done = try await wait(runner)
        XCTAssertEqual(done.stage, .completed, runner.issue ?? "")
        XCTAssertEqual(done.turns.map(\.text).joined(separator: " ").split(separator: " "), ["Ask", "Glyvox", "Glyvox", "again"])
        XCTAssertEqual(done.words.map(\.start), [0, 2.8])
    }

    func testAProvidersTimedTranscriptUsesVocabulary() async throws {
        let (root, _, history) = try fixture()
        let runner = MediaJobRunner(history: history, directory: root,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil }),
            credentialReader: { _ in XCTFail(); return nil }, dictionary: { [.init(term: "Glyvox", aliases: ["glide vox"])] })
        runner.cloudTranscriber = { _, _, _ in [.init(start: 0, end: 0.5, text: "Open"), .init(start: 0.5, end: 1, text: " glide vox")] }
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 16_000), source: .meeting)
        runner.transcribeRecording(asset, configuration: .init(engine: .soniox, identifySpeakers: false), title: "Meeting")
        let done = try await wait(runner)
        XCTAssertEqual(done.text, "Open Glyvox", runner.issue ?? "")
        XCTAssertEqual(done.originalText, "Open glide vox")
    }

    func testMissingAudioLeavesCheckpointIntactAndRestoredFileResumesAtSavedOffset() async throws {
        let (root, _, history) = try fixture()
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32_000), source: .meeting)
        let source = try XCTUnwrap(history.audioURL(for: asset))
        let moved = root.appendingPathComponent("moved.wav")
        var saved = try history.createDocument(asset: asset, title: "Meeting", configuration: .init(identifySpeakers: true))
        saved.stage = .paused
        saved.completedSeconds = 1
        saved.words = [.init(start: 0, end: 1, text: "First")]
        saved.rebuildTurns()
        saved.issue = "Previous checkpoint"
        saved = try history.updateDocument(saved)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil })
        let runner = MediaJobRunner(history: history, directory: root, factory: factory,
            credentialReader: { _ in XCTFail(); return nil },
            windowDecoder: { samples, offset, _ in
                XCTAssertEqual(offset, 1)
                XCTAssertEqual(samples.count, 16_000)
                return [.init(start: 1, end: 2, text: " Second")]
            }, speakerDecoder: { _, duration in [.init(start: 0, end: duration, speaker: "1")] })

        try FileManager.default.moveItem(at: source, to: moved)
        for withoutSpeakers in [true, false] {
            runner.resume(id: saved.id, withoutSpeakers: withoutSpeakers)
            try await waitUntilIdle(runner)
            XCTAssertEqual(runner.issue, MediaError.unavailable.localizedDescription)
            XCTAssertNil(runner.document)
            XCTAssertEqual(try history.document(id: saved.id), saved, "Even the revision and earlier issue must survive")
        }

        try FileManager.default.moveItem(at: moved, to: source)
        saved.title = "Updated while paused"
        saved = try history.updateDocument(saved)
        runner.resume(id: saved.id)
        let completed = try await wait(runner)
        XCTAssertEqual(completed.title, saved.title)
        XCTAssertEqual(completed.stage, .completed)
        XCTAssertEqual(completed.completedSeconds, 2)
        XCTAssertEqual(completed.words.map(\.text), ["First", " Second"])
        XCTAssertTrue(completed.configuration.identifySpeakers)
        XCTAssertTrue(completed.diarizationComplete)
        XCTAssertNil(completed.issue)
        XCTAssertEqual(try history.document(id: saved.id), completed)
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
        settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe")
        let other = pipeline.mediaDictation(refine: false)
        XCTAssertTrue(other.selection.uploadsAudio)
        for selection in [nil, other] {
            runner.resume(id: doc.id, dictation: selection)
            try await waitUntilIdle(runner)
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
        let hearsSecond = Locked(false)
        let first = MediaDictationRequest(selection: selection, recognize: { samples in
            if samples.count < 30 * 16_000 {
                hearsSecond.withLock { $0 = true }
                // Remain suspended until the runner cancels. The test checks the signal, not elapsed time.
                try await Task.sleep(for: .seconds(15))
                XCTFail("Cancelled section must not finish")
            }
            return .init(raw: "First", text: "First.")
        }, refine: { .init(text: $0) })
        runner.transcribeRecording(asset, configuration: .init(), dictation: first)
        try await waitUntil("the second dictation is heard") { !runner.isBusy || hearsSecond.value }
        XCTAssertTrue(runner.isBusy)
        runner.cancel()
        let partial = try await wait(runner)
        XCTAssertEqual(partial.stage, .paused)
        XCTAssertTrue((590...598).contains(partial.completedSeconds))
        XCTAssertEqual(partial.text, "First.")
        let remaining = count - Int((partial.completedSeconds * 16_000).rounded())
        let second = MediaDictationRequest(selection: selection, recognize: { samples in
            XCTAssertEqual(samples.count, remaining)
            return .init(raw: "Second", text: "Second.")
        }, refine: { .init(text: $0) })
        runner.resume(id: partial.id, dictation: second)
        let completed = try await wait(runner)
        XCTAssertEqual(completed.stage, .completed)
        XCTAssertEqual(completed.completedSeconds, 601)
        XCTAssertEqual(completed.originalText, "First\nSecond")
        XCTAssertEqual(completed.text, "First.\nSecond.")
    }

    /// What the fake speech model and the fake refinement were asked, and how refinement answers.
    private struct Desk: Sendable {
        enum Answer { case waits, works, fails }
        let heard = Locked<[Int]>([]), refined = Locked<[String]>([])
        let answer = Locked(Answer.waits)
        /// How the first requests are answered, before `answer` counts.
        let first = Locked<[Answer]>([])
        let words = Locked("Please check glide vox today")
        let onHeard = Locked<(@Sendable () throws -> Void)?>(nil)
        /// What refinement answers instead of the words with a full stop.
        let reply = Locked<String?>(nil)
    }
    private struct DeskSpeech: Transcriber {
        let id = "desk-speech"
        let desk: Desk
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            desk.heard.withLock { $0.append(samples.count) }
            try desk.onHeard.value?()
            return Transcript(text: desk.words.value, engine: id, latencyMs: 1)
        }
    }
    private struct DeskCleanup: Refiner {
        let id = "desk-cleanup"
        let desk: Desk
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            desk.refined.withLock { $0.append(request.transcript) }
            let first = desk.first.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            while (first ?? desk.answer.value) == .waits { try await Task.sleep(for: .milliseconds(5)) }
            if (first ?? desk.answer.value) == .fails { throw RefinerError.incompleteOutput }
            return RefineResult(text: desk.reply.value ?? request.transcript + ".", engine: id, latencyMs: 1, promptVersion: "test")
        }
    }
    private func pipeline(_ desk: Desk, _ root: URL, _ settings: AppSettings) -> (DictationPipeline, EngineFactory) {
        let dictionary = DictionaryStore(directory: root)
        dictionary.add(.init(term: "Glyvox", aliases: ["glide vox"]))
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil },
            transcriberBuilder: { _ in DeskSpeech(desk: desk) }, refinerBuilder: { _ in DeskCleanup(desk: desk) })
        return (DictationPipeline(settings: settings, dictionary: dictionary, profiles: ProfileStore(directory: root),
                                  history: nil, factory: factory), factory)
    }

    /// AD-473: text from Transcribe is refined like a dictation, so a number refinement changed goes back too.
    func testAChangedNumberIsPutBackInTranscribe() async throws {
        let (root, settings, history) = try fixture()
        let desk = Desk()
        desk.words.withLock { $0 = "please check glide vox at six today" }
        desk.reply.withLock { $0 = "Please check Glyvox at seven today." }
        desk.answer.withLock { $0 = .works }
        let (pipeline, factory) = pipeline(desk, root, settings)
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32 * 16_000), source: .imported)
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        runner.transcribeRecording(asset, configuration: .init(), dictation: pipeline.mediaDictation(refine: true))
        let completed = try await wait(runner)
        XCTAssertEqual(completed.stage, .completed, runner.issue ?? "")
        XCTAssertEqual(completed.text, "Please check Glyvox at six today.")
        XCTAssertEqual(completed.originalText, "please check glide vox at six today")
    }

    /// AD-413: stopped while its words were refined, a section was sent to the speech model again.
    func testStoppingDuringRefinementKeepsTheWordsAndResumeOnlyRefinesThem() async throws {
        let (root, settings, history) = try fixture()
        let desk = Desk()
        let (pipeline, factory) = pipeline(desk, root, settings)
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32 * 16_000), source: .imported)
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        runner.transcribeRecording(asset, configuration: .init(), dictation: pipeline.mediaDictation(refine: true))
        try await waitUntil("the words are refined") { !runner.isBusy || !desk.refined.value.isEmpty }
        XCTAssertTrue(runner.isRefining, runner.issue ?? "")

        // What a crash would leave now.
        let saved = try XCTUnwrap(try history.document(id: XCTUnwrap(runner.document?.id)))
        XCTAssertEqual(saved.stage, .transcribing)
        XCTAssertEqual(saved.unrefinedTurn, 0)
        XCTAssertEqual(saved.completedSeconds, 32)
        XCTAssertFalse(saved.transcriptionComplete)
        XCTAssertEqual(saved.originalText, "Please check glide vox today")
        XCTAssertEqual(saved.text, "Please check Glyvox today", "Vocabulary applies before refinement ends")

        runner.cancel()
        let paused = try await wait(runner)
        XCTAssertEqual(paused.stage, .paused)
        XCTAssertEqual(paused.unrefinedTurn, 0)
        XCTAssertEqual(try TranscriptExport.data(paused, format: .txt), Data("Please check Glyvox today".utf8))
        let json = String(decoding: try TranscriptExport.data(paused, format: .json), as: UTF8.self)
        XCTAssertFalse(json.contains("unrefinedTurn"), "The exported format does not change")

        desk.answer.withLock { $0 = .works }
        runner.resume(id: paused.id, dictation: pipeline.mediaDictation(refine: true))
        let completed = try await wait(runner)
        XCTAssertEqual(completed.stage, .completed, runner.issue ?? "")
        XCTAssertNil(completed.unrefinedTurn)
        XCTAssertNil(completed.issue)
        XCTAssertEqual(completed.turns.count, 1)
        XCTAssertEqual(completed.originalText, "Please check glide vox today")
        XCTAssertEqual(completed.text, "Please check Glyvox today.")
        XCTAssertEqual(desk.heard.value, [32 * 16_000], "The speech is sent once")
        XCTAssertEqual(desk.refined.value, Array(repeating: "Please check glide vox today", count: 2))
    }

    private static let threeSentences = ["We all met on Monday morning.", "Anna wrote the whole new plan.", "Ben will send it out today."]

    /// AD-440: Apple Intelligence could not finish ten minutes of speech in one request, and nothing of
    /// it was refined. Each part is saved, so Resume goes on after the last one.
    func testALongSectionIsRefinedInPartsAndResumeGoesOnAfterTheLastOne() async throws {
        let (root, settings, history) = try fixture()
        let desk = Desk(), sentences = Self.threeSentences
        desk.words.withLock { $0 = sentences.joined(separator: " ") }
        desk.first.withLock { $0 = [.works] }
        let (pipeline, factory) = pipeline(desk, root, settings)
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32 * 16_000), source: .imported)
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        var request = pipeline.mediaDictation(refine: true)
        request.refinedAtOnce = 32
        runner.transcribeRecording(asset, configuration: .init(), dictation: request)
        try await waitUntil("the second part is refined") { !runner.isBusy || desk.refined.value.count == 2 }
        XCTAssertTrue(runner.isRefining, runner.issue ?? "")

        // What a crash would leave now.
        let saved = try XCTUnwrap(try history.document(id: XCTUnwrap(runner.document?.id)))
        XCTAssertEqual(saved.unrefinedTurn, 0)
        XCTAssertEqual(saved.refinedPart, .init(turn: 0, end: sentences[0].count + 1, text: sentences[0] + ".", outcome: .init(refined: true)))
        XCTAssertEqual(saved.text, desk.words.value)

        runner.cancel()
        let paused = try await wait(runner)
        XCTAssertEqual(paused.stage, .paused)
        XCTAssertEqual(paused.refinedPart, saved.refinedPart)
        let json = String(decoding: try TranscriptExport.data(paused, format: .json), as: UTF8.self)
        XCTAssertFalse(json.contains("refinedPart"), "The exported format does not change")

        desk.answer.withLock { $0 = .works }
        runner.resume(id: paused.id, dictation: request)
        let completed = try await wait(runner)
        XCTAssertEqual(completed.stage, .completed, runner.issue ?? "")
        XCTAssertNil(completed.unrefinedTurn)
        XCTAssertNil(completed.refinedPart)
        XCTAssertNil(completed.issue)
        XCTAssertEqual(completed.originalText, desk.words.value)
        XCTAssertEqual(completed.text, sentences.map { $0 + "." }.joined(separator: " "))
        XCTAssertEqual(desk.heard.value.count, 1, "The speech is sent once")
        XCTAssertEqual(desk.refined.value, [sentences[0], sentences[1], sentences[1], sentences[2]])
    }

    /// AD-440: one part that fails leaves only its own words as recognized.
    func testAPartThatFailsKeepsItsWordsAndTheOthersAreRefined() async throws {
        let (root, settings, history) = try fixture()
        let desk = Desk(), sentences = Self.threeSentences
        desk.words.withLock { $0 = sentences.joined(separator: " ") }
        desk.first.withLock { $0 = [.works, .fails, .works] }
        let (pipeline, factory) = pipeline(desk, root, settings)
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32 * 16_000), source: .imported)
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        var request = pipeline.mediaDictation(refine: true)
        request.refinedAtOnce = 32
        runner.transcribeRecording(asset, configuration: .init(), dictation: request)
        let completed = try await wait(runner)
        XCTAssertEqual(completed.stage, .completed, runner.issue ?? "")
        XCTAssertEqual(completed.text, "\(sentences[0]). \(sentences[1]) \(sentences[2]).")
        XCTAssertEqual(completed.issue?.hasPrefix("Part of the text couldn’t be refined; that part is shown as raw text."), true, completed.issue ?? "nil")
        XCTAssertNil(completed.unrefinedTurn)
        XCTAssertEqual(desk.refined.value, sentences)
    }

    /// AD-440: a recording over ten minutes has several sections. One that failed was called all of the
    /// text, and after a pause nothing said that its words are as recognized.
    func testAFinishedRecordingSaysWhetherAllOrSomeOfItIsRaw() async throws {
        let failure = RefinementOutcome(failure: "No answer."), refined = RefinementOutcome(refined: true)
        let all = "Refinement failed; the raw text is shown. No answer.", some = "Part of the text couldn’t be refined; that part is shown as raw text." + " No answer."
        let (root, settings, history) = try fixture()
        let (pipeline, factory) = pipeline(Desk(), root, settings)
        let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: 601 * 16_000), source: .imported)
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        for (outcomes, notice) in [([failure, refined], some), ([refined, failure], some), ([failure, failure], all), ([refined, refined], nil)] {
            for pauses in [false, true] {
                let heard = Locked(0), waits = Locked(pauses)
                let request = MediaDictationRequest(selection: pipeline.mediaDictation(refine: true).selection, recognize: { _ in
                    if heard.value == 1, waits.value { waits.withLock { $0 = false }; try await Task.sleep(for: .seconds(3600)) }
                    let outcome = outcomes[heard.withLock { $0 += 1; return $0 - 1 }]
                    return .init(raw: "Words", text: "Words", refinement: .init(run: { .init(text: "Words", outcome: outcome) }))
                }, refine: { .init(text: $0) })
                runner.transcribeRecording(asset, configuration: .init(), dictation: request)
                if pauses {
                    try await waitUntil("the second section is heard") { !runner.isBusy || !waits.value }
                    runner.cancel()
                    let paused = try await wait(runner)
                    XCTAssertEqual(paused.stage, .paused)
                    runner.resume(id: paused.id, dictation: request)
                }
                let completed = try await wait(runner)
                XCTAssertEqual(completed.stage, .completed, runner.issue ?? "")
                XCTAssertEqual(completed.turns.count, 2)
                XCTAssertEqual(completed.issue, notice, "\(outcomes) \(pauses)")
                XCTAssertEqual(try history.document(id: completed.id)?.issue, notice)
            }
        }
    }

    /// AD-440: only the system model gets parts, and only where nothing but cleanup is asked for.
    func testOnlyPlainCleanupByAppleIntelligenceIsDivided() throws {
        let (root, settings, _) = try fixture()
        let (pipeline, _) = pipeline(Desk(), root, settings)
        XCTAssertNotEqual(settings.llm.kind, .appleIntelligence)
        XCTAssertNil(pipeline.mediaDictation(refine: true).refinedAtOnce)
        settings.llm.kind = .appleIntelligence
        XCTAssertNotNil(pipeline.mediaDictation(refine: true).refinedAtOnce)
        XCTAssertNil(pipeline.mediaDictation(refine: true, profileID: RefinementProfile.summaryID).refinedAtOnce)
    }

    /// AD-440: a section gets time for what its model has to write, and never less than a dictation.
    func testRefinementOfASectionGetsTimeByItsLength() {
        func limit(_ text: String, _ dictation: Double = 20) -> Double { RefinementParts.timeLimit(for: text, dictation: dictation) }
        XCTAssertEqual(limit(""), 20)
        XCTAssertLessThan(limit("Please check glide vox today"), 21)
        XCTAssertEqual(limit(String(repeating: "會", count: 1_500)), 120)
        XCTAssertEqual(limit(String(repeating: "會", count: 9_000)), 300)
        XCTAssertEqual(limit(String(repeating: "會", count: 9_000), 400), 400, "A longer choice of the person stays")
    }

    func testPartsEndWithSentencesAndLoseNothing() {
        let texts = [
            "We met on Monday. Dr. Lee paid $3.50 for it! Did Anna write the plan? Ben will send it today. Nobody else came, so we left early.",
            "今天先整理報價單。明天下午三點開會！誰要負責聯絡客戶？林小姐說她可以。最後請大家確認地址，謝謝。",
            "今日は十時に始めました。参加者は三人です。次の会議はいつですか？来週の水曜日です。よろしくお願いします。",
            "오늘 회의는 열 시에 시작했습니다. 참석자는 세 명입니다. 다음 회의는 언제인가요? 다음 주 수요일입니다.",
            "¿Cuándo llega el pedido? Llega el jueves. Ana llamó al taller. Costó 3,50 euros. Nos vemos mañana.",
        ]
        for text in texts {
            let whole = MeetingSummaryPrompt.tokenThirds(text)
            XCTAssertEqual(RefinementParts.split(text, limit: whole), [text[...]])
            let parts = RefinementParts.split(text, limit: whole / 2 + 1)
            XCTAssertEqual(parts.count, 2, text)
            XCTAssertEqual(parts.joined(), text)
            for part in parts {
                XCTAssertTrue(".。!！?？".contains(part.trimmingCharacters(in: .whitespaces).last ?? " "), String(part))
            }
        }
        // Some speech models write no marks, and one long sentence has no end to cut at.
        for text in [Array(repeating: "and then we went on", count: 30).joined(separator: " "), String(repeating: "然後我們就繼續討論", count: 30),
                     String(repeating: "👩‍👩‍👧 e\u{301} ", count: 60)] {
            let whole = MeetingSummaryPrompt.tokenThirds(text), parts = RefinementParts.split(text, limit: whole / 3)
            XCTAssertEqual(parts.joined(), text)
            XCTAssertGreaterThan(parts.count, 2, text)
            for part in parts { XCTAssertLessThan(MeetingSummaryPrompt.tokenThirds(String(part)), whole / 2, String(part)) }
        }
        // Others write commas only. A part that began with one would lose it or begin in the middle of a clause.
        for text in [String(repeating: "然後我們就繼續討論，明天再請大家確認，", count: 20), String(repeating: "それから話を続けました、明日また確認します、", count: 20),
                     String(repeating: "and then we went on, so Anna said, well, we can wait, ", count: 12)] {
            let parts = RefinementParts.split(text, limit: MeetingSummaryPrompt.tokenThirds(text) / 3)
            XCTAssertEqual(parts.joined(), text)
            XCTAssertGreaterThan(parts.count, 2, text)
            for part in parts { XCTAssertTrue("，、,".contains(part.trimmingCharacters(in: .whitespaces).last ?? " "), String(part)) }
        }
        // With a comma only far from the cut, a word ends the part, and marks stay with the word before them.
        let rare = Array(repeating: "went on", count: 40).joined(separator: " ") + ", " + Array(repeating: "(stayed)", count: 40).joined(separator: " ")
        for count in 2...9 {
            let parts = RefinementParts.split(rare, limit: MeetingSummaryPrompt.tokenThirds(rare) / count)
            XCTAssertEqual(parts.joined(), rare)
            for part in parts { XCTAssertFalse(",) ".contains(part.first ?? " "), String(part)) }
        }
        let joined = Array(repeating: "her e-mail of 10:30 didn't say", count: 30).joined(separator: " ")
        for count in 2...9 {
            let parts = RefinementParts.split(joined, limit: MeetingSummaryPrompt.tokenThirds(joined) / count)
            XCTAssertEqual(parts.joined(), joined)
            for part in parts.dropLast() { XCTAssertEqual(part.last, " ", String(part)) }
        }
        // A number is never divided, in whatever words the text goes on without marks.
        for sentence in ["我們買了二十五個然後花了3.50元", "大約兩點半開始", "共有一千兩百五十人大約是百分之三十五點二", "二十五人で3.50ユーロ払いました", "預算是1,250萬或2.5倍", "il reste 1 250 euros pour nous "] {
            let text = String(repeating: sentence, count: 30)
            for count in 2...40 {
                let parts = RefinementParts.split(text, limit: MeetingSummaryPrompt.tokenThirds(text) / count)
                XCTAssertEqual(parts.joined(), text)
                XCTAssertGreaterThan(parts.count, 1)
                for (part, next) in zip(parts, parts.dropFirst()) {
                    let numerals = "0123456789一二三五十百千萬兩點半", last = part.trimmingCharacters(in: .whitespaces).last ?? " "
                    XCTAssertFalse(numerals.contains(last) && numerals.contains(next.first ?? " "), "\(part.suffix(6))|\(next.prefix(6))")
                }
            }
        }
        // What opens a word stays with the word after it.
        let opening = Array(repeating: "she said \"wait (for (me", count: 30).joined(separator: " ") + "\n- and «so» on"
        for count in 2...9 {
            let parts = RefinementParts.split(opening, limit: MeetingSummaryPrompt.tokenThirds(opening) / count)
            XCTAssertEqual(parts.joined(), opening)
            for part in parts.dropLast() { XCTAssertFalse("\"(-«".contains(part.trimmingCharacters(in: .whitespaces).last ?? " "), String(part)) }
        }
        XCTAssertEqual(RefinementParts.split("", limit: 10), [""])
    }

    func testPartsAreJoinedAsOneTextAndListsKeepTheirLines() {
        XCTAssertEqual(RefinementParts.join("", "First."), "First.")
        XCTAssertEqual(RefinementParts.join("First.", "Second."), "First. Second.")
        XCTAssertEqual(RefinementParts.join("第一段。", "第二段。"), "第一段。第二段。")
        XCTAssertEqual(RefinementParts.join("Bring:\n1. Milk", "2. Bread"), "Bring:\n1. Milk\n2. Bread")
        XCTAssertEqual(RefinementParts.join("帶：\n1、牛奶", "然後回家。"), "帶：\n1、牛奶\n然後回家。")
        XCTAssertEqual(RefinementParts.join("It cost", "3.50 euros."), "It cost 3.50 euros.")
    }

    /// AD-413: a refinement that failed has ended. Its words stay, and nothing sends them again.
    func testRefinementThatFailsOrTakesTooLongLeavesNothingToRefine() async throws {
        for answer in [Desk.Answer.fails, .waits] {
            let (root, settings, history) = try fixture()
            if answer == .waits { settings.llm.timeoutSeconds = 0.05 }
            let desk = Desk()
            desk.answer.withLock { $0 = answer }
            let (pipeline, factory) = pipeline(desk, root, settings)
            let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32 * 16_000), source: .imported)
            let runner = MediaJobRunner(history: history, directory: root, factory: factory)
            runner.transcribeRecording(asset, configuration: .init(), dictation: pipeline.mediaDictation(refine: true))
            let document = try await wait(runner)
            XCTAssertEqual(document.stage, .completed, "\(answer): \(runner.issue ?? "")")
            XCTAssertNil(document.unrefinedTurn, "\(answer)")
            XCTAssertEqual(document.text, "Please check Glyvox today", "\(answer)")
            XCTAssertEqual(document.issue?.hasPrefix("Refinement failed; the raw text is shown."), true, document.issue ?? "nil")
            XCTAssertEqual(desk.heard.value.count, 1, "\(answer)")
        }
    }

    /// AD-413: words that did not reach the disk are not refined, and a mark without words changes nothing.
    func testOnlySavedWordsAreRefined() async throws {
        let (root, settings, history) = try fixture()
        let desk = Desk()
        desk.answer.withLock { $0 = .works }
        desk.onHeard.withLock { $0 = {
            try history.dbQueue.write { try $0.execute(sql: """
                CREATE TRIGGER refused BEFORE UPDATE ON mediaDocument BEGIN SELECT RAISE(ABORT, 'refused by the test'); END
                """) }
        } }
        let (pipeline, factory) = pipeline(desk, root, settings)
        let asset = try history.saveRecording(samples: Array(repeating: 0.125, count: 32 * 16_000), source: .imported)
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        runner.transcribeRecording(asset, configuration: .init(), dictation: pipeline.mediaDictation(refine: true))
        try await waitUntilIdle(runner)
        XCTAssertNotNil(runner.issue)
        XCTAssertEqual(desk.refined.value, [])

        try await history.dbQueue.write { try $0.execute(sql: "DROP TRIGGER refused") }
        desk.onHeard.withLock { $0 = nil }
        var document = try XCTUnwrap(try history.document(id: XCTUnwrap(runner.document?.id)))
        document.stage = .paused
        document.completedSeconds = 32
        document.turns = [.init(id: 0, start: 0, end: 32, originalText: "Hello", overlapping: false)]
        document.unrefinedTurn = 7
        document = try history.updateDocument(document)
        runner.resume(id: document.id, dictation: pipeline.mediaDictation(refine: true))
        let completed = try await wait(runner)
        XCTAssertEqual(completed.stage, .completed, runner.issue ?? "")
        XCTAssertNil(completed.unrefinedTurn)
        XCTAssertEqual(completed.text, "Hello")
        XCTAssertEqual(desk.refined.value, [])
        XCTAssertEqual(desk.heard.value.count, 1)
    }

    /// AD-396: every section had five minutes, however much speech it held, and started over on Resume.
    func testALongSectionGetsTimeByItsLengthAndATimeoutKeepsWhatIsDone() async throws {
        for (seconds, limit) in [(0.0, 300.0), (30, 300), (120, 300), (400, 720), (600, 1_020)] {
            XCTAssertEqual(MediaJobRunner.sectionTimeout(seconds: seconds), limit)
        }
        let (root, settings, history) = try fixture()
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil })
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: root),
            profiles: ProfileStore(directory: root), history: nil, factory: factory)
        let count = 625 * 16_000
        let asset = try history.saveRecording(samples: Array(repeating: 0.1, count: count), source: .imported)
        /// Seconds the fake engine takes for a section, and the limits it was given.
        let takes = Locked(900.0), limits = Locked<[Double]>([]), sections = Locked<[Int]>([])
        let request = MediaDictationRequest(selection: pipeline.mediaDictation(refine: false).selection, recognize: { samples in
            // On a busy Mac the limit can begin before the work does.
            try await Task.sleep(for: .milliseconds(50))
            sections.withLock { $0.append(samples.count) }
            let number = sections.value.count
            while limits.value.count < number { try await Task.sleep(for: .milliseconds(5)) }
            // Too slow: only the deadline ends it.
            if takes.value > limits.value[number - 1] { try await Task.sleep(for: .seconds(3600)) }
            return .init(raw: "Section \(number)", text: "Section \(number)")
        }, refine: { .init(text: $0) })
        let runner = MediaJobRunner(history: history, directory: root, factory: factory)
        runner.sectionSleep = { limit in
            let number = limits.withLock { limits -> Int in limits.append(limit); return limits.count }
            if takes.value <= limit { try await Task.sleep(for: .seconds(3600)) }
            // Ended before it began, a section would never be counted.
            try await waitUntil("section \(number) begins") { sections.value.count >= number }
        }
        runner.transcribeRecording(asset, configuration: .init(), dictation: request)
        let partial = try await wait(runner)
        // The first section takes 15 minutes and is kept; half a minute of speech may not take as long.
        XCTAssertGreaterThan(try XCTUnwrap(limits.value.first), 900)
        XCTAssertEqual(limits.value.last, 300)
        XCTAssertEqual(partial.stage, .failed)
        XCTAssertEqual(partial.issue, TranscriberError.timedOut.localizedDescription)
        XCTAssertEqual(partial.originalText, "Section 1")
        XCTAssertNotNil(history.audioURL(for: asset))

        takes.withLock { $0 = 200 }
        runner.resume(id: partial.id, dictation: request)
        let completed = try await wait(runner)
        XCTAssertEqual(completed.stage, .completed)
        XCTAssertEqual(completed.originalText, "Section 1\nSection 3")
        guard sections.value.count == 3 else { return XCTFail("Not three sections: \(sections.value)") }
        XCTAssertEqual(sections.value[1], sections.value[2], "Resume starts the same section over")
        XCTAssertEqual(sections.value[0] + sections.value[1], count)
    }

    /// A very quiet source may fall below the dictation silence threshold.
    /// Keep the source available for a separate, explicitly requested timed version.
    func testQuietTextOnlyImportRetainsRecordingForTimedRetry() async throws {
        let (root, settings, history) = try fixture()
        let config = MediaConfiguration(identifySpeakers: false, localModel: .qwenLarge)
        settings.asr = config.asr
        settings.llm = LLMConfig(kind: .none)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail(); return nil })
        let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: root),
            profiles: ProfileStore(directory: root), history: nil, factory: factory)
        let asset: RecordingAsset
        let runner: MediaJobRunner
        let env = ProcessInfo.processInfo.environment
        if let path = env["GLYVOX_QUIET_FIXTURE"] {
            // Opt-in: a verified, very quiet public WAV plus the isolated local model.
            guard TestModelFolder.chosen != nil,
                  LocalModels.isInstalled(config.asr) else { return XCTFail("Missing isolated model") }
            asset = try history.importRecording(from: URL(fileURLWithPath: path))
            runner = MediaJobRunner(history: history, directory: root, factory: factory)
        } else {
            asset = try history.saveRecording(samples: Array(repeating: 0.0007, count: 32_000), source: .imported)
            runner = MediaJobRunner(history: history, directory: root, factory: factory,
                                    windowDecoder: { samples, _, _ in
                XCTAssertTrue(samples.contains(where: { $0 != 0 }))
                return [.init(start: 0, end: 2, text: "Quiet words")]
            })
        }
        runner.transcribeRecording(asset, configuration: config, dictation: pipeline.mediaDictation(refine: false))
        let first = try await wait(runner)
        XCTAssertEqual(first.stage, .completed)
        XCTAssertNotNil(first.configuration.dictation)
        XCTAssertTrue(first.turns.isEmpty)
        XCTAssertEqual(first.recordingID, asset.id)
        XCTAssertNotNil(history.audioURL(for: asset))
        runner.transcribeRecording(asset, configuration: config)
        let timed = try await wait(runner, seconds: 180)
        XCTAssertEqual(timed.stage, .completed)
        XCTAssertNotEqual(timed.id, first.id)
        XCTAssertNil(timed.configuration.dictation)
        XCTAssertEqual(timed.recordingID, asset.id)
        XCTAssertFalse(timed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertEqual(try history.document(id: first.id), first)
        XCTAssertEqual(try history.count(), 0)
        await factory.unloadAll()
    }

    func testOfflineNanoDictationImport() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["GLYVOX_MEDIA_DICTATION_WAV"], TestModelFolder.chosen != nil else {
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
