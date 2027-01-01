@testable import GlyvoxCore
import XCTest

/// The quit decision, its localized copy and what an approved quit waits for. No alert or device is needed.
final class QuitReviewTests: XCTestCase {
    func testUnsavedTextAloneGetsOneWaitPerQuitAndSuccessNeedsNoAlert() {
        let first = QuitReview(work: [.unsavedDictations], wait: .initial)
        XCTAssertTrue(first.shouldWait)
        XCTAssertFalse(first.shouldConfirm)

        let saved = QuitReview(work: [], wait: .finished)
        XCTAssertFalse(saved.shouldWait)
        XCTAssertFalse(saved.shouldConfirm)

        let failed = QuitReview(work: [.unsavedDictations], wait: .finished)
        XCTAssertFalse(failed.shouldWait)
        XCTAssertTrue(failed.shouldConfirm)
        XCTAssertTrue(failed.warnsAboutDictations)
        XCTAssertEqual(failed.quitTitle, String(localized: "Discard Unsaved Text and Quit"))
        XCTAssertTrue(QuitReview(work: failed.work, wait: .initial).shouldWait)
    }

    func testRecordingCannotHideFailedDraftSaveOrTimeout() {
        let recording = QuitReview(work: [.meeting], wait: .finished)
        XCTAssertTrue(recording.shouldConfirm)
        XCTAssertFalse(recording.warnsAboutDictations)
        XCTAssertEqual(recording.quitTitle, String(localized: "Save Recording and Quit"))

        for review in [
            QuitReview(work: [.meeting, .unsavedDictations], wait: .finished),
            QuitReview(work: [.meeting, .delivery], wait: .timedOut)
        ] {
            XCTAssertFalse(review.shouldWait)
            XCTAssertTrue(review.shouldConfirm)
            XCTAssertTrue(review.warnsAboutDictations)
            XCTAssertTrue(review.message.contains(recording.message))
            XCTAssertTrue(review.message.contains(String(localized: "If you quit now, unsaved dictations will be lost. Keep Glyvox open to retry saving them in History.")))
            XCTAssertEqual(review.quitTitle, String(localized: "Save Recording, Discard Text and Quit"))
        }
    }

    func testNewWorkOnResumeOrDuringConfirmationIsNotSilentlyDiscarded() {
        let recording = QuitReview(work: [.meeting, .downloads], wait: .initial)
        for work in [QuitReview.Work.review, .delivery, .unsavedDictations] {
            XCTAssertTrue(QuitReview(work: [work], wait: .initial).shouldWait)
            let resumed = QuitReview(work: [work], wait: .finished)
            XCTAssertFalse(resumed.shouldWait)
            XCTAssertTrue(resumed.shouldConfirm)
            XCTAssertTrue(resumed.warnsAboutDictations)
            XCTAssertFalse(recording.covers([.meeting, .downloads, work]))
        }
        XCTAssertTrue(recording.covers([.meeting]))
        XCTAssertTrue(recording.covers([]))
        XCTAssertTrue(recording.covers([.meeting, .media]), "the queue went on, and stopping it loses nothing")
        XCTAssertFalse(recording.covers([.downloads, .speech]))
        XCTAssertFalse(recording.covers([.downloads, .keptRecordings]))
        XCTAssertFalse(recording.covers([.downloads, .unsavedChanges]))
        XCTAssertTrue(QuitReview(work: [.speech], wait: .finished).shouldConfirm)
    }

    /// Text that is still on its way to History when quitting is approved arrives there (AD-327).
    @MainActor func testAnApprovedQuitWaitsForHistoryAndRefusesNewRecordings() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        app.pipeline.saveToHistory = { store, record, samples in
            try await Task.sleep(for: .milliseconds(200))
            return try store.save(record, samples: samples)
        }
        app.pipeline.unsavedHistory.append(.init(DictationRecord(
            mode: "Clean", family: "other", rawTranscript: "kept", refinedText: "kept", finalText: "Kept.", asrEngine: "fixture", audioSeconds: 1, asrMs: 0, llmMs: 0, inserted: false), samples: nil))
        app.beginShutdown()
        await app.finishShutdown()
        XCTAssertEqual(try app.pipeline.history?.recent(limit: 5).map(\.finalText), ["Kept."])

        app.pipeline.startRecording()
        XCTAssertTrue(app.pipeline.lastIssue?.hasPrefix("Glyvox is quitting.") == true)
    }

    /// The dictation in progress is lost or saved, and the question says which (AD-329).
    @MainActor func testTheQuestionSaysWhetherTheDictationInProgressIsLost() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let pipeline = isolated.container.pipeline
        func pending() -> Set<QuitReview.Work> { QuitReview.pending(in: isolated.container) }
        XCTAssertEqual(pending(), [])
        for state in [PipelineState.recording, .preparingModel, .transcribing] {
            pipeline.set(state)
            XCTAssertEqual(pending(), [.speech], "\(state)")
        }
        pipeline.set(.refining)
        pipeline.keepCancelledText = (UUID(), {})
        XCTAssertEqual(pending(), [.text])
        pipeline.keepCancelledText = nil
        pipeline.set(.inserting)
        XCTAssertEqual(pending(), [.text])
        pipeline.historyStorageError = "History is unavailable."
        XCTAssertEqual(pending(), [.unsavableText], "saving cannot be promised")
        pipeline.set(.idle)
        XCTAssertEqual(pending(), [], "nothing would be lost")
        pipeline.historyStorageError = nil

        // Work whose audio stays: a queued file, and a review of a saved recording.
        pipeline.isProcessingMedia = true
        XCTAssertEqual(pending(), [.media])
        pipeline.isProcessingMedia = false
        pipeline.set(.transcribing)
        pipeline.reviewGeneration = pipeline.generation
        XCTAssertEqual(pending(), [.media])
        pipeline.reviewGeneration = nil
        // A kept recording exists only in memory, also while it is tried again.
        pipeline.set(.idle)
        pipeline.retain([Float](repeating: 0.1, count: 16_000), context: .empty, target: nil, issue: "No speech model.")
        XCTAssertEqual(pending(), [.keptRecordings])
        pipeline.set(.transcribing)
        pipeline.retryingRecovery = (pipeline.generation, try XCTUnwrap(pipeline.latestPendingDictation).id)
        XCTAssertEqual(pending(), [.keptRecordings])
    }

    /// Everything that Transcribe does was called processing whose audio is kept, also a file that
    /// Glyvox did not hold yet, a summary, a model download and a recording that had not begun (AD-358).
    @MainActor func testTheQuestionNamesWhatTranscribeIsDoing() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        func pending() -> Set<QuitReview.Work> { QuitReview.pending(in: app) }
        let media = try XCTUnwrap(app.media)
        media.importFile(isolated.root.appendingPathComponent("missing.wav"), configuration: MediaConfiguration())
        XCTAssertEqual(pending(), [.importing])
        XCTAssertEqual(GeneralHandlers.activity(app), "transcribing-file")
        XCTAssertTrue(QuitReview(work: [.media], wait: .initial).covers(pending()), "stopping it loses nothing")
        let deadline = Date().addingTimeInterval(20)
        while media.isBusy, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(media.isImporting)
        XCTAssertEqual(pending(), [])

        app.isInstallingMediaModels = true
        XCTAssertTrue(app.pipeline.isProcessingMedia, "Dictation still waits for it")
        XCTAssertEqual(app.pipeline.transcribeWork, .modelDownload)
        XCTAssertEqual(GeneralHandlers.activity(app), "downloading-model")
        XCTAssertEqual(pending(), [.downloads])
        app.isInstallingMediaModels = false
        XCTAssertEqual(pending(), [])
        XCTAssertFalse(app.pipeline.isProcessingMedia)

        // Quitting cancels a recording that is only starting; one that runs is saved.
        let meeting = try XCTUnwrap(app.meeting)
        for reaches in [MeetingController.State.starting, .recording] {
            let begins = reaches == .recording
            meeting.captureFactory = { directory, microphone, _, _ in try StartingCapture(directory: directory, microphone: microphone, begins: begins) }
            meeting.start(applicationID: nil, microphoneID: nil, microphone: false)
            if reaches == .recording { try await meeting.started() }
            XCTAssertEqual(meeting.state, reaches)
            XCTAssertEqual(pending(), reaches == .starting ? [] : [.meeting])
            XCTAssertEqual(GeneralHandlers.activity(app), "recording-audio")
            await meeting.prepareForQuit()
            XCTAssertFalse(meeting.isBusy)
        }
        XCTAssertEqual(try app.history?.meetings().count, 1)
    }

    /// A file that could not be read is nobody's change (AD-358).
    @MainActor func testAFileThatCouldNotBeReadIsNoUnsavedChange() async throws {
        var files: [URL] = []
        let isolated = IsolatedContainer(seed: { data in
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            files = ["profiles.json", "dictionary.json"].map(data.appendingPathComponent)
            let store = ProfileStore(directory: data), words = DictionaryStore(directory: data)
            store.setBaseRules("Saved before.")
            words.add(DictionaryEntry(term: "Glyvox"))
            for file in files { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path) }
        })
        defer { isolated.tearDown() }
        let app = isolated.container
        XCTAssertTrue(app.profiles.unreadableOriginal && app.dictionary.unreadableOriginal)
        XCTAssertEqual(QuitReview.pending(in: app), [])
        XCTAssertEqual(GeneralHandlers.unsaved(app), [])
        func data() -> ReadinessChecks.Check? { ReadinessChecks(container: app).all.first { $0.id == "data" } }
        XCTAssertEqual(data()?.state, .problem)
        XCTAssertEqual(data()?.next, "glyvox doctor --retry")

        app.dictionary.add(DictionaryEntry(term: "Added"))
        XCTAssertEqual(QuitReview.pending(in: app), [.unsavedChanges])
        XCTAssertEqual(GeneralHandlers.unsaved(app), ["dictionary"])
        XCTAssertEqual(data()?.next, "Vocabulary > Reload", "Only a person may replace the change")
        for file in files { try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        XCTAssertEqual(app.profiles.reload(), .done)
        XCTAssertEqual(app.dictionary.reload(), .wouldReplaceChanges)
        XCTAssertEqual(app.dictionary.reload(replacingChanges: true), .done)
        XCTAssertEqual(app.profiles.baseRules, "Saved before.")
        XCTAssertEqual(app.dictionary.entries.map(\.term), ["Glyvox"])
        XCTAssertEqual(QuitReview.pending(in: app), [])
        XCTAssertEqual(data()?.state, .ok)
    }

    func testTheQuestionListsOnlyWhatIsThereAndDiscardsOnlyWhatIsLost() {
        let unsaved = "If you quit now, unsaved dictations will be lost. Keep Glyvox open to retry saving them in History."
        let speech = "The dictation in progress is not text yet. If you quit now, it will be lost."
        let kept = "Recordings kept for retry are not saved. If you quit now, they will be lost."
        let changes = "Some text or changes in Profiles or Vocabulary are not saved. If you quit now, they will be lost."
        let word = "A word from History is not added to Vocabulary yet. If you quit now, what you typed for it will be lost."
        let text = "The dictation in progress is already text. If you quit now, Glyvox saves it in History first."
        let recording = "Glyvox will stop and save the recording before quitting. If saving fails, captured audio remains available for recovery in Transcribe."
        let media = "Processing of a recording or file will stop. Its audio is kept, and you can continue later."
        let importing = "The file you are adding is not in Glyvox yet. If you quit now, add it again later. The original file does not change."
        let summary = "The summary in progress will stop, and you can create it again later. The transcript is unchanged."
        let downloads = "Model downloads will stop. What is already downloaded is kept, and you can continue later."
        let saving = "Glyvox is still saving A.wav and B.wav. If you quit now, saving stops and leaves no new file. The audio stays in Glyvox, and you can save it again later."
        let savingLast = "Glyvox is still saving C.wav. The audio was deleted from Glyvox. If you quit now, it will be lost."
        let cases: [(Set<QuitReview.Work>, QuitReview.Wait, [String], String)] = [
            ([.speech], .initial, [speech], "Quit and Discard"),
            ([.savingAudio], .initial, [saving], "Quit Glyvox"),
            ([.savingLastAudio], .initial, [savingLast], "Quit and Discard"),
            ([.savingAudio, .savingLastAudio, .meeting], .initial, [savingLast, recording, saving], "Save Recording and Quit"),
            ([.text], .initial, [text], "Quit Glyvox"),
            ([.text], .finished, [text], "Quit Glyvox"),
            ([.text], .timedOut, [unsaved], "Discard Unsaved Text and Quit"),
            ([.unsavableText], .initial, [unsaved], "Discard Unsaved Text and Quit"),
            ([.unsavedDictations], .finished, [unsaved], "Discard Unsaved Text and Quit"),
            ([.delivery], .timedOut, [unsaved], "Discard Unsaved Text and Quit"),
            ([.keptRecordings], .initial, [kept], "Quit and Discard"),
            ([.unsavedChanges], .initial, [changes], "Quit and Discard"),
            ([.unsavedWord], .initial, [word], "Quit and Discard"),
            ([.unsavedChanges, .unsavedWord, .text], .initial, [changes, word, text], "Quit and Discard"),
            ([.media], .initial, [media], "Quit Glyvox"),
            ([.importing], .initial, [importing], "Quit Glyvox"),
            ([.summary], .initial, [summary], "Quit Glyvox"),
            ([.importing, .downloads], .initial, [importing, downloads], "Quit Glyvox"),
            ([.downloads], .initial, [downloads], "Quit Glyvox"),
            ([.downloads], .timedOut, [downloads], "Quit Glyvox"),
            ([.meeting], .initial, [recording], "Save Recording and Quit"),
            ([.text, .downloads], .initial, [text, downloads], "Quit Glyvox"),
            ([.text, .keptRecordings], .initial, [kept, text], "Quit and Discard"),
            ([.speech, .keptRecordings, .unsavedChanges, .downloads], .initial, [speech, kept, changes, downloads], "Quit and Discard"),
            ([.unsavedDictations, .text, .media], .finished, [unsaved, media], "Discard Unsaved Text and Quit"),
            ([.meeting, .keptRecordings], .initial, [kept, recording], "Save Recording and Quit"),
            ([.meeting, .unsavedDictations], .finished, [unsaved, recording], "Save Recording, Discard Text and Quit"),
        ]
        for (work, wait, parts, title) in cases {
            let review = QuitReview(work: work, wait: wait, files: (["A.wav", "B.wav"], ["C.wav"]))
            XCTAssertTrue(review.shouldConfirm, "\(work)")
            XCTAssertEqual(review.message, parts.joined(separator: "\n\n"), "\(work) \(wait)")
            XCTAssertEqual(review.quitTitle, title, "\(work) \(wait)")
        }
    }

    /// Recognition and delivery go on behind the question; that takes the answer back only when
    /// something else would be lost.
    func testAnAnswerHoldsWhileTheSameDictationGoesOn() {
        let speech = QuitReview(work: [.speech], wait: .initial)
        for current in [Set<QuitReview.Work>(), [.text], [.review, .text], [.delivery], [.delivery, .unsavedDictations], [.unsavedDictations],
                        [.unsavableText], [.keptRecordings], [.media]] {
            XCTAssertTrue(speech.covers(current), "speech, then \(current)")
        }
        let text = QuitReview(work: [.text], wait: .initial)
        for current in [Set<QuitReview.Work>(), [.review, .text], [.delivery], [.delivery, .unsavedDictations], [.media]] {
            XCTAssertTrue(text.covers(current), "text, then \(current)")
        }
        // The question promised to save it.
        XCTAssertFalse(text.covers([.unsavedDictations]))
        XCTAssertFalse(text.covers([.unsavableText]))
        XCTAssertFalse(text.covers([.keptRecordings]))

        for review in [speech, text] {
            XCTAssertFalse(review.covers([.speech], isSameDictation: false), "another dictation began")
            XCTAssertFalse(review.covers([.unsavedDictations], isSameDictation: false))
            XCTAssertTrue(review.covers([], isSameDictation: false))
            XCTAssertFalse(review.covers([.meeting]))
            XCTAssertFalse(review.covers([.unsavedChanges]))
        }
    }

    /// Asked again, the question looks different and opens with what the earlier answer did not cover.
    func testAskingAgainSaysWhatIsNew() {
        let speech = "The dictation in progress is not text yet. If you quit now, it will be lost."
        let changes = "Some text or changes in Profiles or Vocabulary are not saved. If you quit now, they will be lost."
        let unsaved = "If you quit now, unsaved dictations will be lost. Keep Glyvox open to retry saving them in History."
        let downloads = "Model downloads will stop. What is already downloaded is kept, and you can continue later."
        func again(_ first: QuitReview, _ work: Set<QuitReview.Work>, isSameDictation: Bool = true, wait: QuitReview.Wait = .initial) -> QuitReview {
            QuitReview(work: work, wait: wait, news: first.news(in: work, isSameDictation: isSameDictation, wait: wait))
        }
        let first = QuitReview(work: [.speech, .downloads], wait: .initial)
        XCTAssertEqual(first.title, "Quit with unfinished work?")

        let second = again(first, [.speech, .downloads, .unsavedChanges])
        XCTAssertEqual(second.title, "There is more unfinished work now. Quit anyway?")
        XCTAssertEqual(second.message, ["New since your answer:", changes, "Also unfinished:", speech, downloads].joined(separator: "\n\n"))
        XCTAssertEqual(second.quitTitle, "Quit and Discard")

        // The same words can be about another dictation.
        let other = again(first, [.speech], isSameDictation: false)
        XCTAssertEqual(other.message, "New since your answer:\n\n" + speech)

        // Text that the first question promised to save.
        let text = QuitReview(work: [.text], wait: .initial)
        for (work, wait) in [(Set<QuitReview.Work>([.unsavedDictations]), QuitReview.Wait.finished), ([.text], .timedOut), ([.delivery], .timedOut)] {
            let failed = again(text, work, wait: wait)
            XCTAssertTrue(failed.shouldConfirm)
            XCTAssertEqual(failed.message, "New since your answer:\n\n" + unsaved)
            XCTAssertEqual(failed.quitTitle, "Discard Unsaved Text and Quit")
        }
        // The warning appears once, also when older work shares it.
        let late = again(QuitReview(work: [.delivery], wait: .timedOut), [.delivery, .unsavedDictations], isSameDictation: false, wait: .timedOut)
        XCTAssertEqual(late.message, "New since your answer:\n\n" + unsaved)

        // What came up was saved while Glyvox waited: the earlier answer is enough.
        XCTAssertTrue(again(first, [.unsavedDictations], isSameDictation: false).shouldWait)
        XCTAssertFalse(again(first, [.downloads], isSameDictation: false, wait: .finished).shouldConfirm)
        XCTAssertTrue(QuitReview(work: [.speech], wait: .initial).covers([.downloads]), "stopping a download loses nothing")
        XCTAssertTrue(QuitReview(work: [.speech], wait: .initial).covers([.savingAudio]), "the recording is still in Glyvox")
        XCTAssertFalse(QuitReview(work: [.savingAudio], wait: .initial).covers([.savingLastAudio]), "it was deleted meanwhile")
    }

    /// Text on Profiles and Vocabulary that quitting cannot save is named, and text that turns up
    /// after the first answer asks again (AD-326).
    @MainActor func testTheQuestionCoversTextThatIsNotSaved() throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        let drafts = app.navigation.drafts
        func pending() -> Set<QuitReview.Work> { QuitReview.pending(in: app) }
        let changes = "Some text or changes in Profiles or Vocabulary are not saved. If you quit now, they will be lost."
        let taken = try XCTUnwrap(app.profiles.profiles.first)
        let renamed = try XCTUnwrap(app.profiles.profiles.last)

        drafts.beginRename(renamed)
        drafts.typeName(taken.displayName)
        QuitReview.finishEditing(in: app)
        XCTAssertNotNil(drafts.name?.problem)
        XCTAssertEqual(pending(), [.unsavedChanges])
        let question = QuitReview(work: pending(), wait: .initial)
        XCTAssertTrue(question.shouldConfirm)
        XCTAssertEqual(question.message, changes)
        XCTAssertEqual(question.quitTitle, "Quit and Discard")
        // A free name is saved instead of asked about.
        drafts.typeName("Travel notes")
        QuitReview.finishEditing(in: app)
        XCTAssertEqual(pending(), [])
        XCTAssertEqual(app.profiles.profiles.first { $0.id == renamed.id }?.name, "Travel notes")

        app.pipeline.retain([Float](repeating: 0.1, count: 16_000), context: .empty, target: nil, issue: "No speech model.")
        let first = QuitReview(work: pending(), wait: .initial)
        XCTAssertEqual(first.work, [.keptRecordings])
        let edits: [(String, () -> Void, () -> Void)] = [
            ("word", { drafts.word = "Glyvoks" }, { drafts.word = "" }),
            ("base prompt", { drafts.type("Only fix typos.", for: .base, in: app.profiles) }, { drafts.discard(.base) }),
            ("language note", { drafts.type("Keep it short.", for: .note("en"), in: app.profiles) }, { drafts.discardNotes() }),
        ]
        for (name, type, remove) in edits {
            type()
            XCTAssertFalse(first.covers(pending()), name)
            let second = QuitReview(work: pending(), wait: .initial, news: first.news(in: pending()))
            XCTAssertTrue(second.shouldConfirm, name)
            XCTAssertEqual(second.title, "There is more unfinished work now. Quit anyway?", name)
            XCTAssertEqual(second.message, ["New since your answer:", changes, "Also unfinished:", first.message].joined(separator: "\n\n"), name)
            XCTAssertEqual(second.quitTitle, "Quit and Discard", name)
            XCTAssertTrue(second.covers(pending()), name)
            remove()
            XCTAssertTrue(first.covers(pending()), name)
        }
    }

    /// After a reset, or while another copy owns the data, nothing typed is written or asked about.
    @MainActor func testQuittingLeavesDataAloneThatIsNotItsOwn() async throws {
        func type(in app: AppContainer) throws {
            let drafts = app.navigation.drafts
            drafts.beginRename(try XCTUnwrap(app.profiles.profiles.last))
            drafts.typeName("Travel notes")
            drafts.word = "Glyvoks"
            drafts.type("Only fix typos.", for: .base, in: app.profiles)
            drafts.type("http://studio.example:9000/v1", for: .refinementAddress, in: app.settings)
        }
        func assertLeftAlone(_ isolated: IsolatedContainer, _ message: String) throws {
            let app = isolated.container, refinement = app.settings.llm
            try type(in: app)
            XCTAssertTrue(app.navigation.drafts.hasUnsavedText(in: app.profiles), message)
            let file = isolated.root.appendingPathComponent("data/profiles.json")
            let before = try? Data(contentsOf: file)
            QuitReview.finishEditing(in: app)
            XCTAssertEqual(QuitReview.pending(in: app), [], message)
            XCTAssertFalse(app.profiles.profiles.contains { $0.name == "Travel notes" }, message)
            XCTAssertEqual(app.settings.llm, refinement, message)
            XCTAssertEqual(try? Data(contentsOf: file), before, message)
        }
        let reset = IsolatedContainer()
        defer { reset.tearDown() }
        await reset.container.performCleanup(.reset)
        XCTAssertEqual(reset.container.cleanup.finishedScope, .reset)
        try assertLeftAlone(reset, "after a reset")

        var owner: DataDirectoryLease?
        let blocked = IsolatedContainer(seed: { owner = try DataDirectoryLease(directory: $0) })
        defer { blocked.tearDown() }
        XCTAssertNotNil(owner)
        XCTAssertNil(blocked.container.dataLease)
        try assertLeftAlone(blocked, "without the data lock")
    }

    /// Words that take longer get one more chance once everything else has stopped, and their loss is reported.
    @MainActor func testWordsThatTakeLongerAreSavedAfterEverythingStopped() async throws {
        func dictation(_ text: String) -> DictationPipeline.UnsavedDictation {
            .init(DictationRecord(mode: "Clean", family: "other", rawTranscript: text, refinedText: text, finalText: text, asrEngine: "fixture", audioSeconds: 1, asrMs: 0, llmMs: 0, inserted: false), samples: nil)
        }
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        app.quitSaveSeconds = (0, 30)
        // As a script does that ends only when Glyvox stops it.
        let gate = AsyncStream.makeStream(of: Void.self)
        app.pipeline.set(.inserting)
        app.pipeline.processingTask = Task { @MainActor in
            for await _ in gate.stream { break }
            app.pipeline.unsavedHistory.append(dictation("Late."))
            app.pipeline.set(.idle)
        }
        app.beginShutdown()
        Task { @MainActor in
            await Task.yield()
            gate.continuation.yield()
        }
        let isSaved = await app.finishShutdown()
        XCTAssertTrue(isSaved)
        XCTAssertEqual(try app.pipeline.history?.recent(limit: 5).map(\.finalText), ["Late."])

        app.pipeline.saveToHistory = { _, _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        app.pipeline.unsavedHistory.append(dictation("Refused."))
        let isLost = await app.finishShutdown()
        XCTAssertFalse(isLost)
    }

    /// AD-360: quitting ends the wait for a file another program holds, so the words reach History.
    @MainActor func testAFileThatStaysBusyDoesNotHoldBackTheWords() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let app = isolated.container
        app.quitSaveSeconds = (0, 30)
        let file = isolated.root.appendingPathComponent("log.md"), path = file.path
        try Data("Before\n".utf8).write(to: file)
        let held = AsyncStream.makeStream(of: Void.self), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        DispatchQueue(label: "test.file-holder").async {
            NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: nil) { _ in
                held.continuation.yield()
                _ = release.wait(timeout: .now() + 60)
            }
        }
        for await _ in held.stream { break }
        app.pipeline.set(.inserting)
        app.pipeline.processingTask = Task { @MainActor in
            var reason: String?
            do { try await FileAppendDelivery.append("Kept.", template: path, app: nil) } catch { reason = error.localizedDescription }
            app.pipeline.unsavedHistory.append(.init(DictationRecord(mode: "Clean", family: "other", rawTranscript: "Kept.", refinedText: "Kept.", finalText: "Kept.", asrEngine: "fixture", audioSeconds: 1, asrMs: 0, llmMs: 0, inserted: false, error: reason), samples: nil))
            app.pipeline.set(.idle)
        }
        try await waitUntil("the write waits") { FileAppendDelivery.running.count == 1 }
        app.beginShutdown()
        let isSaved = await app.finishShutdown()
        XCTAssertTrue(isSaved)
        let saved = try XCTUnwrap(app.pipeline.history?.recent(limit: 5).first)
        XCTAssertEqual(saved.finalText, "Kept.")
        XCTAssertNotNil(saved.error)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Before\n")
    }

    func testUnrelatedWorkKeepsTheOrdinaryConfirmation() {
        let other = QuitReview(work: [.unsavedChanges], wait: .initial)
        XCTAssertFalse(other.shouldWait)
        XCTAssertTrue(other.shouldConfirm)
        XCTAssertFalse(other.warnsAboutDictations)
        XCTAssertEqual(other.quitTitle, String(localized: "Quit and Discard"))
        XCTAssertFalse(QuitReview(work: [], wait: .initial).shouldConfirm)
    }
}

/// Starts only when told to, and then records one second.
private actor StartingCapture: MeetingCapturing {
    nonisolated let id: String
    private let writer: MeetingAudioWriter
    private let begins: Bool

    init(directory: URL, microphone: Bool, begins: Bool) throws {
        writer = try MeetingAudioWriter(directory: directory, microphone: microphone)
        id = writer.id
        self.begins = begins
    }

    func start(applicationID: Int32?, microphoneID: String?, includeMicrophone: Bool, microphoneChannel: Int?) async throws {
        guard begins else { return try await Task.sleep(for: .seconds(600)) }
        try writer.append([Float](repeating: 0.2, count: 16_000), track: .system, at: 0)
    }

    func stop(reason: String?) async throws -> MeetingDraft { try writer.finish(reason: reason) }
}
