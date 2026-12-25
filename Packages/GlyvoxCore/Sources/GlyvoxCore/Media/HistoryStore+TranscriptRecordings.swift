import Darwin
import Foundation
import GRDB

/// Recordings no transcript and no dictation uses, such as those left by transcripts deleted
/// before their recordings went with them (AD-320).
public struct UnusedRecordings: Sendable, Equatable {
    public let ids: [String]
    public let bytes: Int64

    public init(ids: [String] = [], bytes: Int64 = 0) {
        self.ids = ids
        self.bytes = bytes
    }
}

/// Deleting a transcript together with its recording, as the iPhone app does. On the Mac the
/// recording stays listed in Transcribe, so `deleteDocument` leaves it alone.
extension HistoryStore {
    private static let isUsed = """
        (EXISTS (SELECT 1 FROM mediaDocument m WHERE m.recordingID = a.id)
        OR EXISTS (SELECT 1 FROM dictation d WHERE d.recordingID = a.id))
        """

    /// Whether another transcript or a dictation uses the recording of this transcript too.
    public func sharesRecording(documentID: String) throws -> Bool {
        try dbQueue.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM mediaDocument o WHERE o.recordingID = m.recordingID AND o.id <> m.id)
                    OR EXISTS (SELECT 1 FROM dictation d WHERE d.recordingID = m.recordingID)
                FROM mediaDocument m WHERE m.id = ?
                """, arguments: [documentID]) ?? false
        }
    }

    /// Deletes a transcript and its recording, unless something else uses the recording.
    /// When either cannot be deleted, both stay.
    public func deleteDocumentAndRecording(id: String) throws {
        try deleteRecordingIfUnused { db in
            let recording = try String.fetchOne(db, sql: "SELECT recordingID FROM mediaDocument WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM mediaDocument WHERE id = ?", arguments: [id])
            forgetUnfinishedSummary(of: id)
            return recording
        }
    }

    /// The caller names recordings that wait to be listed, which nothing uses yet either.
    public func unusedRecordings(excluding waiting: Set<String> = []) throws -> UnusedRecordings {
        try audioLock.withLock {
            try dbQueue.read { db in
                var ids: [String] = [], bytes: Int64 = 0
                for asset in try RecordingAsset.fetchAll(db, sql: "SELECT a.* FROM recordingAsset a WHERE NOT \(Self.isUsed)") {
                    guard !waiting.contains(asset.id), let url = try existingAudioURL(named: asset.filename) else { continue }
                    ids.append(asset.id)
                    bytes += Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                }
                return UnusedRecordings(ids: ids, bytes: bytes)
            }
        }
    }

    /// Deletes those of the given recordings that nothing uses by now. One that cannot be deleted
    /// stays complete and does not keep the others; the first reason is thrown at the end.
    public func deleteUnusedRecordings(_ ids: [String]) throws {
        var failure: (any Error)?
        for id in ids {
            do { try deleteRecordingIfUnused { _ in id } } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    /// `change` runs in the same transaction and names the recording. Its file is renamed first, which
    /// can be undone, and removed once the database has saved the deletion. `pruneAudio` removes a
    /// `.pending` file that is left, as it does after an interrupted save.
    private func deleteRecordingIfUnused(_ change: (Database) throws -> String?) throws {
        try audioLock.withLock {
            var moved: (from: String, to: String)?
            do {
                try dbQueue.write { db in
                    guard let id = try change(db),
                          let asset = try RecordingAsset.fetchOne(db, sql: "SELECT a.* FROM recordingAsset a WHERE a.id = ? AND NOT \(Self.isUsed)",
                                                                  arguments: [id]) else { return }
                    _ = try RecordingAsset.deleteOne(db, key: id)
                    // Only names this store writes, so nothing outside its folder can be meant.
                    guard UUID(uuidString: id) != nil, asset.filename == id + ".wav", let directory = try checkedAudioDirectory() else { return }
                    let file = directory.appendingPathComponent(asset.filename).path
                    let aside = directory.appendingPathComponent(id + ".pending").path
                    if rename(file, aside) == 0 { moved = (file, aside) } else if errno != ENOENT {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
            } catch {
                if let moved { rename(moved.to, moved.from) }
                throw error
            }
            if let moved { unlink(moved.to) }
        }
    }
}

extension MeetingAudioStore {
    /// Removes what is left of a recording's draft. The app saves a draft that it finds at launch, so
    /// one that outlived its saved recording would bring a deleted recording back.
    public static func removeDraft(id: String, in directory: URL) throws {
        guard UUID(uuidString: id) != nil else { return }
        let root = directory.appendingPathComponent("MeetingStaging"), folder = root.appendingPathComponent(id)
        guard !UnreadableFile.isMissing(folder) else { return }
        try ensureDirectory(root)
        try ensureDirectory(folder)
        try FileManager.default.removeItem(at: folder)
    }
}
