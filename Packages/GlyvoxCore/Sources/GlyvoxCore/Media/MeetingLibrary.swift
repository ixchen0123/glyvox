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
    public var title: String {
        if let title = documents.first?.title, !Self.isGeneratedTitle(title) { return title }
        return asset?.title ?? Self.defaultTitle(for: asset?.source)
    }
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
            try dbQueue.write { db in
                guard var asset = try RecordingAsset.fetchOne(db, key: id) else { throw MediaError.unavailable }
                let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                asset.title = title.isEmpty ? nil : title
                try asset.update(db, columns: ["title"])
                return asset
            }
        }
    }

    /// Filtering occurs before pagination; all versions of each matched recording stay reachable.
    public func meetings(limit: Int = 100, offset: Int = 0, query: String = "") throws -> [MeetingLibraryEntry] {
        try audioLock.withLock {
            try dbQueue.read { db in
                let pattern = "%\(query.trimmingCharacters(in: .whitespacesAndNewlines))%"
                let rows = try Row.fetchAll(db, sql: """
                    SELECT a.id, a.createdAt, 0 AS orphan FROM recordingAsset a
                    WHERE a.source != 'dictation' AND (a.id LIKE ? OR a.source LIKE ? OR a.title LIKE ? OR EXISTS
                        (SELECT 1 FROM mediaDocument m WHERE m.recordingID = a.id AND (m.title LIKE ? OR m.text LIKE ?)))
                    UNION ALL
                    SELECT m.id, m.createdAt, 1 AS orphan FROM mediaDocument m
                    WHERE m.recordingID IS NULL AND (m.title LIKE ? OR m.text LIKE ?)
                    ORDER BY createdAt DESC, id DESC LIMIT ? OFFSET ?
                    """, arguments: [pattern, pattern, pattern, pattern, pattern, pattern, pattern, max(1, min(limit, 500)), max(0, offset)])
                return try rows.map { row in
                    let id: String = row["id"]
                    let orphan: Bool = row["orphan"]
                    let asset = orphan ? nil : try RecordingAsset.fetchOne(db, key: id)
                    let documents = try Row.fetchAll(db, sql: orphan
                        ? "SELECT payload, recordingID FROM mediaDocument WHERE id = ?"
                        : "SELECT payload, recordingID FROM mediaDocument WHERE recordingID = ? ORDER BY createdAt DESC, id DESC",
                        arguments: [id]).map(Self.decodeDocument)
                    return MeetingLibraryEntry(id: (orphan ? "document:" : "recording:") + id, createdAt: row["createdAt"],
                        asset: asset, audioAvailable: try asset.map { try existingAudioURL(named: $0.filename) != nil } ?? false,
                        documents: documents)
                }
            }
        }
    }
}
