import Foundation
import GRDB
import XCTest
@testable import GlyvoxCore

final class AudioHistoryTests: XCTestCase {
    private var directory: URL!
    private var directories: [URL] = []
    private var recordings: URL { directory.appendingPathComponent("Recordings", isDirectory: true) }

    override func setUpWithError() throws { try useFreshDirectory() }

    override func tearDownWithError() throws {
        for url in directories { try FileManager.default.removeItem(at: url) }
        directories = []
        directory = nil
    }

    /// Each phase of a merged scenario starts in its own empty data directory.
    private func useFreshDirectory() throws {
        directory = TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directories.append(directory)
    }

    private func record(date: Date = Date()) -> DictationRecord {
        DictationRecord(createdAt: date, mode: "clean", family: "document", rawTranscript: "original words",
                        refinedText: "Original words.", finalText: "Original words.", asrEngine: "test",
                        audioSeconds: 0.5, asrMs: 1, llmMs: 1, inserted: true)
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: recordings.path).sorted()
    }

    /// What a save leaves on its file when the app stops before the database names it.
    private func markUnsaved(_ url: URL) {
        XCTAssertEqual(setxattr(url.path, HistoryStore.unsavedMark, "1", 1, 0, 0), 0)
    }

    private func isMarkedUnsaved(_ url: URL) -> Bool {
        getxattr(url.path, HistoryStore.unsavedMark, nil, 0, 0, 0) >= 0
    }

    private func changeReference(id: Int64, to filename: String) throws {
        let db = try DatabaseQueue(path: directory.appendingPathComponent("history.sqlite").path)
        try db.write { db in
            try db.execute(sql: "UPDATE dictation SET audioFilename = ? WHERE id = ?", arguments: [filename, id])
        }
    }

    func testV1AndV3MigrationsPreserveTextAndAdoptExistingSidecars() throws {
        // V1MigrationPreservesTextAndStartsWithoutAudio
        do {
            let databaseURL = directory.appendingPathComponent("history.sqlite")
            do {
                let db = try DatabaseQueue(path: databaseURL.path)
                var migration = DatabaseMigrator()
                migration.registerMigration("v1") { db in
                    try db.execute(sql: """
                        CREATE TABLE dictation (
                            id INTEGER PRIMARY KEY AUTOINCREMENT, createdAt DATETIME NOT NULL,
                            appBundleId TEXT, appName TEXT, windowTitle TEXT, url TEXT,
                            mode TEXT NOT NULL, family TEXT NOT NULL, rawTranscript TEXT NOT NULL,
                            refinedText TEXT NOT NULL, finalText TEXT NOT NULL, language TEXT,
                            asrEngine TEXT NOT NULL, llmEngine TEXT, promptVersion TEXT,
                            audioSeconds DOUBLE NOT NULL, asrMs INTEGER NOT NULL,
                            llmMs INTEGER NOT NULL, inserted BOOLEAN NOT NULL, error TEXT
                        );
                        INSERT INTO dictation
                            (createdAt, mode, family, rawTranscript, refinedText, finalText,
                             asrEngine, audioSeconds, asrMs, llmMs, inserted)
                        VALUES ('2026-09-01 12:00:00.000', 'clean', 'document', 'old text',
                                'Old text.', 'Old text.', 'legacy', 1.5, 20, 30, 1);
                        """)
                }
                try migration.migrate(db)
            }
            let store = try HistoryStore(directory: directory)
            let migrated = try XCTUnwrap(store.recent().first)
            XCTAssertEqual(migrated.finalText, "Old text.")
            XCTAssertEqual(migrated.asrEngine, "legacy")
            XCTAssertEqual(migrated.audioSeconds, 1.5)
            XCTAssertNil(migrated.audioFilename)
            XCTAssertNil(migrated.outputDestination)
            XCTAssertNil(migrated.outputSucceeded)
            XCTAssertEqual(migrated.deliveryStatus, .delivered, "A pre-destination row keeps its inserted flag")
            XCTAssertFalse(FileManager.default.fileExists(atPath: recordings.path))
            let withAudio = try store.save(record(), samples: [0, 0.5, -0.5])
            XCTAssertNotNil(store.audioURL(for: withAudio))
            XCTAssertEqual(try store.count(), 2)
        }
        // V3MigrationAdoptsExistingSidecarsWithoutCopying
        do {
            try useFreshDirectory()
            try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: false)
            let filename = "\(UUID().uuidString).wav"
            let bytes = WAVEncoder.encode(samples: [0, 0.5])
            try bytes.write(to: recordings.appendingPathComponent(filename))
            do {
                let database = try DatabaseQueue(path: directory.appendingPathComponent("history.sqlite").path)
                try database.write { db in
                    try db.execute(sql: """
                        CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
                        INSERT INTO grdb_migrations VALUES ('v1'), ('v2'), ('v3');
                        CREATE TABLE dictation (
                            id INTEGER PRIMARY KEY AUTOINCREMENT, createdAt DATETIME NOT NULL,
                            appBundleId TEXT, appName TEXT, windowTitle TEXT, url TEXT,
                            mode TEXT NOT NULL, family TEXT NOT NULL, rawTranscript TEXT NOT NULL,
                            refinedText TEXT NOT NULL, finalText TEXT NOT NULL, language TEXT,
                            asrEngine TEXT NOT NULL, llmEngine TEXT, promptVersion TEXT,
                            audioSeconds DOUBLE NOT NULL, asrMs INTEGER NOT NULL,
                            llmMs INTEGER NOT NULL, inserted BOOLEAN NOT NULL, error TEXT,
                            audioFilename TEXT, outputDestination TEXT, outputSucceeded BOOLEAN
                        );
                        """)
                    for name in [filename, "\(UUID().uuidString).wav", "../outside.wav"] {
                        try db.execute(sql: """
                            INSERT INTO dictation (createdAt, mode, family, rawTranscript, refinedText,
                            finalText, asrEngine, audioSeconds, asrMs, llmMs, inserted, audioFilename)
                            VALUES ('2026-09-01 12:00:00.000', 'clean', 'document', 'old', 'Old.',
                                    'Old.', 'legacy', 0.5, 1, 1, 1, ?)
                            """, arguments: [name])
                    }
                }
            }
            let store = try HistoryStore(directory: directory)
            XCTAssertEqual(try store.count(), 3)
            let page = try store.recordings()
            XCTAssertEqual(page.entries.count, 1)
            let entry = try XCTUnwrap(page.entries.first)
            XCTAssertEqual(entry.asset.id, String(filename.dropLast(4)))
            XCTAssertEqual(entry.dictation?.audioFilename, filename)
            XCTAssertEqual(try store.recent().filter { $0.recordingID == nil && $0.audioFilename == nil }.count, 2)
            XCTAssertEqual(try files(), [filename])
            XCTAssertEqual(try Data(contentsOf: recordings.appendingPathComponent(filename)), bytes)
            let reopened = try HistoryStore(directory: directory)
            XCTAssertEqual(try reopened.recordings().entries.first?.asset, entry.asset)
        }
    }

    /// Round trip and permissions, text-only and in-memory saves, failed inserts and concurrent stores.
    func testSavesWritePrivateWAVsOnlyForDiskStoresAndLeaveNoStrayFiles() throws {
        // WAVRoundTripAndPrivatePermissions
        do {
            let store = try HistoryStore(directory: directory)
            let input: [Float] = [-1, -0.5, 0, 0.5, 1]
            let saved = try store.save(record(), samples: input)
            let url = try XCTUnwrap(store.audioURL(for: saved))
            XCTAssertNotNil(UUID(uuidString: url.deletingPathExtension().lastPathComponent))
            XCTAssertEqual(url.pathExtension, "wav")
            XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, recordings.standardizedFileURL)
            XCTAssertEqual(try store.recent().first?.audioFilename, saved.audioFilename)
            let output = try store.audioSamples(for: saved)
            XCTAssertEqual(output.count, input.count)
            for (actual, expected) in zip(output, input) { XCTAssertEqual(actual, expected, accuracy: 0.0001) }
            let fileAttributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let directoryAttributes = try FileManager.default.attributesOfItem(atPath: recordings.path)
            XCTAssertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            XCTAssertEqual((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            XCTAssertEqual(try files(), [url.lastPathComponent], "No temporary write remains")
        }
        // TextOnlyAndInMemorySavesDoNotAttachSuppliedPaths
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            var supplied = record()
            supplied.audioFilename = "\(UUID().uuidString).wav"
            XCTAssertNil(try store.save(supplied).audioFilename)
            XCTAssertFalse(FileManager.default.fileExists(atPath: recordings.path))
            let memory = try HistoryStore(inMemory: true)
            let saved = try memory.save(supplied, samples: [0, 0.5])
            XCTAssertNil(saved.audioFilename)
            XCTAssertNil(memory.audioURL(for: saved))
            XCTAssertThrowsError(try memory.audioSamples(for: saved))
            try memory.pruneAudio(olderThan: nil)
            XCTAssertEqual(try memory.count(), 1)
        }
        // FailedInsertCleansItsNewSidecar
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let saved = try store.save(record(), samples: [0, 0.5])
            XCTAssertThrowsError(try store.save(saved, samples: [0, -0.5]), "Duplicate primary key must fail")
            XCTAssertEqual(try store.count(), 1)
            XCTAssertEqual(try files(), [try XCTUnwrap(saved.audioFilename)])
            XCTAssertNotNil(store.audioURL(for: saved))
            XCTAssertThrowsError(try store.save(record(), samples: [.nan]))
            XCTAssertEqual(try files(), [try XCTUnwrap(saved.audioFilename)])
        }
        // ConcurrentStoresDoNotPruneAnInFlightSaveAsAnOrphan
        do {
            try useFreshDirectory()
            let first = try HistoryStore(directory: directory)
            let second = try HistoryStore(directory: directory)
            let input = record()
            let errors = Locked<[any Error]>([])
            DispatchQueue.concurrentPerform(iterations: 60) { index in
                do {
                    if index.isMultiple(of: 3) {
                        try second.pruneAudio(olderThan: Date.distantPast)
                    } else {
                        let store = index.isMultiple(of: 2) ? first : second
                        try store.save(input, samples: [0, 0.5, -0.5])
                    }
                } catch { errors.withLock { $0.append(error) } }
            }
            XCTAssertTrue(errors.value.isEmpty, "\(errors.value)")
            let saved = try first.recent()
            XCTAssertEqual(saved.count, 40)
            XCTAssertTrue(saved.allSatisfy { first.audioURL(for: $0) != nil })
            XCTAssertEqual(try files(), saved.compactMap(\.audioFilename).sorted())
        }
    }

    func testMissingTraversalAndSymlinkedAudioIsNeverReadRedirectedOrDeleted() throws {
        // MissingAudioReferencesAreClearedWithoutDeletingText
        do {
            let store = try HistoryStore(directory: directory)
            let saved = try store.save(record(), samples: [0, 0.5])
            try FileManager.default.removeItem(at: XCTUnwrap(store.audioURL(for: saved)))
            XCTAssertNil(store.audioURL(for: saved))
            XCTAssertThrowsError(try store.audioSamples(for: saved))
            try store.pruneAudio(olderThan: Date.distantPast)
            XCTAssertNil(try store.recent().first?.audioFilename)
            XCTAssertEqual(try store.recent().first?.finalText, saved.finalText)
        }
        // TraversalAndSymlinkFilesAreNeverReadOrDeleted
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let saved = try store.save(record(), samples: [0, 0.5])
            let outside = directory.appendingPathComponent("\(UUID().uuidString).wav")
            let contents = WAVEncoder.encode(samples: [0.25])
            try contents.write(to: outside)
            for filename in ["../\(outside.lastPathComponent)", outside.path, "sub/\(outside.lastPathComponent)"] {
                var forged = saved
                forged.audioFilename = filename
                XCTAssertNil(store.audioURL(for: forged))
                XCTAssertThrowsError(try store.audioSamples(for: forged))
            }
            let link = recordings.appendingPathComponent("\(UUID().uuidString).wav")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            var linked = saved
            linked.audioFilename = link.lastPathComponent
            XCTAssertNil(store.audioURL(for: linked))
            XCTAssertThrowsError(try store.audioSamples(for: linked))
            try changeReference(id: XCTUnwrap(saved.id), to: "../\(outside.lastPathComponent)")
            try store.pruneAudio(olderThan: nil)
            XCTAssertNil(try store.recent().first?.audioFilename)
            XCTAssertEqual(try Data(contentsOf: outside), contents)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), outside.path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: recordings.appendingPathComponent(saved.audioFilename!).path))
        }
        // SymlinkRecordingDirectoryCannotRedirectStorageOrCleanup
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let outside = directory.appendingPathComponent("unrelated", isDirectory: true)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            let protected = outside.appendingPathComponent("\(UUID().uuidString).wav")
            try Data([1, 2, 3]).write(to: protected)
            try FileManager.default.createSymbolicLink(at: recordings, withDestinationURL: outside)
            XCTAssertThrowsError(try store.save(record(), samples: [0, 0.5]))
            XCTAssertThrowsError(try store.pruneAudio(olderThan: nil))
            XCTAssertEqual(try store.count(), 0)
            XCTAssertEqual(try Data(contentsOf: protected), Data([1, 2, 3]))
        }
    }

    /// Retention and orphans, detached and imported assets, and AD-072: saves never run the full prune.
    @MainActor func testRetentionExpiresDetachedAudioKeepsImportsAndRunsOnlyInPeriodicPasses() async throws {
        // RetentionRemovesOldAudioAndOrphansButPreservesUnrelatedFiles
        do {
            let store = try HistoryStore(directory: directory)
            let now = Date()
            let old = try store.save(record(date: now.addingTimeInterval(-100)), samples: [0, 0.5])
            let recent = try store.save(record(date: now), samples: [0, -0.5])
            let orphan = recordings.appendingPathComponent("\(UUID().uuidString).wav")
            let unfinished = recordings.appendingPathComponent("\(UUID().uuidString).pending")
            let unrelated = recordings.appendingPathComponent("notes.txt")
            for url in [orphan, unfinished, unrelated] { try Data([1]).write(to: url) }
            markUnsaved(orphan)
            let unrelatedDirectory = recordings.appendingPathComponent("\(UUID().uuidString).wav", isDirectory: true)
            try FileManager.default.createDirectory(at: unrelatedDirectory, withIntermediateDirectories: false)
            try Data([2]).write(to: unrelatedDirectory.appendingPathComponent("keep"))
            try store.pruneAudio(olderThan: now.addingTimeInterval(-50))
            XCTAssertNil(store.audioURL(for: old))
            XCTAssertNotNil(store.audioURL(for: recent))
            XCTAssertEqual(try store.count(), 2)
            XCTAssertEqual(try store.recent().filter { $0.audioFilename != nil }.count, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: unfinished.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedDirectory.appendingPathComponent("keep").path))
            try store.pruneAudio(olderThan: nil)
            XCTAssertNil(store.audioURL(for: recent))
            XCTAssertEqual(try store.count(), 2)
            XCTAssertTrue(try store.recent().allSatisfy { $0.audioFilename == nil })
        }
        // DetachedAudioStillExpiresAndImportsUseIndependentRetention
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let old = try store.save(record(date: .distantPast), samples: [0.5])
            let imported = try store.save(record(), samples: [0.25])
            let database = try DatabaseQueue(path: directory.appendingPathComponent("history.sqlite").path)
            try await database.write { db in
                try db.execute(sql: "UPDATE recordingAsset SET source = 'imported' WHERE id = ?", arguments: [imported.recordingID])
            }
            try store.deleteHistoryKeepingAudio()
            try store.pruneAudio(olderThan: nil)
            XCTAssertNil(try store.recording(id: XCTUnwrap(old.recordingID)))
            XCTAssertNotNil(try store.recording(id: XCTUnwrap(imported.recordingID)))
            XCTAssertNotNil(store.audioURL(for: imported))
            try store.deleteAllAudio()
            XCTAssertNil(store.audioURL(for: imported))
        }
        // DictationSaveDoesNotRunFullAudioPrune
        // AD-072: saving a dictation never scans every asset. Retention and orphan
        // reconciliation run through `pruneSavedAudio` (launch, hourly, retention
        // change), which refreshes audio views only when it changed something.
        do {
            try useFreshDirectory()
            let suite = "glyvox.prune.\(UUID().uuidString)"
            defer { TestScratch.removeDefaults(suite) }
            let settings = AppSettings(defaults: TestScratch.defaults(suite))
            settings.audioRetention = .day
            let store = try HistoryStore(directory: directory)
            try store.save(record(date: Date().addingTimeInterval(-3 * 86_400)), samples: [0.1, 0.2])
            let pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
                profiles: ProfileStore(directory: directory), history: store, historyDirectory: directory,
                factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }))
            let revision = pipeline.audioRevision

            pipeline.unsavedHistory.append(.init(record(), samples: [0.3, 0.4]))
            await pipeline.retryHistorySave()
            XCTAssertNil(pipeline.historyStorageError)
            XCTAssertEqual(try store.recordings().entries.count, 2, "The save keeps the expired asset for the periodic pass")
            XCTAssertEqual(pipeline.audioRevision, revision, "A save does not reload audio views")

            await pipeline.pruneSavedAudio()
            XCTAssertEqual(try store.recordings().entries.count, 1, "Retention removes the expired asset")
            XCTAssertEqual(try files().count, 1)
            XCTAssertEqual(pipeline.audioRevision, revision + 1)
            await pipeline.pruneSavedAudio()
            XCTAssertEqual(pipeline.audioRevision, revision + 1, "A pass that changes nothing keeps playback and views")
        }
    }

    /// AD-319: when files and database do not fit, neither is deleted to match the other.
    func testRecordingsSurviveAMissingFolderALostDatabaseAndLinkedFiles() throws {
        let manager = FileManager.default
        func fill(_ store: HistoryStore) throws -> [DictationRecord] {
            try (0..<3).map { _ in try store.save(record(), samples: [0, 0.5]) }
        }
        // FolderThatCannotBeReadOrIsGoneKeepsItsLinks
        do {
            let store = try HistoryStore(directory: directory)
            let saved = try fill(store)
            try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: recordings.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recordings.path) }
            XCTAssertThrowsError(try store.pruneAudio(olderThan: .distantPast))
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recordings.path)
            XCTAssertTrue(try store.recent().allSatisfy { store.audioURL(for: $0) != nil })

            let away = directory.appendingPathComponent("away")
            try manager.moveItem(at: recordings, to: away)
            XCTAssertEqual(try store.pruneAudio(olderThan: .distantPast), 0)
            XCTAssertTrue(try store.recent().allSatisfy { store.audioURL(for: $0) == nil })
            try manager.moveItem(at: away, to: recordings)
            XCTAssertEqual(try store.pruneAudio(olderThan: .distantPast), 0)
            XCTAssertEqual(try store.recent().compactMap { store.audioURL(for: $0) }.count, saved.count)

            // Retention still applies while the folder is gone.
            try manager.moveItem(at: recordings, to: away)
            XCTAssertEqual(try store.pruneAudio(olderThan: nil), saved.count)
        }
        // LostDatabaseLeavesTheRecordings
        do {
            try useFreshDirectory()
            let first = try HistoryStore(directory: directory)
            _ = try fill(first)
            _ = try first.saveRecording(samples: [0.1], source: .meeting)
            try first.close()
            let kept = try files()
            for name in try manager.contentsOfDirectory(atPath: directory.path) where name.hasPrefix("history.sqlite") {
                try manager.removeItem(at: directory.appendingPathComponent(name))
            }
            let second = try HistoryStore(directory: directory)
            for cutoff in [Date.distantPast, nil] { try second.pruneAudio(olderThan: cutoff) }
            XCTAssertEqual(try files(), kept)
            // Neither does the first new dictation make them deletable.
            _ = try second.save(record(), samples: [0, 0.5])
            try second.pruneAudio(olderThan: .distantPast)
            XCTAssertEqual(try files().count, kept.count + 1)
            // Removing audio is the person's choice and removes them all.
            try second.deleteAllAudio()
            XCTAssertEqual(try files(), [])
        }
        // OlderDatabaseLeavesTheOnlyNewerRecordingAndAnInterruptedSaveDoesNot
        do {
            try useFreshDirectory()
            let database = directory.appendingPathComponent("history.sqlite")
            let backup = directory.appendingPathComponent("backup.sqlite")
            let first = try HistoryStore(directory: directory)
            let older = try first.save(record(), samples: [0, 0.5])
            try first.close()
            try manager.copyItem(at: database, to: backup)
            let second = try HistoryStore(directory: directory)
            let newer = try XCTUnwrap(second.audioURL(for: second.save(record(), samples: [0, 0.5])))
            XCTAssertFalse(isMarkedUnsaved(newer), "A saved recording carries no mark")
            try second.close()
            for name in try manager.contentsOfDirectory(atPath: directory.path) where name.hasPrefix("history.sqlite") {
                try manager.removeItem(at: directory.appendingPathComponent(name))
            }
            try manager.moveItem(at: backup, to: database)

            let restored = try HistoryStore(directory: directory)
            let interrupted = recordings.appendingPathComponent("\(UUID().uuidString).wav")
            try Data([1]).write(to: interrupted)
            markUnsaved(interrupted)
            // Stopped after the commit: the database names this one, so the mark means nothing.
            let known = try XCTUnwrap(restored.audioURL(for: older))
            markUnsaved(known)
            try restored.pruneAudio(olderThan: .distantPast)
            XCTAssertEqual(try files(), [known, newer].map(\.lastPathComponent).sorted())
            XCTAssertFalse(isMarkedUnsaved(known))
        }
        // HardLinkedRecordingIsStillTheRecording
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let saved = try store.save(record(), samples: [0, 0.5])
            let url = try XCTUnwrap(store.audioURL(for: saved))
            let link = directory.appendingPathComponent("backup.wav")
            try manager.linkItem(at: url, to: link)
            XCTAssertEqual(try store.pruneAudio(olderThan: .distantPast), 0)
            XCTAssertTrue(manager.fileExists(atPath: url.path))
            try manager.removeItem(at: link)
            XCTAssertEqual(store.audioURL(for: saved), url)
        }
    }

    /// AD-319: only a saved choice deletes by age. Mac and iPhone both ask `savedAudioCutoff`.
    @MainActor func testOnlyASavedRetentionChoiceDeletesRecordings() throws {
        let suite = "glyvox.retention.\(UUID().uuidString)"
        defer { TestScratch.removeDefaults(suite) }
        let defaults = TestScratch.defaults(suite)
        let store = try HistoryStore(directory: directory)
        for days in [0.0, 40, 4_000] { try store.save(record(date: Date().addingTimeInterval(-days * 86_400)), samples: [0, 0.5]) }

        // Preferences that are gone, and a choice this version cannot read.
        XCTAssertEqual(AppSettings(defaults: defaults).audioRetention, .off)
        XCTAssertEqual(try store.pruneAudio(olderThan: AppSettings(defaults: defaults).savedAudioCutoff()), 0)
        XCTAssertNil(defaults.object(forKey: "settings.audioRetention"), "Launching saves no choice")
        defaults.set(Data(#""year""#.utf8), forKey: "settings.audioRetention")
        XCTAssertEqual(try store.pruneAudio(olderThan: AppSettings(defaults: defaults).savedAudioCutoff()), 0)
        XCTAssertEqual(try files().count, 3)
        defaults.removeObject(forKey: "settings.audioRetention")

        // Saved choices, read again as after a restart. Off saves even though it was already shown.
        for (choice, left) in [(AudioRetention.forever, 3), (.month, 1), (.off, 0)] {
            AppSettings(defaults: defaults).audioRetention = choice
            try store.pruneAudio(olderThan: AppSettings(defaults: defaults).savedAudioCutoff())
            XCTAssertEqual(try files().count, left, choice.rawValue)
        }
        defaults.removeObject(forKey: "settings.audioRetention")
        AppSettings(defaults: defaults).audioRetention = .off
        XCTAssertNil(AppSettings(defaults: defaults).savedAudioCutoff())
        XCTAssertEqual(try store.count(), 3, "The text stays")
    }

    /// AD-319: Mac, iPhone and the command line ask before a choice deletes audio kept until now.
    @MainActor func testChoosingARetentionAsksOnlyWhenRecordingsWouldGo() async throws {
        let suite = "glyvox.retention.\(UUID().uuidString)"
        defer { TestScratch.removeDefaults(suite) }
        let defaults = TestScratch.defaults(suite)
        let settings = AppSettings(defaults: defaults)
        let store = try HistoryStore(directory: directory)
        func asking(_ history: HistoryStore?) async -> [AudioRetention] {
            var asked: [AudioRetention] = []
            for choice in AudioRetention.allCases {
                if await settings.asksBeforeChoosing(choice, history: history) { asked.append(choice) }
            }
            return asked
        }
        // Without a saved choice: a new user, imported audio, a recent dictation, then an old one.
        var asked = await asking(store)
        XCTAssertEqual(asked, [])
        _ = try store.saveRecording(samples: [0.1], source: .imported, createdAt: .distantPast)
        asked = await asking(store)
        XCTAssertEqual(asked, [])
        try store.save(record(date: Date().addingTimeInterval(-3_600)), samples: [0, 0.5])
        asked = await asking(store)
        XCTAssertEqual(asked, [.off])
        try store.save(record(date: Date().addingTimeInterval(-10 * 86_400)), samples: [0, 0.5])
        asked = await asking(store)
        XCTAssertEqual(asked, [.off, .day, .week])
        XCTAssertNil(defaults.object(forKey: "settings.audioRetention"), "Asking saves nothing")

        // The count is what the cleanup deletes, also while the folder is away.
        let week = AudioRetention.week.cutoff()
        XCTAssertEqual(try store.dictationAudio(olderThan: week).count, 1)
        XCTAssertEqual(try store.dictationAudio(olderThan: nil).count, 2)
        let away = directory.appendingPathComponent("away")
        try FileManager.default.moveItem(at: recordings, to: away)
        XCTAssertEqual(try store.dictationAudio(olderThan: week).count, 1)
        try FileManager.default.moveItem(at: away, to: recordings)
        XCTAssertEqual(try store.pruneAudio(olderThan: week), 1)

        // A saved choice asks whenever it gets shorter, as before.
        settings.audioRetention = .week
        asked = await asking(store)
        XCTAssertEqual(asked, [.off, .day])
        // What cannot be checked counts as recordings.
        defaults.removeObject(forKey: "settings.audioRetention")
        let unsaved = AppSettings(defaults: defaults)
        try store.close()
        for history in [store, nil] {
            let asks = await unsaved.asksBeforeChoosing(.week, history: history)
            XCTAssertTrue(asks)
        }
    }

    /// Single/all deletion, failed deletion retry, history-only and audio-only deletion.
    func testDeletionScopesRemoveOnlyTheirDataAndFailuresCanBeRetried() throws {
        // DeleteAndDeleteAllRemoveAudioAndRetainUnrelatedFiles
        do {
            let store = try HistoryStore(directory: directory)
            let first = try store.save(record(), samples: [0, 0.5])
            let second = try store.save(record(), samples: [0, -0.5])
            let unrelated = recordings.appendingPathComponent("keep.txt")
            try Data([42]).write(to: unrelated)
            try store.delete(id: XCTUnwrap(first.id))
            XCTAssertNil(store.audioURL(for: first))
            XCTAssertNotNil(store.audioURL(for: second))
            XCTAssertEqual(try store.count(), 1)
            try store.deleteAll()
            XCTAssertNil(store.audioURL(for: second))
            XCTAssertEqual(try store.count(), 0)
            XCTAssertEqual(try files(), ["keep.txt"])
        }
        // DeletionFailureKeepsRecordAndCanBeRetried
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let saved = try store.save(record(), samples: [0, 0.5])
            let url = try XCTUnwrap(store.audioURL(for: saved))
            let bytes = try Data(contentsOf: url)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            let protected = url.appendingPathComponent("keep")
            try Data([42]).write(to: protected)
            XCTAssertThrowsError(try store.delete(id: XCTUnwrap(saved.id)))
            XCTAssertEqual(try store.count(), 1)
            XCTAssertEqual(try store.recent().first?.audioFilename, saved.audioFilename)
            XCTAssertTrue(FileManager.default.fileExists(atPath: protected.path))
            try FileManager.default.removeItem(at: url)
            try bytes.write(to: url)
            try store.delete(id: XCTUnwrap(saved.id))
            XCTAssertEqual(try store.count(), 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
        // HistoryOnlyDeletionKeepsIndependentRecordingsAndErasesSearchContext
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let saved = try store.save(record(), samples: [0, 0.5])
            let id = try XCTUnwrap(saved.recordingID)
            let originalURL = try XCTUnwrap(store.audioURL(for: saved))
            let originalBytes = try Data(contentsOf: originalURL)
            try store.deleteHistoryKeepingAudio()
            XCTAssertEqual(try store.count(), 0)
            XCTAssertEqual(try store.stats().words, 0)
            XCTAssertTrue(try store.recordings(query: "original").entries.isEmpty)
            let entry = try XCTUnwrap(store.recordings().entries.first)
            XCTAssertEqual(entry.asset.id, id)
            XCTAssertNil(entry.dictation)
            XCTAssertEqual(store.audioURL(for: entry.asset), originalURL)
            try store.pruneAudio(olderThan: .distantPast)
            XCTAssertEqual(try Data(contentsOf: originalURL), originalBytes, "Detached assets are not orphans")
            try store.deleteAll()
            XCTAssertTrue(try store.recordings().entries.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        }
        // AudioOnlyDeletionPreservesTextAndIsIdempotent
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let saved = try store.save(record(), samples: [0, 0.5])
            let id = try XCTUnwrap(saved.recordingID)
            try store.deleteRecording(id: id)
            try store.deleteRecording(id: id)
            let text = try XCTUnwrap(store.recent().first)
            XCTAssertEqual(text.finalText, saved.finalText)
            XCTAssertNil(text.recordingID)
            XCTAssertNil(text.audioFilename)
            XCTAssertNil(try store.recording(id: id))
            _ = try store.save(record(), samples: [0.25])
            try store.deleteAllAudio()
            try store.deleteAllAudio()
            XCTAssertEqual(try store.count(), 2)
            XCTAssertTrue(try store.recordings().entries.isEmpty)
            XCTAssertTrue(try files().isEmpty)
        }
    }

    func testRecordingPaginationAndByteIdenticalExport() throws {
        // RecordingPaginationScansPastMissingFilesAndFiltersBeforePaging
        do {
            let store = try HistoryStore(directory: directory)
            for index in 0..<12 {
                var input = record(date: Date(timeIntervalSince1970: Double(index)))
                input.finalText = index.isMultiple(of: 2) ? "match" : "different"
                let saved = try store.save(input, samples: [0.25])
                if index >= 7 { try FileManager.default.removeItem(at: XCTUnwrap(store.audioURL(for: saved))) }
            }
            let first = try store.recordings(limit: 2, query: "match")
            XCTAssertEqual(first.entries.map { $0.asset.createdAt.timeIntervalSince1970 }, [6, 4])
            let second = try store.recordings(limit: 2, query: "match", offset: XCTUnwrap(first.nextOffset))
            XCTAssertEqual(second.entries.map { $0.asset.createdAt.timeIntervalSince1970 }, [2, 0])
            let last = try store.recordings(limit: 2, query: "match", offset: XCTUnwrap(second.nextOffset))
            XCTAssertTrue(last.entries.isEmpty)
            XCTAssertNil(last.nextOffset)
            XCTAssertEqual(Set((first.entries + second.entries).map(\.id)).count, 4)
        }
        // ExportIsByteIdenticalAndFailuresDoNotChangeSource
        do {
            try useFreshDirectory()
            let store = try HistoryStore(directory: directory)
            let saved = try store.save(record(), samples: [-0.25, 0, 0.75])
            let id = try XCTUnwrap(saved.recordingID)
            let source = try XCTUnwrap(store.audioURL(for: saved))
            let bytes = try Data(contentsOf: source)
            let exported = directory.deletingLastPathComponent().appendingPathComponent("glyvox-export-\(UUID()).wav")
            defer { try? FileManager.default.removeItem(at: exported) }
            try store.openForExport(id: id, to: exported).copy()
            XCTAssertEqual(try Data(contentsOf: exported), bytes)
            XCTAssertThrowsError(try store.openForExport(id: id, to: exported).copy())
            try Data([42]).write(to: exported)
            try store.openForExport(id: id, to: exported, replacing: true).copy()
            XCTAssertEqual(try Data(contentsOf: exported), bytes)
            XCTAssertThrowsError(try store.openForExport(id: id, to: source, replacing: true).copy())
            XCTAssertThrowsError(try store.openForExport(id: id, to: recordings.appendingPathComponent("copy.wav")).copy())
            XCTAssertThrowsError(try store.openForExport(id: id, to: directory.appendingPathComponent("copy.wav")).copy())
            XCTAssertThrowsError(try store.openForExport(id: id, to: exported.appendingPathComponent("missing/export.wav")).copy())
            XCTAssertEqual(try Data(contentsOf: source), bytes)
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasSuffix(".pending") })
            try store.deleteAll()
            XCTAssertEqual(try Data(contentsOf: exported), bytes, "Exported copies are user-owned")
        }
    }

    /// The copy holds no lock, reads what it opened and leaves either the whole file or nothing (AD-406).
    func testACopyHoldsNothingUpAndLeavesTheWholeFileOrNone() async throws {
        let store = try HistoryStore(directory: directory)
        // More than one piece.
        let samples = (0..<RecordingExport.pieceSize).map { Float($0 % 200) / 400 }
        func saved() throws -> (id: String, source: URL, bytes: Data) {
            let asset = try store.saveRecording(samples: samples)
            let url = try XCTUnwrap(store.audioURL(for: asset))
            return (asset.id, url, try Data(contentsOf: url))
        }
        let folder = directory.deletingLastPathComponent().appendingPathComponent("glyvox-export-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        directories.append(folder)
        let target = folder.appendingPathComponent("audio.wav")
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
        func copy(_ id: String, replacing: Bool = false, sharesBlocks: Bool = false, _ beforePiece: @escaping @Sendable (Int) throws -> Void = { _ in }) throws -> RecordingExport {
            try store.openForExport(id: id, to: target, replacing: replacing, hooks: .init(sharesBlocks: sharesBlocks, beforePiece: beforePiece))
        }

        // In the middle of a copy a dictation is saved, and the recording is deleted.
        let first = try saved()
        let record = record()
        let pieces = Locked<[Int]>([])
        try await copy(first.id) { offset in
            pieces.withLock { $0.append(offset) }
            guard offset > 0, pieces.withLock({ $0.count }) == 2 else { return }
            _ = try store.save(record, samples: nil)
            try store.deleteRecording(id: first.id)
        }.run()
        XCTAssertGreaterThan(pieces.withLock { $0.count }, 2)
        XCTAssertEqual(try store.count(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.source.path))
        XCTAssertEqual(try Data(contentsOf: target), first.bytes)
        XCTAssertEqual(try names(), ["audio.wav"])

        // Deleted before the copy begins, it can still share its blocks.
        let second = try saved()
        let opened = try copy(second.id, replacing: true, sharesBlocks: true)
        try store.deleteRecording(id: second.id)
        try await opened.run()
        XCTAssertEqual(try Data(contentsOf: target), second.bytes)
        XCTAssertThrowsError(try copy(second.id))

        // Stopped or failed, with and without a file of that name.
        let third = try saved()
        let old = Data([42])
        for replacing in [true, false] {
            if replacing { try old.write(to: target) } else { try FileManager.default.removeItem(at: target) }
            let expected = replacing ? ["audio.wav"] : []
            let running = Locked<RecordingExport?>(nil)
            let stopped = try copy(third.id, replacing: replacing) { if $0 > 0 { running.withLock { $0 }?.cancel() } }
            running.withLock { $0 = stopped }
            do { try await stopped.run(); XCTFail("A stopped copy must not say that it is done") } catch is CancellationError {}
            running.withLock { $0 = nil }
            XCTAssertEqual(try names(), expected)

            let full = try copy(third.id, replacing: replacing) { if $0 > 0 { throw CocoaError(.fileWriteOutOfSpace) } }
            do { try await full.run(); XCTFail("A failed copy must not say that it is done") } catch CocoaError.fileWriteOutOfSpace {}
            XCTAssertEqual(try names(), expected)

            // Stopping the task that waits for it stops the copy too.
            let held = DispatchSemaphore(value: 0), begun = Locked(false)
            let waiting = try copy(third.id, replacing: replacing) { _ in begun.withLock { $0 = true }; _ = held.wait(timeout: .now() + 60) }
            let task = Task { try await waiting.run() }
            try await waitUntil { begun.withLock { $0 } }
            task.cancel(); held.signal()
            do { try await task.value; XCTFail("A stopped copy must not say that it is done") } catch is CancellationError {}
            XCTAssertEqual(try names(), expected)
            if replacing { XCTAssertEqual(try Data(contentsOf: target), old) }
        }

        // A file that appeared meanwhile is not replaced without being asked.
        let late = try copy(third.id) { [target] in if $0 == 0 { try old.write(to: target) } }
        do { try await late.run(); XCTFail("The other file must stay") } catch CocoaError.fileWriteFileExists {}
        XCTAssertEqual(try Data(contentsOf: target), old)
        XCTAssertEqual(try names(), ["audio.wav"])
        XCTAssertEqual(try Data(contentsOf: third.source), third.bytes)
    }

}
