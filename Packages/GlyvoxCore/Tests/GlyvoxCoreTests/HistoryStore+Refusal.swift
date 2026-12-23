#if os(macOS)
import GRDB
@testable import GlyvoxCore

extension HistoryStore {
    /// Makes every new dictation row fail, as a full disk would, without touching the audio folder.
    func refuseDictations(_ refuse: Bool) throws {
        try dbQueue.write { db in
            try db.execute(sql: refuse
                ? "CREATE TRIGGER refuseDictations BEFORE INSERT ON dictation BEGIN SELECT RAISE(ABORT, 'refused by the test'); END"
                : "DROP TRIGGER refuseDictations")
        }
    }
}
#endif
