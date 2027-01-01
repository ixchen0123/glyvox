import Foundation
@testable import GlyvoxCore
import XCTest

/// Bringing a list of words from another app into Vocabulary (AD-458).
@MainActor
final class VocabularyImportTests: XCTestCase {
    private func read(_ text: String, isCSV: Bool = false) -> [String] {
        VocabularyList.lines(in: text, isCSV: isCSV).map { ($0.isHeader ? "#" : "") + ($0.heard.isEmpty ? $0.word : "\($0.heard) > \($0.word)") }
    }

    private func plan(_ text: String, into entries: [DictionaryEntry] = [], existing: VocabularyImport.Existing = .merge) throws -> VocabularyImport {
        try VocabularyImport(VocabularyList.lines(in: text), into: entries, existing: existing)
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

    /// The words that the saved file marks as imported (AD-471).
    private func marked(_ store: DictionaryStore) throws -> [String] {
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [[String: Any]])
        return list.filter { $0["imported"] as? Bool == true }.compactMap { $0["term"] as? String }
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

    /// A replacement made by mistake changes what the person says from then on.
    func testNamesAndPlacesWithACommaAreNotMisheard() {
        for text in ["Glyvox, Claude", "Glyvox,Claude", "Chen, Felix", "Chen, Felix\nWang, Amy", "San Francisco, CA\nPortland, OR", "Smith,\u{A0}John\nDoe,\u{A0}Jane"] {
            XCTAssertEqual(read(text), text.components(separatedBy: "\n"))
        }
    }

    func testAFileOfNamesWithACommaIsNoTable() {
        XCTAssertEqual(read("Chen, Felix\r\nWang, Amy\r\n", isCSV: true), ["Chen, Felix", "Wang, Amy"])
        XCTAssertEqual(read("misheard, correct\nglee vox, Glyvox", isCSV: true), ["#misheard > correct", "glee vox > Glyvox"], "Named columns count with a space, too")
        XCTAssertEqual(read("super base,Supabase\n\"Chen, Felix\",Felix", isCSV: true), ["super base > Supabase", "Chen, Felix > Felix"])
    }

    func testTheMarksOfAListInNotesAreNoPartOfTheWords() {
        XCTAssertEqual(read("- Glyvox\n- Kestrel"), ["Glyvox", "Kestrel"])
        XCTAssertEqual(read("- Glyvox"), ["Glyvox"])
        XCTAssertEqual(read("• Kestrel\n\n  ◦ glee vox → Glyvox\n•"), ["Kestrel", "glee vox > Glyvox"])
        XCTAssertEqual(read("\t•\tGlyvox\n\t•\tsuper base\tSupabase"), ["Glyvox", "super base > Supabase"], "Other apps copy a tab after the bullet")
        XCTAssertEqual(read("- [ ] Glyvox\n- [x] Kestrel"), ["Glyvox", "Kestrel"])
        XCTAssertEqual(read("1. Glyvox\n2. Kestrel\n3. 陳逸軒"), ["Glyvox", "Kestrel", "陳逸軒"])
        XCTAssertEqual(read("1)\tGlyvox\n2)\tKestrel"), ["Glyvox", "Kestrel"])
        XCTAssertEqual(read("1、微軟\n2、蘋果"), ["微軟", "蘋果"])
        // Only part of the lines has a mark, or it is no mark.
        for text in ["1. FC Köln\nGlyvox", "1. FC Köln", "1. FC Köln\n1. FSV Mainz 05", "2. Glyvox\n3. Kestrel", "- Glyvox\nKestrel", "-webkit\n-moz", "1.5 GHz\n2.5 GHz", "*args\n*rest"] {
            XCTAssertEqual(read(text), text.components(separatedBy: "\n"))
        }
        XCTAssertEqual(read("→ Glyvox\n-> Kestrel"), ["Glyvox", "Kestrel"])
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
        // One known name is enough: a column with another name says something else about the word, and
        // taking it for what to write would replace every word of the list.
        XCTAssertEqual(read("Glyvox,Replacement\na,b"), ["#Replacement", "b"])
    }

    func testOtherColumnsOfATableAreNoWords() {
        XCTAssertEqual(read("word,category\nClaude,product\nGlyvox,product", isCSV: true), ["#word", "Claude", "Glyvox"])
        XCTAssertEqual(read("term,count\nClaude,5", isCSV: true), ["#term", "Claude"])
        XCTAssertEqual(read("id,term,created\n1,Glyvox,2026-12-01\n2,Claude,2026-12-02", isCSV: true), ["#term", "Glyvox", "Claude"])
        XCTAssertEqual(read("word\tcategory\nClaude\tproduct"), ["#word", "Claude"])
        XCTAssertEqual(read("First Name,Last Name,Phone\nFelix,Chen,555-0100", isCSV: true), ["#First Name", "Felix"])
        XCTAssertEqual(read("id,misheard,language,correct\n7,glee vox,en,Glyvox\n8,clod,en,", isCSV: true), ["#misheard > correct", "glee vox > Glyvox", "clod > "],
                       "What is misheard is no word when nothing says what to write")
        XCTAssertEqual(read("misheard,language\nglee vox,en", isCSV: true), ["#misheard > ", "glee vox > "])
    }

    func testWithoutNamesOnlyTwoColumnsOfWordsAreAReplacement() {
        XCTAssertEqual(read("Claude,5\nGlyvox,1", isCSV: true), ["Claude", "Glyvox"])
        XCTAssertEqual(read("1\tGlyvox\n2\tClaude"), ["Glyvox", "Claude"])
        XCTAssertEqual(read("1,Glyvox,product\n2,Claude,product", isCSV: true), ["Glyvox", "Claude"])
        XCTAssertEqual(read("Glyvox,Claude,Kestrel\nSwift,Rust,Go", isCSV: true), ["Glyvox", "Swift"])
        XCTAssertEqual(read("Glyvox,Claude,Kestrel", isCSV: true), ["Glyvox", "Claude", "Kestrel"], "One row of words")
        XCTAssertEqual(read("super base,Supabase\nglee vox,Glyvox,x\n克勞德,Claude", isCSV: true), ["super base > Supabase", "glee vox > Glyvox", "克勞德 > Claude"],
                       "A stray comma makes no column")
        XCTAssertEqual(read("three sixty five,365\nglee vox,Glyvox", isCSV: true), ["three sixty five > 365", "glee vox > Glyvox"])
    }

    func testJSONIsNoList() {
        XCTAssertTrue(VocabularyList.isJSON("\u{FEFF} \n{\"entries\": []}"))
        XCTAssertTrue(VocabularyList.isJSON("[1]"))
        XCTAssertFalse(VocabularyList.isJSON("Glyvox\n[sic]"))
        XCTAssertFalse(VocabularyList.isJSON(""))
    }

    // MARK: - What would be added

    func testSaysWhatIsAddedAndWhyTheRestIsNot() throws {
        let entries = [DictionaryEntry(term: "PostgreSQL"), DictionaryEntry(term: "Glyvox", aliases: ["給我 box"]), DictionaryEntry(term: "Apple")]
        let list = try plan("""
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
    func testEverythingAddedIsReplaced() throws {
        let list = try plan("apple → Banana\nglee vox → Glyvox\nApple\nglee vox → Kestrel\nx ray → X-ray\nGlee Vox → Glyvox", into: [])
        XCTAssertEqual(list.skipped.map(\.reason), [.preferred("Apple"), .replaced("Glyvox")])
        for row in list.added where !row.heard.isEmpty {
            XCTAssertEqual(DictionaryPostProcessor.apply(row.heard, entries: list.after), row.word)
        }
        XCTAssertFalse(list.after.contains { $0.term == "Banana" || $0.term == "Kestrel" }, "A line that is left out leaves nothing behind")
        // An entry that minds its case leaves other cases to be replaced.
        let exact = try plan("apple → Banana", into: [DictionaryEntry(term: "Apple", caseSensitive: true)])
        XCTAssertEqual(exact.added.map(\.word), ["Banana"])
    }

    /// Each is the other's correct spelling, so neither can be replaced.
    func testTwoWordsThatWouldReplaceEachOtherAreLeftOut() throws {
        let list = try plan("aa → bb\nbb → aa")
        XCTAssertEqual(list.added, [])
        XCTAssertEqual(list.skipped.map(\.reason), [.preferred("aa"), .preferred("bb")])
    }

    /// The index only leaves out entries that change nothing.
    func testTheEntriesFoundForATextReplaceWhatAllOfThemWould() throws {
        var random = SystemRandomNumberGenerator()
        let parts = ["a", "b", "A", "B", "ab", " ", " ", "ς", "Σ", "é", "陳", "가", "-", "+"]
        func text(_ length: ClosedRange<Int>) -> String { (0..<Int.random(in: length, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined() }
        for _ in 0..<400 {
            let entries = (0..<Int.random(in: 1...12, using: &random)).map { _ in
                DictionaryEntry(term: DictionaryStore.line(text(1...4)), aliases: (0..<Int.random(in: 0...4, using: &random)).map { _ in text(1...4) }, caseSensitive: Bool.random(using: &random))
            }
            let index = try SpellingIndex(entries), spoken = text(1...12)
            XCTAssertEqual(DictionaryPostProcessor.apply(spoken, entries: index.entries(in: spoken)), DictionaryPostProcessor.apply(spoken, entries: entries), "“\(spoken)” with \(entries)")
        }
    }

    func testStopsWhenTheListIsChanged() async {
        let work = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try VocabularyImport(VocabularyList.lines(in: "glee vox → Glyvox"), into: [])
        }
        work.cancel()
        do {
            _ = try await work.value
            XCTFail("It was worked out for nothing")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testAccentsAndOneCharacterWordsStay() throws {
        let list = try plan("año\n陳\nAñO", into: [DictionaryEntry(term: "ano")])
        XCTAssertEqual(list.added.map(\.word), ["año", "陳"])
        XCTAssertEqual(list.skipped.map(\.reason), [.repeated])
    }

    func testOtherWaysToTreatWhatIsKnown() throws {
        let entries = [DictionaryEntry(term: "Glyvox", aliases: ["old"], caseSensitive: true)]
        let skipped = try plan("glee vox → Glyvox\nKestrel", into: entries, existing: .skip)
        XCTAssertEqual(skipped.skipped.map(\.reason), [.known("Glyvox")])
        XCTAssertEqual(skipped.added.map(\.word), ["Kestrel"])
        let replaced = try plan("glee vox → GlyVox\ngly box → glyvox\nGlyVox", into: entries, existing: .replace)
        XCTAssertEqual(replaced.added.map(\.change), [.replaced, .merged])
        XCTAssertEqual(replaced.skipped.map(\.reason), [.repeated])
        XCTAssertEqual(replaced.after, [DictionaryEntry(id: entries[0].id, term: "GlyVox", aliases: ["glee vox", "gly box"], caseSensitive: true)])
    }

    // MARK: - Adding and taking back

    func testAddsAtOnceAndTakesBackOnlyThat() throws {
        let store = try store([DictionaryEntry(term: "Glyvox", aliases: ["給我 box"])])
        let before = store.entries
        guard case .added(let addition) = store.add(try plan("glee vox → Glyvox\n克勞德 → Claude\nKestrel", into: before)) else { return XCTFail("Not added") }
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
        guard case .added(let addition) = store.add(try plan("glee vox → Glyvox\na b → Claude\nc d → Kestrel\nSwift\nRust", into: store.entries)) else { return XCTFail("Not added") }
        func id(_ term: String) -> UUID { store.entries.first { $0.term == term }!.id }
        store.add(spelling: "Glyvox", misheardAs: ["by hand"])
        store.add(spelling: "Claude", misheardAs: ["clod"])
        store.edit(id: id("Kestrel"), spelling: "Kestrels", misheardAs: ["c d"])
        store.remove(id: id("Rust"))
        store.add(spelling: "Later")
        store.undo(addition)
        XCTAssertEqual(store.entries.map { "\($0.term): \($0.aliases)" }, ["Glyvox: [\"by hand\"]", "Claude: [\"clod\"]", "Kestrels: [\"c d\"]", "Later: []"])
    }

    func testOnlyWordsThatCameWithAListAreMarked() throws {
        for existing in [VocabularyImport.Existing.merge, .skip, .replace] {
            let store = try store([DictionaryEntry(term: "Glyvox", aliases: ["gly vox"])])
            store.add(spelling: "Claude", misheardAs: ["clod"])
            store.add(DictionaryEntry(term: "Rust"))
            let list = try plan("glee vox → glyvox\nclaud → Claude\nRust\nKestrel\na b → Kestrel\nc d → Swift", into: store.entries, existing: existing)
            guard case .added = store.add(list) else { return XCTFail("Not added") }
            XCTAssertEqual(try marked(store), ["Kestrel", "Swift"], "\(existing): a word that was there before is not one from the list")
        }
    }

    func testAWordThatAPersonChangesIsNoLongerMarked() throws {
        let store = try store()
        guard case .added = store.add(try plan("a b → Spelling\nc d → Heard\ne f → Whole\ng h → Removed\ni j → Same", into: [])) else { return XCTFail("Not added") }
        func entry(_ term: String) -> DictionaryEntry { store.entries.first { $0.term == term }! }
        XCTAssertEqual(try marked(store).count, 5)
        store.edit(id: entry("Spelling").id, spelling: "Spellings", misheardAs: ["a b"])
        store.add(spelling: "Heard", misheardAs: ["by hand"])
        var whole = entry("Whole")
        whole.caseSensitive = true
        store.update(whole)
        let removal = try XCTUnwrap(store.removeAlias("g h", from: entry("Removed").id))
        // Nothing of this changes the word.
        store.edit(id: entry("Same").id, spelling: "Same", misheardAs: ["i j"])
        store.update(entry("Same"))
        XCTAssertEqual(store.add(spelling: "Same", misheardAs: ["i j"]), .exists("Same"))
        XCTAssertEqual(try marked(store), ["Same"])

        // Opening the file again finds the same, and a later list marks none of them again.
        let again = DictionaryStore(directory: store.fileURL.deletingLastPathComponent())
        guard case .added = again.add(try plan("k l → Heard\nm n → Whole\no p → Same\nLater", into: again.entries)) else { return XCTFail("Not added") }
        XCTAssertEqual(try marked(again), ["Same", "Later"])

        store.undo(removal)
        XCTAssertEqual(try marked(store), ["Removed", "Same"], "Undo brings back the word as it was")
    }

    func testUndoBringsTheMarkBackOnlyWithTheSameWord() throws {
        let store = try store()
        guard case .added(let addition) = store.add(try plan("a b → Kestrel\nc d → Swift\ne f → Go\ng h → Go\nRust", into: [])) else { return XCTFail("Not added") }
        func id(_ term: String) -> UUID { store.entries.first { $0.term == term }!.id }
        let whole = try XCTUnwrap(store.remove(id: id("Rust")))
        store.undo(whole)
        XCTAssertEqual(try marked(store), ["Kestrel", "Swift", "Go", "Rust"])

        // What was changed after the removal is still a change.
        let form = try XCTUnwrap(store.removeAlias("a b", from: id("Kestrel")))
        store.add(spelling: "Kestrel", misheardAs: ["by hand"])
        store.undo(form)
        XCTAssertEqual(try marked(store), ["Swift", "Go", "Rust"])

        // Of an entry that is gone altogether, only the removed form comes back.
        let first = try XCTUnwrap(store.removeAlias("e f", from: id("Go")))
        store.remove(id: id("Go"))
        store.undo(first)
        XCTAssertEqual(try marked(store), ["Swift", "Rust"])
        // A word that was typed again meanwhile stays the person's own.
        let swift = try XCTUnwrap(store.remove(id: id("Swift")))
        store.add(spelling: "Swift")
        store.undo(swift)
        XCTAssertEqual(try marked(store), ["Rust"])
        store.undo(addition)
        XCTAssertEqual(try marked(store), [])
    }

    func testAddsNothingThatCannotBeSaved() throws {
        let store = try store([DictionaryEntry(term: "Glyvox")])
        let before = store.entries, list = try plan("Kestrel\nglee vox → Glyvox", into: before)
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
        let list = try plan("Kestrel", into: store.entries)
        store.add(spelling: "kestrel")
        XCTAssertEqual(store.add(list), .outdated)
        XCTAssertEqual(store.entries.map(\.term), ["Glyvox", "kestrel"])
    }

    /// A pipe that nobody writes to is like a network drive that does not answer.
    @MainActor func testAFileThatDoesNotAnswerHoldsNoSharedThread() async throws {
        let pipe = TestScratch.directory.appendingPathComponent("words-\(UUID().uuidString)")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        defer { try? FileManager.default.removeItem(at: pipe) }
        let data = try await FewThreads.leave(1, atMost: 20) {
            async let data = VocabularyList.data(in: pipe)
            for _ in 0..<20 { await Task.detached {}.value }
            let writer = try FileHandle(forWritingTo: pipe)
            try writer.write(contentsOf: Data("Glyvox".utf8))
            try writer.close()
            return await data
        }
        XCTAssertEqual(data, Data("Glyvox".utf8))
    }

    func testReadsNoMoreThanIsAllowed() async throws {
        let file = TestScratch.directory.appendingPathComponent("words-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        for (size, read) in [(0, 0), (1, 1), (VocabularyList.maximumBytes, VocabularyList.maximumBytes), (3 * VocabularyList.maximumBytes, VocabularyList.maximumBytes + 1)] {
            try Data(count: size).write(to: file)
            let data = await VocabularyList.data(in: file)
            XCTAssertEqual(data?.count, read)
        }
        for unreadable in [TestScratch.directory, file.appendingPathExtension("missing")] {
            let data = await VocabularyList.data(in: unreadable)
            XCTAssertNil(data)
        }
    }

    /// Words that begin alike took minutes when each was compared with every other.
    func testThousandsOfWordsTakeLittleTime() throws {
        let entries = (0..<2_000).map { DictionaryEntry(term: "Known\($0)", aliases: ["term heard \($0)"]) }
        for (name, text) in [("alike", (0..<10_000).map { "term number \($0) → Term\($0)" }), ("of one word", (0..<10_000).map { "term number \($0) → Glyvox" })] {
            let start = ContinuousClock.now
            let list = try plan(text.joined(separator: "\n"), into: entries)
            let time = ContinuousClock.now - start
            XCTAssertEqual(list.added.count, 10_000)
            print("VocabularyImport: 10,000 lines \(name) took \(time)")
            XCTAssertLessThan(time, .seconds(20))
        }
    }
}
