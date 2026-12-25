#if DEBUG
import GlyvoxCore
import SQLite3
import Foundation

@MainActor enum MediaPreview {
    static var document: TranscriptDocument {
        var value = TranscriptDocument(recordingID: "fixture", title: "Product planning · Wednesday", configuration: .init())
        value.words = [
            .init(start: 0.5, end: 4.2, text: "Let's review the two priorities for the next release. ", speaker: "1"),
            .init(start: 4.5, end: 9.8, text: "先完成錄音保存，再加入分人逐字稿。我們也要保留原始文字。", speaker: "2"),
            .init(start: 10.2, end: 14.6, text: "Agreed. The transcript should remain available even when speaker detection fails.", speaker: "1"),
            .init(start: 14.7, end: 18.5, text: "Yes, and retries should resume from the last saved stage.", speaker: "2", overlapping: true)
        ]
        value.speakerNames = ["1": "Alex", "2": "Jamie"]
        value.summary = "- Alex: keep the original text when speaker detection fails.\n- Jamie: make retries resume from the last saved stage."
        value.summaryTemplate = .actionItems
        value.transcriptionComplete = true; value.diarizationComplete = true; value.stage = .completed
        if RenderMode.value("MEDIA_MISSING") == "1" {
            // Transcription succeeded, but the source was removed before diarization.
            value.stage = .failed
            value.diarizationComplete = false
            value.summary = nil
            value.summaryTemplate = nil
            value.speakerNames = [:]
            for index in value.words.indices {
                value.words[index].speaker = nil
                value.words[index].overlapping = false
            }
        }
        if RenderMode.value("MEDIA_GAP") == "1" {
            // Five seconds the model could not finish, between two speakers.
            for index in value.words.indices.suffix(2) { value.words[index].start += 5; value.words[index].end += 5 }
            value.gaps = [.init(start: 9.8, end: 15.2)]
        }
        value.rebuildTurns()
        return value
    }
    static func seedQuiet(_ history: HistoryStore, in container: AppContainer) throws -> TranscriptDocument {
        var configuration = MediaConfiguration(identifySpeakers: false)
        configuration.dictation = container.pipeline.mediaDictation(refine: false).selection
        let asset = try history.saveRecording(samples: Array(repeating: 0.0007, count: 32_000), source: .imported)
        var saved = try history.createDocument(asset: asset, title: "Quiet meeting", configuration: configuration)
        saved.stage = .completed
        saved.transcriptionComplete = true
        saved.diarizationComplete = true
        return try history.updateDocument(saved)
    }
    static func seed(_ history: HistoryStore) throws {
        let asset = try history.saveRecording(samples: Array(repeating: 0, count: 20 * 16_000), source: .imported)
        var saved = try history.createDocument(asset: asset, title: document.title, configuration: document.configuration)
        saved.words = document.words; saved.turns = document.turns; saved.gaps = document.gaps; saved.speakerNames = document.speakerNames
        saved.stage = .completed; saved.transcriptionComplete = true; saved.diarizationComplete = true
        _ = try history.updateDocument(saved)
        // Names only, as the editor's Recent menu offers them.
        try history.rememberSpeakerNames(["Morgan Lee", "林語晴", "Jamie", "Alex"])
    }
    /// `GLYVOX_RENDER_UNSAVED=1`: a transcript with changes that are not saved, one of which was
    /// also made elsewhere (AD-363).
    static func leaveUnsaved(_ history: HistoryStore, in container: AppContainer) throws -> TranscriptDocument? {
        guard var saved = try history.documents(limit: 10).first(where: { $0.turns.count > 1 }) else { return nil }
        container.navigation.drafts.changeTranscript(saved) { document, _ in
            document.title = "Product planning"
            document.turns[0].editedText = "Let’s review the two priorities first."
        }
        saved.turns[0].editedText = "Let’s review both priorities for the next release."
        return try history.updateDocument(saved)
    }
    /// `GLYVOX_RENDER_UNREADABLE=1`: two transcripts another version wrote, one without its audio.
    static func seedUnreadable(_ history: HistoryStore, in directory: URL) throws {
        for (title, keepsAudio) in [("Interview", true), ("Budget review", false)] {
            let asset = try history.saveRecording(samples: Array(repeating: 0, count: 8 * 16_000), source: .meeting)
            let document = try history.createDocument(asset: asset, title: title, configuration: .init())
            var database: OpaquePointer?
            defer { sqlite3_close(database) }
            guard sqlite3_open(directory.appendingPathComponent("history.sqlite").path, &database) == SQLITE_OK,
                  sqlite3_exec(database, "UPDATE mediaDocument SET payload = CAST('{}' AS BLOB) WHERE id = '\(document.id)'", nil, nil, nil) == SQLITE_OK
            else { throw MediaError.unavailable }
            if !keepsAudio { try history.deleteRecording(id: asset.id) }
        }
    }
    static func seedMeetings(_ history: HistoryStore) throws {
        let now = Date()
        let latest = try history.saveRecording(samples: Array(repeating: 0, count: 32_000), source: .meeting, createdAt: now)
        _ = latest
        let older = try history.saveRecording(samples: Array(repeating: 0, count: 20 * 16_000), source: .meeting,
                                             createdAt: now.addingTimeInterval(-86_400))
        for title in ["Planning review · Original", "Planning review"] {
            var saved = try history.createDocument(asset: older, title: title, configuration: .init(language: "en", localModel: .qwenSmall))
            saved.words = document.words; saved.turns = document.turns; saved.gaps = document.gaps; saved.speakerNames = document.speakerNames
            saved.stage = .completed; saved.transcriptionComplete = true; saved.diarizationComplete = true
            _ = try history.updateDocument(saved)
        }
        _ = try history.saveRecording(samples: Array(repeating: 0, count: 4 * 16_000), source: .meeting,
                                      createdAt: now.addingTimeInterval(-2 * 86_400))
    }
}
#endif
