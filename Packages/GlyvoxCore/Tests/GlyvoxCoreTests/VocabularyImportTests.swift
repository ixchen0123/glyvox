import Foundation
@testable import GlyvoxCore
import XCTest

/// Bringing a list of words from another app into Vocabulary (AD-458).
@MainActor
final class VocabularyImportTests: XCTestCase {
    private func read(_ text: String, isCSV: Bool = false) -> [String] {
        VocabularyList.lines(in: text, isCSV: isCSV).map { ($0.isHeader ? "#" : "") + ($0.heard.isEmpty ? $0.word : "\($0.heard) > \($0.word)") }
    }

    private func plan(_ text: String, into entries: [DictionaryEntry] = [], existing: VocabularyImport.Existing = .merge) -> VocabularyImport {
        VocabularyImport(VocabularyList.lines(in: text), into: entries, existing: existing)
    }

    private func store(_ entries: [DictionaryEntry] = []) throws -> DictionaryStore {
        let folder = TestScratch.directory.appendingPathComponent("vocabulary-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let store = DictionaryStore(directory: folder)
        XCTAssertNil(store.replaceAll(with: entries))
        return store
    }

    private func saved(_ store: DictionaryStore) throws -> [DictionaryEntry] {
        try JSONDecoder().decode([DictionaryEntry].self, from: Data(contentsOf: store.fileURL))
    }

    // MARK: - Reading

    func testReadsOneWordOnEachLine() {
        XCTAssertEqual(read("Glyvox\n\n  TypeScript  \r\n陳逸軒\n"), ["Glyvox", "TypeScript", "陳逸軒"])
        XCTAssertEqual(read("super whisper → Superwhisper\nglee vox -> Glyvox\n克勞德=>Claude\nTypeScript"),
                       ["super whisper > Superwhisper", "glee vox > Glyvox", "克勞德 > Claude", "TypeScript"])
        XCTAssertEqual(read("a → b → c"), ["a > b → c"], "Only the first arrow separates")
        XCTAssertEqual(read("foo →\n→ Bar"), ["foo > ", "Bar"])
        XCTAssertEqual(read(" \n\t\n"), [])
        XCTAssertEqual(read(""), [])
    }

    func testReadsWhatSpreadsheetsCopy() {
        XCTAssertEqual(read("super base\tSupabase\nTypeScript\t\n\tKestrel\n"), ["super base > Supabase", "TypeScript", "Kestrel"])
        XCTAssertEqual(read("Original\tReplacement\tEnabled\nsuper base\tSupabase\tyes"), ["#Original > Replacement", "super base > Supabase"])
        XCTAssertEqual(read("\"two\nlines\"\tTwo Lines"), ["two\nlines > Two Lines"])
    }

    func testCommasSeparateOnlyWhenEveryLineHasTwoColumns() {
        XCTAssertEqual(read("super base,Supabase\nglee vox,Glyvox"), ["super base > Supabase", "glee vox > Glyvox"])
        XCTAssertEqual(read("San Francisco, CA\nGlyvox"), ["San Francisco, CA", "Glyvox"])
        XCTAssertEqual(read("one, two, three"), ["one, two, three"])
        XCTAssertEqual(read("a, b → C\nd, e → F"), ["a, b > C", "d, e > F"], "An arrow already says which column is which")
    }

    func testReadsCSVFiles() {
        let file = "\u{FEFF}Word,Replacement,Notes\r\nsuper base,Supabase,\"a, b\"\r\n\"Smith, John\",\"Smyth, \"\"Jon\"\"\",\r\nTypeScript,,\r\n"
        XCTAssertEqual(read(file, isCSV: true), ["#Word > Replacement", "super base > Supabase", "Smith, John > Smyth, \"Jon\"", "TypeScript"])
        XCTAssertEqual(read("\"two\r\nlines\",Lines", isCSV: true), ["two\r\nlines > Lines"])
        XCTAssertEqual(read("TypeScript\nglee vox,Glyvox", isCSV: true), ["TypeScript", "glee vox > Glyvox"])
        XCTAssertEqual(read("glee vox;Glyvox\n\"1,5\";uno", isCSV: true), ["glee vox > Glyvox", "1,5 > uno"])
        XCTAssertEqual(read("glee vox → Glyvox\nTypeScript", isCSV: true), ["glee vox > Glyvox", "TypeScript"])
        // A quote that nothing closes does not swallow the rest of the file.
        XCTAssertEqual(read("\"open,One\n5\" disk,Two\n\"fine\",Three", isCSV: true), ["\"open > One", "5\" disk > Two", "fine > Three"])
    }

    func testFirstRowMayNameTheColumns() {
        XCTAssertEqual(read("term,misheard\nGlyvox,glee vox\nKestrel,", isCSV: true), ["#misheard > term", "glee vox > Glyvox", "Kestrel"])
        XCTAssertEqual(read("聽錯的說法,正確的寫法\n克勞德,Claude"), ["#聽錯的說法 > 正確的寫法", "克勞德 > Claude"])
        XCTAssertEqual(read("Words\nGlyvox", isCSV: true), ["#Words", "Glyvox"])
        XCTAssertEqual(read("Word\nExcel"), ["Word", "Excel"], "A pasted list has no column names, and Word is an app")
        XCTAssertEqual(read("Glyvox,Replacement\na,b"), ["Glyvox > Replacement", "a > b"])
    }

    func testJSONIsNoList() {
        XCTAssertTrue(VocabularyList.isJSON("\u{FEFF} \n{\"entries\": []}"))
        XCTAssertTrue(VocabularyList.isJSON("[1]"))
        XCTAssertFalse(VocabularyList.isJSON("Glyvox\n[sic]"))
        XCTAssertFalse(VocabularyList.isJSON(""))
    }

    // MARK: - What would be added

    func testSaysWhatIsAddedAndWhyTheRestIsNot() {
        let entries = [DictionaryEntry(term: "PostgreSQL"), DictionaryEntry(term: "Glyvox", aliases: ["給我 box"]), DictionaryEntry(term: "Apple")]
        let list = plan("""
            克勞德 → Claude
            postgresql
            給我 box → Clipbox
            誠 → 林育誠
            克勞德 → Claude
            Claude
            給我 box → glyvox
            glee vox → GLYVOX
            apple → Banana
            foo →
            \(String(repeating: "長", count: 101))
            \(String(repeating: "長", count: 100))
            """, into: entries)
        XCTAssertEqual(list.added.map(\.word), ["Claude", "Glyvox", String(repeating: "長", count: 100)])
        XCTAssertEqual(list.added.map(\.heard), ["克勞德", "glee vox", ""])
        XCTAssertEqual(list.added.map(\.change), [.created, .merged, .created])
        XCTAssertEqual(list.skipped.map(\.reason), [.known("PostgreSQL"), .replaced("Glyvox"), .tooShort, .repeated, .repeated, .known("Glyvox"),
                                                    .preferred("Apple"), .incomplete, .tooLong])
        XCTAssertEqual(list.after.map(\.term), ["PostgreSQL", "Glyvox", "Apple", "Claude", String(repeating: "長", count: 100)])
        XCTAssertEqual(list.after[1].aliases, ["給我 box", "glee vox"])
    }

    /// Whatever is added really is replaced, also when a later line names the same words.
    func testEverythingAddedIsReplaced() {
        let list = plan("apple → Banana\nglee vox → Glyvox\nApple\nglee vox → Kestrel\nx ray → X-ray\nGlee Vox → Glyvox", into: [])
        XCTAssertEqual(list.skipped.map(\.reason), [.preferred("Apple"), .replaced("Glyvox")])
        for row in list.added where !row.heard.isEmpty {
            XCTAssertEqual(DictionaryPostProcessor.apply(row.heard, entries: list.after), row.word)
        }
        XCTAssertFalse(list.after.contains { $0.term == "Banana" || $0.term == "Kestrel" }, "A line that is left out leaves nothing behind")
        // An entry that minds its case leaves other cases to be replaced.
        let exact = plan("apple → Banana", into: [DictionaryEntry(term: "Apple", caseSensitive: true)])
        XCTAssertEqual(exact.added.map(\.word), ["Banana"])
    }

    func testAccentsAndOneCharacterWordsStay() {
        let list = plan("año\n陳\nAñO", into: [DictionaryEntry(term: "ano")])
        XCTAssertEqual(list.added.map(\.word), ["año", "陳"])
        XCTAssertEqual(list.skipped.map(\.reason), [.repeated])
    }

    func testOtherWaysToTreatWhatIsKnown() {
        let entries = [DictionaryEntry(term: "Glyvox", aliases: ["old"], caseSensitive: true)]
        let skipped = plan("glee vox → Glyvox\nKestrel", into: entries, existing: .skip)
        XCTAssertEqual(skipped.skipped.map(\.reason), [.known("Glyvox")])
        XCTAssertEqual(skipped.added.map(\.word), ["Kestrel"])
        let replaced = plan("glee vox → GlyVox\ngly box → glyvox\nGlyVox", into: entries, existing: .replace)
        XCTAssertEqual(replaced.added.map(\.change), [.replaced, .merged])
        XCTAssertEqual(replaced.skipped.map(\.reason), [.repeated])
        XCTAssertEqual(replaced.after, [DictionaryEntry(id: entries[0].id, term: "GlyVox", aliases: ["glee vox", "gly box"], caseSensitive: true)])
    }

    // MARK: - Adding and taking back

    func testAddsAtOnceAndTakesBackOnlyThat() throws {
        let store = try store([DictionaryEntry(term: "Glyvox", aliases: ["給我 box"])])
        let before = store.entries
        guard case .added(let addition) = store.add(plan("glee vox → Glyvox\n克勞德 → Claude\nKestrel", into: before)) else { return XCTFail("Not added") }
        XCTAssertEqual(try saved(store), store.entries)
        XCTAssertEqual(store.entries.map(\.term), ["Glyvox", "Claude", "Kestrel"])
        store.undo(addition)
        XCTAssertEqual(store.entries, before)
        XCTAssertEqual(try saved(store), before)
        store.undo(addition)
        XCTAssertEqual(store.entries, before)
    }

    func testTakingBackKeepsWhatWasChangedSince() throws {
        let store = try store([DictionaryEntry(term: "Glyvox")])
        guard case .added(let addition) = store.add(plan("glee vox → Glyvox\na b → Claude\nc d → Kestrel\nSwift\nRust", into: store.entries)) else { return XCTFail("Not added") }
        func id(_ term: String) -> UUID { store.entries.first { $0.term == term }!.id }
        store.add(spelling: "Glyvox", misheardAs: ["by hand"])
        store.add(spelling: "Claude", misheardAs: ["clod"])
        store.edit(id: id("Kestrel"), spelling: "Kestrels", misheardAs: ["c d"])
        store.remove(id: id("Rust"))
        store.add(spelling: "Later")
        store.undo(addition)
        XCTAssertEqual(store.entries.map { "\($0.term): \($0.aliases)" }, ["Glyvox: [\"by hand\"]", "Claude: [\"clod\"]", "Kestrels: [\"c d\"]", "Later: []"])
    }

    func testAddsNothingThatCannotBeSaved() throws {
        let store = try store([DictionaryEntry(term: "Glyvox")])
        let before = store.entries, list = plan("Kestrel\nglee vox → Glyvox", into: before)
        let folder = store.fileURL.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        guard case .notSaved(let reason) = store.add(list) else { return XCTFail("It cannot be saved") }
        XCTAssertTrue(reason.contains("not saved"), reason)
        XCTAssertEqual(store.entries, before)
        XCTAssertNil(store.persistenceError, "What is shown is what is saved")
        XCTAssertFalse(store.hasUnsavedChanges)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        guard case .added = store.add(list) else { return XCTFail("It can be saved again") }
        XCTAssertEqual(try saved(store), store.entries)
    }

    func testAListWorkedOutForAnotherVocabularyIsNotAdded() throws {
        let store = try store([DictionaryEntry(term: "Glyvox")])
        let list = plan("Kestrel", into: store.entries)
        store.add(spelling: "kestrel")
        XCTAssertEqual(store.add(list), .outdated)
        XCTAssertEqual(store.entries.map(\.term), ["Glyvox", "kestrel"])
    }

    func testThousandsOfWordsTakeLittleTime() throws {
        func word(_ number: Int) -> String { String((0..<4).map { Character(UnicodeScalar(97 + number / [1, 26, 676, 17_576][$0] % 26)!) }) + " word" }
        let text = (0..<5_000).map { "\(word($0 * 7)) → Term\($0)" }.joined(separator: "\n")
        let entries = (0..<2_000).map { DictionaryEntry(term: "Known\($0)", aliases: ["\(word($0 * 11 + 3)) heard"]) }
        let start = ContinuousClock.now
        let list = plan(text, into: entries)
        let time = ContinuousClock.now - start
        XCTAssertEqual(list.added.count, 5_000)
        print("VocabularyImport: 5,000 lines took \(time)")
        XCTAssertLessThan(time, .seconds(20))
    }
}
