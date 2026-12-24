import XCTest
@testable import GlyvoxCore

@MainActor
final class LocalPersistenceTests: XCTestCase {
    func testVocabularyEditsUndoAndUnreadableFilesPersistExactly() throws {
        // Alias undo preserves aliases and edits added after removal.
        do {
            try withFolder { folder in
                let store = DictionaryStore(directory: folder)
                let snapshot = DictionaryEntry(term: "Glyvox", aliases: ["a", "b"])
                store.add(snapshot)
                let removal = try XCTUnwrap(store.removeAlias("a", from: snapshot.id))
                var edited = try XCTUnwrap(store.entries.first)
                edited.aliases.append("c")
                edited.term = "GLYVOX"
                edited.caseSensitive = true
                store.update(edited)
                store.undo(removal)
                let restored = try XCTUnwrap(DictionaryStore(directory: folder).entries.first)
                XCTAssertEqual(restored.aliases, ["a", "b", "c"])
                XCTAssertEqual(restored.term, "GLYVOX")
                XCTAssertTrue(restored.caseSensitive)
            }
        }

        // Create, edit, delete and restore persist exact Unicode and case.
        do {
            try withFolder { folder in
                let store = DictionaryStore(directory: folder)
                var entry = DictionaryEntry(term: "Glyvox 測試", aliases: ["gly vox", "氣流"], caseSensitive: true)
                store.add(entry)
                XCTAssertEqual(DictionaryStore(directory: folder).entries, [entry])
                entry.term = "測試 $1 \\ text"
                entry.aliases = ["gly vox", "glee vox"]
                entry.caseSensitive = false
                store.update(entry)
                XCTAssertEqual(DictionaryStore(directory: folder).entries, [entry])
                let alias = try XCTUnwrap(store.removeAlias("gly vox", from: entry.id))
                XCTAssertEqual(DictionaryStore(directory: folder).entries[0].aliases, ["glee vox"])
                store.undo(alias)
                XCTAssertEqual(DictionaryStore(directory: folder).entries, [entry])
                let whole = try XCTUnwrap(store.remove(id: entry.id))
                XCTAssertTrue(DictionaryStore(directory: folder).entries.isEmpty)
                store.undo(whole)
                XCTAssertEqual(DictionaryStore(directory: folder).entries, [entry])
                XCTAssertNil(store.persistenceError)
            }
        }

        // Unreadable vocabulary is preserved before new entries are saved.
        do {
            try withFolder { folder in
                let original = Data("malformed vocabulary fixture".utf8)
                let file = folder.appendingPathComponent("dictionary.json")
                try original.write(to: file)
                let store = DictionaryStore(directory: folder)
                XCTAssertNil(store.persistenceError, "The empty list can be saved")
                XCTAssertNotNil(store.setAsideNotice)
                let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                XCTAssertEqual(backups.count, 1)
                XCTAssertNotEqual(backups[0], file)
                XCTAssertEqual(try Data(contentsOf: backups[0]), original)
                let entry = DictionaryEntry(term: "Recovered")
                store.add(entry)
                XCTAssertNil(store.persistenceError)
                XCTAssertNotNil(store.setAsideNotice, "Saving a new word must not hide where the old ones went")
                XCTAssertEqual(DictionaryStore(directory: folder).entries, [entry])
                XCTAssertEqual(try Data(contentsOf: backups[0]), original)
            }
        }
    }

    func testProfilesSurviveUnreadableFilesResetAndReload() throws {
        // Unreadable profiles preserve the original, and reset can persist.
        do {
            try withFolder { folder in
                let original = Data("malformed profile fixture".utf8)
                let file = folder.appendingPathComponent("profiles.json")
                try original.write(to: file)
                let store = ProfileStore(directory: folder)
                XCTAssertNil(store.persistenceError, "The defaults can be saved")
                XCTAssertNotNil(store.setAsideNotice)
                XCTAssertNotNil(ProfileStore(directory: folder).setAsideNotice, "Still explained when nothing was saved since")
                XCTAssertEqual(store.profiles, RefinementProfile.defaults)
                let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                XCTAssertEqual(backups.count, 1)
                XCTAssertNotEqual(backups[0], file)
                XCTAssertEqual(try Data(contentsOf: backups[0]), original)
                store.resetAll()
                XCTAssertNil(store.persistenceError)
                XCTAssertNotNil(store.setAsideNotice, "Saving must not hide where the old profiles went")
                store.dismissSetAsideNotice()
                XCTAssertNil(store.setAsideNotice)
                XCTAssertEqual(ProfileStore(directory: folder).profiles, RefinementProfile.defaults)
                XCTAssertEqual(try Data(contentsOf: backups[0]), original)
            }
        }

        // Profile creation names and selection survive reset and reload.
        do {
            try withFolder { folder in
                let store = ProfileStore(directory: folder)
                let first = store.addNew()
                let second = store.addNew()
                XCTAssertEqual(first.name, "Clean copy")
                XCTAssertEqual(second.name, "Clean copy 2")
                store.setActive(RefinementProfile.verbatimID)
                let fromRaw = store.addNew()
                XCTAssertEqual(fromRaw.name, "New profile")
                XCTAssertTrue(fromRaw.usesLLM)
                store.setActive(first.id)
                store.resetProfile(id: RefinementProfile.cleanID)
                let reloaded = ProfileStore(directory: folder)
                XCTAssertEqual(reloaded.activeProfileID, first.id)
                XCTAssertEqual(reloaded.profiles.filter { !$0.isBuiltIn }, [first, second, fromRaw])
                reloaded.setActive(UUID())
                XCTAssertEqual(reloaded.activeProfileID, first.id)
            }
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = TestScratch.directory.appendingPathComponent("glyvox-persistence-fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }
}
