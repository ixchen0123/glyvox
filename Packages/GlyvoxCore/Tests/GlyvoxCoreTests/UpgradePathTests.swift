import GRDB
import XCTest
@testable import GlyvoxCore

/// Data an older or newer Glyvox left behind (AD-318). Everything here is invented and written
/// the way the tagged sources of that version wrote it, never with today's encoders.
@MainActor
final class UpgradePathTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws { folder = try newFolder() }

    private func newFolder() throws -> URL {
        let url = TestScratch.directory.appendingPathComponent("glyvox-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    // MARK: - History

    private typealias Values = [String: (any DatabaseValueConvertible)?]

    /// One entry per schema change ever shipped, with what that version saved. A new migration
    /// needs an entry here: the first History test compares the two lists.
    private static let history: [(migration: String, adds: Values, also: (Database, Int) throws -> Void)] = [
        ("v1", ["createdAt": "2026-09-01 12:00:00.000", "appBundleId": "com.example.editor", "appName": "Editor",
                "mode": "Clean", "family": "document", "asrEngine": "example-speech", "llmEngine": "example-model",
                "promptVersion": "p5", "audioSeconds": 1.5, "asrMs": 20, "llmMs": 30, "inserted": true], { _, _ in }),
        ("v2", ["audioFilename": ""], { _, _ in }),
        // A cursor paste nothing confirmed.
        ("v3", ["inserted": false, "outputDestination": "cursor", "outputSucceeded": true], { _, _ in }),
        ("v4-recording-assets", ["recordingID": ""], { _, _ in }),
        ("v5-media-documents", [:], { db, index in
            let payload = """
                {"id":"document-1","createdAt":812345678.5,"recordingID":"\(audioID(index))","title":"Interview",
                 "configuration":{"engine":"local","whisperModel":"large-v3-v20240930_turbo","language":"en","identifySpeakers":true},
                 "stage":"completed","completedSeconds":2,"transcriptionComplete":true,"diarizationComplete":true,
                 "words":[{"start":0,"end":1,"text":"Hello there.","speaker":"1","overlapping":false}],
                 "turns":[{"id":0,"start":0,"end":1,"speaker":"1","originalText":"Hello there.","originalSpeaker":"1",
                           "editedText":"Hello, there.","overlapping":false}],
                 "speakerNames":{"1":"Ana"},"summary":"A greeting.","revision":3}
                """
            try insert(["id": "document-1", "createdAt": "2026-09-05 12:00:00.000", "recordingID": audioID(index),
                        "title": "Interview", "text": "Hello, there.", "revision": 3, "payload": Data(payload.utf8)],
                       into: "mediaDocument", db)
        }),
        ("v6-meeting-metadata", [:], { db, index in
            try db.execute(sql: "UPDATE recordingAsset SET source = 'meeting', captureIssue = 'App audio is missing.' WHERE id = ?",
                           arguments: [audioID(index)])
        }),
        ("v7-word-count", ["wordCount": 3], { _, _ in }),
        ("v8-speaker-names", [:], { db, _ in
            try insert(["key": "ana", "name": "Ana", "lastUsedAt": "2026-09-08 12:00:00.000"], into: "speakerName", db)
        }),
        ("v9-speed", ["flags": "[]", "sendRequest": "shift", "submitted": true], { _, _ in }),
        ("v10-stage-models", ["speechModel": "Example Speech", "speechOnDevice": true,
                              "refinementModel": "Example Model", "refinementOnDevice": false], { _, _ in }),
        ("v11-recording-title", [:], { db, index in
            try db.execute(sql: "UPDATE recordingAsset SET title = 'Weekly call' WHERE id = ?", arguments: [audioID(index)])
        }),
        ("v12-typed-characters", ["chineseCharacters": 0, "japaneseCharacters": 0], { _, _ in }),
    ]

    private nonisolated static func audioID(_ index: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", index) }

    /// Different for each, so one that was changed or took another's place shows.
    private nonisolated static func audio(_ index: Int) -> Data { WAVEncoder.encode(samples: [0, 0.5, -Float(index) / 32]) }

    private nonisolated static func insert(_ values: Values, into table: String, _ db: Database) throws {
        let columns = values.keys.sorted()
        try db.execute(sql: "INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))",
                       arguments: StatementArguments(columns.map { values[$0] ?? nil }))
    }

    /// Someone who used every version up to `last`: one dictation from each, with audio from v2 on.
    private func writeHistory(upTo last: Int, in folder: URL) throws {
        let audio = folder.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let final = folder.appendingPathComponent("history.sqlite"), draft = folder.appendingPathComponent("draft.sqlite")
        do {
            let store = try HistoryStore(directory: folder)
            let migrator = store.migrator()
            var configuration = Configuration()
            configuration.prepareDatabase { try $0.execute(sql: "PRAGMA synchronous = OFF") }
            let database = try DatabaseQueue(path: draft.path, configuration: configuration)
            var row: Values = [:]
            for (index, version) in Self.history.enumerated().prefix(last + 1) {
                try migrator.migrate(database, upTo: version.migration)
                row.merge(version.adds) { $1 }
                if index != 2 { row["inserted"] = true }
                for (column, suffix) in [("rawTranscript", "raw"), ("refinedText", "refined"), ("finalText", "final")] {
                    row[column] = "\(version.migration) \(suffix) words"
                }
                if index >= 1 {
                    row["audioFilename"] = Self.audioID(index) + ".wav"
                    try Self.audio(index).write(to: audio.appendingPathComponent(Self.audioID(index) + ".wav"))
                }
                if index >= 3 { row["recordingID"] = Self.audioID(index) }
                try database.write { db in
                    if index >= 3 {
                        try Self.insert(["id": Self.audioID(index), "createdAt": "2026-09-01 12:00:00.000",
                                         "filename": Self.audioID(index) + ".wav", "duration": 1.5, "source": "dictation"],
                                        into: "recordingAsset", db)
                    }
                    try Self.insert(row, into: "dictation", db)
                    try version.also(db, index)
                }
            }
            try database.close()
            try store.close()
        }
        try FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: draft, to: final)
    }

    private func checkHistory(_ store: HistoryStore, upTo last: Int, in folder: URL, _ message: String) throws {
        let records = try store.recent()
        XCTAssertEqual(records.map(\.finalText).sorted(),
                       Self.history.prefix(last + 1).map { "\($0.migration) final words" }.sorted(), message)
        for (index, version) in Self.history.enumerated().prefix(last + 1) {
            let note = "\(message): \(version.migration)"
            let record = try XCTUnwrap(records.first { $0.finalText == "\(version.migration) final words" }, note)
            XCTAssertEqual(record.rawTranscript, "\(version.migration) raw words", note)
            XCTAssertEqual(record.refinedText, "\(version.migration) refined words", note)
            XCTAssertEqual(record.appName, "Editor", note)
            XCTAssertEqual(record.createdAt, records[0].createdAt, note)
            XCTAssertEqual(record.deliveryStatus, index == 2 ? .sentUnverified : .delivered, note)
            XCTAssertNotNil(record.wordCount, note)
            XCTAssertEqual(record.submitted, index >= 8 ? true : nil, note)
            XCTAssertEqual(record.speechModel, index >= 9 ? "Example Speech" : nil, note)
            XCTAssertEqual(record.recordingID, index >= 1 ? Self.audioID(index) : nil, note)
            XCTAssertEqual(try store.audioURL(for: record).map { try Data(contentsOf: $0) }, index >= 1 ? Self.audio(index) : nil, note)
        }
        if last >= 4 {
            let document = try XCTUnwrap(store.document(id: "document-1"), message)
            XCTAssertEqual(document.text, "Hello, there.", message)
            XCTAssertEqual(document.originalText, "Hello there.", message)
            XCTAssertEqual(document.speakerName("1"), "Ana", message)
            XCTAssertEqual(document.summary, "A greeting.", message)
            XCTAssertEqual(document.recordingID, Self.audioID(4), message)
        }
        let assets = try store.recordings().entries.map(\.asset)
        XCTAssertEqual(assets.count, last, message)
        if last >= 5 { XCTAssertEqual(assets.first { $0.source == .meeting }?.captureIssue, "App audio is missing.", message) }
        if last >= 7 { XCTAssertEqual(try store.recentSpeakerNames(), ["Ana"], message) }
        if last >= 10 { XCTAssertEqual(assets.first { $0.id == Self.audioID(10) }?.title, "Weekly call", message) }
        // The cleanup every launch runs finds nothing to remove.
        XCTAssertEqual(try store.pruneAudio(olderThan: .distantPast), 0, message)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Recordings").path).count, last, message)
    }

    func testHistoryFromEveryEarlierSchemaKeepsTextAudioAndDelivery() async throws {
        XCTAssertEqual(try HistoryStore(inMemory: true).migrator().migrations, Self.history.map(\.migration),
                       "A schema change needs an entry in `history` with what that version saves")
        for last in Self.history.indices {
            let folder = try newFolder()
            try writeHistory(upTo: last, in: folder)
            for launch in 1...2 {
                let store = try HistoryStore(directory: folder)
                try checkHistory(store, upTo: last, in: folder, "from \(Self.history[last].migration), launch \(launch)")
                try await store.countTypedCharacters(pause: .zero)
                XCTAssertTrue(try store.recent().allSatisfy { $0.chineseCharacters == 0 && $0.japaneseCharacters == 0 })
                try store.close()
            }
        }
    }

    func testAnUpgradeThatStopsHalfwayFinishesAtTheNextLaunch() throws {
        // Each name is taken, so the change that creates it fails and later ones never run.
        let blockers = ["TABLE recordingAsset (x)", "TABLE mediaDocument (x)", "INDEX dictation_uncounted ON dictation(mode)",
                        "TABLE speakerName (x)", "INDEX dictation_untyped ON dictation(mode)"]
        for blocker in blockers {
            let folder = try newFolder()
            try writeHistory(upTo: 2, in: folder)
            let database = try DatabaseQueue(path: folder.appendingPathComponent("history.sqlite").path)
            try database.write { try $0.execute(sql: "CREATE \(blocker)") }
            XCTAssertThrowsError(try HistoryStore(directory: folder), blocker)
            let words = blocker.split(separator: " ")
            try database.write { try $0.execute(sql: "DROP \(words[0]) \(words[1])") }
            try database.close()
            try checkHistory(HistoryStore(directory: folder), upTo: 2, in: folder, blocker)
        }

        // A read-only data folder.
        try writeHistory(upTo: 2, in: folder)
        let file = folder.appendingPathComponent("history.sqlite")
        let original = try Data(contentsOf: file)
        try setPermissions(0o444, file)
        try setPermissions(0o555, folder)
        XCTAssertThrowsError(try HistoryStore(directory: folder))
        XCTAssertEqual(try Data(contentsOf: file), original)
        try setPermissions(0o755, folder)
        try setPermissions(0o644, file)
        try checkHistory(HistoryStore(directory: folder), upTo: 2, in: folder, "after a read-only folder")
    }

    func testHistorySurvivesGoingBackToAnOlderVersionAndForwardAgain() async throws {
        let last = Self.history.count - 1
        try writeHistory(upTo: last, in: folder)
        let file = folder.appendingPathComponent("history.sqlite").path
        do {
            let database = try DatabaseQueue(path: file)
            // What a newer version leaves, then a row 0.28.0 adds without the columns it lacks.
            try await database.write { db in
                try db.execute(sql: "ALTER TABLE dictation ADD COLUMN newer TEXT")
                try db.execute(sql: "UPDATE dictation SET newer = 'kept'")
                try db.execute(sql: "INSERT INTO grdb_migrations VALUES ('v99-newer')")
                try db.execute(sql: """
                    INSERT INTO dictation (createdAt, mode, family, rawTranscript, refinedText, finalText, asrEngine, audioSeconds, asrMs, llmMs, inserted)
                    VALUES ('2026-12-20 12:00:00.000', 'Clean', 'document', '測試文字', '測試文字', '測試文字', 'example-speech', 1, 1, 1, 1)
                    """)
            }
            try database.close()
        }
        let store = try HistoryStore(directory: folder)
        try await store.countTypedCharacters(pause: .zero)
        let added = try XCTUnwrap(store.recent().first { $0.finalText == "測試文字" })
        XCTAssertNotNil(added.wordCount)
        XCTAssertEqual(added.chineseCharacters, 4)
        let kept = try await store.dbQueue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM dictation WHERE newer = 'kept'") }
        XCTAssertEqual(kept, last + 1)
        try store.deleteForUpgradeTest(finalText: "測試文字")
        try checkHistory(store, upTo: last, in: folder, "after a newer version")
    }

    // MARK: - Settings

    /// Every setting 0.28.0, the first version under this name, could save, each changed by the user.
    private static let settings0_28: [String: String] = [
        "asr": #"{"kind":"groq","whisperModel":"large-v3-v20240930_turbo","qwen3Model":"aufklarer/Qwen3-ASR-0.6B-MLX-4bit","cohereModel":"example/cohere","appleLocale":"ja-JP","elevenLabsModel":"scribe_v2","baseURL":"https://api.groq.com/openai/v1","model":"whisper-large-v3","modelByProvider":{"groq":"whisper-large-v3","deepgram":"nova-3"},"language":"ja","chineseScript":"simplified","apiKeyRef":"asr.groq"}"#,
        "llm": #"{"kind":"anthropic","baseURL":"http://localhost:1234/v1","model":"claude-example","modelByProvider":{"openAICompatible":"local-example"},"cliPaths":{},"apiKeyRef":"llm.openai-compatible","temperature":0.3,"timeoutSeconds":25,"minWordsForLLM":7,"thinkingEffort":"low","effortByProvider":{},"fastMode":true,"fastModeByProvider":{},"openRouterRoutingByModel":{}}"#,
        "hotkey": #"{"keyCode":49,"modifiers":524288,"isModifierOnly":false}"#, "hotkeyBehavior": #""toggle""#,
        "triggerDelayMilliseconds": "150", "insertionMethod": #""paste""#, "outputDestination": #""script""#,
        "outputScriptPath": #""/tmp/example.sh""#, "useAppContext": "true", "sendWithShift": "true",
        "flagHandling": #""pasteOnly""#, "identifiersHoldSend": "false", "sendsWhenUnconfirmed": "true",
        "showsFlagsAfterDictation": "true",
        "profileHotkeys": #"[{"id":"11111111-0000-4000-8000-000000000001","profileID":"6B1F0C1E-0000-4000-8000-000000000003","hotkey":{"keyCode":1,"modifiers":262144,"isModifierOnly":false}}]"#,
        "editHotkey": #"{"keyCode":2,"modifiers":262144,"isModifierOnly":false}"#, "vocabularyBiasesOnDeviceSpeech": "false",
        "maxRecordingSeconds": "120", "appearance": #""dark""#, "appIcons": #"{"light":"pureWave","dark":"carvedWave"}"#,
        "textSize": #""larger""#, "idleUnloadMinutes": "5", "unloadLLMOnQuit": "false", "hudStyle": #""orbit""#,
        "hudDiscoEnabled": "true", "hudDiscoIntensity": "0.25", "hudTimer": #"{"isEnabled":true,"position":"left"}"#,
        "livePreviewEnabled": "true", "livePreviewLocale": #""ja-JP""#, "livePreviewSource": #""speechModel""#,
        "liveText": #"{"style":"frost","lines":3,"textSize":"large","reveal":"wave"}"#, "audioRetention": #""week""#,
        "microphone": #"{"uid":"example-device","name":"Example Microphone","channelIndex":1}"#, "meetingSummaryTemplate": #""minutes""#,
    ]

    private func defaults(_ settings: [String: String] = [:], _ suite: String = UUID().uuidString) -> UserDefaults {
        let defaults = TestScratch.defaults(suite)
        for (key, json) in settings { defaults.set(Data(json.utf8), forKey: "settings.\(key)") }
        return defaults
    }

    func testEverySettingOf0_28IsKept() throws {
        let defaults = defaults(Self.settings0_28)
        for launch in 1...2 {
            let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
            XCTAssertEqual(settings.asr.kind, .groq)
            XCTAssertEqual(settings.asr.model, "whisper-large-v3")
            XCTAssertEqual(settings.asr.modelByProvider["deepgram"], "nova-3")
            XCTAssertEqual(settings.asr.language, "ja")
            XCTAssertEqual(settings.asr.chineseScript, .simplified)
            XCTAssertEqual(settings.llm.kind, .anthropic)
            XCTAssertEqual(settings.llm.model, "claude-example")
            XCTAssertEqual(settings.llm.modelByProvider["openAICompatible"], "local-example")
            XCTAssertEqual(settings.llm.minWordsForLLM, 7)
            XCTAssertTrue(settings.llm.fastMode)
            XCTAssertEqual(settings.hotkey, .optionSpace)
            XCTAssertEqual(settings.hotkeyBehavior, .toggle)
            XCTAssertEqual(settings.triggerDelayMilliseconds, 150)
            XCTAssertEqual(settings.outputDestination, .script)
            XCTAssertEqual(settings.outputScriptPath, "/tmp/example.sh")
            XCTAssertTrue(settings.useAppContext && settings.sendWithShift && settings.sendsWhenUnconfirmed)
            XCTAssertEqual(settings.profileHotkeys.first?.profileID, RefinementProfile.summaryID)
            XCTAssertEqual(settings.editHotkey?.keyCode, 2)
            XCTAssertEqual(settings.maxRecordingSeconds, 120)
            XCTAssertEqual(settings.idleUnloadMinutes, 5)
            XCTAssertEqual(settings.hudStyle, .orbit)
            XCTAssertEqual(settings.liveText, LiveTextOptions(style: .frost, lines: 3, textSize: .large, reveal: .wave))
            XCTAssertEqual(settings.audioRetention, .week)
            XCTAssertEqual(settings.microphone.uid, "example-device")
            XCTAssertTrue(settings.hadExistingSetup)
            // Nothing was rewritten, so nothing this version misread was lost either.
            for (key, json) in Self.settings0_28 {
                XCTAssertEqual(defaults.data(forKey: "settings.\(key)"), Data(json.utf8), "\(key), launch \(launch)")
            }
        }
    }

    /// Choices about how a page looks are plain values outside `settings.`. 0.28.0 saved the first two,
    /// 0.37.0 the third.
    func testViewChoicesAreKept() {
        let defaults = defaults()
        defaults.set(["deepgram/nova-3", "example-local"], forKey: "models.pinnedSpeechModels")
        defaults.set(true, forKey: "models.showsAllLocalModels")
        defaults.set(true, forKey: "transcribe.withTimestamps")
        for launch in 1...2 {
            let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
            XCTAssertEqual(settings.pinnedSpeechModels, ["deepgram/nova-3", "example-local"], "launch \(launch)")
            XCTAssertTrue(settings.showsAllLocalModels, "launch \(launch)")
            XCTAssertTrue(settings.transcribesWithTimestamps, "launch \(launch)")
        }
    }

    /// A setting nobody changed has no saved value, so a new default replaces it for everyone.
    /// Changing one here needs a decision and, for what people rely on, a conversion that first
    /// writes down the old value (AD-284, AD-289).
    func testDefaultsPeopleRelyOnWithoutSavingThemStayTheSame() {
        let settings = AppSettings(defaults: defaults(), preferredLanguages: ["en-US"], launchedBefore: false)
        let values: [String] = [
            settings.asr.kind.rawValue, settings.asr.model, settings.asr.language, settings.llm.kind.rawValue,
            settings.hotkey.displayString, settings.hotkeyBehavior.rawValue, "\(settings.triggerDelayMilliseconds)",
            settings.insertionMethod.rawValue, settings.outputDestination.rawValue, "\(settings.useAppContext)",
            "\(settings.vocabularyBiasesOnDeviceSpeech)", "\(settings.maxRecordingSeconds)", settings.interfaceStyle.rawValue,
            "\(settings.idleUnloadMinutes)", "\(settings.unloadLLMOnQuit)", settings.hudStyle.rawValue,
            "\(settings.livePreviewEnabled)", settings.audioRetention.rawValue,
        ]
        XCTAssertEqual(values, ["transcribeCpp", "cohere-transcribe-2.0-nano", "", "none", Hotkey.controlOption.displayString, "hold", "0",
                                "auto", "cursor", "false", "true", "600", "flat", "30", "true", "classic", "false", "off"])
        XCTAssertEqual(ASRConfig.systemDefault(preferredLanguages: ["ru"]).kind, .whisperKit)
    }

    func testAFirstLaunchThatStopsHalfwayConvertsAtTheNextOne() throws {
        // 0.28.0 ran the provider's first model for a blank one, and LM Studio with nothing saved.
        let old = ["asr": try XCTUnwrap(Self.settings0_28["asr"]).replacingOccurrences(of: #""model":"whisper-large-v3""#, with: #""model":"""#)]
        let expected = AppSettings(defaults: defaults(old), preferredLanguages: ["en-US"])
        XCTAssertEqual(expected.asr.model, "whisper-large-v3-turbo")
        XCTAssertEqual(expected.llm, .beforeModelChoice)
        for writes in 0...8 {
            let suite = UUID().uuidString
            _ = defaults(old, suite)
            let stopping = StoppingDefaults(suite)
            stopping.writesLeft = writes
            _ = AppSettings(defaults: stopping, preferredLanguages: ["en-US"])
            let next = AppSettings(defaults: TestScratch.defaults(suite), preferredLanguages: ["en-US"])
            XCTAssertEqual(next.asr, expected.asr, "stopped after \(writes) writes")
            XCTAssertEqual(next.llm, expected.llm, "stopped after \(writes) writes")
        }
    }

    func testUnreadableSettingsAreKeptAndNeverDeleteRecordings() throws {
        XCTAssertEqual(AppSettings(defaults: defaults()).audioRetention, .off)
        let newer = #"{"kind":"futureEngine","model":"future","language":"ja"}"#
        let defaults = defaults(["audioRetention": #""year""#, "asr": newer])
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.audioRetention, .forever, "Off would delete every saved recording at launch")
        XCTAssertEqual(defaults.data(forKey: "settings.asr"), Data(newer.utf8))
        settings.asr.language = "en"
        XCTAssertEqual(defaults.data(forKey: "unreadable.settings.asr"), Data(newer.utf8))
        settings.asr.language = "fr"
        XCTAssertEqual(defaults.data(forKey: "unreadable.settings.asr"), Data(newer.utf8), "A later change keeps the copy")
        XCTAssertEqual(AppSettings(defaults: defaults).asr.language, "fr")
    }

    // MARK: - Profiles and vocabulary

    private var profilesFile: URL { folder.appendingPathComponent("profiles.json") }
    private static let custom = UUID(uuidString: "22222222-0000-4000-8000-000000000001")!

    /// 0.28.0's file, with places for what a newer version might add.
    private func profiles(root: String = "", profile: String = "", speech: String = #"{"kind":"qwen3","model":"example/qwen"}"#,
                          output: String = #"{"kind":"file","filePath":"/tmp/{date}.md"}"#, rule: String = "") -> Data {
        Data("""
            {\(root)"version":1,"baseRules":"My own rules.","activeProfileID":"\(Self.custom.uuidString)","choosesProfileByApp":true,
             "languageNotes":{"en":"Keep it short.","xx":"A later language."},
             "appRules":[{\(rule)"id":"33333333-0000-4000-8000-000000000001","match":{"family":{"_0":"email"}},"profileID":"\(Self.custom.uuidString)"},
                         {"id":"33333333-0000-4000-8000-000000000002","match":{"newer":{}},"profileID":"\(Self.custom.uuidString)"}],
             "profiles":[{"id":"\(RefinementProfile.cleanID.uuidString)","name":"Clean","symbol":"sparkles","usesLLM":true,"task":"",
                          "instructions":"Mine.","isBuiltIn":true,"nameIsCustom":false,"sendsAutomatically":false},
                         {\(profile)"id":"\(Self.custom.uuidString)","name":"Notes","symbol":"star","usesLLM":true,"task":"Task.",
                          "instructions":"Do this.","isBuiltIn":false,"nameIsCustom":true,"sendsAutomatically":true,
                          "speechModel":\(speech),"output":\(output)}]}
            """.utf8)
    }

    private func savedProfiles() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: profilesFile)) as? [String: Any])
    }
    private func savedProfile(_ id: UUID) throws -> [String: Any] {
        try XCTUnwrap((savedProfiles()["profiles"] as? [[String: Any]])?.first { $0["id"] as? String == id.uuidString })
    }

    func testProfilesOf0_28AreKept() throws {
        try profiles().write(to: profilesFile)
        for _ in 1...2 {
            let store = ProfileStore(directory: folder)
            XCTAssertNil(store.persistenceError)
            XCTAssertEqual(store.baseRules, "My own rules.")
            XCTAssertEqual(store.languageNotes, ["en": "Keep it short.", "xx": "A later language."])
            XCTAssertEqual(store.activeProfile.name, "Notes")
            XCTAssertEqual(store.activeProfile.speechModel?.kind, .qwen3)
            XCTAssertEqual(store.activeProfile.output, ProfileOutput(kind: .file, filePath: "/tmp/{date}.md"))
            XCTAssertTrue(store.activeProfile.sendsAutomatically && store.activeProfile.nameIsCustom && store.choosesProfileByApp)
            XCTAssertEqual(store.profiles.first { $0.id == RefinementProfile.cleanID }?.instructions, "Mine.")
            XCTAssertEqual(store.appRules.map(\.match), [.family(.email)])
            XCTAssertEqual(store.profiles.count, RefinementProfile.defaults.count + 1)
            store.retrySave()
        }
        XCTAssertEqual((try savedProfiles()["appRules"] as? [Any])?.count, 2, "The rule a newer version wrote stays")
    }

    /// AD-344: a binding to a provider that had one model could leave it unnamed. The file is what
    /// 0.37 wrote.
    func testAProfileBoundToAnUnnamedSoleModelKeepsWhatItUsed() throws {
        for (kind, model) in [("soniox", "stt-async-v5"), ("mistral", "voxtral-mini-latest"), ("gemini", "gemini-3.5-transcribe"), ("groq", "")] {
            try profiles(speech: #"{"kind":"\#(kind)","model":""}"#).write(to: profilesFile)
            let store = ProfileStore(directory: folder)
            let binding = try XCTUnwrap(store.activeProfile.speechModel)
            XCTAssertEqual(binding.kind.rawValue, kind)
            XCTAssertEqual(binding.applying(to: ASRConfig()).speechModelID, model, kind)
            store.retrySave()
            XCTAssertEqual((try savedProfile(Self.custom)["speechModel"] as? [String: Any])?["model"] as? String, model, kind)
        }
        try profiles(speech: #"{"kind":"soniox","model":"stt-async-v5"}"#).write(to: profilesFile)
        XCTAssertEqual(ProfileStore(directory: folder).activeProfile.speechModel?.model, "stt-async-v5")
    }

    /// AD-344: what 0.37 stored for Soniox named no model, in a transcript, in the iPhone's Transcribe
    /// options and in a waiting file.
    func testTranscribeSetupsFromBeforeKeepTheSonioxModelTheyUsed() throws {
        let old = Data(#"{"engine":"soniox","whisperModel":"large-v3-v20240930_turbo","language":"zh","identifySpeakers":true,"localModel":"apple"}"#.utf8)
        let configuration = try JSONDecoder().decode(MediaConfiguration.self, from: old)
        XCTAssertEqual(configuration.asr.engineID, "soniox:stt-async-v5")
        XCTAssertEqual(configuration.selectedModelTitle, "Soniox v5")
        try configuration.validate()
        let options = try JSONDecoder().decode(TranscriptionJobOptions.self, from: Data(#"""
            {"profileID":"22222222-0000-4000-8000-000000000001","speechModel":{"kind":"soniox","model":""},"refine":false,
             "timestamps":true,"identifySpeakers":false,"keep":"all"}
            """#.utf8))
        let speech = try XCTUnwrap(options.speechModel).applying(to: ASRConfig())
        XCTAssertEqual(try MediaConfiguration(timing: speech, identifySpeakers: false).asr.engineID, "soniox:stt-async-v5")
    }

    /// AD-413: `TranscriptDocument` is encoded by hand, so a field without its two lines would be lost.
    func testEveryFieldOfATranscriptIsSaved() throws {
        var document = TranscriptDocument(recordingID: "recording", title: "Call", configuration: .init(), createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        document.stage = .paused; document.completedSeconds = 2.5
        document.transcriptionComplete = true; document.diarizationComplete = true
        document.speakerIntervals = [.init(start: 0, end: 1, speaker: "1")]
        document.words = [.init(start: 0, end: 1, text: "Hello", speaker: "1")]
        document.turns = [.init(id: 4, start: 0, end: 1, originalText: "Hello", editedText: "Hello.", overlapping: false)]
        document.unrefinedTurn = 4
        document.refinedPart = .init(turn: 4, end: 3, text: "Hel", outcome: .init(refined: true, failure: "Why"))
        document.refinementOutcome = .init(refined: true, failure: "Why")
        document.gaps = [.init(start: 1, end: 2)]; document.missingFromFile = [.init(start: 1, end: 2)]
        document.speakerNames = ["1": "Ana"]
        document.summary = "A greeting."; document.summaryTemplate = MeetingSummaryTemplate.allCases[0]
        document.issue = "Paused"; document.remoteFileID = "file"; document.remoteJobID = "job"; document.revision = 3
        let fields = Mirror(reflecting: document).children.compactMap(\.label).filter { $0 != "newerFields" }
        XCTAssertEqual(Set(fields), Set(TranscriptDocument.CodingKeys.allCases.map(\.rawValue)))
        let data = try JSONEncoder().encode(document)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(saved.keys), Set(fields), "Every field was set above")
        XCTAssertEqual(try JSONDecoder().decode(TranscriptDocument.self, from: data), document)
    }

    /// AD-413: a transcript saved by a newer version keeps what this one does not know, and one from
    /// before has nothing left to refine. A version that drops the mark still has every word.
    func testATranscriptMovesBetweenVersionsWithoutLosingAnything() throws {
        let history = try HistoryStore(directory: folder)
        defer { try? history.close() }
        let asset = try history.saveRecording(samples: Array(repeating: 0, count: 16_000), source: .imported)
        var document = try history.createDocument(asset: asset, title: "Call", configuration: .init(identifySpeakers: false))
        document.stage = .paused; document.completedSeconds = 1
        document.turns = [.init(id: 0, start: 0, end: 1, originalText: "Hello there", overlapping: false)]
        document.unrefinedTurn = 0
        document = try history.updateDocument(document)
        func payload() throws -> [String: Any] {
            let data = try XCTUnwrap(try history.dbQueue.read { try Data.fetchOne($0, sql: "SELECT payload FROM mediaDocument") })
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func save(_ payload: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: payload)
            try history.dbQueue.write { try $0.execute(sql: "UPDATE mediaDocument SET payload = ?", arguments: [data]) }
        }

        var newer = try payload()
        newer["later"] = ["a": [1, true, 2.5, "x"] as [Any]]
        try save(newer)
        document = try XCTUnwrap(try history.document(id: document.id))
        document.title = "Renamed"
        document.unrefinedTurn = nil
        document = try history.updateDocument(document)
        var saved = try payload()
        XCTAssertEqual(saved["title"] as? String, "Renamed")
        let later = try JSONSerialization.data(withJSONObject: XCTUnwrap(saved["later"]))
        XCTAssertEqual(String(decoding: later, as: UTF8.self), #"{"a":[1,true,2.5,"x"]}"#)
        XCTAssertNil(saved["unrefinedTurn"], "A field this version knows is cleared for good")

        // An earlier version writes back only what it knows.
        document.unrefinedTurn = 0
        document = try history.updateDocument(document)
        saved = try payload()
        saved["unrefinedTurn"] = nil; saved["later"] = nil
        try save(saved)
        let back = try XCTUnwrap(try history.document(id: document.id))
        XCTAssertNil(back.unrefinedTurn)
        XCTAssertEqual(back.text, "Hello there")

        // AD-440: one that does not know what is refined so far refines all of the words again.
        document.refinedPart = .init(turn: 0, end: 6, text: "Hello,")
        document = try history.updateDocument(document)
        XCTAssertEqual(document.text, "Hello there", "Words refined in part are not shown before the rest is")
        document.unrefinedTurn = nil
        XCTAssertNil(document.refinedPart)
        XCTAssertEqual(back.completedSeconds, 1, "Its audio is not sent again")
    }

    func testWhatANewerVersionAddedToProfilesSurvivesSavingHere() throws {
        try profiles(root: #""later":{"a":[1,true,2.5]},"#, profile: #""tone":"warm","#,
                     speech: #"{"kind":"futureEngine","model":"future","tuning":3}"#,
                     output: #"{"kind":"calendar","filePath":""}"#, rule: #""hours":"9-17","#).write(to: profilesFile)
        let store = ProfileStore(directory: folder)
        XCTAssertNil(store.persistenceError)
        XCTAssertEqual(store.activeProfile.name, "Notes")
        XCTAssertNotNil(store.activeProfile.speechModel?.unavailableReason, "It asks for another model, never using one silently")
        XCTAssertEqual(store.rename(id: Self.custom, to: "Renamed"), .renamed)
        _ = ProfileStore(directory: folder).addNew()

        XCTAssertEqual((try savedProfiles()["later"] as? [String: [NSNumber]])?["a"], [1, true, 2.5])
        XCTAssertEqual((try savedProfiles()["appRules"] as? [[String: Any]])?.first?["hours"] as? String, "9-17")
        var saved = try savedProfile(Self.custom)
        XCTAssertEqual(saved["name"] as? String, "Renamed")
        XCTAssertEqual(saved["tone"] as? String, "warm")
        XCTAssertEqual((saved["speechModel"] as? [String: Any])?["kind"] as? String, "futureEngine")
        XCTAssertEqual((saved["speechModel"] as? [String: Any])?["tuning"] as? Int, 3)
        XCTAssertEqual((saved["output"] as? [String: Any])?["kind"] as? String, "calendar")

        // The user's own choice here replaces it, and clearing that choice does not bring it back.
        let again = ProfileStore(directory: folder)
        var profile = try XCTUnwrap(again.profiles.first { $0.id == Self.custom })
        profile.output = .copy
        profile.speechModel = nil
        again.update(profile)
        profile.output = nil
        again.update(profile)
        saved = try savedProfile(Self.custom)
        XCTAssertNil(saved["output"])
        XCTAssertNil(saved["speechModel"])
        XCTAssertEqual(saved["tone"] as? String, "warm")
        again.resetAll()
        XCTAssertNil(try savedProfiles()["later"])
    }

    func testVocabularyKeepsNewerFields() throws {
        let file = folder.appendingPathComponent("dictionary.json")
        let id = "44444444-0000-4000-8000-000000000001"
        try Data(#"[{"id":"\#(id)","term":"Glyvox","aliases":["gly vox"],"caseSensitive":true,"language":"en"}]"#.utf8).write(to: file)
        let store = DictionaryStore(directory: folder)
        XCTAssertEqual(store.entries, [DictionaryEntry(id: UUID(uuidString: id)!, term: "Glyvox", aliases: ["gly vox"], caseSensitive: true)])
        store.add(DictionaryEntry(term: "Added"))
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        XCTAssertEqual(saved.map { $0["language"] as? String }, ["en", nil])
        XCTAssertEqual(DictionaryStore(directory: folder).entries.map(\.term), ["Glyvox", "Added"])
    }

    /// Words without the mark of an import (AD-471) are saved exactly as the versions before it saved them.
    func testVocabularyWithoutImportedWordsIsSavedAsBefore() throws {
        let file = folder.appendingPathComponent("dictionary.json")
        let id = "44444444-0000-4000-8000-000000000001"
        try Data(#"[{"id":"\#(id)","term":"Glyvox","aliases":["gly vox"],"caseSensitive":true}]"#.utf8).write(to: file)
        let store = DictionaryStore(directory: folder)
        store.add(DictionaryEntry(id: UUID(uuidString: "44444444-0000-4000-8000-000000000002")!, term: "Kestrel"))
        store.edit(id: UUID(uuidString: id)!, spelling: "Glyvox", misheardAs: ["gly vox", "給我 box"])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), """
        [
          {
            "aliases" : [
              "gly vox",
              "給我 box"
            ],
            "caseSensitive" : true,
            "id" : "44444444-0000-4000-8000-000000000001",
            "term" : "Glyvox"
          },
          {
            "aliases" : [

            ],
            "caseSensitive" : false,
            "id" : "44444444-0000-4000-8000-000000000002",
            "term" : "Kestrel"
          }
        ]
        """)
    }

    /// Going back to a version without the mark, changing something there and updating again.
    func testAnOlderVersionKeepsTheMarkOfImportedWords() throws {
        /// An entry as the versions before the mark know it. Since 0.37.3 they keep other fields.
        struct Entry: Codable { var id: UUID, term: String, aliases: [String], caseSensitive: Bool }
        let file = folder.appendingPathComponent("dictionary.json")
        func marks() throws -> [String: Bool?] {
            let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
            return Dictionary(uniqueKeysWithValues: list.map { ($0["term"] as! String, $0["imported"] as? Bool) })
        }
        let store = DictionaryStore(directory: folder)
        store.add(spelling: "Glyvox")
        guard case .added = store.add(try VocabularyImport(VocabularyList.lines(in: "a b → Kestrel\nSwift"), into: store.entries)) else { return XCTFail("Not added") }
        XCTAssertEqual(try marks(), ["Glyvox": nil, "Kestrel": true, "Swift": true])

        let saved = try Data(contentsOf: file), encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var entries = try JSONDecoder().decode([Entry].self, from: saved)
        var newer = NewerFields(saved: saved, understood: try JSONEncoder().encode(entries))
        entries.append(Entry(id: UUID(), term: "Older", aliases: [], caseSensitive: false))
        try newer.adding(to: encoder.encode(entries)).write(to: file)
        XCTAssertEqual(try marks(), ["Glyvox": nil, "Kestrel": true, "Swift": true, "Older": nil])

        // Back in this version the mark counts again, and a change takes it away for good.
        let again = DictionaryStore(directory: folder)
        again.edit(id: again.entries[1].id, spelling: "Kestrels", misheardAs: ["a b"])
        XCTAssertEqual(try marks(), ["Glyvox": nil, "Kestrels": nil, "Swift": true, "Older": nil])
    }

    func testFilesThatCannotBeOpenedOrWrittenKeepTheirContent() throws {
        let vocabulary = folder.appendingPathComponent("dictionary.json")
        let original = profiles(), words = Data(#"[{"id":"44444444-0000-4000-8000-000000000001","term":"Glyvox","aliases":[],"caseSensitive":false}]"#.utf8)
        try original.write(to: profilesFile)
        try words.write(to: vocabulary)

        // No permission to read: the content may be fine, so it is neither moved nor replaced.
        for file in [profilesFile, vocabulary] { try setPermissions(0o000, file) }
        do {
            let store = ProfileStore(directory: folder), dictionary = DictionaryStore(directory: folder)
            XCTAssertNotNil(store.persistenceError)
            XCTAssertNotNil(dictionary.persistenceError)
            _ = store.addNew()
            dictionary.add(DictionaryEntry(term: "Added"))
        }
        for file in [profilesFile, vocabulary] { try setPermissions(0o644, file) }
        XCTAssertEqual(try Data(contentsOf: profilesFile), original)
        XCTAssertEqual(try Data(contentsOf: vocabulary), words)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)

        // No room or permission to write: the old file stays whole and the change can be saved later.
        let store = ProfileStore(directory: folder)
        try setPermissions(0o555, folder)
        store.setBaseRules("Changed.")
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(try Data(contentsOf: profilesFile), original)
        try setPermissions(0o755, folder)
        store.retrySave()
        XCTAssertNil(store.persistenceError)
        XCTAssertEqual(ProfileStore(directory: folder).baseRules, "Changed.")
    }

    /// Retry Saving did nothing for a file that could not be read, and quitting warned about changes
    /// that nobody had made (AD-358).
    func testAFileThatCouldNotBeReadIsReadAgainAndNeverReplacesChangesUnasked() throws {
        let vocabulary = folder.appendingPathComponent("dictionary.json")
        let original = profiles(), words = Data(#"[{"id":"44444444-0000-4000-8000-000000000001","term":"Glyvox","aliases":[],"caseSensitive":false}]"#.utf8)
        try original.write(to: profilesFile)
        try words.write(to: vocabulary)
        let saved = ProfileStore(directory: folder)

        func blocked() throws -> (ProfileStore, DictionaryStore) {
            for file in [profilesFile, vocabulary] { try setPermissions(0o000, file) }
            return (ProfileStore(directory: folder), DictionaryStore(directory: folder))
        }
        func unblock() throws { for file in [profilesFile, vocabulary] { try setPermissions(0o644, file) } }

        // Nothing was changed: nothing would be lost, and nothing has to be asked.
        var (store, dictionary) = try blocked()
        XCTAssertTrue(store.unreadableOriginal && dictionary.unreadableOriginal)
        XCTAssertFalse(store.hasUnsavedChanges || dictionary.hasUnsavedChanges)
        XCTAssertEqual(store.reload(), .stillUnreadable)
        XCTAssertEqual(dictionary.reload(), .stillUnreadable)
        for error in [store.persistenceError, dictionary.persistenceError] {
            XCTAssertTrue(error?.hasPrefix("The file still can’t be read. ") == true, "The button did something: \(error ?? "")")
        }
        try unblock()
        XCTAssertEqual(store.reload(), .done)
        XCTAssertEqual(dictionary.reload(), .done)
        XCTAssertEqual(store.profiles, saved.profiles)
        XCTAssertEqual(store.baseRules, saved.baseRules)
        XCTAssertEqual(dictionary.entries.map(\.term), ["Glyvox"])
        XCTAssertNil(store.persistenceError)
        XCTAssertNil(dictionary.persistenceError)
        XCTAssertFalse(store.unreadableOriginal || dictionary.unreadableOriginal)

        // Changed meanwhile: both versions stay until the person has chosen.
        (store, dictionary) = try blocked()
        store.setBaseRules("Changed.")
        dictionary.add(DictionaryEntry(term: "Added"))
        XCTAssertTrue(store.hasUnsavedChanges && dictionary.hasUnsavedChanges)
        try unblock()
        store.retrySave()
        dictionary.retrySave()
        XCTAssertEqual(store.reload(), .wouldReplaceChanges)
        XCTAssertEqual(dictionary.reload(), .wouldReplaceChanges)
        XCTAssertEqual(store.baseRules, "Changed.")
        XCTAssertEqual(dictionary.entries.map(\.term), ["Added"])
        XCTAssertNotNil(store.persistenceError)
        XCTAssertNotNil(dictionary.persistenceError)
        XCTAssertEqual(try Data(contentsOf: profilesFile), original)
        XCTAssertEqual(try Data(contentsOf: vocabulary), words)
        XCTAssertEqual(store.reload(replacingChanges: true), .done)
        XCTAssertEqual(dictionary.reload(replacingChanges: true), .done)
        XCTAssertEqual(store.baseRules, saved.baseRules)
        XCTAssertEqual(dictionary.entries.map(\.term), ["Glyvox"])
        XCTAssertFalse(store.hasUnsavedChanges || dictionary.hasUnsavedChanges)

        // Saving works again after that.
        store.setBaseRules("Later.")
        dictionary.add(DictionaryEntry(term: "Later"))
        XCTAssertEqual(ProfileStore(directory: folder).baseRules, "Later.")
        XCTAssertEqual(DictionaryStore(directory: folder).entries.map(\.term), ["Glyvox", "Later"])

        // The file is gone: what is shown is all there is, so it is saved.
        (store, dictionary) = try blocked()
        store.setBaseRules("Kept.")
        dictionary.add(DictionaryEntry(term: "Kept"))
        for file in [profilesFile, vocabulary] { try FileManager.default.removeItem(at: file) }
        XCTAssertEqual(store.reload(), .done)
        XCTAssertEqual(dictionary.reload(), .done)
        XCTAssertEqual(ProfileStore(directory: folder).baseRules, "Kept.")
        XCTAssertEqual(DictionaryStore(directory: folder).entries.map(\.term), ["Kept"])

        // A folder that cannot be entered is not an empty one, so nothing in it is replaced.
        let kept = try Data(contentsOf: profilesFile)
        try setPermissions(0o000, folder)
        (store, dictionary) = (ProfileStore(directory: folder), DictionaryStore(directory: folder))
        XCTAssertTrue(store.unreadableOriginal && dictionary.unreadableOriginal)
        store.setBaseRules("Not over the saved file.")
        try setPermissions(0o755, folder)
        store.retrySave()
        XCTAssertEqual(try Data(contentsOf: profilesFile), kept)

        // Damaged instead of blocked: it is set aside as at launch, and what is shown is saved.
        try setPermissions(0o000, profilesFile)
        store = ProfileStore(directory: folder)
        store.setBaseRules("Written while it was blocked.")
        try setPermissions(0o644, profilesFile)
        let damaged = Data("{".utf8)
        try damaged.write(to: profilesFile)
        XCTAssertEqual(store.reload(), .done)
        XCTAssertNotNil(store.setAsideNotice)
        XCTAssertEqual(ProfileStore(directory: folder).baseRules, "Written while it was blocked.")
        let copies = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("profiles.") && $0 != "profiles.json" }
        XCTAssertEqual(try copies.map { try Data(contentsOf: folder.appendingPathComponent($0)) }, [damaged])
    }

    // MARK: - Counters

    func testSpeedCountersAreKeptOrSetAsideUntilHistoryIsRemoved() async throws {
        let file = folder.appendingPathComponent(SpeedMetricsStore.filename)
        let old = Data(#"{"version":1,"since":"2026-12-19T00:00:00Z","ignoredPresses":2,"acceptedPresses":40,"captureSamples":[{"ms":90,"transport":"usb","at":"2026-12-19T00:00:00Z"}],"deliveries":{"com.example.editor":{"delivered":30,"notDelivered":1}}}"#.utf8)
        try old.write(to: file)
        var store = SpeedMetricsStore(directory: folder)
        await store.noteAcceptedPress()
        let kept = await SpeedMetricsStore(directory: folder).snapshot()
        XCTAssertEqual(kept.acceptedPresses, 41)
        XCTAssertEqual(kept.deliveries["com.example.editor"]?.delivered, 30)

        // Not even opened: counting goes on in memory only.
        try old.write(to: file)
        try setPermissions(0o000, file)
        store = SpeedMetricsStore(directory: folder)
        await store.noteAcceptedPress()
        try setPermissions(0o644, file)
        XCTAssertEqual(try Data(contentsOf: file), old)

        // Nor when the folder cannot be entered, which is not the same as no counts (AD-358).
        try setPermissions(0o000, folder)
        store = SpeedMetricsStore(directory: folder)
        await store.noteAcceptedPress()
        do { try await store.clear(); XCTFail("The counts are still there") } catch {}
        try setPermissions(0o700, folder)
        await store.noteAcceptedPress()
        XCTAssertEqual(try Data(contentsOf: file), old)

        let damaged = Data("damaged".utf8)
        try damaged.write(to: file)
        store = SpeedMetricsStore(directory: folder)
        await store.noteAcceptedPress()
        let copy = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.contains("unreadable") })
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(copy)), damaged)
        try await store.clear()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "Removing History removes the copy too")
    }

    private func setPermissions(_ mode: Int, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }
}

/// Stops saving after a number of writes, as if the app had ended there. One test on the main actor uses it.
private final class StoppingDefaults: MemoryDefaults {
    var writesLeft = 0
    private func mayWrite() -> Bool { writesLeft -= 1; return writesLeft >= 0 }
    override func set(_ value: Any?, forKey key: String) { if mayWrite() { super.set(value, forKey: key) } }
    override func set(_ value: Bool, forKey key: String) { if mayWrite() { super.set(value, forKey: key) } }
    override func removeObject(forKey key: String) { if mayWrite() { super.removeObject(forKey: key) } }
}

private extension HistoryStore {
    func deleteForUpgradeTest(finalText: String) throws {
        try dbQueue.write { try $0.execute(sql: "DELETE FROM dictation WHERE finalText = ?", arguments: [finalText]) }
    }
}
