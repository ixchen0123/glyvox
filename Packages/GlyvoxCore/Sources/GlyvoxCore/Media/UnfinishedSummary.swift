import CryptoKit
import Foundation

/// The sections of a summary that ended before its last one (AD-414), so that asking for the same
/// summary again only sends the rest. It stays in memory, one at a time, and is never written to disk.
struct UnfinishedSummary: Sendable {
    /// Everything the finished sections depend on. Any difference starts the summary over.
    struct Key: Sendable, Equatable {
        let documentID: String
        let template: MeetingSummaryTemplate
        let configuration: LLMConfig
        /// The exact rules and text of every request, as a digest.
        let prompts: Data

        init(documentID: String, template: MeetingSummaryTemplate, configuration: LLMConfig, requests: [RefineRequest]) {
            self.documentID = documentID
            self.template = template
            // Waiting longer after a timeout asks for nothing else.
            var configuration = configuration
            configuration.timeoutSeconds = 0
            self.configuration = configuration
            var hash = SHA256()
            for text in requests.flatMap({ [PromptBuilder.systemPrompt(for: $0), PromptBuilder.userMessage(for: $0)] }) {
                let bytes = Data(text.utf8)
                // The length first, so that no text can end inside another.
                withUnsafeBytes(of: bytes.count) { hash.update(bufferPointer: $0) }
                hash.update(data: bytes)
            }
            prompts = Data(hash.finalize())
        }
    }

    let key: Key
    /// What the model wrote, after its checks and before the Chinese script is applied.
    var parts: [String] = []
    var pending: [RefineRequest]
    /// A passage was left out because the model would not work with it, and the summary says so.
    var leavesOutPassages = false

    /// Dividing a section adds one, so this can fall.
    var progress: Double { Double(parts.count) / Double(max(1, parts.count + pending.count)) }
}

extension HistoryStore {
    /// The finished sections of this very summary. Those of the same transcript for another one are
    /// of no more use and go away.
    func unfinishedSummary(for key: UnfinishedSummary.Key) -> UnfinishedSummary? {
        unfinishedSummary.withLock { kept in
            if kept?.key == key { return kept }
            if kept?.key.documentID == key.documentID { kept = nil }
            return nil
        }
    }

    /// Replaces the one before. The database's own order of work decides between this and a deletion,
    /// so nothing of a deleted transcript stays.
    func keep(_ summary: UnfinishedSummary) throws {
        guard !summary.parts.isEmpty else { return }
        try dbQueue.read { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM mediaDocument WHERE id = ?)",
                                    arguments: [summary.key.documentID]) == true else { return }
            unfinishedSummary.withLock { $0 = summary }
        }
    }

    /// Without an ID, whichever there is.
    func forgetUnfinishedSummary(of documentID: String? = nil) {
        unfinishedSummary.withLock { if documentID == nil || $0?.key.documentID == documentID { $0 = nil } }
    }
}
