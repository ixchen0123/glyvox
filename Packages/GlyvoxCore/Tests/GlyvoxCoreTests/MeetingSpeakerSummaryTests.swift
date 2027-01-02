import XCTest
import FoundationModels
import GRDB
@testable import GlyvoxCore

/// AD-086: speaker-name suggestions across meetings and summary templates.
/// Disposable stores, injected refiners; no network, audio devices or daily data.
final class MeetingSpeakerSummaryTests: XCTestCase {
    private func directory() throws -> URL {
        let root = TestScratch.directory.appendingPathComponent("Glyvox-SpeakerSummary-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func completedDocument(_ history: HistoryStore) throws -> TranscriptDocument {
        let asset = try history.saveRecording(samples: Array(repeating: 0, count: 16_000), source: .meeting)
        var document = try history.createDocument(asset: asset, title: "Weekly sync", configuration: .init())
        document.words = [
            .init(start: 0, end: 1, text: "We ship on Friday. ", speaker: "1"),
            .init(start: 1.2, end: 2, text: "I will write the notes. ", speaker: "2"),
            .init(start: 4, end: 5, text: "Then the beta opens. ", speaker: "1")
        ]
        document.rebuildTurns(); document.stage = .completed
        document.transcriptionComplete = true; document.diarizationComplete = true
        return try history.updateDocument(document)
    }

    // MARK: Library

    /// The library stores names only, deduplicates keeping the newest spelling ordered by
    /// last use, persists bounded across reopen, and is removed by text cleanup and reset
    /// but kept by audio-only cleanup.
    func testLibraryStoresBoundedDeduplicatedNamesAndFollowsCleanupScopes() throws {
        do { // LibraryStoresNamesOnlyAndRejectsPassagesAndDefaultLabels
            let history = try HistoryStore(directory: try directory())
            let long = String(repeating: "x", count: SpeakerNameLibrary.maximumNameLength + 1)
            try history.rememberSpeakerNames(["  Alex   Chen ", "Speaker 2", TranscriptDocument.defaultSpeakerName("3"),
                                              TranscriptDocument.unknownSpeakerName, "", "two\nlines", long, "林語晴"],
                                             at: Date(timeIntervalSince1970: 10))
            XCTAssertEqual(Set(try history.recentSpeakerNames()), ["Alex Chen", "林語晴"])
            // The schema itself has no room for transcripts, documents, speaker IDs or embeddings.
            let columns = try history.dbQueue.read { db in try db.columns(in: "speakerName").map(\.name) }
            XCTAssertEqual(Set(columns), ["key", "name", "lastUsedAt"])
        }

        do { // LibraryDeduplicatesKeepsNewestSpellingAndOrdersByLastUse
            let history = try HistoryStore(directory: try directory())
            try history.rememberSpeakerNames(["Alex", "Jamie"], at: Date(timeIntervalSince1970: 10))
            try history.rememberSpeakerNames(["Morgan"], at: Date(timeIntervalSince1970: 20))
            try history.rememberSpeakerNames(["ALEX"], at: Date(timeIntervalSince1970: 30))
            XCTAssertEqual(try history.recentSpeakerNames(), ["ALEX", "Morgan", "Jamie"])
            XCTAssertEqual(try history.recentSpeakerNames(limit: 1), ["ALEX"])
            XCTAssertEqual(try history.speakerNameCount(), 3)
        }

        do { // LibraryPersistsAcrossReopenAndStaysBounded
            let root = try directory()
            do {
                let history = try HistoryStore(directory: root)
                for index in 0..<(SpeakerNameLibrary.capacity + 5) {
                    try history.rememberSpeakerNames(["Person \(index)"], at: Date(timeIntervalSince1970: Double(index)))
                }
                try history.close()
            }
            let reopened = try HistoryStore(directory: root)
            XCTAssertEqual(try reopened.speakerNameCount(), SpeakerNameLibrary.capacity)
            XCTAssertEqual(try reopened.recentSpeakerNames(limit: 2), ["Person \(SpeakerNameLibrary.capacity + 4)", "Person \(SpeakerNameLibrary.capacity + 3)"])
            XCTAssertFalse(try reopened.recentSpeakerNames(limit: 500).contains("Person 0"))
        }

        do { // TextCleanupScopesAndResetRemoveLibraryButAudioCleanupKeepsIt
            let root = try directory()
            let history = try HistoryStore(directory: root)
            try history.rememberSpeakerNames(["Alex"])
            try history.deleteAllAudio()
            XCTAssertEqual(try history.recentSpeakerNames(), ["Alex"], "Audio-only cleanup keeps text-derived names")
            try history.deleteHistoryKeepingAudio()
            XCTAssertEqual(try history.speakerNameCount(), 0)
            try history.rememberSpeakerNames(["Jamie"])
            try history.deleteAll()
            XCTAssertEqual(try history.speakerNameCount(), 0)
            try history.rememberSpeakerNames(["Morgan"])
            try history.forgetSpeakerNames()
            XCTAssertEqual(try history.speakerNameCount(), 0)
            // Reset removes the database file that holds the library.
            try history.rememberSpeakerNames(["Priya"])
            try history.close()
            try ManagedDataFiles.resetContents(in: root)
            XCTAssertEqual(try HistoryStore(directory: root).speakerNameCount(), 0)
        }
    }

    // MARK: Renaming

    func testRenameAppliesToEverySegmentAndSuggestionsSkipDefaultsAndTakenNames() throws {
        do { // RenameAppliesToEverySegmentOfThatSpeakerAndPreservesOriginals
            let history = try HistoryStore(directory: try directory())
            var document = try completedDocument(history)
            XCTAssertEqual(document.turns.filter { $0.speaker == "1" }.count, 2)
            let stale = document
            document.setSpeakerName("Alex", for: "1")
            document = try history.updateDocument(document)
            let saved = try XCTUnwrap(history.document(id: document.id))
            for turn in saved.turns where turn.speaker == "1" { XCTAssertEqual(saved.speakerName(turn.speaker), "Alex") }
            XCTAssertEqual(saved.speakerName("2"), "Speaker 2")
            // Original words and speaker assignments remain intact.
            XCTAssertEqual(saved.words.map(\.speaker), ["1", "2", "1"])
            XCTAssertEqual(saved.turns.map(\.originalSpeaker), ["1", "2", "1"])
            XCTAssertTrue(saved.turns.allSatisfy { $0.editedText == nil })
            let text = String(decoding: try TranscriptExport.data(saved, format: .txt), as: UTF8.self)
            XCTAssertEqual(text.components(separatedBy: "Alex:").count - 1, 2)
            let original = String(decoding: try TranscriptExport.data(saved, format: .txt, original: true), as: UTF8.self)
            XCTAssertEqual(original.components(separatedBy: "Alex:").count - 1, 2, "Names are shared between versions")
            // A cleared name shows the label instead of an empty speaker.
            var cleared = saved
            cleared.setSpeakerName("  ", for: "1")
            XCTAssertEqual(cleared.speakerName("1"), "Speaker 1")
            XCTAssertThrowsError(try history.updateDocument(stale), "Stale revisions cannot overwrite the saved names")
        }

        do { // RememberableNamesAndSuggestionsSkipDefaultsAndNamesTakenByOtherSpeakers
            var document = TranscriptDocument(recordingID: "fixture", title: "Sync", configuration: .init())
            document.speakerNames = ["1": "Alex", "2": TranscriptDocument.defaultSpeakerName("2"), "3": " alex ", "4": "Jamie"]
            XCTAssertEqual(document.rememberableSpeakerNames, ["Alex", "Jamie"])
            XCTAssertEqual(document.speakerNameSuggestions(["Morgan", "ALEX", "Jamie"], for: "2"), ["Morgan"])
            XCTAssertEqual(document.speakerNameSuggestions(["Morgan", "Jamie"], for: "4"), ["Morgan", "Jamie"])
        }
    }

    // MARK: Templates

    @MainActor func testTemplateChoicePersistsAndLegacyValuesFallBackOrDecode() throws {
        do { // TemplateChoicePersistsPerUserAndFallsBackForUnknownValues
            let name = "glyvox.tests.summary.\(UUID().uuidString)"
            let defaults = TestScratch.defaults(name)
            defer { TestScratch.removeDefaults(name) }
            XCTAssertEqual(AppSettings(defaults: defaults).meetingSummaryTemplate, .brief)
            AppSettings(defaults: defaults).meetingSummaryTemplate = .minutes
            XCTAssertEqual(AppSettings(defaults: defaults).meetingSummaryTemplate, .minutes)
            defaults.set(Data("\"retired\"".utf8), forKey: "settings.meetingSummaryTemplate")
            XCTAssertEqual(AppSettings(defaults: defaults).meetingSummaryTemplate, .default)
        }

        do { // LegacyDocumentPayloadWithoutTemplateStillDecodes
            var document = TranscriptDocument(recordingID: "fixture", title: "Old", configuration: .init())
            document.summary = "Old summary"
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as? [String: Any])
            json.removeValue(forKey: "summaryTemplate")
            let decoded = try JSONDecoder().decode(TranscriptDocument.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(decoded.summary, "Old summary"); XCTAssertNil(decoded.summaryTemplate)
        }
    }

    func testPromptAssemblyPerTemplateAndBoundedSectionsMatchingCharacterSplit() throws {
        do { // PromptAssemblyIsEnglishPerTemplateAndAsksForTranscriptLanguage
            var document = TranscriptDocument(recordingID: "fixture", title: "Sync", configuration: .init())
            document.words = [.init(start: 0, end: 1, text: "我們週五上線。", speaker: "1"), .init(start: 2, end: 3, text: "OK.", speaker: "2")]
            document.rebuildTurns(); document.speakerNames = ["1": "林語晴"]
            var systems: Set<String> = []
            for template in MeetingSummaryTemplate.allCases {
                let requests = MeetingSummaryPrompt.requests(for: document, template: template)
                XCTAssertEqual(requests.count, 1)
                let request = try XCTUnwrap(requests.first)
                let system = PromptBuilder.systemPrompt(for: request)
                XCTAssertTrue(system.hasPrefix("TASK: " + template.task), "\(template)")
                XCTAssertTrue(system.contains(template.shape))
                XCTAssertTrue(system.contains("Write in the language or languages used in the transcript"))
                XCTAssertTrue(system.contains(MeetingSummaryPrompt.baseRules))
                XCTAssertFalse(system.contains("You are a dictation post-processor"), "Summaries use their own base rules")
                XCTAssertTrue(system.allSatisfy(\.isASCII), "Prompts are never localized")
                XCTAssertTrue(PromptBuilder.userMessage(for: request).contains("林語晴: 我們週五上線。\nSpeaker 2: OK."))
                systems.insert(system)
            }
            XCTAssertEqual(systems.count, MeetingSummaryTemplate.allCases.count, "Each template has its own prompt")
        }

        do { // SectionsStayBoundedAndSplitLongEdits
            var document = TranscriptDocument(recordingID: "fixture", title: "Long", configuration: .init())
            document.words = (0..<40).map { .init(start: Double($0) * 2, end: Double($0) * 2 + 1, text: String(repeating: "a", count: 500), speaker: $0 % 2 == 0 ? "1" : "2") }
            document.rebuildTurns()
            document.turns[0].editedText = String(repeating: "b", count: 20_000)
            let sections = MeetingSummaryPrompt.sections(for: document)
            XCTAssertGreaterThan(sections.count, 3)
            XCTAssertTrue(sections.allSatisfy { $0.count <= MeetingSummaryPrompt.sectionCharacterLimit })
            XCTAssertEqual(sections.joined().filter { $0 == "b" }.count, 20_000)
        }

        // The tracked-length split must match the original character-by-character
        // split exactly, and stay fast for a long CJK meeting (review #5).
        do { // SectionsMatchCharacterSplitAndStayFast
            func reference(_ document: TranscriptDocument, limit: Int) -> [String] {
                var chunks: [String] = []; var current = ""
                for turn in document.turns {
                    let line = document.speakerName(turn.speaker, labels: .english) + ": " + turn.text + "\n"
                    if current.count + line.count > limit, !current.isEmpty { chunks.append(current); current = "" }
                    for character in line {
                        current.append(character)
                        if current.count >= limit { chunks.append(current); current = "" }
                    }
                }
                if !current.isEmpty { chunks.append(current) }
                return chunks
            }
            for (count, length) in [(3, 10), (40, 37), (25, 199), (12, 1_000)] {
                var document = TranscriptDocument(recordingID: "fixture", title: "Split", configuration: .init())
                document.words = (0..<count).map { .init(start: Double($0) * 2, end: Double($0) * 2 + 1,
                    text: String(repeating: $0 % 3 == 0 ? "會" : "a", count: length + $0), speaker: $0 % 2 == 0 ? "1" : "2") }
                document.rebuildTurns()
                for limit in [50, 200, 1_000] {
                    XCTAssertEqual(MeetingSummaryPrompt.sections(for: document, limit: limit), reference(document, limit: limit),
                                   "\(count)×\(length) at \(limit)")
                }
            }
            var long = TranscriptDocument(recordingID: "fixture", title: "Long", configuration: .init())
            long.words = (0..<300).map { .init(start: Double($0) * 2, end: Double($0) * 2 + 1,
                text: String(repeating: "我們週五上線", count: 80), speaker: $0 % 2 == 0 ? "1" : "2") }
            long.rebuildTurns()
            let started = ContinuousClock.now
            let sections = MeetingSummaryPrompt.sections(for: long)
            XCTAssertLessThan(started.duration(to: .now), .seconds(1), "About 150,000 characters must split quickly")
            XCTAssertEqual(sections.joined().count, long.turns.map { long.speakerName($0.speaker, labels: .english).count + 2 + $0.text.count + 1 }.reduce(0, +))
        }
    }

    /// `xcodebuild -testLanguage <code>` checks what people copy and export in the other languages (AD-321).
    func testSpeakerLabelsFollowTheInterfaceLanguageAndRequestsStayInEnglish() throws {
        let labels = ["en": ("Speaker 2", "Speaker 007", "Unknown speaker"), "es": ("Hablante 2", "Hablante 007", "Hablante desconocido"),
                      "ja": ("話者 2", "話者 007", "不明な話者"), "zh-Hans": ("发言人 2", "发言人 007", "未知发言人"),
                      "zh-Hant": ("講者 2", "講者 007", "未知講者")]
        var document = TranscriptDocument(recordingID: "fixture", title: "Sync", configuration: .init())
        document.words = [.init(start: 0, end: 1, text: "Hello.", speaker: "2"), .init(start: 3, end: 4, text: "Hi.", speaker: "007"),
                          .init(start: 6, end: 7, text: "Bye.")]
        document.rebuildTurns()
        for (language, expected) in labels {
            let localized = try XCTUnwrap(SpeakerLabel(language: language), language)
            XCTAssertEqual(document.speakerName("2", labels: localized), expected.0)
            XCTAssertEqual(document.speakerName("007", labels: localized), expected.1, "IDs that only look alike stay apart")
            XCTAssertEqual(document.speakerName(nil, labels: localized), expected.2)
            let output = TranscriptDocument.OutputSpeakerLabels(document, labels: localized)
            XCTAssertEqual(["2", "007", nil].map { output.prefix($0) }, [expected.0, expected.1, expected.2].map { $0 + ": " })
            // Add Speaker used to save the label as the name, in the language of that day.
            var saved = document
            saved.speakerNames = ["2": expected.0]
            XCTAssertNil(saved.givenSpeakerName("2"), language)
            XCTAssertEqual(saved.speakerName("2", labels: .english), "Speaker 2")
            XCTAssertTrue(SpeakerNameLibrary.isPlaceholder(expected.0) && SpeakerNameLibrary.isPlaceholder(expected.2), language)
            XCTAssertEqual(saved.rememberableSpeakerNames, [])
            XCTAssertEqual(saved.speakerNames, ["2": expected.0], "The saved transcript is not rewritten")
        }
        // What people copy and export follows the language this process runs in; -testLanguage runs the others.
        let current = try XCTUnwrap(labels[XCTUnwrap(Bundle.module.preferredLocalizations.first)])
        let text = "\(current.0): Hello.\n\n\(current.1): Hi.\n\n\(current.2): Bye."
        XCTAssertEqual(document.textForCopy(original: false), text)
        for format in [TranscriptExport.Format.txt, .srt, .vtt] {
            let exported = String(decoding: try TranscriptExport.data(document, format: format), as: UTF8.self)
            for line in text.components(separatedBy: "\n\n") { XCTAssertTrue(exported.contains(line), exported) }
        }
        // A model reads the same request everywhere, also where two speakers share a name.
        XCTAssertEqual(MeetingSummaryPrompt.sections(for: document), ["Speaker 2: Hello.\nSpeaker 007: Hi.\nUnknown speaker: Bye.\n"])
        document.speakerNames = ["2": "Alex", "007": "Alex", "9": " "]
        XCTAssertEqual(MeetingSummaryPrompt.sections(for: document),
                       ["Speaker 2 · Alex: Hello.\nSpeaker 007 · Alex: Hi.\nUnknown speaker: Bye.\n"])
        struct Saved: Decodable { let speakers: [String: String] }
        let json = try JSONDecoder().decode(Saved.self, from: TranscriptExport.data(document, format: .json))
        XCTAssertEqual(json.speakers, ["2": "Alex", "007": "Alex"], "Only names a person gave")
        // A name that only starts or ends like a label is a name.
        document.speakerNames = ["2": "Speaker 3", "007": "Agent 007"]
        XCTAssertEqual(["2", "007"].map { document.speakerName($0) }, ["Speaker 3", "Agent 007"])
    }

    // MARK: Runner

    private struct FakeRefiner: Refiner {
        let id = "fake"
        let requests: Locked<[RefineRequest]>
        let reply: @Sendable (Int) throws -> String
        func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            let index = requests.withLock { $0.append(request); return $0.count - 1 }
            return RefineResult(text: try reply(index), engine: id, latencyMs: 1, promptVersion: "test")
        }
    }

    @MainActor private func runner(_ history: HistoryStore, root: URL, refiner: any Refiner) -> MediaJobRunner {
        let media = MediaJobRunner(history: history, directory: root,
                                   factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                                   credentialReader: { _ in nil }, refinerProvider: { _ in refiner })
        // What the system model holds differs between Macs, and with it the number of sections.
        media.summaryContextSize = { _ in nil }
        return media
    }

    @MainActor func testSummarizeRecordsSelectedTemplateAndFailedOrEmptyResultKeepsEarlierSummary() async throws {
        do { // SummarizeUsesSelectedTemplateThroughInjectedRefinerAndRecordsIt
            let root = try directory(); let history = try HistoryStore(directory: root)
            var document = try completedDocument(history)
            document.setSpeakerName("Alex", for: "1"); document = try history.updateDocument(document)
            let requests = Locked<[RefineRequest]>([])
            let media = runner(history, root: root, refiner: FakeRefiner(requests: requests, reply: { _ in "  - Alex: ship on Friday\n" }))
            media.summarize(id: document.id, configuration: LLMConfig(), template: .actionItems)
            while media.isBusy { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(media.issue)
            let saved = try XCTUnwrap(history.document(id: document.id))
            XCTAssertEqual(saved.summary, "- Alex: ship on Friday")
            XCTAssertEqual(saved.summaryTemplate, .actionItems)

            // An introduction line is not part of the summary.
            let introduced = runner(history, root: root, refiner: FakeRefiner(requests: Locked<[RefineRequest]>([]),
                                                                               reply: { _ in "Here is the summary:\n\n- Alex: ship on Friday" }))
            introduced.summarize(id: document.id, configuration: LLMConfig(), template: .actionItems)
            while introduced.isBusy { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(introduced.issue)
            XCTAssertEqual(try XCTUnwrap(history.document(id: document.id)).summary, "- Alex: ship on Friday")
            XCTAssertEqual(saved.turns, document.turns, "The transcript is unchanged")
            let sent = requests.value
            XCTAssertEqual(sent.count, 1)
            XCTAssertEqual(sent.first?.profile.task, MeetingSummaryTemplate.actionItems.profile.task)
            XCTAssertTrue(sent.first?.transcript.contains("Alex: We ship on Friday.") == true)
        }

        do { // FailedOrEmptySummaryKeepsTranscriptAndEarlierSummary
            let root = try directory(); let history = try HistoryStore(directory: root)
            var document = try completedDocument(history)
            document.summary = "Earlier summary"; document.summaryTemplate = .brief
            document = try history.updateDocument(document)
            struct Offline: Error {}
            // AD-225: a summary that carries the model's deliberation is not saved either.
            let replies: [@Sendable (Int) throws -> String] = [
                { _ in throw Offline() }, { _ in "  \n" },
                { _ in "Wait, let me reconsider who owns the launch.\n\n- Alex: ship on Friday\n\nLet me double-check that." },
                { _ in "<think>Who said Friday?\n\n- Alex: ship on Friday" },
            ]
            for reply in replies {
                let media = runner(history, root: root, refiner: FakeRefiner(requests: Locked<[RefineRequest]>([]), reply: reply))
                media.summarize(id: document.id, configuration: LLMConfig(), template: .minutes)
                while media.isBusy { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertNotNil(media.issue)
                let saved = try XCTUnwrap(history.document(id: document.id))
                XCTAssertEqual(saved.summary, "Earlier summary"); XCTAssertEqual(saved.summaryTemplate, .brief)
                XCTAssertEqual(saved.turns, document.turns); XCTAssertEqual(saved.revision, document.revision)
            }
        }
    }

    // MARK: Longer transcripts (AD-405)

    /// Answers when `reply` does; a wait inside it ends with the request's own cancellation.
    private struct SlowRefiner: Refiner {
        let id = "slow"
        let requests: Locked<[RefineRequest]>
        let reply: @Sendable (RefineRequest) async throws -> String
        func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            requests.withLock { $0.append(request) }
            return RefineResult(text: try await reply(request), engine: id, latencyMs: 1, promptVersion: "test")
        }
    }

    /// Ends only by cancellation, so no test waits for the clock.
    private static let never: @Sendable (TimeInterval) async throws -> Void = { _ in try await Task.sleep(for: .seconds(600)) }

    @MainActor private func finish(_ media: MediaJobRunner) async throws {
        while media.isBusy { try await Task.sleep(for: .milliseconds(5)) }
    }

    func testASummaryRequestHasItsOwnBoundedTimeLimit() {
        func limit(_ kind: LLMProviderKind, _ seconds: Double, baseURL: String? = nil) -> TimeInterval {
            var config = LLMConfig(kind: kind, model: "fixture")
            config.timeoutSeconds = seconds
            if let baseURL { config.baseURL = baseURL }
            return MediaJobRunner.summaryRequestTimeout(for: config)
        }
        XCTAssertEqual(limit(.openAI, 20), 120)
        XCTAssertEqual(limit(.claudeCode, 20), 120)
        XCTAssertEqual(limit(.appleIntelligence, 20), 240)
        XCTAssertEqual(limit(.openAICompatible, 3, baseURL: "http://localhost:1234/v1"), 240)
        XCTAssertEqual(limit(.openAICompatible, 3, baseURL: "http://192.0.2.4:1234/v1"), 240, "A server of one's own may be slow too")
        XCTAssertEqual(limit(.openAI, 180), 180, "A longer limit of the person's own stays")
        XCTAssertEqual(limit(.openAI, 9_000), 300, "Nothing waits without end")
    }

    @MainActor func testTheModelIsReadyBeforeTheFirstRequestAndLoadingHasItsOwnTime() async throws {
        let root = try directory(), history = try HistoryStore(directory: root)
        let document = try completedDocument(history)
        let events = Locked<[String]>([]), asked = Locked<[LLMConfig]>([])
        let refiner = SlowRefiner(requests: Locked([])) { _ in events.withLock { $0.append("request") }; return "- Friday" }
        let media = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                                   credentialReader: { _ in nil }, refinerProvider: { config in asked.withLock { $0.append(config) }; return refiner })
        media.summarySleep = { seconds in events.withLock { $0.append("limit \(Int(seconds))") }; try await Self.never(seconds) }
        media.prepareRefinement = { config in
            asked.withLock { $0.append(config) }
            events.withLock { $0.append("loaded") }
            return .lmStudio
        }
        media.summarize(id: document.id, configuration: LLMConfig(kind: .openAICompatible, model: "fixture"), template: .brief)
        try await finish(media)
        XCTAssertNil(media.issue)
        XCTAssertEqual(try history.document(id: document.id)?.summary, "- Friday")
        XCTAssertEqual(events.value.filter { !$0.hasPrefix("limit") }, ["loaded", "request"])
        // A timer that never got to run before its work ended leaves no trace.
        XCTAssertTrue(Set(events.value.filter { $0.hasPrefix("limit") }).isSubset(of: ["limit 300", "limit 240"]), "\(events.value)")
        XCTAssertEqual(asked.value.map(\.timeoutSeconds), [240, 240], "The refiner's own limit is the summary's, not dictation's")
    }

    @MainActor func testAFailedSummarySaysWhyAndWhatToDoAndKeepsTheEarlierOne() async throws {
        let root = try directory(), history = try HistoryStore(directory: root)
        var document = try completedDocument(history)
        document.summary = "Earlier summary"; document.summaryTemplate = .brief
        document = try history.updateDocument(document)

        /// Runs one summary and returns its failure and how many requests were sent.
        func run(prepare: (@MainActor @Sendable (LLMConfig) async throws -> RefinementPreparationBackend)? = nil,
                 expires: TimeInterval? = nil, reply: @escaping @Sendable (RefineRequest) async throws -> String) async throws -> (issue: String, requests: Int) {
            let requests = Locked<[RefineRequest]>([])
            let media = runner(history, root: root, refiner: SlowRefiner(requests: requests, reply: reply))
            media.prepareRefinement = prepare
            media.summarySleep = { seconds in if seconds != expires { try await Self.never(seconds) } }
            media.summarize(id: document.id, configuration: LLMConfig(kind: .openAICompatible, model: "fixture"), template: .minutes)
            try await finish(media)
            let saved = try XCTUnwrap(history.document(id: document.id))
            XCTAssertEqual(saved.summary, "Earlier summary"); XCTAssertEqual(saved.revision, document.revision)
            guard case .failed = media.outcome else { XCTFail("Not a failure: \(String(describing: media.outcome))"); return ("", 0) }
            return (try XCTUnwrap(media.issue), requests.value.count)
        }
        func text(_ error: any Error) -> String {
            FailureText.sentences("Summary failed. The transcript is unchanged.", FailureText.reason(error))
        }

        let slow = try await run(expires: 240) { _ in try await Self.never(0); return "" }
        XCTAssertEqual(slow.issue, text(MediaError.summaryTimedOut)); XCTAssertLessThanOrEqual(slow.requests, 1, "Never asked again")

        let loading = try await run(prepare: { _ in try await Self.never(0); return .lmStudio }, expires: 300) { _ in "- Friday" }
        XCTAssertEqual(loading.issue, text(MediaError.summaryModelTimedOut)); XCTAssertEqual(loading.requests, 0)

        let unreachable = try await run(prepare: { _ in throw URLError(.cannotConnectToHost) }) { _ in "- Friday" }
        XCTAssertEqual(unreachable.issue, text(URLError(.cannotConnectToHost))); XCTAssertEqual(unreachable.requests, 0)

        let failures: [(any Error, MediaError)] = [
            (RefinerError.timeout, .summaryTimedOut), (URLError(.timedOut), .summaryTimedOut),
            (RefinerError.incompleteOutput, .summaryIncomplete), (RefinerError.offline, .summaryOffline),
        ]
        for (error, shown) in failures {
            let failed = try await run { _ in throw error }
            XCTAssertEqual(failed.issue, text(shown))
        }
        for error in [MediaError.summaryTimedOut, .summaryModelTimedOut, .summaryTooLong, .summaryIncomplete, .summaryOffline] {
            XCTAssertTrue(FailureText.isOwn(error)); XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    @MainActor func testCancellingEndsASummaryWhileItsModelLoads() async throws {
        let root = try directory(), history = try HistoryStore(directory: root)
        let document = try completedDocument(history), requests = Locked<[RefineRequest]>([]), loading = Locked(false)
        let media = runner(history, root: root, refiner: SlowRefiner(requests: requests) { _ in "- Friday" })
        media.summarySleep = Self.never
        media.prepareRefinement = { _ in loading.withLock { $0 = true }; try await Self.never(0); return .lmStudio }
        media.summarize(id: document.id, configuration: LLMConfig(kind: .openAICompatible, model: "fixture"), template: .brief)
        while !loading.value { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(media.canPause, "A summary has no Resume")
        media.cancel()
        try await finish(media)
        guard case .cancelled = media.outcome else { return XCTFail("\(String(describing: media.outcome))") }
        XCTAssertEqual(requests.value.count, 0)
        XCTAssertNil(try history.document(id: document.id)?.summary)
    }

    // MARK: Asking again (AD-414)

    /// A transcript of four sections whose first letters tell them apart, and what was asked of the model.
    @MainActor private final class LongSummary {
        let history: HistoryStore, root: URL
        var document: TranscriptDocument
        let media: MediaJobRunner
        let requests = Locked<[RefineRequest]>([])
        /// Answers a section by its number, 0 to 3.
        let answer = Locked<@Sendable (Int) async throws -> String>({ "- \($0)" })
        let loads = Locked(0)
        var asked: [Int] { requests.value.map { Self.number($0) } }

        nonisolated static func number(_ request: RefineRequest) -> Int {
            let letters = Array("ABCD")
            return letters.firstIndex { request.transcript.filter { $0.isUppercase }.contains($0) } ?? -1
        }

        init(root: URL, document: TranscriptDocument, history: HistoryStore) throws {
            self.root = root; self.history = history
            var document = document
            let limit = MeetingSummaryPrompt.sectionCharacterLimit
            document.words = []
            document.turns = "ABCD".enumerated().map { index, letter in
                .init(id: index, start: Double(index), end: Double(index) + 1, originalText: String(letter) + String(repeating: "x", count: limit - 1000),
                      overlapping: false)
            }
            document.configuration.identifySpeakers = false
            self.document = try history.updateDocument(document)
            let requests = requests, answer = answer, loads = loads
            media = MediaJobRunner(history: history, directory: root, factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                                   credentialReader: { _ in nil }, refinerProvider: { _ in
                loads.withLock { $0 += 1 }
                return SlowRefiner(requests: requests) { try await answer.value(LongSummary.number($0)) }
            })
            media.summarySleep = MeetingSpeakerSummaryTests.never
        }

        /// The sections one attempt asks for.
        func summarize(_ template: MeetingSummaryTemplate = .brief, _ configuration: LLMConfig = LLMConfig(kind: .openAI, model: "one")) async -> [Int] {
            let before = requests.value.count
            media.summarize(id: document.id, configuration: configuration, template: template)
            await media.finished()
            return Array(asked.dropFirst(before))
        }
        func fails(at section: Int, with reply: String? = nil) {
            answer.withLock { $0 = { if $0 != section { return "- \($0)" }; if let reply { return reply }; throw RefinerError.timeout } }
        }
        func works() { answer.withLock { $0 = { "- \($0)" } } }
        var summary: String? { get throws { try history.document(id: document.id)?.summary } }
        static let whole = "Part 1\n- 0\n\nPart 2\n- 1\n\nPart 3\n- 2\n\nPart 4\n- 3"
    }
    @MainActor private func longSummary() throws -> LongSummary {
        let root = try directory(), history = try HistoryStore(directory: root)
        return try LongSummary(root: root, document: completedDocument(history), history: history)
    }

    @MainActor func testAskingAgainOnlySendsTheSectionsThatAreMissing() async throws {
        // Whatever ended it: a timeout, an empty answer or one that failed its check.
        for reply in [nil, "  \n", "<think>Who said Friday?\n\n- Alex"] as [String?] {
            let long = try longSummary()
            long.fails(at: 2, with: reply)
            var asked = await long.summarize()
            XCTAssertEqual(asked, [0, 1, 2])
            XCTAssertNil(try long.summary)
            XCTAssertNotNil(long.media.issue)
            // Again in the same place: nothing before it is sent, and what was refused is not kept.
            asked = await long.summarize()
            XCTAssertEqual(asked, [2])
            long.works()
            // Waiting longer is the same summary.
            var patient = LLMConfig(kind: .openAI, model: "one"); patient.timeoutSeconds = 200
            asked = await long.summarize(.brief, patient)
            XCTAssertEqual(asked, [2, 3])
            XCTAssertNil(long.media.issue)
            XCTAssertEqual(try long.summary, LongSummary.whole)
            // A finished summary leaves nothing behind.
            asked = await long.summarize()
            XCTAssertEqual(asked, [0, 1, 2, 3])
        }
    }

    @MainActor func testCancellingKeepsTheFinishedSections() async throws {
        let long = try longSummary(), waiting = Locked(false)
        long.answer.withLock { $0 = { if $0 == 1 { waiting.withLock { $0 = true }; try await Self.never(0) }; return "- \($0)" } }
        long.media.summarize(id: long.document.id, configuration: LLMConfig(kind: .openAI, model: "one"), template: .brief)
        try await waitUntil("the second section is asked for") { !long.media.isBusy || waiting.value }
        long.media.cancel()
        await long.media.finished()
        guard case .cancelled = long.media.outcome else { return XCTFail("\(String(describing: long.media.outcome))") }
        long.works()
        let asked = await long.summarize()
        XCTAssertEqual(asked, [1, 2, 3])
        XCTAssertEqual(try long.summary, LongSummary.whole)
    }

    /// When only saving failed, asking again saves and needs no model.
    @MainActor func testASummaryThatCouldNotBeSavedIsNotWrittenAgain() async throws {
        let long = try longSummary()
        try await long.history.dbQueue.write { try $0.execute(sql: """
            CREATE TRIGGER refused BEFORE UPDATE ON mediaDocument BEGIN SELECT RAISE(ABORT, 'refused by the test'); END
            """) }
        var asked = await long.summarize()
        XCTAssertEqual(asked, [0, 1, 2, 3])
        XCTAssertNotNil(long.media.issue)
        try await long.history.dbQueue.write { try $0.execute(sql: "DROP TRIGGER refused") }
        asked = await long.summarize()
        XCTAssertEqual(asked, [])
        XCTAssertEqual(long.loads.value, 1)
        XCTAssertEqual(try long.summary, LongSummary.whole)
    }

    @MainActor func testAnyDifferenceStartsTheSummaryOver() async throws {
        let one = LLMConfig(kind: .openAI, model: "one")
        var harder = one; harder.thinkingEffort = one.thinkingEffort == .high ? .low : .high
        let others: [(String, MeetingSummaryTemplate, LLMConfig)] = [
            ("template", .minutes, one), ("model", .brief, LLMConfig(kind: .openAI, model: "two")),
            ("provider", .brief, LLMConfig(kind: .gemini, model: "one")), ("thinking effort", .brief, harder),
        ]
        for (what, template, configuration) in others {
            let long = try longSummary()
            long.fails(at: 2)
            _ = await long.summarize()
            var asked = await long.summarize(template, configuration)
            XCTAssertEqual(asked, [0, 1, 2], what)
            // The first one was given up with it.
            asked = await long.summarize()
            XCTAssertEqual(asked, [0, 1, 2], what)
        }
        // A word, or a name in front of it, in a section that was finished.
        for change in ["text", "gap"] {
            let long = try longSummary()
            long.fails(at: 2)
            _ = await long.summarize()
            var edited = try XCTUnwrap(try long.history.document(id: long.document.id))
            if change == "text" { edited.turns[0].editedText = edited.turns[0].originalText + "y" }
            else { edited.gaps = [.init(start: 3.5, end: 4)] }
            long.document = try long.history.updateDocument(edited)
            let asked = await long.summarize()
            XCTAssertEqual(asked, [0, 1, 2], change)
        }
        // A title is not part of a request.
        let long = try longSummary()
        long.fails(at: 2)
        _ = await long.summarize()
        var renamed = try XCTUnwrap(try long.history.document(id: long.document.id))
        renamed.title = "Renamed"
        long.document = try long.history.updateDocument(renamed)
        let asked = await long.summarize()
        XCTAssertEqual(asked, [2])
    }

    /// One transcript's sections at a time, and none of a transcript that is gone.
    @MainActor func testFinishedSectionsAreBoundedAndGoWithTheirTranscript() async throws {
        let long = try longSummary(), first = long.document
        long.fails(at: 2)
        _ = await long.summarize()
        XCTAssertEqual(long.history.unfinishedSummary.withLock { $0?.parts }, ["- 0", "- 1"])
        let other = try LongSummary(root: long.root, document: completedDocument(long.history), history: long.history)
        other.fails(at: 0)
        _ = await other.summarize()
        XCTAssertEqual(long.history.unfinishedSummary.withLock { $0?.key.documentID }, first.id, "Nothing finished replaces nothing")
        other.fails(at: 1)
        _ = await other.summarize()
        XCTAssertEqual(long.history.unfinishedSummary.withLock { $0?.key.documentID }, other.document.id)
        try long.history.deleteDocument(id: first.id)
        XCTAssertNotNil(long.history.unfinishedSummary.withLock { $0 })

        let removals: [(String, @MainActor (LongSummary) async throws -> Void)] = [
            ("deleting it", { try $0.history.deleteDocument(id: $0.document.id) }),
            ("deleting it with its recording", { try $0.history.deleteDocumentAndRecording(id: $0.document.id) }),
            ("removing history and audio", { try $0.history.deleteAll() }),
            ("removing history", { try $0.history.deleteHistoryKeepingAudio() }),
            ("any cleanup", { try await $0.media.prepareCleanup() }),
            ("closing for Reset", { try $0.history.close() }),
        ]
        for (what, remove) in removals {
            let long = try longSummary()
            long.fails(at: 2)
            _ = await long.summarize()
            let kept = try XCTUnwrap(long.history.unfinishedSummary.withLock { $0 })
            try await remove(long)
            XCTAssertNil(long.history.unfinishedSummary.withLock { $0 }, what)
            if what.hasPrefix("deleting") {
                // A summary that ends after its transcript was deleted leaves nothing either.
                try long.history.keep(kept)
                XCTAssertNil(long.history.unfinishedSummary.withLock { $0 }, what)
            }
        }
    }

    /// One long line, as an edited text-only transcript has, and short ones.
    private func longDocument(_ sentence: String, characters: Int) -> TranscriptDocument {
        var document = TranscriptDocument(recordingID: "fixture", title: "Long", configuration: .init())
        document.words = (0..<20).map { .init(start: Double($0) * 2, end: Double($0) * 2 + 1, text: sentence, speaker: $0 % 2 == 0 ? "1" : "2") }
        document.rebuildTurns()
        document.turns[0].editedText = String(String(repeating: sentence, count: characters / sentence.count + 1).prefix(characters))
        return document
    }

    func testRequestsLeaveTheSystemModelRoomForItsAnswer() {
        XCTAssertEqual(MeetingSummaryPrompt.tokenThirds("We ship."), 8)
        XCTAssertEqual(MeetingSummaryPrompt.tokenThirds("週五上線"), 12)
        for sentence in ["我們決定週五上線，由陳小姐負責通知客戶。", "金曜日に公開することに決めました。", "금요일에 출시하기로 결정했습니다.",
                         "We decided to ship on Friday and tell the customers. ", "Мы решили выпустить это в пятницу. "] {
            let document = longDocument(sentence, characters: 12_000)
            for template in MeetingSummaryTemplate.allCases {
                let plain = MeetingSummaryPrompt.requests(for: document, template: template)
                let requests = MeetingSummaryPrompt.requests(for: document, template: template, contextSize: 4_096)
                // English is short enough in tokens that smaller sections can still be as many.
                XCTAssertGreaterThanOrEqual(requests.count, plain.count, sentence)
                XCTAssertLessThan(requests.map(\.transcript.count).max() ?? 0, plain.map(\.transcript.count).max() ?? 0, sentence)
                XCTAssertEqual(requests.map(\.transcript).joined(), plain.map(\.transcript).joined(), "Nothing is left out")
                for request in requests {
                    let thirds = MeetingSummaryPrompt.tokenThirds(PromptBuilder.systemPrompt(for: request) + PromptBuilder.userMessage(for: request))
                    XCTAssertLessThanOrEqual(thirds, (4_096 - 1_300) * 3, "\(template) \(sentence)")
                    let own = AppleIntelligenceSummarizer(template: template, document: document)
                    XCTAssertLessThanOrEqual(MeetingSummaryPrompt.tokenThirds(own.instructions(for: request.transcript) + own.prompt(for: request.transcript)),
                                             (4_096 - 1_300) * 3, "\(template) \(sentence)")
                }
                // A roomier model still gets no more than any other provider.
                let roomy = MeetingSummaryPrompt.requests(for: document, template: template, contextSize: 200_000)
                XCTAssertEqual(roomy.map(\.transcript), plain.map(\.transcript))
            }
        }
    }

    @MainActor func testASectionThatStillDoesNotFitIsDividedAndNothingIsLost() async throws {
        guard #available(macOS 26, *) else { return }
        let full = LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "fixture"))
        XCTAssertTrue(AppleIntelligenceRefiner.isContextSizeExceeded(full))
        XCTAssertFalse(AppleIntelligenceRefiner.isContextSizeExceeded(RefinerError.timeout))
        if #available(macOS 27, *) {
            XCTAssertTrue(AppleIntelligenceRefiner.isContextSizeExceeded(
                LanguageModelError.contextSizeExceeded(.init(contextSize: 4_096, tokenCount: 5_000, debugDescription: "fixture"))))
        }
        let root = try directory(), history = try HistoryStore(directory: root)
        var document = try completedDocument(history)
        document.turns[0].editedText = longDocument("我們決定週五上線。", characters: 6_000).turns[0].text
        document = try history.updateDocument(document)
        let whole = MeetingSummaryPrompt.requests(for: document, template: .brief, contextSize: 4_096).map(\.transcript)

        let answered = Locked<[String]>([]), requests = Locked<[RefineRequest]>([]), fails = Locked(false)
        let media = runner(history, root: root, refiner: SlowRefiner(requests: requests) { request in
            guard request.transcript.count <= 1_000 else { throw full }
            if fails.value, answered.value.count == 3 { throw RefinerError.timeout }
            answered.withLock { $0.append(request.transcript) }
            return "- Friday"
        })
        media.summarySleep = Self.never
        media.summaryContextSize = { _ in 4_096 }
        fails.withLock { $0 = true }
        media.summarize(id: document.id, configuration: LLMConfig(kind: .appleIntelligence), template: .brief)
        try await finish(media)
        XCTAssertNotNil(media.issue)
        XCTAssertEqual(answered.value.count, 3)
        // Halves already written are not asked for again (AD-414).
        fails.withLock { $0 = false }
        media.summarize(id: document.id, configuration: LLMConfig(kind: .appleIntelligence), template: .brief)
        try await finish(media)
        XCTAssertNil(media.issue)
        XCTAssertGreaterThan(answered.value.count, whole.count)
        XCTAssertEqual(answered.value.joined(), whole.joined(), "Every character once, in order")
        XCTAssertEqual(try history.document(id: document.id)?.summary?.components(separatedBy: "- Friday").count, answered.value.count + 1)

        // A model that never has room ends the summary instead of dividing for ever.
        let refused = Locked<[RefineRequest]>([])
        let small = runner(history, root: root, refiner: SlowRefiner(requests: refused) { _ in throw full })
        small.summarySleep = Self.never
        small.summaryContextSize = { _ in 4_096 }
        small.summarize(id: document.id, configuration: LLMConfig(kind: .appleIntelligence), template: .brief)
        try await finish(small)
        XCTAssertTrue(small.issue?.contains(MediaError.summaryTooLong.localizedDescription) == true, small.issue ?? "")
        XCTAssertLessThan(refused.value.count, 10)
    }

    // MARK: What the system model really did (AD-438)

    /// Asked as if to clean up a dictation, it copied the transcript. Only a summary's own words go to it.
    @MainActor func testTheSystemModelIsAskedForASummaryInWordsOfItsOwn() async throws {
        let root = try directory(), history = try HistoryStore(directory: root)
        let document = try completedDocument(history), asked = Locked<[[String]]>([])
        let media = runner(history, root: root, refiner: AppleIntelligenceRefiner(timeout: 1, availability: { nil }, generate: { _, _ in
            XCTFail("The dictation's request"); return ""
        }))
        media.systemModel = { rules, prompt in asked.withLock { $0.append([rules, prompt]) }; return "**Plan**\n- - Ship on Friday." }
        for template in MeetingSummaryTemplate.allCases {
            media.summarize(id: document.id, configuration: LLMConfig(kind: .appleIntelligence), template: template)
            try await finish(media)
            XCTAssertNil(media.issue)
            XCTAssertEqual(try history.document(id: document.id)?.summary, "Plan\n- Ship on Friday.")
        }
        XCTAssertEqual(Set(asked.value.map { $0[0] }).count, 4); XCTAssertEqual(Set(asked.value.map { $0[1] }).count, 4)
        for request in asked.value {
            XCTAssertTrue(request.joined().allSatisfy(\.isASCII), "Prompts are never localized")
            for words in ["<transcription>", "CLEANUP", "RECOGNITION ERRORS", "dictation"] { XCTAssertFalse(request.joined().contains(words), words) }
        }
    }

    func testASummaryOfTheSystemModelNamesItsLanguageAndOnlyRealSpeakers() {
        var document = TranscriptDocument(recordingID: "fixture", title: "Sync", configuration: .init())
        document.words = [.init(start: 0, end: 1, text: "我們決定週五上線，由陳小姐通知客戶。", speaker: nil)]
        document.rebuildTurns()
        func asked(_ template: MeetingSummaryTemplate = .brief) -> (rules: String, prompt: String) {
            let own = AppleIntelligenceSummarizer(template: template, document: document)
            let text = MeetingSummaryPrompt.requests(for: document, template: template)[0].transcript
            return (own.instructions(for: text), own.prompt(for: text))
        }
        // Without speakers every line began with the same label, which the model took for a person.
        XCTAssertFalse(asked().prompt.contains("Unknown speaker")); XCTAssertFalse(asked().rules.contains("speaker. Credit"))
        XCTAssertTrue(asked().prompt.contains("<transcript>\n我們決定週五上線"))
        document.words = [.init(start: 0, end: 1, text: "我們決定週五上線。", speaker: "1"), .init(start: 2, end: 3, text: "好，我來通知客戶。", speaker: nil)]
        document.rebuildTurns(); document.speakerNames = ["1": "林語晴"]
        XCTAssertTrue(asked().prompt.contains("林語晴: 我們決定週五上線。\nUnknown speaker: 好，我來通知客戶。"))
        XCTAssertTrue(asked().rules.contains("speaker. Credit")); XCTAssertFalse(asked().rules.contains(MeetingSummaryPrompt.gapRule))
        document.addGaps([TranscriptGap(start: 1, end: 2)])
        XCTAssertTrue(asked().rules.contains(MeetingSummaryPrompt.gapRule))
        for (text, language) in [("我們決定週五上線，由陳小姐通知客戶。", "Chinese, Traditional"), ("我们决定周五上线，由陈小姐通知客户。", "Chinese, Simplified"),
                                 ("金曜日に公開することに決めました。", "Japanese"), ("금요일에 출시하기로 결정했습니다.", "Korean"),
                                 ("Decidimos publicarlo el viernes y avisar a los clientes.", "Spanish"), ("We decided to ship on Friday.", "English")] {
            let own = AppleIntelligenceSummarizer(template: .minutes, document: document)
            XCTAssertTrue(own.instructions(for: text).contains("Write in \(language);"), text); XCTAssertTrue(own.prompt(for: text).contains("minutes in \(language),"), text)
        }
    }

    /// The declined passage is found by dividing and left out; the rest of the summary stays and says so.
    @MainActor func testADeclinedPassageNeverCostsTheWholeSummary() async throws {
        guard #available(macOS 26, *) else { return }
        let declined = LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: "fixture"))
        XCTAssertTrue(AppleIntelligenceRefiner.isDeclined(declined))
        XCTAssertFalse(AppleIntelligenceRefiner.isDeclined(RefinerError.timeout))
        XCTAssertFalse(AppleIntelligenceRefiner.isDeclined(
            LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "fixture"))))
        if #available(macOS 27, *) {
            XCTAssertTrue(AppleIntelligenceRefiner.isDeclined(LanguageModelError.guardrailViolation(.init(debugDescription: "fixture"))))
            XCTAssertTrue(AppleIntelligenceRefiner.isDeclined(LanguageModelError.refusal(.init(explanation: "", debugDescription: "fixture"))))
        }
        let root = try directory(), history = try HistoryStore(directory: root)
        var document = try completedDocument(history)
        document.turns[0].editedText = String(repeating: "a", count: 3_000) + "!" + String(repeating: "b", count: 3_000)
        document = try history.updateDocument(document)
        let whole = MeetingSummaryPrompt.requests(for: document, template: .brief).map(\.transcript).joined()
        let configuration = LLMConfig(kind: .appleIntelligence), notice = "declined to summarize some passages"

        let answered = Locked<[String]>([]), refused = Locked<[String]>([]), fails = Locked(true)
        let media = runner(history, root: root, refiner: SlowRefiner(requests: Locked([])) { request in
            guard !request.transcript.contains("!") else { refused.withLock { $0.append(request.transcript) }; throw declined }
            // After the passage was left out, so that what is kept for the next try has to remember it.
            if fails.value, request.transcript.hasPrefix("b") { throw RefinerError.timeout }
            answered.withLock { $0.append(request.transcript) }
            return "- Friday"
        })
        media.summarySleep = Self.never
        media.summarize(id: document.id, configuration: configuration, template: .brief)
        try await finish(media)
        XCTAssertNotNil(media.issue)
        fails.withLock { $0 = false }
        media.summarize(id: document.id, configuration: configuration, template: .brief)
        try await finish(media)
        XCTAssertNil(media.issue)
        let summary = try XCTUnwrap(history.document(id: document.id)?.summary)
        XCTAssertTrue(summary.contains("- Friday") && summary.contains(notice), summary)
        let lost = whole.count - answered.value.joined().count
        XCTAssertGreaterThan(lost, 0); XCTAssertLessThan(lost, 2 * MeetingSummaryPrompt.smallestSection, "Only what is around the passage")
        XCTAssertLessThan(refused.value.count, 10)

        // Nothing at all to keep is a failure, and the summary from before stays.
        let nothing = runner(history, root: root, refiner: SlowRefiner(requests: Locked([])) { _ in throw declined })
        nothing.summarySleep = Self.never
        nothing.summarize(id: document.id, configuration: configuration, template: .minutes)
        try await finish(nothing)
        XCTAssertTrue(nothing.issue?.contains(MediaError.summaryDeclined.localizedDescription) == true, nothing.issue ?? "")
        XCTAssertEqual(try history.document(id: document.id)?.summary, summary)
        // Another transcript's summary says nothing of it.
        XCTAssertFalse(MeetingSummaryPrompt.combine(["- Friday"], for: document).contains(notice))
    }

    /// An answer that goes on for ever ends early, and its section is asked for again in two.
    @MainActor func testAnAnswerThatRunsOnIsAskedForInSmallerParts() async throws {
        let root = try directory(), history = try HistoryStore(directory: root)
        var document = try completedDocument(history)
        document.turns[0].editedText = String(repeating: "a", count: 4_000)
        document = try history.updateDocument(document)
        let answered = Locked<[String]>([])
        let media = runner(history, root: root, refiner: SlowRefiner(requests: Locked([])) { request in
            guard request.transcript.count <= 2_500 else { throw AppleIntelligenceSummarizer.AnswerRanOn() }
            answered.withLock { $0.append(request.transcript) }
            return "- Friday"
        })
        media.summarySleep = Self.never
        media.summarize(id: document.id, configuration: LLMConfig(kind: .appleIntelligence), template: .minutes)
        try await finish(media)
        XCTAssertNil(media.issue)
        XCTAssertEqual(answered.value.joined(), MeetingSummaryPrompt.requests(for: document, template: .minutes).map(\.transcript).joined())
        XCTAssertEqual(answered.value.count, 2)
    }

    /// Every form here came from the system model, which was asked for plain text.
    func testASummaryIsTidiedIntoThePlainTextThatWasAskedFor() {
        let forms = [
            ("- - the barge will be repaired", "- the barge will be repaired"), ("  - - 子項", "  - 子項"), ("* one\n• two", "- one\n- two"),
            ("**決定事項**", "決定事項"), ("## Decisions", "Decisions"), ("- **柏睿**：四月底前完成", "- 柏睿：四月底前完成"),
            ("- \"先在高雄試用\"", "- 先在高雄試用"), ("- 「先在高雄試用」", "- 先在高雄試用"), ("- “Ship on Friday.”", "- Ship on Friday."),
            ("- \"- 先在高雄試用。\"", "- 先在高雄試用。"), ("- \"- 後來全店都學了手語。", "- 後來全店都學了手語。"), ("- one  \n- two ", "- one\n- two"),
        ]
        for (written, wanted) in forms { XCTAssertEqual(MeetingSummaryPrompt.tidied(written), wanted) }
        // Everything else stays as written.
        for kept in ["- 「柏睿」和「郁翔」", "- \"A\" or \"B\"", "- 2 ** 3 ** 2", "- -3 degrees", "-", "#1 priority", "他說「可以」", "- 5 * 3", "「決定」", "", "a\n\nb"] {
            XCTAssertEqual(MeetingSummaryPrompt.tidied(kept), kept)
        }
    }

    func testASectionIsDividedBetweenLinesWherePossible() throws {
        func request(_ text: String) -> RefineRequest {
            RefineRequest(transcript: text, profile: MeetingSummaryTemplate.brief.profile, context: .empty, family: .general, dictionary: [])
        }
        let line = String(repeating: "a", count: 399) + "\n"
        XCTAssertEqual(try XCTUnwrap(MeetingSummaryPrompt.halves(of: request(line + line + line))).map(\.transcript.count), [400, 800])
        XCTAssertEqual(try XCTUnwrap(MeetingSummaryPrompt.halves(of: request(String(repeating: "會", count: 700)))).map(\.transcript.count), [350, 350])
        // A break too near an end would leave nearly the same request.
        let uneven = "a\n" + String(repeating: "b", count: 998)
        XCTAssertEqual(try XCTUnwrap(MeetingSummaryPrompt.halves(of: request(uneven))).map(\.transcript.count), [500, 500])
        XCTAssertNil(MeetingSummaryPrompt.halves(of: request(String(repeating: "a", count: 599))))
    }

    // MARK: Chinese script (AD-405)

    @MainActor func testASummaryIsWrittenInTheScriptOfItsTranscript() async throws {
        let reply = "- 范老師說可以\n- 这个后面再谈"
        let traditional = "- 范老師說可以\n- 這個後面再談", simplified = "- 范老师说可以\n- 这个后面再谈"
        func timed(_ script: ChineseScript?, language: String = "") -> MediaConfiguration {
            var configuration = MediaConfiguration(language: language, localModel: .qwenLarge)
            configuration.chineseScript = script
            return configuration
        }
        func plain(_ script: ChineseScript) -> MediaConfiguration {
            var configuration = MediaConfiguration(identifySpeakers: false)
            configuration.dictation = MediaDictationSelection(profileID: UUID(), engineID: "fixture", model: "Fixture", language: "",
                                                              chineseScript: script, uploadsAudio: false, refinement: nil)
            return configuration
        }
        let chinese = "范老師說可以", japanese = "参列者の数が多すぎて、全員が国境に参加した。"
        let cases: [(name: String, configuration: MediaConfiguration, spoken: String, current: ChineseScript?, expected: String)] = [
            ("the script it was transcribed in", timed(.traditional), chinese, .simplified, traditional),
            ("the same, text only", plain(.traditional), chinese, .simplified, traditional),
            ("simplified", plain(.simplified), chinese, .traditional, simplified),
            ("saved without a script", timed(nil), chinese, .traditional, traditional),
            ("no script anywhere", timed(nil), chinese, nil, reply),
            ("Auto", timed(.auto), chinese, .traditional, reply),
            ("Auto, text only", plain(.auto), chinese, .traditional, reply),
            ("another speech language", timed(nil, language: "ja"), japanese, .traditional, reply),
            ("mostly Japanese", timed(.traditional), japanese, .traditional, reply),
            ("mostly Japanese, text only", plain(.traditional), japanese, .traditional, reply),
        ]
        let root = try directory(), history = try HistoryStore(directory: root)
        for item in cases {
            var document = try completedDocument(history)
            document.configuration = item.configuration
            document.words = [.init(start: 0, end: 1, text: item.spoken)]
            document.rebuildTurns(); document = try history.updateDocument(document)
            let current = Locked<ChineseScript?>(item.current)
            let media = MediaJobRunner(history: history, directory: root,
                                       factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                                       credentialReader: { _ in nil },
                                       refinerProvider: { _ in FakeRefiner(requests: Locked([]), reply: { _ in reply }) },
                                       chineseScript: { current.value })
            media.summarize(id: document.id, configuration: LLMConfig())
            // The job has not begun yet, and a change made meanwhile belongs to the next summary.
            current.withLock { $0 = item.current == .simplified ? .traditional : .simplified }
            try await finish(media)
            XCTAssertNil(media.issue, item.name)
            XCTAssertEqual(try history.document(id: document.id)?.summary, item.expected, item.name)
        }
    }

    @MainActor func testASummaryKeepsVocabularyAndTheNamesOfSpeakers() async throws {
        let root = try directory(), history = try HistoryStore(directory: root)
        var document = try completedDocument(history)
        document.configuration.chineseScript = .traditional
        document.setSpeakerName("林志杰", for: "1"); document = try history.updateDocument(document)
        let media = MediaJobRunner(history: history, directory: root,
                                   factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }),
                                   credentialReader: { _ in nil },
                                   refinerProvider: { _ in FakeRefiner(requests: Locked([]), reply: { _ in "- 林志杰负责\n- 后小姐后天来" }) },
                                   dictionary: { [DictionaryEntry(term: "后小姐")] })
        media.summarize(id: document.id, configuration: LLMConfig())
        try await finish(media)
        XCTAssertNil(media.issue)
        XCTAssertEqual(try history.document(id: document.id)?.summary, "- 林志杰負責\n- 后小姐後天來")
    }
}
