import Foundation
import GRDB
import AVFoundation
import OSLog

extension HistoryStore {
    public func createDocument(asset: RecordingAsset, title: String, configuration: MediaConfiguration, createdAt: Date = Date(),
                               missing: [TranscriptGap]? = nil) throws -> TranscriptDocument {
        try dbQueue.write { db in
            guard try RecordingAsset.fetchOne(db, key: asset.id) != nil else { throw MediaError.unavailable }
            var document = TranscriptDocument(recordingID: asset.id, title: title, configuration: configuration, createdAt: createdAt)
            if let missing, !missing.isEmpty { document.gaps = missing; document.missingFromFile = missing }
            try db.execute(sql: "INSERT INTO mediaDocument (id, createdAt, recordingID, title, text, revision, payload) VALUES (?, ?, ?, ?, ?, ?, ?)",
                           arguments: [document.id, document.createdAt, asset.id, title, "", 0, try JSONEncoder().encode(document)])
            return document
        }
    }

    /// Optimistic revision check prevents late callbacks from recreating removed/edited documents.
    @discardableResult public func updateDocument(_ document: TranscriptDocument) throws -> TranscriptDocument {
        try dbQueue.write { db in try Self.updateDocument(document, in: db) }
    }

    static func updateDocument(_ document: TranscriptDocument, in db: Database) throws -> TranscriptDocument {
        var next = document
        next.revision += 1
        try db.execute(sql: "UPDATE mediaDocument SET title = ?, text = ?, payload = ?, revision = ? WHERE id = ? AND revision = ?",
                       arguments: [next.title, next.text, try JSONEncoder().encode(next), next.revision, next.id, document.revision])
        guard db.changesCount == 1 else { throw MediaError.conflict }
        return next
    }

    public func document(id: String) throws -> TranscriptDocument? {
        try dbQueue.read { db in try Row.fetchOne(db, sql: "SELECT payload, recordingID FROM mediaDocument WHERE id = ?", arguments: [id]).map(Self.decodeDocument) }
    }
    public func document(recordingID: String) throws -> TranscriptDocument? {
        try dbQueue.read { db in try Row.fetchOne(db, sql: "SELECT payload, recordingID FROM mediaDocument WHERE recordingID = ? ORDER BY createdAt DESC LIMIT 1", arguments: [recordingID]).map(Self.decodeDocument) }
    }
    /// Leaves out transcripts this version cannot read, so a page can be shorter than `limit`.
    public func documents(limit: Int = 200, offset: Int = 0, query: String = "") throws -> [TranscriptDocument] {
        try documentPage(limit: limit, offset: offset, query: query).documents
    }
    /// The same page with the number of transcripts it leaves out because this version cannot read them.
    public func documentPage(limit: Int = 200, offset: Int = 0, query: String = "") throws -> (documents: [TranscriptDocument], unreadable: Int) {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT payload, recordingID FROM mediaDocument WHERE textMatches(title, ?) OR textMatches(text, ?) ORDER BY createdAt DESC, id DESC LIMIT ? OFFSET ?",
                             arguments: [query, query, limit, offset])
            let documents = rows.compactMap(Self.readableDocument)
            return (documents, rows.count - documents.count)
        }
    }
    static func decodeDocument(_ row: Row) throws -> TranscriptDocument {
        var document = try JSONDecoder().decode(TranscriptDocument.self, from: row["payload"] as Data)
        document.recordingID = row["recordingID"] // Foreign-key deletion is authoritative, not the JSON snapshot.
        return document
    }
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "documents")
    /// Nil for a transcript this version cannot read. Its row stays as it is, and it never hides
    /// the readable ones (AD-319).
    static func readableDocument(_ row: Row) -> TranscriptDocument? {
        do { return try decodeDocument(row) } catch {
            log.error("a saved transcript could not be read: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }
    /// Transcripts whose provider may still hold audio, found without decoding them, so one
    /// this version cannot read is not passed over. An encoded nil leaves no key behind.
    func remoteDocumentIDs() throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM mediaDocument
                WHERE instr(payload, CAST('"remoteFileID"' AS BLOB)) > 0 OR instr(payload, CAST('"remoteJobID"' AS BLOB)) > 0
                ORDER BY createdAt DESC, id DESC
                """)
        }
    }
    /// The same question to the file itself, for a database that cannot be opened or read (AD-331).
    /// Deleted transcripts are overwritten, so their IDs are not found again. True when the file
    /// cannot be read either.
    public static func mayNameRemoteCopies(in directory: URL) -> Bool {
        let file = directory.appendingPathComponent("history.sqlite")
        guard !UnreadableFile.isMissing(file) else { return false }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return true }
        return remoteKeys.contains { data.range(of: Data("\"\($0.name)\"".utf8)) != nil }
    }
    /// Reading the database again gives the same error, unlike a full disk or a busy file.
    static func isDamage(_ error: any Error) -> Bool {
        [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains((error as? DatabaseError)?.resultCode)
    }
    /// What a provider may still hold of a transcript this version cannot read.
    struct UnreadableRemote: Sendable {
        /// Carries the IDs and the provider, enough to delete its copy; nil when there are none.
        var held: TranscriptDocument?
        /// IDs are named that this version cannot use, so a copy may stay behind.
        var mayRemain = false
    }
    /// Nil for a transcript that can be read or is gone. Reads the IDs alone, since a newer
    /// version usually changes something else.
    func unreadableRemote(documentID: String) throws -> UnreadableRemote? {
        guard let payload = try payload(documentID: documentID),
              (try? JSONDecoder().decode(TranscriptDocument.self, from: payload)) == nil else { return nil }
        guard Self.remoteKeys.contains(where: { payload.range(of: Data("\"\($0.name)\"".utf8)) != nil }) else { return .init() }
        guard case .object(let values)? = try? JSONDecoder().decode(RawJSON.self, from: payload),
              Self.remoteKeys.contains(where: { values[$0.name] != nil }) else { return .init(mayRemain: true) }
        // Asking the wrong provider would report the copy as gone.
        if case .object(let configuration)? = values["configuration"], let engine = configuration["engine"],
           engine != .string(MediaConfiguration.Engine.soniox.rawValue) { return .init(mayRemain: true) }
        var held = TranscriptDocument(recordingID: "", title: "", configuration: .init(engine: .soniox)), remote = UnreadableRemote()
        for key in Self.remoteKeys {
            switch values[key.name] {
            case nil, .null?: continue
            case .string(let id)? where SonioxMediaTranscriber.isRemoteID(id):
                held[keyPath: key.path] = id
                remote.held = held
            default: remote.mayRemain = true
            }
        }
        return remote
    }
    /// Takes out the IDs of a deleted copy and leaves everything else as another version wrote it.
    func clearRemoteIDs(_ held: TranscriptDocument, unreadableID: String) throws {
        guard let payload = try payload(documentID: unreadableID),
              case .object(var values)? = try? JSONDecoder().decode(RawJSON.self, from: payload) else { return }
        for key in Self.remoteKeys where held[keyPath: key.path] != nil { values[key.name] = nil }
        let cleared = try JSONEncoder().encode(RawJSON.object(values))
        try dbQueue.write {
            try $0.execute(sql: "UPDATE mediaDocument SET payload = ? WHERE id = ? AND payload = ?", arguments: [cleared, unreadableID, payload])
        }
    }
    private func payload(documentID: String) throws -> Data? {
        try dbQueue.read { try Data.fetchOne($0, sql: "SELECT payload FROM mediaDocument WHERE id = ?", arguments: [documentID]) }
    }
    private static var remoteKeys: [(name: String, path: WritableKeyPath<TranscriptDocument, String?>)] {
        [("remoteFileID", \.remoteFileID), ("remoteJobID", \.remoteJobID)]
    }
    public func deleteDocument(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM mediaDocument WHERE id = ?", arguments: [id])
            forgetUnfinishedSummary(of: id)
        }
    }

    /// Adopts a completed, normalized WAV under the SQL writer lease. The importer owns its staging file.
    public func importRecording(from wav: URL, source: RecordingAsset.Source = .imported,
                                recordingID: String? = nil, captureIssue: String? = nil, createdAt: Date = Date()) throws -> RecordingAsset {
        try audioLock.withLock {
            let info = try FileManager.default.attributesOfItem(atPath: wav.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                  (info[.referenceCount] as? NSNumber)?.intValue == 1 else { throw MediaError.invalidAudio }
            let file = try AVAudioFile(forReading: wav)
            guard file.processingFormat.sampleRate == 16_000, (file.processingFormat.channelCount == 1 || (source == .meeting && file.processingFormat.channelCount == 2)), file.length > 0 else { throw MediaError.invalidAudio }
            let duration = Double(file.length) / 16_000
            guard duration <= MediaConfiguration.maximumDuration else { throw MediaError.tooLong }
            guard let directory = try checkedAudioDirectory(create: true) else { throw MediaError.unavailable }
            let id = recordingID ?? UUID().uuidString
            guard UUID(uuidString: id) != nil else { throw MediaError.invalidAudio }
            let destination = directory.appendingPathComponent(id + ".wav")
            // A file nothing names is this recording's own copy from a save that was interrupted.
            guard try dbQueue.read({ try RecordingAsset.filter(Column("filename") == destination.lastPathComponent).fetchCount($0) }) == 0
            else { throw MeetingError.storage }
            let pending = directory.appendingPathComponent(id + ".pending")
            var isPublished = false
            do {
                let saved = try dbQueue.write { db in
                    try? FileManager.default.removeItem(at: pending)
                    try FileManager.default.copyItem(at: wav, to: pending)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pending.path)
                    let handle = try FileHandle(forWritingTo: pending)
                    try handle.synchronize(); try handle.close()
                    try publishAudio(pending, as: destination)
                    isPublished = true
                    let asset = RecordingAsset(filename: destination.lastPathComponent, createdAt: createdAt, duration: duration, source: source, captureIssue: captureIssue)
                    try asset.insert(db)
                    return asset
                }
                Self.clearUnsavedMark(at: destination)
                return saved
            } catch {
                try? FileManager.default.removeItem(at: pending)
                if isPublished { try? FileManager.default.removeItem(at: destination) }
                throw error
            }
        }
    }
}

public struct HistoryItem: Sendable {
    public let dictation: DictationRecord?
    public let document: TranscriptDocument?
    public let asset: RecordingAsset?
}

extension HistoryStore {
    /// A single SQL order/cursor across both kinds. Documents never masquerade as dictations.
    public func historyItems(limit: Int = 200, offset: Int = 0, query: String = "") throws -> [HistoryItem] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT 'dictation' AS kind, CAST(id AS TEXT) AS itemID, createdAt FROM dictation
                WHERE textMatches(rawTranscript, ?) OR textMatches(finalText, ?) OR textMatches(appName, ?)
                UNION ALL
                SELECT 'document' AS kind, id AS itemID, createdAt FROM mediaDocument
                WHERE textMatches(title, ?) OR textMatches(text, ?)
                ORDER BY createdAt DESC, itemID DESC LIMIT ? OFFSET ?
                """, arguments: [query, query, query, query, query, limit, offset])
            return try rows.map { row in
                let id: String = row["itemID"]
                let record = row["kind"] as String == "dictation" ? try DictationRecord.fetchOne(db, key: Int64(id)) : nil
                let document = row["kind"] as String == "document" ? try Row.fetchOne(db, sql: "SELECT payload, recordingID FROM mediaDocument WHERE id = ?", arguments: [id]).flatMap(Self.readableDocument) : nil
                let assetID = record?.recordingID ?? document?.recordingID
                let asset = try assetID.flatMap { try RecordingAsset.fetchOne(db, key: $0) }
                let available = try asset.flatMap { try existingAudioURL(named: $0.filename) == nil ? nil : $0 }
                return HistoryItem(dictation: record, document: document, asset: available)
            }
        }
    }
}
