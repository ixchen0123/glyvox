import Foundation
import GRDB

/// One durable recording with every transcript version, or a transcript whose
/// audio was removed. Audio-only meetings remain visible after relaunch.
public struct MeetingLibraryEntry: Identifiable, Sendable {
    public let id: String
    public let createdAt: Date
    public let asset: RecordingAsset?
    public let audioAvailable: Bool
    public let documents: [TranscriptDocument]
    /// Versions this version of Glyvox cannot read. They stay saved.
    public let unreadableDocumentIDs: [String]
    /// The recording's ID, or the transcript's once its audio is gone.
    public let recordID: String
    /// The newest version's, readable or not.
    let documentTitle: String?
    /// As saved, and as commands report it. People read `shownTitle`.
    public var title: String {
        if let title = documentTitle, !Self.isGeneratedTitle(title) { return title }
        return asset?.title ?? Self.defaultTitle(for: asset?.source)
    }
    /// The title in the interface language when nobody named the recording (AD-380).
    public var shownTitle: String { RecordingTitle.localized.text(title, asset: asset) }
    /// A new transcript starts with the library's name; the card shows its date separately.
    public static func defaultTitle(for source: RecordingAsset.Source?) -> String {
        source == .imported ? "Imported Recording" : "Recording"
    }
    /// Earlier builds named transcripts "Recording · <date>", repeating the card's date.
    static func isGeneratedTitle(_ title: String) -> Bool { title.hasPrefix("Recording · ") }
}

extension HistoryStore {
    /// Names a saved recording before, or without, transcribing it.
    @discardableResult
    public func renameRecording(id: String, title: String) throws -> RecordingAsset {
        try audioLock.withLock {
            try dbQueue.write { db in try Self.renameRecording(id: id, title: title, in: db) }
        }
    }

    private static func renameRecording(id: String, title: String, in db: Database) throws -> RecordingAsset {
        guard var asset = try RecordingAsset.fetchOne(db, key: id) else { throw MediaError.unavailable }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        asset.title = title.isEmpty ? nil : title
        try asset.update(db, columns: ["title"])
        return asset
    }

    /// Gives a recording and these versions of its transcript one title, or changes none of them:
    /// a version saved meanwhile is a conflict (AD-359).
    public func renameTranscript(_ documents: [TranscriptDocument], recordingID: String?, title: String) throws {
        try audioLock.withLock {
            try dbQueue.write { db in
                for var document in documents where document.title != title {
                    document.title = title
                    _ = try Self.updateDocument(document, in: db)
                }
                if let recordingID { _ = try Self.renameRecording(id: recordingID, title: title, in: db) }
            }
        }
    }

    /// Filtering occurs before pagination; all versions of each matched recording stay reachable.
    /// An unnamed recording is found by the name it is shown with.
    public func meetings(limit: Int = 100, offset: Int = 0, query: String = "", titles: RecordingTitle = .localized) throws -> [MeetingLibraryEntry] {
        try audioLock.withLock {
            try dbQueue.read { db in
                let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let pattern = "%\(query)%"
                let unnamed = titles.savedTitles(matching: query)
                let isUnnamed = unnamed.isEmpty ? "" : """
                     OR id IN (SELECT id FROM (\(Self.librarySQL)) WHERE title IN (\(unnamed.map { _ in "?" }.joined(separator: ", "))))
                    """
                let words = StatementArguments([pattern, pattern, pattern, pattern, pattern])
                let arguments = words + StatementArguments(unnamed) + StatementArguments([pattern, pattern]) + StatementArguments(unnamed)
                let rows = try Row.fetchAll(db, sql: """
                    SELECT a.id, a.createdAt, 0 AS orphan FROM recordingAsset a
                    WHERE a.source != 'dictation' AND (a.id LIKE ? OR a.source LIKE ? OR a.title LIKE ? OR EXISTS
                        (SELECT 1 FROM mediaDocument m WHERE m.recordingID = a.id AND (m.title LIKE ? OR m.text LIKE ?))\(isUnnamed))
                    UNION ALL
                    SELECT m.id, m.createdAt, 1 AS orphan FROM mediaDocument m
                    WHERE m.recordingID IS NULL AND (m.title LIKE ? OR m.text LIKE ?\(isUnnamed))
                    ORDER BY createdAt DESC, id DESC LIMIT ? OFFSET ?
                    """, arguments: arguments + StatementArguments([max(1, min(limit, 500)), max(0, offset)]))
                return try rows.map { try libraryEntry($0, in: db) }
            }
        }
    }

    private func libraryEntry(_ row: Row, in db: Database) throws -> MeetingLibraryEntry {
        let id: String = row["id"]
        let orphan: Bool = row["orphan"]
        let asset = orphan ? nil : try RecordingAsset.fetchOne(db, key: id)
        let versions = try Row.fetchAll(db, sql: orphan
            ? "SELECT id, title, payload, recordingID FROM mediaDocument WHERE id = ?"
            : "SELECT id, title, payload, recordingID FROM mediaDocument WHERE recordingID = ? ORDER BY createdAt DESC, id DESC",
            arguments: [id])
        var documents: [TranscriptDocument] = [], unreadable: [String] = []
        for version in versions {
            if let document = Self.readableDocument(version) { documents.append(document) } else { unreadable.append(version["id"]) }
        }
        return MeetingLibraryEntry(id: (orphan ? "document:" : "recording:") + id, createdAt: row["createdAt"],
            asset: asset, audioAvailable: try asset.map { try existingAudioURL(named: $0.filename) != nil } ?? false,
            documents: documents, unreadableDocumentIDs: unreadable, recordID: id, documentTitle: versions.first.map { $0["title"] as String })
    }

    /// Every library entry with the title `MeetingLibraryEntry.title` shows, read
    /// without decoding a transcript.
    private static let librarySQL = """
        SELECT a.id AS id, a.createdAt AS createdAt, 0 AS orphan, COALESCE(
            (SELECT CASE WHEN m.title LIKE 'Recording · %' THEN NULL ELSE m.title END FROM mediaDocument m
             WHERE m.recordingID = a.id ORDER BY m.createdAt DESC, m.id DESC LIMIT 1),
            a.title, CASE a.source WHEN 'imported' THEN 'Imported Recording' ELSE 'Recording' END) AS title
        FROM recordingAsset a WHERE a.source != 'dictation'
        UNION ALL
        SELECT m.id, m.createdAt, 1, CASE WHEN m.title LIKE 'Recording · %' THEN 'Recording' ELSE m.title END
        FROM mediaDocument m WHERE m.recordingID IS NULL
        """

    /// One page of Transcribe's library, newest first, by title only.
    public func transcripts(titled title: String? = nil, limit: Int = 50, offset: Int = 0) throws -> TranscriptLibraryPage {
        try audioLock.withLock {
            try dbQueue.read { db in
                let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let pattern = "%" + Self.escaped(title) + "%"
                let filter = " FROM (\(Self.librarySQL)) WHERE title LIKE ? ESCAPE '\\'"
                let total = try Int.fetchOne(db, sql: "SELECT COUNT(*)" + filter, arguments: [pattern]) ?? 0
                let rows = try Row.fetchAll(db, sql: "SELECT *" + filter + " ORDER BY createdAt DESC, id DESC LIMIT ? OFFSET ?",
                                            arguments: [pattern, max(0, limit), max(0, offset)])
                return TranscriptLibraryPage(total: total, entries: try rows.map { try libraryEntry($0, in: db) })
            }
        }
    }

    /// Every title, to find one by name without reading its transcripts.
    public func transcriptReferences() throws -> [TranscriptReference] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: Self.librarySQL + " ORDER BY createdAt DESC, id DESC").map {
                TranscriptReference(id: $0["id"], title: $0["title"], createdAt: $0["createdAt"])
            }
        }
    }

    /// The entry with this recording ID or transcript version ID.
    public func transcript(id: String) throws -> MeetingLibraryEntry? {
        try audioLock.withLock {
            try dbQueue.read { db in
                let recording = try String.fetchOne(db, sql: "SELECT recordingID FROM mediaDocument WHERE id = ?", arguments: [id]) ?? id
                return try Row.fetchOne(db, sql: "SELECT * FROM (\(Self.librarySQL)) WHERE id = ?", arguments: [recording])
                    .map { try libraryEntry($0, in: db) }
            }
        }
    }
}

public struct TranscriptLibraryPage: Sendable {
    public let total: Int
    public let entries: [MeetingLibraryEntry]
}

public struct TranscriptReference: Sendable, Equatable {
    public let id: String
    public let title: String
    public let createdAt: Date
}
