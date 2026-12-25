import Foundation
import GRDB
import Darwin
import OSLog

public struct DictationRecord: Codable, Sendable, Identifiable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "dictation"

    public var id: Int64?
    public var createdAt: Date
    public var appBundleId: String?
    public var appName: String?
    public var windowTitle: String?
    public var url: String?
    public var mode: String
    public var family: String
    public var rawTranscript: String
    public var refinedText: String
    public var finalText: String
    public var language: String?
    public var asrEngine: String
    public var llmEngine: String?
    public var promptVersion: String?
    public var audioSeconds: Double
    public var asrMs: Int
    public var llmMs: Int
    /// The destination field confirmed the text.
    public var inserted: Bool
    public var error: String?
    public var audioFilename: String?
    public var recordingID: String?
    public var outputDestination: String?
    /// Output reached its destination without a detected failure. A cursor
    /// paste sent unverified succeeded without `inserted`; see `deliveryStatus`.
    public var outputSucceeded: Bool?
    /// `DictationPipeline.approximateWordCount(finalText)`, stored when the row
    /// is saved so totals never decode every transcript. Nil for rows written
    /// before migration `v7-word-count` or by an older app version.
    public internal(set) var wordCount: Int?
    /// AD-293: how many of `wordCount` are Chinese and Japanese characters
    /// (`ApproximateWordCount.typedCharacters`), for the time typing would take.
    /// Nil until `countTypedCharacters` reaches a row from before migration
    /// `v12-typed-characters` or from an older app version.
    public internal(set) var chineseCharacters: Int?
    public internal(set) var japaneseCharacters: Int?
    /// AD-104: JSON array of `DictationFlag`; nil when not checked (older rows,
    /// edits, practice), `[]` when checked and clean.
    public var flags: String?
    /// AD-104: `SendRequest` raw value when Return was to follow the paste.
    public var sendRequest: String?
    /// AD-104: whether a requested Return was pressed; nil without a request.
    public var submitted: Bool?
    /// AD-142: the speech model's readable name when the row was saved
    /// (`ASRConfig.displayName`), grouped by `asrEngine`. Nil for older rows.
    public var speechModel: String?
    /// AD-142: whether that speech model ran on this Mac; nil for older rows.
    public var speechOnDevice: Bool?
    /// AD-142: the refinement model's readable name, set only when refinement
    /// produced the text (`llmEngine` is set too). Nil otherwise and for older rows.
    public var refinementModel: String?
    /// AD-142: whether that refinement ran on this Mac.
    public var refinementOnDevice: Bool?

    /// `outputDestination` for a profile that only copies (AD-104).
    public static let copyDestination = "copy"
    /// `outputDestination` for a profile that appends to a file (AD-104).
    public static let fileDestination = "file"

    public init(
        id: Int64? = nil,
        createdAt: Date = Date(),
        appBundleId: String? = nil,
        appName: String? = nil,
        windowTitle: String? = nil,
        url: String? = nil,
        mode: String,
        family: String,
        rawTranscript: String,
        refinedText: String,
        finalText: String,
        language: String? = nil,
        asrEngine: String,
        llmEngine: String? = nil,
        promptVersion: String? = nil,
        audioSeconds: Double,
        asrMs: Int,
        llmMs: Int,
        inserted: Bool,
        error: String? = nil,
        audioFilename: String? = nil,
        recordingID: String? = nil,
        outputDestination: String? = nil,
        outputSucceeded: Bool? = nil,
        flags: String? = nil,
        sendRequest: String? = nil,
        submitted: Bool? = nil,
        speechModel: String? = nil,
        speechOnDevice: Bool? = nil,
        refinementModel: String? = nil,
        refinementOnDevice: Bool? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.appBundleId = appBundleId
        self.appName = appName
        self.windowTitle = windowTitle
        self.url = url
        self.mode = mode
        self.family = family
        self.rawTranscript = rawTranscript
        self.refinedText = refinedText
        self.finalText = finalText
        self.language = language
        self.asrEngine = asrEngine
        self.llmEngine = llmEngine
        self.promptVersion = promptVersion
        self.audioSeconds = audioSeconds
        self.asrMs = asrMs
        self.llmMs = llmMs
        self.inserted = inserted
        self.error = error
        self.audioFilename = audioFilename
        self.recordingID = recordingID
        self.outputDestination = outputDestination
        self.outputSucceeded = outputSucceeded
        self.flags = flags
        self.sendRequest = sendRequest
        self.submitted = submitted
        self.speechModel = speechModel
        self.speechOnDevice = speechOnDevice
        self.refinementModel = refinementModel
        self.refinementOnDevice = refinementOnDevice
    }

    /// The stored flags, decoded; empty for rows that have none.
    public var decodedFlags: [DictationFlag] {
        guard let flags, let data = flags.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([DictationFlag].self, from: data)) ?? []
    }

    static func encodeFlags(_ flags: [DictationFlag]) -> String {
        guard let data = try? JSONEncoder().encode(flags) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// Derived from the stored columns, so older rows need no migration.
    /// Cursor output that succeeded without confirmed insertion is a paste
    /// sent to a caretless editor; earlier versions never stored that pair.
    public var deliveryStatus: TextDeliveryStatus {
        if [TextOutputDestination.script.rawValue, Self.copyDestination, Self.fileDestination].contains(outputDestination) {
            return outputSucceeded == true ? .delivered : .notDelivered
        }
        if inserted { return .delivered }
        return outputDestination == TextOutputDestination.cursor.rawValue && outputSucceeded == true
            ? .sentUnverified : .notDelivered
    }
}

/// SQLite history at ~/Library/Application Support/Glyvox/history.sqlite.
public final class HistoryStore: Sendable {
    let dbQueue: DatabaseQueue
    private let audioDirectory: URL?
    // GRDB serializes SQL; this also covers the corresponding sidecar operations.
    let audioLock = NSLock()
    private static let log = Logger(subsystem: "com.ixchen.glyvox", category: "history")

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("history.sqlite")
        audioDirectory = directory.appendingPathComponent("Recordings", isDirectory: true)
        dbQueue = try DatabaseQueue(path: url.path, configuration: Self.configuration)
        try migrate()
    }

    public init(inMemory: Bool) throws {
        audioDirectory = nil
        dbQueue = try DatabaseQueue(configuration: Self.configuration)
        try migrate()
    }

    /// Release the database handle before a disposable fixture removes its files.
    /// Call only after its pipeline work has been cancelled or completed.
    public func close() throws {
        try dbQueue.close()
    }

    /// Deleted dictations are overwritten on disk, not left in free pages.
    private static var configuration: Configuration {
        var config = Configuration()
        config.busyMode = .timeout(5)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
            SearchFunctions.register(in: db)
        }
        return config
    }

    private func migrate() throws {
        try migrator().migrate(dbQueue)
        // Rows an older version inserted after the migration have no count yet.
        try dbQueue.write { db in try Self.backfillWordCounts(db) }
    }

    /// Every schema change ever shipped. Never edit one after release: add another, and with it
    /// the rows of the version before to `UpgradePathTests`, which fails without them.
    func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: DictationRecord.databaseTableName) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("createdAt", .datetime).notNull().indexed()
                t.column("appBundleId", .text).indexed()
                t.column("appName", .text)
                t.column("windowTitle", .text)
                t.column("url", .text)
                t.column("mode", .text).notNull()
                t.column("family", .text).notNull()
                t.column("rawTranscript", .text).notNull()
                t.column("refinedText", .text).notNull()
                t.column("finalText", .text).notNull()
                t.column("language", .text)
                t.column("asrEngine", .text).notNull()
                t.column("llmEngine", .text)
                t.column("promptVersion", .text)
                t.column("audioSeconds", .double).notNull()
                t.column("asrMs", .integer).notNull()
                t.column("llmMs", .integer).notNull()
                t.column("inserted", .boolean).notNull()
                t.column("error", .text)
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: DictationRecord.databaseTableName) { t in
                t.add(column: "audioFilename", .text)
            }
        }
        migrator.registerMigration("v3") { db in
            try db.alter(table: DictationRecord.databaseTableName) { t in
                t.add(column: "outputDestination", .text)
                t.add(column: "outputSucceeded", .boolean)
            }
        }
        migrator.registerMigration("v4-recording-assets") { [self] db in
            try db.create(table: RecordingAsset.databaseTableName) { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull().indexed()
                t.column("filename", .text).notNull().unique()
                t.column("duration", .double).notNull()
                t.column("source", .text).notNull()
            }
            try db.alter(table: DictationRecord.databaseTableName) { t in
                t.add(column: "recordingID", .text).references(RecordingAsset.databaseTableName, onDelete: .setNull).indexed()
            }
            // Adopt existing sidecars in place. Invalid or missing paths never
            // become assets; the text remains available with no audio attached.
            // Reads only columns this version of the table has, never today's record type.
            for record in try Row.fetchAll(db, sql: "SELECT id, createdAt, audioFilename, audioSeconds FROM dictation WHERE audioFilename IS NOT NULL") {
                let id: Int64 = record["id"]
                if let url = try existingAudioURL(named: record["audioFilename"]) {
                    let asset = RecordingAsset(filename: url.lastPathComponent, createdAt: record["createdAt"],
                                               duration: record["audioSeconds"])
                    try db.execute(sql: "INSERT OR IGNORE INTO recordingAsset (id, createdAt, filename, duration, source) VALUES (?, ?, ?, ?, ?)",
                               arguments: [asset.id, asset.createdAt, asset.filename, asset.duration, asset.source.rawValue])
                    try db.execute(sql: "UPDATE dictation SET recordingID = ? WHERE id = ?", arguments: [asset.id, id])
                } else {
                    try db.execute(sql: "UPDATE dictation SET audioFilename = NULL WHERE id = ?", arguments: [id])
                }
            }
        }
        migrator.registerMigration("v5-media-documents") { db in
            try db.create(table: "mediaDocument") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull().indexed()
                t.column("recordingID", .text).references("recordingAsset", onDelete: .setNull).indexed()
                t.column("title", .text).notNull()
                t.column("text", .text).notNull()
                t.column("revision", .integer).notNull()
                t.column("payload", .blob).notNull()
            }
        }
        migrator.registerMigration("v6-meeting-metadata") { db in
            try db.alter(table: "recordingAsset") { table in table.add(column: "captureIssue", .text) }
        }
        migrator.registerMigration("v7-word-count") { db in
            // Nullable: an older app version can still insert rows, which totals
            // count from their text until a later save or launch backfills them.
            try db.alter(table: DictationRecord.databaseTableName) { t in t.add(column: "wordCount", .integer) }
            // Keeps finding uncounted rows independent of history size.
            try db.execute(sql: "CREATE INDEX dictation_uncounted ON dictation(id) WHERE wordCount IS NULL")
            try Self.backfillWordCounts(db)
        }
        migrator.registerMigration("v8-speaker-names") { db in
            // Names only (SpeakerNameLibrary): no transcript, document or voice data.
            try db.create(table: "speakerName") { t in
                t.primaryKey("key", .text)
                t.column("name", .text).notNull()
                t.column("lastUsedAt", .datetime).notNull().indexed()
            }
        }
        migrator.registerMigration("v9-speed") { db in
            // AD-104: flags and send outcome; nullable so older rows stay valid.
            try db.alter(table: DictationRecord.databaseTableName) { t in
                t.add(column: "flags", .text)
                t.add(column: "sendRequest", .text)
                t.add(column: "submitted", .boolean)
            }
        }
        migrator.registerMigration("v10-stage-models") { db in
            // AD-142: which models produced each row, for per-model stage speeds.
            // Names and locations only; timings already live in asrMs and llmMs.
            try db.alter(table: DictationRecord.databaseTableName) { t in
                t.add(column: "speechModel", .text)
                t.add(column: "speechOnDevice", .boolean)
                t.add(column: "refinementModel", .text)
                t.add(column: "refinementOnDevice", .boolean)
            }
        }
        migrator.registerMigration("v11-recording-title") { db in
            try db.alter(table: RecordingAsset.databaseTableName) { t in t.add(column: "title", .text) }
        }
        migrator.registerMigration("v12-typed-characters") { db in
            // Columns only: reading every transcript here would delay the first
            // launch, so `countTypedCharacters` fills them in the background.
            try db.alter(table: DictationRecord.databaseTableName) { t in
                t.add(column: "chineseCharacters", .integer)
                t.add(column: "japaneseCharacters", .integer)
            }
            try db.execute(sql: "CREATE INDEX dictation_untyped ON dictation(id) WHERE chineseCharacters IS NULL")
        }
        return migrator
    }

    /// AD-104 measurements, counted in SQL without reading any text.
    public func speedStatistics() throws -> SpeedStatistics {
        try dbQueue.read { db in
            var stats = SpeedStatistics()
            let row = try Row.fetchOne(db, sql: """
                SELECT
                  SUM(flags IS NOT NULL),
                  SUM(flags IS NOT NULL AND flags != '[]'),
                  SUM(flags LIKE '%"holdsSend":true%'),
                  SUM(sendRequest IS NOT NULL),
                  SUM(submitted = 1)
                FROM dictation
                """)
            stats.checked = row?[0] ?? 0
            stats.flagged = row?[1] ?? 0
            stats.holding = row?[2] ?? 0
            stats.sendRequested = row?[3] ?? 0
            stats.sent = row?[4] ?? 0
            return stats
        }
    }

    /// Stores the word count of rows that have none. Reads only those rows.
    private static func backfillWordCounts(_ db: Database) throws {
        let missing = try Row.fetchAll(db, sql: "SELECT id, finalText FROM dictation WHERE wordCount IS NULL")
        guard !missing.isEmpty else { return }
        let update = try db.makeStatement(sql: "UPDATE dictation SET wordCount = ? WHERE id = ?")
        for row in missing {
            let id: Int64 = row["id"]
            let text: String = row["finalText"]
            try update.execute(arguments: [DictationPipeline.approximateWordCount(text), id])
        }
    }

    /// Counts the Chinese and Japanese characters of rows that have no such counts
    /// yet, newest first, so recent periods are complete soonest. Small batches
    /// leave the database free for saves in between; text is read outside a write.
    /// Until a period's rows are all counted, its `minutesSaved` is nil.
    public func countTypedCharacters(batchSize: Int = 200, pause: Duration = .milliseconds(5)) async throws {
        var before = Int64.max
        while true {
            try Task.checkCancellation()
            let last = before
            let rows = try await dbQueue.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT id, finalText FROM dictation
                    WHERE chineseCharacters IS NULL AND id < ? ORDER BY id DESC LIMIT ?
                    """, arguments: [last, batchSize]).map { (id: $0["id"] as Int64, text: $0["finalText"] as String) }
            }
            guard let oldest = rows.last?.id else { return }
            let counts = rows.map { row in
                let typed = ApproximateWordCount.typedCharacters(in: row.text)
                return (id: row.id, chinese: typed.chinese, japanese: typed.japanese)
            }
            try await dbQueue.write { db in
                let update = try db.makeStatement(sql: "UPDATE dictation SET chineseCharacters = ?, japaneseCharacters = ? WHERE id = ?")
                for row in counts { try update.execute(arguments: [row.chinese, row.japanese, row.id]) }
            }
            before = oldest
            try await Task.sleep(for: pause)
        }
    }

    @discardableResult
    public func save(_ record: DictationRecord, samples: [Float]? = nil) throws -> DictationRecord {
        try audioLock.withLock {
            var r = record
            // An insert may only attach audio created by this store, never a supplied path.
            r.audioFilename = nil
            r.recordingID = nil
            r.wordCount = DictationPipeline.approximateWordCount(r.finalText)
            let typed = ApproximateWordCount.typedCharacters(in: r.finalText)
            r.chineseCharacters = typed.chinese
            r.japaneseCharacters = typed.japanese
            var writtenURL: URL?
            do {
                let saved = try dbQueue.write { db in
                    // Take SQLite's writer lease before creating the file. Another store
                    // pruning this directory must not mistake an in-flight save for an orphan.
                    if let samples, !samples.isEmpty, audioDirectory != nil {
                        writtenURL = try writeAudio(samples)
                        r.audioFilename = writtenURL?.lastPathComponent
                        if let filename = r.audioFilename {
                            let asset = RecordingAsset(filename: filename, createdAt: r.createdAt, duration: r.audioSeconds)
                            try asset.insert(db)
                            r.recordingID = asset.id
                        }
                    }
                    try r.insert(db)
                    return r
                }
                if let writtenURL { Self.clearUnsavedMark(at: writtenURL) }
                return saved
            } catch {
                let saveError = error
                if let writtenURL {
                    do { try removeAudio(named: writtenURL.lastPathComponent) }
                    catch { throw AudioStorageError.cleanupFailed(saveError, error) }
                }
                throw saveError
            }
        }
    }

    /// Keep audio without carrying any transcript or app context into its asset.
    public func saveRecording(samples: [Float], source: RecordingAsset.Source = .dictation,
                              createdAt: Date = Date()) throws -> RecordingAsset {
        try audioLock.withLock {
            var written: URL?
            do {
                let saved = try dbQueue.write { db in
                    let url = try writeAudio(samples)
                    written = url
                    let asset = RecordingAsset(filename: url.lastPathComponent, createdAt: createdAt,
                                               duration: Double(samples.count) / AudioRecorder.sampleRate, source: source)
                    try asset.insert(db)
                    return asset
                }
                if let written { Self.clearUnsavedMark(at: written) }
                return saved
            } catch {
                if let written { try removeAudio(named: written.lastPathComponent) }
                throw error
            }
        }
    }

    public func cleanupPreview() throws -> CleanupPreview {
        try audioLock.withLock {
            try dbQueue.read { db in
                let root = audioDirectory?.deletingLastPathComponent()
                return CleanupPreview(dictationCount: try DictationRecord.fetchCount(db),
                               transcriptCount: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mediaDocument") ?? 0,
                               recordingCount: try RecordingAsset.fetchCount(db),
                               audioBytes: try root.map(ManagedDataFiles.audioBytes) ?? 0,
                               unfinishedAudioBytes: try root.map(ManagedDataFiles.unfinishedAudioBytes) ?? 0,
                               managedBytes: try root.map(ManagedDataFiles.bytes) ?? 0)
            }
        }
    }

    /// Only UUID-named regular files inside this store are exposed for playback.
    public func audioURL(for record: DictationRecord) -> URL? {
        audioLock.withLock { try? existingAudioURL(named: record.audioFilename) }
    }

    public func audioSamples(for record: DictationRecord) throws -> [Float] {
        try audioLock.withLock {
            guard let url = try existingAudioURL(named: record.audioFilename) else {
                throw AudioStorageError.unavailable
            }
            return try AudioFile.load(path: url.path)
        }
    }

    /// A nil cutoff removes saved dictation audio while retaining text history.
    /// Explicit media imports and meetings have independent retention.
    /// Every pass also reconciles missing references and unfinished/orphaned writes.
    /// It examines every asset and file, so it runs at launch, hourly and after a
    /// retention change, never per dictation. Returns how many assets it removed
    /// or detached, so callers refresh audio views only when something changed.
    /// Files that do not fit the database are left alone when it may be the database or the
    /// folder that is missing something (AD-319).
    @discardableResult
    public func pruneAudio(olderThan cutoff: Date?) throws -> Int {
        try audioLock.withLock {
            try dbQueue.write { db in
                // Moved away or not restored yet, the folder can come back with its recordings.
                let isFolderMissing = try checkedAudioDirectory() == nil
                var retained = Set<String>()
                var changed = 0
                for asset in try RecordingAsset.fetchAll(db) {
                    let expired = asset.source == .dictation && (cutoff.map { asset.createdAt < $0 } ?? true)
                    if expired {
                        try removeAudio(named: asset.filename)
                    } else if try isFolderMissing || hasAudioFile(named: asset.filename) {
                        retained.insert(asset.filename)
                        if let directory = audioDirectory { Self.clearUnsavedMark(at: directory.appendingPathComponent(asset.filename)) }
                        continue
                    }
                    try detachAndDelete(asset, in: db)
                    changed += 1
                }
                try db.execute(sql: "UPDATE dictation SET audioFilename = NULL WHERE recordingID IS NULL")
                try removeOrphanAudio(retaining: retained, onlyUnsaved: true)
                return changed
            }
        }
    }

    /// The dictation audio `pruneAudio(olderThan:)` would delete by age, for a warning before it does.
    /// Counted from the database, so a missing `Recordings` folder does not read as nothing to lose.
    public func dictationAudio(olderThan cutoff: Date?) throws -> (count: Int, seconds: Double) {
        try dbQueue.read { db in
            var request = RecordingAsset.filter(Column("source") == RecordingAsset.Source.dictation.rawValue)
            if let cutoff { request = request.filter(Column("createdAt") < cutoff) }
            let assets = try request.fetchAll(db)
            return (assets.count, assets.reduce(0) { $0 + $1.duration })
        }
    }

    public func recent(limit: Int = 200, query: String = "", offset: Int = 0) throws -> [DictationRecord] {
        try dbQueue.read { db in
            var request = DictationRecord.order(Column("createdAt").desc, Column("id").desc).limit(limit, offset: max(0, offset))
            if TextSearch(query) != nil {
                let matches = SearchFunctions.matches
                request = request.filter(matches(Column("rawTranscript"), query) || matches(Column("finalText"), query)
                    || matches(Column("appName"), query))
            }
            return try request.fetchAll(db)
        }
    }

    /// How far back and how many earlier same-app dictations reach a prompt.
    public static let recentFinalsWindow: TimeInterval = 20 * 60
    public static let recentFinalsLimit = 3

    /// Final texts of recent dictations into the same app, oldest first.
    public func recentFinals(appBundleId: String?, within seconds: TimeInterval = recentFinalsWindow,
                             limit: Int = recentFinalsLimit) throws -> [String] {
        guard let appBundleId else { return [] }
        return Self.recentFinals(saved: try recentRecords(appBundleId: appBundleId, within: seconds, limit: limit),
                                 pending: [], appBundleId: appBundleId, within: seconds, limit: limit)
    }

    /// Saved dictations from the last `seconds`, newest first. A nil app returns
    /// every app's records, so a caller can read before it knows the destination.
    public func recentRecords(appBundleId: String?, within seconds: TimeInterval = recentFinalsWindow,
                              limit: Int) throws -> [DictationRecord] {
        try dbQueue.read { db in
            let since = Date().addingTimeInterval(-seconds)
            var request = DictationRecord.filter(Column("createdAt") >= since)
            if let appBundleId { request = request.filter(Column("appBundleId") == appBundleId) }
            return try request.order(Column("createdAt").desc).limit(limit).fetchAll(db)
        }
    }

    /// Recent same-app final texts, oldest first, from saved rows plus delivered
    /// dictations whose history save is still pending. A pending record that has
    /// meanwhile been saved appears once.
    public static func recentFinals(saved: [DictationRecord], pending: [DictationRecord], appBundleId: String?,
                                    now: Date = Date(), within seconds: TimeInterval = recentFinalsWindow,
                                    limit: Int = recentFinalsLimit) -> [String] {
        guard let appBundleId, limit > 0 else { return [] }
        let since = now.addingTimeInterval(-seconds)
        let scoped = saved.filter { $0.appBundleId == appBundleId && $0.createdAt >= since }
        // Stored dates lose sub-millisecond precision; match within a second.
        let unsaved = pending.filter { record in
            record.appBundleId == appBundleId && record.createdAt >= since && !scoped.contains {
                $0.finalText == record.finalText && abs($0.createdAt.timeIntervalSince(record.createdAt)) < 1
            }
        }
        let merged = (scoped + unsaved).sorted { $0.createdAt < $1.createdAt }
        return merged.suffix(limit).map(\.finalText)
    }

    public func delete(id: Int64) throws {
        try audioLock.withLock {
            try dbQueue.write { db in
                guard let record = try DictationRecord.fetchOne(db, key: id) else { return }
                // A migrated sidecar may be referenced by more than one old row.
                let shared = try record.recordingID.map { assetID in
                    try DictationRecord.filter(Column("recordingID") == assetID).fetchCount(db) > 1
                } ?? false
                // Remove the file first. A failure leaves the row available for retry.
                if !shared { try removeAudio(named: record.audioFilename) }
                _ = try DictationRecord.deleteOne(db, key: id)
                if let assetID = record.recordingID,
                   try DictationRecord.filter(Column("recordingID") == assetID).fetchCount(db) == 0 {
                    _ = try RecordingAsset.deleteOne(db, key: assetID)
                }
            }
        }
    }

    public func deleteAll() throws {
        try audioLock.withLock {
            try dbQueue.write { db in
                for asset in try RecordingAsset.fetchAll(db) {
                    try removeAudio(named: asset.filename)
                }
                try removeOrphanAudio(retaining: [])
                _ = try DictationRecord.deleteAll(db)
                try db.execute(sql: "DELETE FROM mediaDocument")
                try db.execute(sql: "DELETE FROM speakerName")
                _ = try RecordingAsset.deleteAll(db)
            }
            try dbQueue.vacuum()
        }
    }

    /// Removes transcript text and app context, retaining only independent audio metadata.
    public func deleteHistoryKeepingAudio() throws {
        try audioLock.withLock {
            try dbQueue.write { db in
                _ = try DictationRecord.deleteAll(db)
                try db.execute(sql: "DELETE FROM mediaDocument")
                // Speaker names come from transcripts, so text cleanup removes them too.
                try db.execute(sql: "DELETE FROM speakerName")
                // A title is text someone wrote, like the transcript titles above.
                try db.execute(sql: "UPDATE recordingAsset SET title = NULL")
            }
            try dbQueue.vacuum()
        }
    }

    public func deleteAllAudio() throws {
        try audioLock.withLock {
            try dbQueue.write { db in
                for asset in try RecordingAsset.fetchAll(db) {
                    try removeAudio(named: asset.filename)
                    try detachAndDelete(asset, in: db)
                }
                try db.execute(sql: "UPDATE dictation SET audioFilename = NULL, recordingID = NULL")
                try removeOrphanAudio(retaining: [])
            }
        }
    }

    public func deleteRecording(id: String) throws {
        try audioLock.withLock {
            try dbQueue.write { db in
                guard let asset = try RecordingAsset.fetchOne(db, key: id) else { return }
                try removeAudio(named: asset.filename)
                try detachAndDelete(asset, in: db)
            }
        }
    }

    private func detachAndDelete(_ asset: RecordingAsset, in db: Database) throws {
        try db.execute(sql: "UPDATE dictation SET audioFilename = NULL, recordingID = NULL WHERE recordingID = ?",
                       arguments: [asset.id])
        _ = try RecordingAsset.deleteOne(db, key: asset.id)
    }

    public func audioURL(for asset: RecordingAsset) -> URL? {
        audioLock.withLock { try? dbQueue.read { db in
            guard let stored = try RecordingAsset.fetchOne(db, key: asset.id), stored.filename == asset.filename else { return nil }
            return try existingAudioURL(named: stored.filename)
        } }
    }

    public func audioSamples(for asset: RecordingAsset) throws -> [Float] {
        try audioLock.withLock {
            // A writer lease also prevents another store from removing the file
            // between validating its reference and decoding it.
            try dbQueue.write { db in
                guard let stored = try RecordingAsset.fetchOne(db, key: asset.id),
                      let url = try existingAudioURL(named: stored.filename) else { throw AudioStorageError.unavailable }
                return try AudioFile.load(path: url.path)
            }
        }
    }

    public func recording(id: String) throws -> RecordingAsset? {
        try dbQueue.read { db in try RecordingAsset.fetchOne(db, key: id) }
    }

    /// Copies the stored bytes under the same writer lease as deletion. The
    /// destination is published only after a complete copy; the source is never moved.
    public func exportRecording(id: String, to destination: URL, replacing: Bool = false) throws {
        try audioLock.withLock {
            try dbQueue.write { db in
                guard destination.isFileURL,
                      let asset = try RecordingAsset.fetchOne(db, key: id),
                      let source = try existingAudioURL(named: asset.filename),
                      let directory = audioDirectory else { throw AudioStorageError.unavailable }
                let target = destination.standardizedFileURL.resolvingSymlinksInPath()
                let managed = directory.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
                guard target.path != managed, !target.path.hasPrefix(managed + "/") else {
                    throw AudioStorageError.exportInManagedDirectory
                }
                let temporary = target.deletingLastPathComponent().appendingPathComponent(".Glyvox-\(UUID().uuidString).pending")
                do {
                    try FileManager.default.copyItem(at: source, to: temporary)
                    let handle = try FileHandle(forWritingTo: temporary)
                    defer { try? handle.close() }
                    try handle.synchronize()
                    if replacing {
                        guard rename(temporary.path, target.path) == 0 else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                    } else {
                        try FileManager.default.moveItem(at: temporary, to: target)
                    }
                } catch {
                    let exportError = error
                    do { try removeManagedFile(at: temporary) }
                    catch { throw AudioStorageError.cleanupFailed(exportError, error) }
                    throw exportError
                }
            }
        }
    }

    /// Filters before paging and resolves availability off the UI thread.
    public func recordings(limit: Int = 200, query: String = "", offset: Int = 0, source: RecordingAsset.Source? = nil) throws -> RecordingPage {
        try audioLock.withLock {
            try dbQueue.read { db in
                let pageSize = max(1, min(limit, 500))
                let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
                var scan = max(0, offset)
                var entries: [RecordingPage.Entry] = []
                let filter = query.isEmpty ? "" : """
                    AND (textMatches(a.id, ?) OR EXISTS (
                        SELECT 1 FROM dictation d WHERE d.recordingID = a.id AND
                        (textMatches(d.rawTranscript, ?) OR textMatches(d.finalText, ?) OR textMatches(d.appName, ?)))
                    OR EXISTS (SELECT 1 FROM mediaDocument m WHERE m.recordingID = a.id AND (textMatches(m.title, ?) OR textMatches(m.text, ?))))
                    """
                while entries.count < pageSize {
                    var arguments: StatementArguments = [source?.rawValue, source?.rawValue]
                    if !query.isEmpty { arguments += [query, query, query, query, query, query] }
                    arguments += [pageSize, scan]
                    let batch = try RecordingAsset.fetchAll(db, sql: """
                        SELECT a.* FROM recordingAsset a WHERE (? IS NULL OR a.source = ?) \(filter)
                        ORDER BY a.createdAt DESC, a.id DESC LIMIT ? OFFSET ?
                        """, arguments: arguments)
                    for asset in batch {
                        scan += 1
                        guard try existingAudioURL(named: asset.filename) != nil else { continue }
                        let dictation = try DictationRecord.filter(Column("recordingID") == asset.id).fetchOne(db)
                        let document = try Row.fetchOne(db, sql: "SELECT payload, recordingID FROM mediaDocument WHERE recordingID = ? ORDER BY createdAt DESC LIMIT 1", arguments: [asset.id]).flatMap(Self.readableDocument)
                        entries.append(.init(asset: asset, dictation: dictation, document: document))
                        if entries.count == pageSize { return RecordingPage(entries: entries, nextOffset: scan) }
                    }
                    if batch.count < pageSize { return RecordingPage(entries: entries, nextOffset: nil) }
                }
                return RecordingPage(entries: entries, nextOffset: nil)
            }
        }
    }

    private enum AudioStorageError: LocalizedError {
        case unavailable, unsafeLocation, invalidSamples, exportInManagedDirectory
        case cleanupFailed(Error, Error)

        var errorDescription: String? {
            switch self {
            case .exportInManagedDirectory: return String(localized: "Choose a folder outside Glyvox’s managed data folder so your exported copy survives app cleanup.", bundle: .module)
            case .unavailable: return String(localized: "This recording is no longer available.", bundle: .module)
            case .unsafeLocation: return String(localized: "The recording location is not a regular file or private folder.", bundle: .module)
            case .invalidSamples: return String(localized: "The recording contains invalid audio samples.", bundle: .module)
            case let .cleanupFailed(original, cleanup):
                return FailureText.sentences(FailureText.reason(original), FailureText.reason(cleanup))
            }
        }
    }

    private static func isAudioFilename(_ filename: String, extension suffix: String = "wav") -> Bool {
        guard filename.hasSuffix(".\(suffix)") else { return false }
        let stem = String(filename.dropLast(suffix.count + 1))
        return stem.count == 36 && UUID(uuidString: stem)?.uuidString == stem.uppercased()
    }

    /// attributesOfItem uses lstat, so symbolic links are never accepted as audio.
    private func attributes(at url: URL) throws -> [FileAttributeKey: Any]? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    func checkedAudioDirectory(create: Bool = false) throws -> URL? {
        guard let directory = audioDirectory else { return nil }
        var info = try attributes(at: directory)
        if info == nil, create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            info = try attributes(at: directory)
        }
        guard let info else { return nil }
        guard info[.type] as? FileAttributeType == .typeDirectory else {
            throw AudioStorageError.unsafeLocation
        }
        if create {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        return directory
    }

    func existingAudioURL(named filename: String?) throws -> URL? {
        guard let filename, Self.isAudioFilename(filename),
              let directory = try checkedAudioDirectory() else { return nil }
        let url = directory.appendingPathComponent(filename)
        guard let info = try attributes(at: url),
              info[.type] as? FileAttributeType == .typeRegular,
              (info[.referenceCount] as? NSNumber)?.intValue == 1 else { return nil }
        return url
    }

    /// Also true for a file that is not played, such as one a backup tool hard-linked.
    private func hasAudioFile(named filename: String) throws -> Bool {
        guard Self.isAudioFilename(filename), let directory = try checkedAudioDirectory() else { return false }
        return try attributes(at: directory.appendingPathComponent(filename)) != nil
    }

    private func writeAudio(_ samples: [Float]) throws -> URL {
        guard samples.count <= (Int(UInt32.max) - 36) / 2, samples.allSatisfy(\.isFinite) else {
            throw AudioStorageError.invalidSamples
        }
        guard let directory = try checkedAudioDirectory(create: true) else { throw AudioStorageError.unavailable }
        let stem = UUID().uuidString
        let temporary = directory.appendingPathComponent("\(stem).pending")
        let destination = directory.appendingPathComponent("\(stem).wav")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: WAVEncoder.encode(samples: samples))
            try handle.synchronize()
            try handle.close()
            try publishAudio(temporary, as: destination)
            return destination
        } catch {
            let writeError = error
            try? handle.close()
            do { try removeManagedFile(at: temporary) }
            catch { throw AudioStorageError.cleanupFailed(writeError, error) }
            throw writeError
        }
    }

    /// On a finished file until the database names it. An interrupted save leaves it there, which is
    /// how `pruneAudio` tells that file from a recording whose database was lost or restored from an
    /// older copy. Where the mark cannot be written or was lost, the file is kept (AD-319).
    static let unsavedMark = "com.ixchen.glyvox.unsaved"

    /// Same-directory rename publishes only a completely written WAV, marked as not saved yet.
    func publishAudio(_ temporary: URL, as destination: URL) throws {
        setxattr(temporary.path, Self.unsavedMark, "1", 1, 0, XATTR_NOFOLLOW)
        guard rename(temporary.path, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// After the commit. When the app stops in between, the next `pruneAudio` does it.
    static func clearUnsavedMark(at url: URL) {
        removexattr(url.path, unsavedMark, XATTR_NOFOLLOW)
    }

    private func removeAudio(named filename: String?) throws {
        guard let filename, Self.isAudioFilename(filename),
              let directory = try checkedAudioDirectory() else { return }
        try removeManagedFile(at: directory.appendingPathComponent(filename))
    }

    private func removeManagedFile(at url: URL) throws {
        guard let info = try attributes(at: url) else { return }
        guard info[.type] as? FileAttributeType == .typeRegular else { throw AudioStorageError.unsafeLocation }
        // Never use recursive FileManager deletion on an unverified path.
        guard unlink(url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// `onlyUnsaved` keeps finished recordings without the mark an interrupted save leaves: the
    /// database was lost or restored from an older copy, not the recordings.
    private func removeOrphanAudio(retaining filenames: Set<String>, onlyUnsaved: Bool = false) throws {
        guard let directory = try checkedAudioDirectory() else { return }
        let orphans = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { url in
            let name = url.lastPathComponent
            guard !filenames.contains(name),
                  Self.isAudioFilename(name) || Self.isAudioFilename(name, extension: "pending") || Self.isAudioFilename(name, extension: "upload") else { return false }
            // Unexpected directories and links belong to neither our writer nor cleanup.
            return try attributes(at: url)?[.type] as? FileAttributeType == .typeRegular
        }
        var kept = 0
        for url in orphans {
            if onlyUnsaved, Self.isAudioFilename(url.lastPathComponent),
               getxattr(url.path, Self.unsavedMark, nil, 0, 0, XATTR_NOFOLLOW) < 0 {
                kept += 1
            } else { try removeManagedFile(at: url) }
        }
        if kept > 0 { Self.log.error("\(kept) recordings are not in History; kept") }
    }

    public func count() throws -> Int {
        try dbQueue.read { db in try DictationRecord.fetchCount(db) }
    }

    /// Whether any saved dictation reached another app, confirmed or sent unverified.
    /// Setup's practice also counts as inserted; it names no app, or Glyvox itself with
    /// Read app context on. Stops at the first match, so launch can ask.
    public func hasDeliveredDictation(outside ownBundleID: String? = Bundle.main.bundleIdentifier) throws -> Bool {
        let app = Column("appBundleId")
        return try dbQueue.read { db in
            try DictationRecord.filter(Column("inserted") == true || Column("outputSucceeded") == true)
                .filter(app != nil && app != ownBundleID).limit(1).fetchOne(db) != nil
        }
    }

    public struct Stats: Sendable, Equatable {
        public var dictations: Int
        public var words: Int
        public var audioSeconds: Double
        public var apps: Int
        /// How many of `words` are Chinese and Japanese characters (AD-293).
        public var chineseCharacters = 0
        public var japaneseCharacters = 0
        /// Whether every row in the period has those counts.
        public var hasTypedCharacters = true

        /// Typing speeds behind `minutesSaved`, chosen from published measurements
        /// so the estimate stays modest. Words cover every other language.
        public static let typedWordsPerMinute = 40
        public static let typedChineseCharactersPerMinute = 60
        public static let typedJapaneseCharactersPerMinute = 90

        /// Words per minute of speech.
        public var wordsPerMinute: Int { audioSeconds > 1 ? Int(Double(words) / (audioSeconds / 60)) : 0 }
        /// Estimated time to type the same text minus the time spent speaking. Nil
        /// while older rows wait for `countTypedCharacters`: never a figure that
        /// shrinks once they are counted.
        public var minutesSaved: Int? {
            guard hasTypedCharacters else { return nil }
            let typing = Double(words - chineseCharacters - japaneseCharacters) / Double(Self.typedWordsPerMinute)
                + Double(chineseCharacters) / Double(Self.typedChineseCharactersPerMinute)
                + Double(japaneseCharacters) / Double(Self.typedJapaneseCharactersPerMinute)
            return max(0, Int(typing - audioSeconds / 60))
        }
    }

    /// The totals behind `stats` and `overview`, so both report the same figures.
    private static let totalsColumns = """
        COUNT(*) AS dictations, COALESCE(SUM(wordCount), 0) AS words,
        COALESCE(SUM(chineseCharacters), 0) AS chinese, COALESCE(SUM(japaneseCharacters), 0) AS japanese,
        COUNT(*) - COUNT(chineseCharacters) AS untyped, COALESCE(SUM(audioSeconds), 0) AS seconds,
        COUNT(DISTINCT COALESCE(appBundleId, appName)) AS apps
        """

    private static func totals(_ row: Row, uncountedWords: Int) -> Stats {
        let words: Int = row["words"], untyped: Int = row["untyped"]
        return Stats(dictations: row["dictations"], words: words + uncountedWords, audioSeconds: row["seconds"], apps: row["apps"],
                     chineseCharacters: row["chinese"], japaneseCharacters: row["japanese"], hasTypedCharacters: untyped == 0)
    }

    /// Aggregates over all history, or over the last `days` days, in SQL from
    /// stored word counts. Only rows without a stored count read their text.
    public func stats(days: Int? = nil, now: Date = Date()) throws -> Stats {
        try dbQueue.read { db in
            let since = days.map { now.addingTimeInterval(-Double($0) * 86_400) }
            let filter = since == nil ? "" : "WHERE createdAt >= ?"
            let arguments: StatementArguments = since.map { [$0] } ?? []
            guard let row = try Row.fetchOne(db, sql: """
                SELECT \(Self.totalsColumns) FROM dictation \(filter)
                """, arguments: arguments) else { return Stats(dictations: 0, words: 0, audioSeconds: 0, apps: 0) }
            return Self.totals(row, uncountedWords: try Self.uncountedWords(db, since: since))
        }
    }

    /// Words dictated over all history: the sidebar total after every save.
    public func totalWords() throws -> Int {
        try dbQueue.read { db in
            let stored = try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(wordCount), 0) FROM dictation") ?? 0
            return stored + (try Self.uncountedWords(db, since: nil))
        }
    }

    /// Rows an older app version wrote after migration, before the next backfill.
    private static func uncountedWords(_ db: Database, since: Date?) throws -> Int {
        let texts = try String.fetchAll(db, sql: "SELECT finalText FROM dictation WHERE wordCount IS NULL"
                                            + (since == nil ? "" : " AND createdAt >= ?"),
                                        arguments: since.map { [$0] } ?? [])
        return texts.reduce(0) { $0 + DictationPipeline.approximateWordCount($1) }
    }

    /// Everything the Home page summarises, computed locally from history.
    public struct Overview: Sendable, Equatable {
        /// One dictation, drawn as a bar in the Home waveform.
        public struct Pulse: Sendable, Equatable, Identifiable {
            public var id: Int64
            public var date: Date
            public var words: Int
            public var wordsPerMinute: Int
            public var appName: String?
            public var finalText: String
        }

        public struct AppShare: Sendable, Equatable {
            public var bundleId: String?
            public var name: String
            public var words: Int
        }

        public var stats: Stats
        /// The most recent dictations in the period, oldest first.
        public var pulses: [Pulse]
        /// Apps ranked by words dictated in the period.
        public var topApps: [AppShare]
        /// Consecutive days with a dictation, ending today or yesterday, over all history.
        public var streakDays: Int
        /// Distinct days with a dictation in the period.
        public var activeDays: Int
        /// Words in the period's longest dictation.
        public var longestWords: Int

        public static let empty = Overview(stats: Stats(dictations: 0, words: 0, audioSeconds: 0, apps: 0),
                                           pulses: [], topApps: [], streakDays: 0, activeDays: 0, longestWords: 0)
    }

    /// Aggregates in SQL from stored word counts and selects only the columns
    /// each figure needs: full text is read only for the waveform's latest
    /// pulses and for rows an older version left without a count.
    public func overview(days: Int? = nil, now: Date = Date(), calendar: Calendar = .current, calendarDay: Bool = false,
                         pulseLimit: Int = 48, appLimit: Int = 3) throws -> Overview {
        try dbQueue.read { db in
            let period = Self.period(days: days, now: now, since: calendarDay ? calendar.startOfDay(for: now) : nil)
            let appKey = "COALESCE(appBundleId, appName)"

            // Rows written without a stored count, normally none after the backfill on open.
            let uncounted = try Row.fetchAll(db, sql: """
                SELECT appBundleId, appName, finalText FROM dictation
                WHERE wordCount IS NULL AND \(period.condition)
                """, arguments: period.arguments).map { row -> (key: String?, words: Int) in
                let bundleId: String? = row["appBundleId"]
                let name: String? = row["appName"]
                return (bundleId ?? name, DictationPipeline.approximateWordCount(row["finalText"] ?? ""))
            }

            guard let totals = try Row.fetchOne(db, sql: """
                SELECT \(Self.totalsColumns), COALESCE(MAX(wordCount), 0) AS longest
                FROM dictation WHERE \(period.condition)
                """, arguments: period.arguments) else { return .empty }
            let storedLongest: Int = totals["longest"]
            let stats = Self.totals(totals, uncountedWords: uncounted.reduce(0) { $0 + $1.words })

            // Latest pulses, oldest first. Only these rows read their delivered text.
            let pulses = try Row.fetchAll(db, sql: """
                SELECT id, createdAt, audioSeconds, appName, finalText, wordCount FROM dictation
                WHERE \(period.condition) ORDER BY createdAt DESC, id DESC LIMIT ?
                """, arguments: period.arguments + [max(0, pulseLimit)]).reversed().map { row -> Overview.Pulse in
                let text: String = row["finalText"]
                let words = (row["wordCount"] as Int?) ?? DictationPipeline.approximateWordCount(text)
                let seconds: Double = row["audioSeconds"]
                return Overview.Pulse(id: row["id"], date: row["createdAt"], words: words,
                                      wordsPerMinute: seconds > 1 ? Int(Double(words) / (seconds / 60)) : 0,
                                      appName: row["appName"], finalText: text)
            }

            // One row per app; its identity comes from the app's earliest dictation in the period.
            var shares: [String: Overview.AppShare] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT \(appKey) AS appKey, appBundleId, appName, MIN(createdAt) AS firstAt,
                       COALESCE(SUM(wordCount), 0) AS words
                FROM dictation WHERE \(appKey) IS NOT NULL AND \(period.condition) GROUP BY \(appKey)
                """, arguments: period.arguments) {
                let key: String = row["appKey"]
                shares[key] = .init(bundleId: row["appBundleId"], name: row["appName"] ?? key, words: row["words"])
            }
            for row in uncounted { if let key = row.key { shares[key]?.words += row.words } }
            let topApps = shares.values
                .sorted { $0.words != $1.words ? $0.words > $1.words : $0.name < $1.name }
                .prefix(appLimit)

            let periodDates = try Date.fetchAll(db, sql: "SELECT createdAt FROM dictation WHERE \(period.condition)",
                                                arguments: period.arguments)
            let allDates = try Date.fetchAll(db, sql: "SELECT createdAt FROM dictation")
            return Overview(stats: stats, pulses: pulses, topApps: Array(topApps),
                            streakDays: Self.streak(allDates, now: now, calendar: calendar),
                            activeDays: Set(periodDates.map { calendar.startOfDay(for: $0) }).count,
                            longestWords: max(storedLongest, uncounted.map(\.words).max() ?? 0))
        }
    }

    /// The overview's period as one SQL condition: the last `days` days, or
    /// from `since` (the start of today) up to `now`.
    static func period(days: Int?, now: Date, since: Date?) -> (condition: String, arguments: StatementArguments) {
        if let since { return ("createdAt >= ? AND createdAt <= ?", [since, now]) }
        if let days { return ("createdAt >= ?", [now.addingTimeInterval(-Double(days) * 86_400)]) }
        return ("1", [])
    }

    /// A streak survives until the end of the day after the last dictation.
    static func streak(_ dates: [Date], now: Date, calendar: Calendar) -> Int {
        let days = Set(dates.map { calendar.startOfDay(for: $0) })
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day), days.contains(yesterday) else { return 0 }
            day = yesterday
        }
        var count = 0
        while days.contains(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }
}

/// AD-104 counts for Settings; `scripts/speed-metrics.py` reports more.
public struct SpeedStatistics: Sendable, Equatable {
    /// Dictations whose words were checked for flags.
    public var checked = 0
    public var flagged = 0
    /// Dictations with a flag that holds a send.
    public var holding = 0
    public var sendRequested = 0
    public var sent = 0
    public init() {}
}
