import XCTest
import AVFoundation
import GRDB
@testable import GlyvoxCore

final class MediaDocumentTests: XCTestCase {
    func testSameNameLabelsFollowTheOutputVersionWithoutChangingStoredNames() throws {
        var document = TranscriptDocument(recordingID: "fixture", title: "Meeting", configuration: .init())
        document.words = [
            .init(start: 0, end: 1, text: "First", speaker: "7"),
            .init(start: 3, end: 4, text: "Second", speaker: "2"),
            .init(start: 6, end: 7, text: "Third", speaker: "4"),
            .init(start: 9, end: 10, text: "Last", speaker: "7")
        ]
        document.rebuildTurns()
        document.speakerNames = ["2": "Alex", "7": "Alex", "4": "Jo", "8": "Jo"]
        let first = TranscriptDocument.defaultSpeakerName("7") + " · Alex"
        let second = TranscriptDocument.defaultSpeakerName("2") + " · Alex"
        let lines = ["\(first): First", "\(second): Second", "Jo: Third", "\(first): Last"]
        XCTAssertEqual(document.textForCopy(original: true), lines.joined(separator: "\n\n"))
        XCTAssertEqual(document.textForCopy(original: false), lines.joined(separator: "\n\n"))
        let sections = MeetingSummaryPrompt.sections(for: document, limit: 25)
        XCTAssertGreaterThan(sections.count, 1)
        XCTAssertEqual(sections.joined(), lines.joined(separator: "\n") + "\n")

        document.turns[1].speaker = "7"
        document.turns[1].editedText = "Changed"
        let snapshot = document
        for format in [TranscriptExport.Format.txt, .srt, .vtt] {
            let raw = String(decoding: try TranscriptExport.data(document, format: format, original: true), as: UTF8.self)
            let edited = String(decoding: try TranscriptExport.data(document, format: format), as: UTF8.self)
            for line in lines { XCTAssertTrue(raw.contains(line), raw) }
            XCTAssertFalse(raw.contains("Changed"))
            XCTAssertTrue(edited.contains("Alex: Changed"))
            XCTAssertFalse(edited.contains(" · "))
        }
        XCTAssertEqual(MeetingSummaryPrompt.sections(for: document).joined(), "Alex: First\nAlex: Changed\nJo: Third\nAlex: Last\n")
        struct Saved: Decodable { let speakers: [String: String]; let turns: [TranscriptTurn] }
        let saved = try JSONDecoder().decode(Saved.self, from: TranscriptExport.data(document, format: .json))
        XCTAssertEqual(saved.speakers, snapshot.speakerNames)
        XCTAssertEqual(saved.turns, snapshot.turns)
        XCTAssertEqual(document, snapshot)
    }

    func testTimedTurnsFollowTheChineseScriptAndKeepTheOriginal() throws {
        func document(_ texts: [String], language: String = "auto", script: ChineseScript?) -> TranscriptDocument {
            var configuration = MediaConfiguration(identifySpeakers: false, localModel: .senseVoiceMultilingual)
            configuration.language = language
            configuration.chineseScript = script
            var document = TranscriptDocument(recordingID: "fixture", title: "Script", configuration: configuration)
            document.words = texts.enumerated().map { .init(start: Double($0 * 5), end: Double($0 * 5 + 1), text: $1) }
            document.rebuildTurns()
            return document
        }
        // Whole turns convert, so a word split across recognized pieces still reads right.
        let simplified = ["这个项目的数据", "头发很长"]
        for language in ["auto", "zh", "yue"] {
            let converted = document(simplified, language: language, script: .traditional)
            XCTAssertEqual(converted.turns.map(\.text), ["這個項目的數據", "頭髮很長"], language)
            XCTAssertEqual(converted.turns.map(\.originalText), simplified)
            XCTAssertEqual(converted.words.map(\.text), simplified)
            XCTAssertEqual(converted.words.map(\.start), [0, 5])
            for format in [TranscriptExport.Format.txt, .srt, .vtt] {
                let edited = String(decoding: try TranscriptExport.data(converted, format: format), as: UTF8.self)
                let original = String(decoding: try TranscriptExport.data(converted, format: format, original: true), as: UTF8.self)
                XCTAssertTrue(edited.contains("這個項目的數據"), edited)
                XCTAssertFalse(edited.contains("这"), edited)
                XCTAssertTrue(original.contains("这个项目的数据"), original)
            }
            XCTAssertTrue(converted.textForCopy(original: false).contains("頭髮"))
            XCTAssertTrue(converted.textForCopy(original: true).contains("头发"))
        }
        XCTAssertEqual(document(["這個項目"], script: .simplified).text, "这个项目")
        XCTAssertNil(document(["這個項目"], script: .traditional).turns[0].editedText, "Nothing to change is no edit")

        // Auto, an unsaved script (older documents) and other languages keep the recognized text.
        XCTAssertEqual(document(simplified, script: .auto).turns.compactMap(\.editedText), [])
        XCTAssertEqual(document(simplified, script: nil).turns.compactMap(\.editedText), [])
        XCTAssertEqual(document(["国会"], language: "ja", script: .traditional).text, "国会")

        // Japanese stays as it is, its kanji-only replies too, but not a lone Japanese quote.
        let japanese = ["今日は会議です。", "会議室", "資料を送ります。"]
        XCTAssertEqual(document(japanese, script: .traditional).turns.map(\.text), japanese)
        XCTAssertEqual(document(["这个项目我们今天说了很久", "ありがとう国", "数据"], script: .traditional).turns.map(\.text),
                       ["這個項目我們今天說了很久", "ありがとう国", "數據"])

        // A document saved before the setting decodes without one and encodes none.
        let old = try JSONEncoder().encode(document(simplified, script: nil).configuration)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("chineseScript"))
        XCTAssertNil(try JSONDecoder().decode(MediaConfiguration.self, from: old).chineseScript)
    }

    func testPlainDictationNeverGetsSpeakerPrefixes() throws {
        var document = TranscriptDocument(recordingID: "fixture", title: "Plain", configuration: .init())
        document.configuration.dictation = .init(profileID: UUID(), engineID: "test", model: "test",
                                                language: "en", chineseScript: .auto, uploadsAudio: false, refinement: nil)
        document.words = [.init(start: 0, end: 1, text: "One", speaker: "1"),
                          .init(start: 3, end: 4, text: "Two", speaker: "2")]
        document.rebuildTurns()
        document.speakerNames = ["1": "Alex", "2": "Alex"]
        document.turns[0].editedText = "Edit"
        XCTAssertEqual(document.textForCopy(original: true), "One\nTwo")
        XCTAssertEqual(document.textForCopy(original: false), "Edit\nTwo")
        XCTAssertEqual(try TranscriptExport.data(document, format: .txt), Data("Edit\nTwo".utf8))
        XCTAssertEqual(MeetingSummaryPrompt.sections(for: document).joined(), "Edit\nTwo\n")
    }

    func testATranscriptWithoutSpeakersHasNoSpeakerPrefixes() throws {
        var document = TranscriptDocument(recordingID: "fixture", title: "Plain", configuration: .init())
        document.words = [.init(start: 0, end: 1, text: "One "), .init(start: 5, end: 6, text: "Two")]
        document.rebuildTurns()
        XCTAssertEqual(document.textForCopy(original: false).filter { $0 == ":" }, "")
        let srt = String(decoding: try TranscriptExport.data(document, format: .srt), as: UTF8.self)
        XCTAssertTrue(srt.contains("00:00:01,000\nOne\n\n"), srt)
        let txt = String(decoding: try TranscriptExport.data(document, format: .txt), as: UTF8.self)
        XCTAssertTrue(txt.contains("[00:00:00.000] One"), txt)
        // One known speaker makes the rest worth marking.
        document.turns[0].speaker = "1"
        let mixed = String(decoding: try TranscriptExport.data(document, format: .txt), as: UTF8.self)
        XCTAssertTrue(mixed.contains(TranscriptDocument.unknownSpeakerName + ": Two"), mixed)
    }

    private func directory() throws -> URL {
        let root = TestScratch.directory.appendingPathComponent("Glyvox-MediaTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func fixture(_ history: HistoryStore, duration: Double = 1) throws -> RecordingAsset {
        try history.saveRecording(samples: Array(repeating: 0, count: Int(duration * 16_000)), source: .imported)
    }
    /// AD-319: a transcript this version cannot read stays saved, is counted and hides no other.
    @MainActor
    func testATranscriptThatCannotBeReadStaysSavedAndHidesNoOther() async throws {
        let root = try directory()
        let history = try HistoryStore(directory: root)
        func payload(_ id: String) throws -> Data? {
            try history.dbQueue.read { try Data.fetchOne($0, sql: "SELECT payload FROM mediaDocument WHERE id = ?", arguments: [id]) }
        }
        func damage(_ id: String, _ text: String) throws {
            try history.dbQueue.write {
                try $0.execute(sql: "UPDATE mediaDocument SET payload = ? WHERE id = ?", arguments: [Data(text.utf8), id])
            }
        }
        let asset = try fixture(history), other = try fixture(history)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let older = try history.createDocument(asset: asset, title: "Readable", configuration: .init(), createdAt: start)
        let newer = try history.createDocument(asset: asset, title: "Newer", configuration: .init(), createdAt: start + 1)
        let alone = try history.createDocument(asset: other, title: "Alone", configuration: .init(), createdAt: start + 2)
        try damage(newer.id, #"{"stage":"imagined"}"#)
        try damage(alone.id, "{broken")

        XCTAssertEqual(try history.documents().map(\.id), [older.id])
        XCTAssertEqual(try history.recordings().entries.count, 2)
        XCTAssertEqual(try history.recordings().entries.compactMap(\.document).count, 0, "Only the newest version is looked at")
        let entries = try history.meetings()
        let entry = try XCTUnwrap(entries.first { $0.recordID == asset.id })
        XCTAssertEqual(entry.documents.map(\.id), [older.id])
        XCTAssertEqual(entry.unreadableDocumentIDs, [newer.id])
        XCTAssertEqual(entry.title, "Newer")
        XCTAssertEqual(entries.first { $0.recordID == other.id }?.unreadableDocumentIDs, [alone.id])
        XCTAssertEqual(try history.transcripts().entries.map(\.title).sorted(), try history.transcriptReferences().map(\.title).sorted())
        // Without its audio it is still found, under its own ID and title.
        try history.deleteRecording(id: other.id)
        let orphan = try XCTUnwrap(history.transcript(id: alone.id))
        XCTAssertEqual([orphan.recordID, orphan.title], [alone.id, "Alone"])
        XCTAssertTrue(orphan.documents.isEmpty)
        XCTAssertEqual(try payload(alone.id), Data("{broken".utf8), "Reading changes nothing")

        try history.deleteAll()
        XCTAssertEqual(try history.transcripts().total, 0, "Removing history removes them too")
    }

    /// AD-358: imported audio that cannot be reached was not removed, so the cleanup is not done.
    @MainActor
    func testCleanupFailsWhileImportedAudioCannotBeReached() async throws {
        let history = try HistoryStore(directory: directory()), root = try directory()
        let scratch = root.appendingPathComponent("MediaStaging", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try Data([1]).write(to: scratch.appendingPathComponent("import.wav"))
        let runner = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus()))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        do { try await runner.prepareCleanup(); XCTFail("The audio is still there") } catch {}
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try await runner.prepareCleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
        // Nothing to remove is no error.
        try await runner.prepareCleanup()
    }

    /// AD-319: a transcript this version cannot read never blocks a cleanup for good. The
    /// provider's copy goes when its IDs can be read, a refusal can be retried, and only IDs
    /// nobody can read are left for the person to check.
    @MainActor
    func testCleanupDeletesProviderCopiesOfTranscriptsThatCannotBeRead() async throws {
        struct Refused: Error {}
        let root = try directory()
        let history = try HistoryStore(directory: root)
        let asset = try fixture(history)
        func payload(_ id: String) throws -> String {
            try history.dbQueue.read { String(decoding: try Data.fetchOne($0, sql: "SELECT payload FROM mediaDocument WHERE id = ?", arguments: [id]) ?? Data(), as: UTF8.self) }
        }
        func unreadable(_ text: String) throws -> String {
            let id = try history.createDocument(asset: asset, title: "Unreadable", configuration: .init()).id
            try history.dbQueue.write { try $0.execute(sql: "UPDATE mediaDocument SET payload = ? WHERE id = ?", arguments: [Data(text.utf8), id]) }
            return id
        }
        let refuses = Locked(false), cleaned = Locked<[String?]>([]), offered = Locked<[Bool]>([])
        let current = Locked<MediaJobRunner?>(nil)
        defer { current.value = nil }
        let runner = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus()), remoteCleanup: { document in
            // AD-409: a cleanup cannot be paused, so nothing may offer it.
            let state = await MainActor.run { current.value.map { [$0.isBusy, $0.isPreparingCleanup, $0.canPause] } ?? [] }
            offered.withLock { $0 = state }
            if refuses.withLock({ $0 }) { throw Refused() }
            cleaned.withLock { $0 += [document.remoteFileID, document.remoteJobID] }
        })
        current.value = runner
        func takeCleaned() -> [String?] { cleaned.withLock { let ids = $0; $0 = []; return ids } }

        // Nothing at a provider, past a whole page of them, then one that can be read.
        for _ in 0..<100 { _ = try unreadable("{}") }
        _ = try unreadable(#"{"remoteFileID":null,"remoteJobID":null}"#)
        var cloud = try history.createDocument(asset: asset, title: "Cloud", configuration: .init(engine: .soniox))
        cloud.remoteFileID = "file-cloud"
        cloud = try history.updateDocument(cloud)
        try await runner.prepareCleanup()
        XCTAssertEqual(takeCleaned(), ["file-cloud", nil])
        XCTAssertEqual(offered.value, [true, true, false])
        XCTAssertFalse(runner.isPreparingCleanup)
        XCTAssertNil(try history.document(id: cloud.id)?.remoteFileID)
        XCTAssertFalse(runner.remoteCopyMayRemain)

        // A newer version's document: a refusal changes nothing, the retry deletes its copy.
        let file = UUID().uuidString, job = UUID().uuidString
        let text = #"{"stage":"imagined","configuration":{"engine":"soniox","mode":9},"remoteFileID":"\#(file)","remoteJobID":"\#(job)","extra":[1,2.5]}"#
        let newer = try unreadable(text)
        refuses.withLock { $0 = true }
        do { try await runner.prepareCleanup(); XCTFail("The provider still holds its audio") } catch {}
        XCTAssertEqual(runner.cleanupKeyReferences, ["asr.soniox"])
        XCTAssertEqual(try payload(newer), text)
        refuses.withLock { $0 = false }
        try await runner.prepareCleanup()
        XCTAssertEqual(takeCleaned(), [file, job])
        XCTAssertFalse(runner.remoteCopyMayRemain)
        let kept = try payload(newer)
        XCTAssertFalse(kept.contains("remote"), "A deleted copy is not asked for again")
        for part in ["imagined", #""mode":9"#, "[1,2.5]"] { XCTAssertTrue(kept.contains(part), part) }

        // IDs nobody can use, or another provider's: the cleanup goes on and says so.
        for text in [#"{"remoteFileID":"file-lost"}"#, #"{"remoteFileID":"\#(file)""#, #"{"remote":{"remoteFileID":"\#(file)"}}"#,
                     #"{"configuration":{"engine":"other"},"remoteFileID":"\#(file)"}"#] {
            let id = try unreadable(text)
            try await runner.prepareCleanup()
            XCTAssertTrue(runner.remoteCopyMayRemain, text)
            XCTAssertEqual(takeCleaned(), [], text)
            XCTAssertEqual(try payload(id), text)
            // A cleanup that goes on after removing it still says so; the next one does not.
            try history.deleteDocument(id: id)
            try await runner.prepareCleanup(resuming: true)
            XCTAssertTrue(runner.remoteCopyMayRemain, text)
            try await runner.prepareCleanup()
            XCTAssertFalse(runner.remoteCopyMayRemain, text)
        }

        // Deleting one alone follows the same rules and never takes a readable transcript.
        let one = try unreadable(#"{"remoteFileID":"\#(file)"}"#), lost = try unreadable(#"{"remoteFileID":"file-lost"}"#)
        refuses.withLock { $0 = true }
        do { _ = try await runner.deleteUnreadable(documentID: one); XCTFail("The provider still holds its audio") } catch {}
        XCTAssertFalse(try payload(one).isEmpty)
        refuses.withLock { $0 = false }
        var isClean = try await runner.deleteUnreadable(documentID: one)
        XCTAssertTrue(isClean)
        XCTAssertEqual(takeCleaned(), [file, nil])
        isClean = try await runner.deleteUnreadable(documentID: lost)
        XCTAssertFalse(isClean)
        for id in [one, lost] { XCTAssertTrue(try payload(id).isEmpty) }
        do { _ = try await runner.deleteUnreadable(documentID: cloud.id); XCTFail("It can be read") } catch {}
        XCTAssertNotNil(try history.document(id: cloud.id))
    }
    // Opt in with a disposable model root and a speech fixture. No downloads.
    @MainActor
    func testOfflineWhisperImport() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["GLYVOX_MEDIA_OFFLINE_WAV"], TestModelFolder.chosen != nil else {
            throw XCTSkip("Requires an isolated model root and a WAV fixture")
        }
        let root = try directory()
        let history = try HistoryStore(directory: root)
        let runner = MediaJobRunner(history: history, directory: root,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
            credentialReader: { _ in nil })
        runner.importFile(URL(fileURLWithPath: path), configuration: .init())
        let start = Date()
        let deadline = start.addingTimeInterval(240)
        var previousStatus = ""
        while runner.isBusy && Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            guard let doc = runner.document else { continue }
            let status = "\(runner.activity) saved=\(doc.completedSeconds) words=\(doc.words.count)"
            if status != previousStatus {
                print("WAV elapsed=\(Date().timeIntervalSince(start)) \(status)")
                previousStatus = status
            }
        }
        if runner.isBusy { runner.cancel(); XCTFail("Stalled import"); return }
        let doc = try XCTUnwrap(try history.documents().first)
        XCTAssertEqual(doc.stage, .completed, runner.issue ?? "")
        XCTAssertTrue(doc.diarizationComplete)
        XCTAssertTrue(doc.transcriptionComplete)
        XCTAssertFalse(doc.originalText.isEmpty)
        let asset = try XCTUnwrap(history.recording(id: XCTUnwrap(doc.recordingID)))
        XCTAssertEqual(doc.completedSeconds, asset.duration, accuracy: 0.001)
        XCTAssertFalse(doc.turns.isEmpty)
        try history.close()
    }

    @MainActor
    func testStalledWindowTimesOutWithoutAdvancingAndResumesFromCheckpoint() async throws {
        let root = try directory()
        let history = try HistoryStore(directory: root)
        let asset = try fixture(history, duration: 30)
        let config = MediaConfiguration(identifySpeakers: false)
        var doc = try history.createDocument(asset: asset, title: "Timeout", configuration: config)
        doc.stage = .paused
        doc.completedSeconds = 20
        doc.words = [.init(start: 0, end: 20, text: "First")]
        try history.updateDocument(doc)

        let status = EngineStatus()
        let factory = EngineFactory(status: status, credentialReader: { _ in nil })
        let blocked = AsyncStream<Void>.makeStream()
        defer { blocked.continuation.finish() }
        let runner = MediaJobRunner(history: history, directory: root, factory: factory,
            windowDecoder: { _, offset, _ in
                // Even if the decoder returns words on cancellation they must not be saved.
                for await _ in blocked.stream {}
                return [.init(start: offset, end: 30, text: "Late")]
            }, windowTimeout: 0)
        runner.resume(id: doc.id)
        try await waitUntil("the stuck window times out") { !runner.isBusy }
        let failed = try XCTUnwrap(history.document(id: doc.id))
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertEqual(failed.issue, TranscriberError.timedOut.localizedDescription)
        XCTAssertEqual(failed.originalText, "First")
        XCTAssertEqual(failed.completedSeconds, 20)

        let ready = AsyncStream<Void>.makeStream()
        defer { ready.continuation.finish() }
        let resumed = MediaJobRunner(history: history, directory: root, factory: factory,
            windowDecoder: { _, offset, _ in
                XCTAssertEqual(offset, failed.completedSeconds)
                for await _ in ready.stream {}
                return [.init(start: offset, end: 30, text: " Second")]
            })
        status.set(config.asr.engineID, .loading)
        resumed.resume(id: doc.id)
        try await waitUntil("the transcription goes on") { resumed.document?.stage == .transcribing }
        XCTAssertTrue(resumed.activity.contains(EngineLoadState.loading.label))
        status.set(config.asr.engineID, .ready)
        XCTAssertEqual(resumed.activity, "Transcribing…")
        ready.continuation.finish()
        try await waitUntil("the transcription ends") { !resumed.isBusy }
        let saved = try XCTUnwrap(history.document(id: doc.id))
        XCTAssertEqual(saved.stage, .completed)
        XCTAssertNil(saved.issue)
        XCTAssertEqual(saved.completedSeconds, 30)
        XCTAssertEqual(saved.originalText, "First Second")
    }

    /// Times Whisper Large v3 Turbo really gave at the start of a window (AD-439): the first word up to
    /// 29 seconds behind the next, so its passage and subtitle started that late.
    @MainActor func testAWordTimedFarBehindTheNextOneStartsNoPassageLate() async throws {
        typealias Word = TranscriptWord
        func times(_ words: [Word]) -> [[Double]] { words.map { [$0.start, $0.end] } }
        let window: [Word] = [.init(start: 203.71, end: 204.57, text: "好"), .init(start: 174.86, end: 175.08, text: "負"), .init(start: 175.08, end: 175.26, text: "責")]
        let ordered = Word.inOrder(window, from: 174.53, to: 199.5)
        XCTAssertEqual(times(ordered), [[174.53, 174.86], [174.86, 175.08], [175.08, 175.26]])
        XCTAssertEqual(ordered.map(\.text), window.map(\.text))
        XCTAssertEqual(TranscriptTurn.group(ordered).map(\.start), [174.53])
        // Inside a window, the room is what the words around it leave.
        XCTAssertEqual(times(Word.inOrder([.init(start: 1, end: 2, text: "a"), .init(start: 29, end: 30, text: "b"), .init(start: 2.25, end: 3, text: "c")], from: 0, to: 25)),
                       [[1, 2], [2, 2.25], [2.25, 3]])
        // Two in a row, as Whisper timed an invented 謝謝大家 in front of 也會用手語.
        XCTAssertEqual(times(Word.inOrder([.init(start: 1311, end: 1312, text: "到"), .init(start: 1339, end: 1340, text: "謝謝"), .init(start: 1340, end: 1340, text: "大家"),
                                           .init(start: 1312.5, end: 1313, text: "也"), .init(start: 1313, end: 1314, text: "會")], from: 1311, to: 1336)),
                       [[1311, 1312], [1312, 1312.25], [1312.25, 1312.5], [1312.5, 1313], [1313, 1314]])
        // One word too early among the others.
        XCTAssertEqual(times(Word.inOrder([.init(start: 10, end: 11, text: "a"), .init(start: 11, end: 12, text: "b"), .init(start: 2, end: 3, text: "c")], from: 0, to: 25)),
                       [[10, 11], [11, 12], [12, 12.5]])
        // A lone word after the end of the audio.
        XCTAssertEqual(times(Word.inOrder([.init(start: 29.7, end: 29.8, text: "a")], from: 0, to: 2)), [[1.5, 2]])
        // Times in order, overlapping words and measured passages stay.
        let kept: [[Word]] = [
            [.init(start: 1, end: 2.5, text: "a"), .init(start: 2, end: 3, text: "b"), .init(start: 2, end: 2, text: "c")],
            [.init(start: 9, end: 10, text: "a", timing: .segment), .init(start: 1, end: 2, text: "b", timing: .segment)], [],
        ]
        for words in kept { XCTAssertEqual(Word.inOrder(words, from: 0, to: 25), words) }

        let root = try directory()
        let samples = (0..<10 * 16_000).map { Float(sin(Double($0) / 10) * 0.1) }
        let url = root.appendingPathComponent("words.wav"); try WAVEncoder.encode(samples: samples).write(to: url)
        let history = try HistoryStore(directory: root), media = MediaJobRunner(history: history, directory: root,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }), credentialReader: { _ in nil },
            windowDecoder: { _, offset, _ in [.init(start: offset + 29, end: offset + 29.9, text: "好"), .init(start: offset + 0.4, end: offset + 3, text: "負責人")] })
        media.importFile(url, configuration: .init(identifySpeakers: false))
        try await waitUntil("the transcription ends") { !media.isBusy }
        let saved = try XCTUnwrap(media.document)
        XCTAssertEqual(saved.turns.first?.start, 0); XCTAssertEqual(saved.turns.first?.end, 3)
        XCTAssertEqual(saved.originalText, "好負責人")
    }

    /// Opt-in direct-file integration. No speaker output, microphone, Keychain or daily data access.
    func testInstalledLocalInferenceOnRecordedFixture() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GLYVOX_MEDIA_INFERENCE"] == "1",
              let fixturePath = environment["GLYVOX_MEDIA_FIXTURE"] else { throw XCTSkip("Opt-in recorded-file model integration") }
        let root = try directory()
        let configuration = ASRConfig(kind: .whisperKit, whisperModel: "large-v3-v20240930_turbo", language: "en")
        let restore = TestModelFolder.chosen == nil ? TestScratch.useModels(in: root.appendingPathComponent("Models")) : {}
        defer { restore() }
        if let path = TestModelFolder.chosen {
            // An explicit fixture root is read-only. Never fill a missing model by downloading it.
            guard LocalModels.root.standardizedFileURL == URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL,
                  LocalModels.isInstalled(configuration), LocalSpeakerDiarizer.isInstalled else {
                return XCTFail("An isolated root with Whisper Turbo and speaker identification is required")
            }
        } else {
            try await ModelDownloader.shared.download(configuration) { _ in }
            try await ModelDownloader.shared.downloadSpeakerModel { _ in }
        }
        let normalized = root.appendingPathComponent("fixture.wav")
        let duration = try await MediaAudioDecoder.normalize(URL(fileURLWithPath: fixturePath), to: normalized).duration
        let factory = await EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
        let samples = try MediaAudioWindow.read(normalized, from: 0)
        let rms = sqrt(samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count))
        print("MEDIA_FIXTURE_PCM rms=\(rms) frames=\(samples.count)")
        XCTAssertGreaterThan(rms, 0.05)
        let words = try await factory.transcribeMediaWindow(samples, offset: 0, config: configuration).words
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.map(\.text).joined().lowercased().contains("country"))
        await factory.unloadAll()
        let speakers = try await LocalSpeakerDiarizer.identify(url: normalized, duration: duration) { _ in }
        XCTAssertFalse(speakers.isEmpty)
        let aligned = SpeakerReconciliation.align(words, speakers: speakers)
        XCTAssertTrue(aligned.contains { $0.speaker != nil })
        print("MEDIA_RECORDED_FIXTURE duration=\(duration) words=\(words.count) speakers=\(Set(speakers.map(\.speaker)).count)")
    }

    func testDocumentAlignmentExportsAndCleanupScopesPreserveOriginalsAndPreventResurrection() throws {
        // AD-117: Chinese and Japanese segments join without spaces, and short segments
        // under Auto reuse the language longer segments showed.
        do {
            let texts = ["でまだそれが終わんねえんだ。", "それで", "Okay.", "Next one", "最好就是周日，", "OK"]
            let words = TranscriptJoin.separated(texts.enumerated().map {
                .init(start: Double($0.offset), end: Double($0.offset + 1), text: $0.element, timing: .segment)
            })
            XCTAssertEqual(words.map(\.text).joined(), "でまだそれが終わんねえんだ。それで Okay. Next one 最好就是周日，OK")
            let qwen = ASRConfig(kind: .qwen3, language: "")
            var lock = MediaLanguageLock()
            XCTAssertEqual(lock.config(for: qwen, seconds: 1).language, "", "Nothing is locked before evidence arrives")
            lock.observe("うん", seconds: 0.8)
            XCTAssertNil(lock.language, "Short segments are not evidence")
            lock.observe("でまだそれが終わんねえんだ。それであと一教科残して大体終わるんだな。分かんないけど、全体がうまくいけば取れるんだって。", seconds: 9)
            XCTAssertEqual(lock.language, "ja")
            XCTAssertEqual(lock.config(for: qwen, seconds: 1).language, "ja", "A short reply reuses the recording's language")
            XCTAssertEqual(lock.config(for: qwen, seconds: 8).language, "", "Long segments keep identifying their own language")
            XCTAssertEqual(lock.config(for: ASRConfig(kind: .qwen3, language: "zh"), seconds: 1).language, "zh",
                           "An explicit language is never replaced")
            let resumed = MediaLanguageLock(words: [TranscriptWord(start: 0, end: 9,
                text: "Señor Presidente, quiero comenzar mis palabras haciendo referencia a la huelga general.")])
            XCTAssertEqual(resumed.language, "es", "Resuming rebuilds the lock from saved segments")
        }
        // Cleanup scopes retain independent audio and prevent document resurrection.
        do {
            let history = try HistoryStore(directory: directory())
            let asset = try fixture(history)
            let original = try history.createDocument(asset: asset, title: "Interview", configuration: .init())
            var edited = original
            edited.words = [.init(start: 0, end: 1, text: "private text", speaker: "1")]; edited.rebuildTurns()
            edited.speakerNames = ["1": "Private name"]; edited.summary = "private summary"
            edited = try history.updateDocument(edited)
            XCTAssertThrowsError(try history.updateDocument(original))
            XCTAssertEqual(try history.historyItems().count, 1)
            XCTAssertEqual(try history.stats().dictations, 0)
            XCTAssertEqual(try history.recordings(query: "private").entries.count, 1)
            try history.deleteHistoryKeepingAudio()
            XCTAssertNil(try history.document(id: edited.id))
            XCTAssertNotNil(history.audioURL(for: asset))
            XCTAssertThrowsError(try history.updateDocument(edited))
            XCTAssertEqual(try history.recordings(query: "private").entries.count, 0)
            let replacement = try history.createDocument(asset: asset, title: "Survives", configuration: .init())
            try history.deleteAllAudio()
            XCTAssertNil(try history.document(id: replacement.id)?.recordingID)
            XCTAssertEqual(try history.document(id: replacement.id)?.title, "Survives")
            try history.deleteAll()
            XCTAssertEqual(try history.documents().count, 0)
        }

        // Alignment leaves gaps unknown and marks overlap across global speakers.
        do {
            let words: [TranscriptWord] = [.init(start: 0, end: 1, text: "A"), .init(start: 2, end: 3, text: " B"), .init(start: 5, end: 6, text: " C")]
            let result = SpeakerReconciliation.align(words, speakers: [.init(start: 0, end: 1, speaker: "1"), .init(start: 2, end: 3, speaker: "2"), .init(start: 2.2, end: 3, speaker: "1")])
            XCTAssertEqual(result[0].speaker, "1"); XCTAssertEqual(result[1].speaker, "2")
            XCTAssertTrue(result[1].overlapping); XCTAssertNil(result[2].speaker)
            XCTAssertEqual(TranscriptTurn.group(result).count, 3)
        }

        // Exports preserve the original and escape WebVTT.
        do {
            var document = TranscriptDocument(recordingID: "asset", title: "Test", configuration: .init())
            document.words = [.init(start: 3661.001, end: 3662.5, text: "Original", speaker: "1")]; document.rebuildTurns()
            document.turns[0].editedText = "Edited <text>"; document.speakerNames["1"] = "A&B"
            let srt = String(decoding: try TranscriptExport.data(document, format: .srt), as: UTF8.self)
            XCTAssertTrue(srt.contains("01:01:01,001 --> 01:01:02,500"))
            let vtt = String(decoding: try TranscriptExport.data(document, format: .vtt), as: UTF8.self)
            XCTAssertTrue(vtt.hasPrefix("WEBVTT\n")); XCTAssertTrue(vtt.contains("A&amp;B: Edited &lt;text&gt;"))
            let json = String(decoding: try TranscriptExport.data(document, format: .json), as: UTF8.self)
            XCTAssertTrue(json.contains("Original")); XCTAssertTrue(json.contains("Edited")); XCTAssertFalse(json.contains("remoteFileID"))
            document.turns[0].speaker = "2"
            document.speakerNames["2"] = "Reassigned"
            document.summary = "Separate summary"
            let original = String(decoding: try TranscriptExport.data(document, format: .txt, original: true), as: UTF8.self)
            XCTAssertTrue(original.contains("A&B: Original")); XCTAssertFalse(original.contains("Edited"))
            XCTAssertFalse(original.contains("Reassigned")); XCTAssertFalse(original.contains("Separate summary"))
        }
    }

    @MainActor
    func testNormalizedShortAndLongFilesRemainWindowBounded() async throws {
        // A normalized file uses bounded windows.
        do {
            let root = try directory()
            let source = root.appendingPathComponent("source.wav")
            try WAVEncoder.encode(samples: Array(repeating: 0.25, count: 40 * 16_000)).write(to: source)
            let target = root.appendingPathComponent("normalized.wav")
            let duration = try await MediaAudioDecoder.normalize(source, to: target).duration
            XCTAssertEqual(duration, 40, accuracy: 0.01)
            XCTAssertEqual(try MediaAudioWindow.read(target, from: 25).count, 15 * 16_000)
            XCTAssertEqual(try MediaAudioWindow.read(target, from: 40).count, 0)
        }

        // 30, 60 and 120 minute files remain window bounded.
        do {
            // Releases cover 30, 60 and 120 minutes; everyday runs check one 10-minute file.
            for minutes in LongTests.enabled ? [30, 60, 120] : [10] {
                let root = try directory()
                let wav = root.appendingPathComponent("long.wav")
                // Write silence directly to disk. This test never instantiates an output device.
                let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
                do {
                    let file = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                        AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
                    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
                    buffer.frameLength = 16_000
                    buffer.floatChannelData![0].initialize(repeating: 0, count: 16_000)
                    for _ in 0..<(minutes * 60) { try file.write(from: buffer) }
                }
                let history = try HistoryStore(directory: root)
                let asset = try history.importRecording(from: wav)
                let document = try history.createDocument(asset: asset, title: "Long silent fixture", configuration: .init(identifySpeakers: false))
                let runner = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                    credentialReader: { _ in nil }, windowDecoder: { samples, offset, _ in
                        XCTAssertLessThanOrEqual(samples.count, 25 * 16_000)
                        return [.init(start: offset, end: offset + Double(samples.count) / 16_000, text: " window")]
                    })
                runner.resume(id: document.id)
                let deadline = Date().addingTimeInterval(60)
                while runner.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertFalse(runner.isBusy)
                let result = try XCTUnwrap(history.document(id: document.id))
                XCTAssertEqual(result.stage, .completed)
                XCTAssertEqual(result.completedSeconds, Double(minutes * 60), accuracy: 0.001)
                XCTAssertEqual(result.words.last?.end ?? 0, Double(minutes * 60), accuracy: 0.001)
                for pair in zip(result.words, result.words.dropFirst()) { XCTAssertEqual(pair.0.end, pair.1.start, accuracy: 0.001) }
                try history.close()
            }
        }
    }

    @MainActor
    func testDiarizationFailureAndCancelledLateWindowResumeWithoutRepeatingOrCheckpointing() async throws {
        // A diarization failure keeps text, and resume skips ASR.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let asset = try fixture(history, duration: 28)
            let document = try history.createDocument(asset: asset, title: "Silent fixture", configuration: .init())
            let calls = Counter()
            let first = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                credentialReader: { _ in nil }, windowDecoder: { samples, offset, _ in
                    await calls.increment()
                    return [.init(start: offset, end: offset + Double(samples.count) / 16_000, text: " word")]
                }, speakerDecoder: { _, _ in throw MediaError.missingSpeakerModel })
            first.resume(id: document.id)
            while first.isBusy { try await Task.sleep(for: .milliseconds(10)) }
            let saved = try XCTUnwrap(history.document(id: document.id))
            XCTAssertTrue(saved.transcriptionComplete); XCTAssertFalse(saved.words.isEmpty); XCTAssertEqual(saved.stage, .failed)
            let before = await calls.value
            let second = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                credentialReader: { _ in nil }, windowDecoder: { _, _, _ in await calls.increment(); return [] },
                speakerDecoder: { _, _ in [.init(start: 0, end: 28, speaker: "1")] })
            second.resume(id: document.id)
            while second.isBusy { try await Task.sleep(for: .milliseconds(10)) }
            let after = await calls.value
            XCTAssertEqual(before, after)
            XCTAssertEqual(try history.document(id: document.id)?.stage, .completed)
            XCTAssertEqual(try history.document(id: document.id)?.turns.first?.speaker, "1")
        }

        // A cancelled late window does not checkpoint and can resume after relaunch.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let asset = try fixture(history, duration: 30)
            let document = try history.createDocument(asset: asset, title: "Cancel", configuration: .init(identifySpeakers: false))
            let started = Counter()
            let runner = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                credentialReader: { _ in nil }, windowDecoder: { _, _, _ in
                    await started.increment()
                    try? await Task.sleep(for: .milliseconds(100))
                    return [.init(start: 0, end: 1, text: "Late")]
                })
            runner.resume(id: document.id)
            while await started.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(runner.canPause)
            runner.cancel()
            while runner.isBusy { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(runner.canPause)
            XCTAssertEqual(try history.document(id: document.id)?.stage, .paused)
            XCTAssertEqual(try history.document(id: document.id)?.words.count, 0)
            XCTAssertEqual(try history.document(id: document.id)?.completedSeconds, 0)
        }
    }

}
private actor Counter {
    var value = 0
    func increment() { value += 1 }
}
