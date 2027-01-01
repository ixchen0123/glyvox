import AppKit
import GlyvoxCore
import XCTest

/// A misheard word goes from a dictation in History into Vocabulary (AD-461).
final class HistoryVocabularyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = TestScratch.directory.appendingPathComponent("history-vocabulary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor private func draft(_ drafts: EditingDrafts, _ heard: String, _ word: String = "") throws -> CorrectionDraft {
        drafts.discardCorrection()
        drafts.beginCorrection(in: "one", picked: heard)
        let draft = try XCTUnwrap(drafts.correction)
        draft.word = word
        return draft
    }

    func testOnlyAWordCanBePicked() {
        for (selection, word) in [
            ("格力佛斯", "格力佛斯"), (" 格力佛斯，", "格力佛斯"), ("「格力佛斯」。", "格力佛斯"), ("Gliff Ox.", "Gliff Ox"), ("(glee vox)?", "glee vox"),
            // Signs that belong to a name.
            ("C#", "C#"), ("C++,", "C++"), (".NET", ".NET"), ("o'clock", "o'clock"), ("斯", "斯"),
            (String(repeating: "a", count: 100), String(repeating: "a", count: 100)),
            (String(repeating: "a", count: 101), nil), ("", nil), ("，。 ", nil), ("...", nil), ("one\ntwo", nil),
        ] as [(String, String?)] {
            XCTAssertEqual(VocabularyWord.picked(from: selection), word, selection)
        }
    }

    /// Words of an import carry a mark that puts them behind the person's own (AD-471).
    @MainActor func testAnAddedWordIsThePersonsOwn() async throws {
        let store = DictionaryStore(directory: directory), drafts = EditingDrafts()
        XCTAssertNil(store.replaceAll(with: ["Kestrel", "Merganser"].map { DictionaryEntry(term: $0, imported: true) }))

        let first = try draft(drafts, "格力佛斯", " Glyvox ")
        await first.check(against: store.entries)
        XCTAssertEqual(first.explanation, "When “格力佛斯” appears in later dictations, it becomes “Glyvox”")
        let added = await drafts.addCorrection(first, to: store)
        XCTAssertTrue(added)
        XCTAssertNil(drafts.correction)

        // Another form of a word that came with a list, typed in another case.
        let second = try draft(drafts, "凱斯特", "kestrel")
        await second.check(against: store.entries)
        XCTAssertEqual(second.explanation, "When “凱斯特” appears in later dictations, it becomes “Kestrel”")
        let merged = await drafts.addCorrection(second, to: store)
        XCTAssertTrue(merged)

        let third = try draft(drafts, "林雅涵")
        await third.check(against: store.entries)
        XCTAssertEqual(third.explanation, "“林雅涵” will be added as the correct spelling")
        let alone = await drafts.addCorrection(third, to: store)
        XCTAssertTrue(alone)

        let saved = DictionaryStore(directory: directory).entries
        XCTAssertEqual(saved.map(\.term), ["Kestrel", "Merganser", "Glyvox", "林雅涵"])
        XCTAssertEqual(saved.map(\.aliases), [["凱斯特"], [], ["格力佛斯"], []])
        XCTAssertEqual(saved.map(\.imported), [nil, true, nil, nil], "Only the word nobody touched still came with a list")
        XCTAssertEqual(DictionaryPostProcessor.apply("順便問格力佛斯什麼時候上線", entries: saved), "順便問Glyvox什麼時候上線")
    }

    /// The reasons are those of an import, and the typed text stays.
    @MainActor func testAWordThatCannotBeAddedSaysWhy() async throws {
        let store = DictionaryStore(directory: directory), drafts = EditingDrafts()
        store.add(spelling: "Glyvox", misheardAs: ["格力佛斯"])
        store.add(spelling: "Kestrel")
        let before = store.entries
        for (heard, word, reason) in [
            ("格力佛斯", "Glyvox", "“Glyvox” is already in Vocabulary"), ("glyvox", "", "“Glyvox” is already in Vocabulary"),
            ("斯", "Glyvox", "One character is never replaced"), ("Kestrel", "Merganser", "“Kestrel” is a correct spelling and is never replaced"),
            ("格力佛斯", "Merganser", "Already replaced with “Glyvox”"),
            (String(repeating: "a", count: 101), "Glyvox", "Longer than 100 characters"),
        ] {
            let draft = try draft(drafts, heard, word)
            let added = await drafts.addCorrection(draft, to: store)
            XCTAssertFalse(added, heard)
            XCTAssertEqual(draft.explanation, reason)
            XCTAssertTrue(drafts.correction === draft, "What was typed stays")
            XCTAssertEqual([draft.heard, draft.word], [heard, word])
            XCTAssertEqual(store.entries, before, heard)
        }
        let empty = try draft(drafts, "")
        let added = await drafts.addCorrection(empty, to: store)
        XCTAssertFalse(added)
        XCTAssertNil(empty.line)
        XCTAssertEqual(store.entries, before)
    }

    @MainActor func testAFailedSaveAddsNothingAndCanBeRepeated() async throws {
        let store = DictionaryStore(directory: directory), drafts = EditingDrafts()
        store.add(spelling: "Kestrel")
        let before = store.entries, draft = try draft(drafts, "格力佛斯", "Glyvox")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        let failed = await drafts.addCorrection(draft, to: store)
        XCTAssertFalse(failed)
        XCTAssertEqual(store.entries, before)
        XCTAssertTrue(draft.explanation?.hasPrefix("Nothing was added. ") == true, draft.explanation ?? "")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let added = await drafts.addCorrection(draft, to: store)
        XCTAssertTrue(added)
        XCTAssertEqual(DictionaryStore(directory: directory).entries.map(\.term), ["Kestrel", "Glyvox"])
    }

    /// Vocabulary changes, more is typed or Return is pressed twice while the word is checked.
    @MainActor func testWhatHappensWhileAWordIsCheckedIsKept() async throws {
        let store = DictionaryStore(directory: directory), drafts = EditingDrafts()
        let first = try draft(drafts, "格力佛斯", "Glyvox")
        async let once = drafts.addCorrection(first, to: store)
        async let twice = drafts.addCorrection(first, to: store)
        await Task.yield()
        store.add(spelling: "Merganser")
        let results = await [once, twice]
        XCTAssertEqual(results.count { $0 }, 1)
        XCTAssertEqual(Set(store.entries.map(\.term)), ["Merganser", "Glyvox"])
        XCTAssertEqual(store.entries.count, 2)

        let second = try draft(drafts, "凱斯特", "Kes")
        async let early = drafts.addCorrection(second, to: store)
        await Task.yield()
        second.word = "Kestrel"
        let added = await early
        // It was added before the letters arrived or with all of them, or what was typed is still there.
        XCTAssertEqual(store.entries.count { ["Kes", "Kestrel"].contains($0.term) }, added ? 1 : 0)
        XCTAssertEqual(store.entries.count, added ? 3 : 2)
        if !added { XCTAssertEqual(drafts.correction?.word, "Kestrel") }
    }

    @MainActor func testWhatWasTypedWaitsForItsDictation() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let drafts = isolated.container.navigation.drafts
        func pending() -> Set<QuitReview.Work> { QuitReview.pending(in: isolated.container) }
        drafts.word = "Kestrel"

        let untouched = drafts.beginCorrection(in: "one", picked: "格力佛斯")
        drafts.closeCorrection(untouched)
        XCTAssertNil(drafts.correction, "Nothing was typed")

        // The next form opens before the one it replaces is gone.
        let first = drafts.beginCorrection(in: "one", picked: "格力佛斯"), next = drafts.beginCorrection(in: "two", picked: "林雅涵")
        drafts.closeCorrection(first)
        XCTAssertTrue(drafts.correction === next)

        let typed = drafts.beginCorrection(in: "one", picked: "格力佛斯")
        typed.word = "  "
        XCTAssertFalse(typed.isTyped, "Spaces are nothing to lose")
        typed.word = "Glyv"
        drafts.closeCorrection(typed)
        drafts.beginCorrection(in: "one")
        XCTAssertEqual(drafts.correction?.word, "Glyv")
        drafts.beginCorrection(in: "one", picked: "格力佛斯")
        XCTAssertEqual(drafts.correction?.word, "Glyv")
        XCTAssertEqual(drafts.word, "Kestrel", "The row on Vocabulary holds another word")
        XCTAssertEqual(pending(), [.unsavedChanges, .unsavedWord], "Quitting names both places")
        drafts.word = ""
        XCTAssertEqual(pending(), [.unsavedWord])

        drafts.beginCorrection(in: "one", picked: "林雅涵")
        XCTAssertEqual(drafts.correction?.heard, "林雅涵")
        XCTAssertEqual(drafts.correction?.word, "")
        XCTAssertEqual(pending(), [])

        drafts.correction?.heard = "林雅"
        XCTAssertEqual(pending(), [.unsavedWord])
        drafts.forgetTranscripts()
        XCTAssertNil(drafts.correction, "It quotes a dictation that was deleted")
    }

    @MainActor func testTheButtonStaysUntilItsClickArrives() {
        let state = HistoryCardState()
        state.select("格力佛斯")
        XCTAssertTrue(state.hasPick)
        state.select(nil)
        XCTAssertFalse(state.hasPick)

        // Pressing the button ends the selection.
        state.select("格力佛斯")
        state.point(atButton: true)
        state.select(nil)
        XCTAssertEqual(state.picked, "格力佛斯")
        XCTAssertTrue(state.hasPick)
        state.point(atButton: false)
        XCTAssertNil(state.picked)
        XCTAssertFalse(state.hasPick)

        // Passing over it changes nothing while the word is selected.
        state.select("林雅涵")
        state.point(atButton: true)
        state.point(atButton: false)
        XCTAssertEqual(state.picked, "林雅涵")

        // Typed words come back once with the page, not with every row that scrolls in again.
        let draft = CorrectionDraft(entryID: "one", picked: "格力佛斯")
        draft.word = "Glyv"
        state.reopenVocabulary(draft)
        XCTAssertTrue(state.vocabulary === draft)
        state.dismissPresentation()
        XCTAssertNil(state.vocabulary)
        state.reopenVocabulary(draft)
        XCTAssertNil(state.vocabulary)
        let later = HistoryCardState()
        later.reopenVocabulary(nil)
        later.reopenVocabulary(draft)
        XCTAssertNil(later.vocabulary, "It was typed after the card had appeared")
    }

    @MainActor func testTheTranscriptSaysWhatIsSelectedAndOffersIt() throws {
        let window = NSWindow(contentRect: NSRect(x: -9_000, y: -9_000, width: 420, height: 120), styleMask: [.borderless], backing: .buffered, defer: true)
        func transcript(_ text: String) -> HistoryTranscript.BackingView {
            let view = HistoryTranscript.BackingView()
            view.configure(content: HistoryTextContent(text), expanded: false)
            view.frame = NSRect(x: 0, y: 0, width: 400, height: 100)
            window.contentView?.addSubview(view)
            view.layoutSubtreeIfNeeded()
            return view
        }
        func select(_ range: NSRange, in view: HistoryTranscript.BackingView) throws -> NSTextView {
            view.textField.selectText(nil)
            let editor = try XCTUnwrap(view.textField.currentEditor() as? NSTextView)
            editor.setSelectedRange(range)
            return editor
        }
        func items(_ view: HistoryTranscript.BackingView, _ editor: NSTextView) -> [NSMenuItem] {
            let menu = NSMenu()
            menu.addItem(withTitle: "Copy", action: nil, keyEquivalent: "")
            return view.textField.textView(editor, menu: menu, for: NSEvent(), at: 0)?.items ?? []
        }
        var selected: [String?] = [], added: [String] = []
        let history = transcript("請順便問格力佛斯，什麼時候"), other = transcript("林雅涵"), home = transcript("格力佛斯")
        history.textField.selection = HistorySelection(changed: { selected.append($0) }, addToVocabulary: { added.append($0) })

        var editor = try select(NSRange(location: 4, length: 5), in: history)
        XCTAssertEqual(selected.last, "格力佛斯", "Without the comma")
        let offered = items(history, editor)
        XCTAssertEqual(offered.map(\.title), ["Add to Vocabulary…", "", "Copy"])
        let item = try XCTUnwrap(offered.first)
        _ = (item.target as? NSObject)?.perform(item.action)
        XCTAssertEqual(added, ["格力佛斯"])

        editor.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertEqual(selected.last, .some(nil))
        XCTAssertEqual(items(history, editor).map(\.title), ["Copy"], "Nothing is selected")

        // The next card's words are its own.
        _ = try select(NSRange(location: 4, length: 4), in: history)
        XCTAssertEqual(selected.last, "格力佛斯")
        editor = try select(NSRange(location: 0, length: 3), in: other)
        XCTAssertEqual(selected.last, .some(nil))
        XCTAssertEqual(items(other, editor).map(\.title), ["Copy"])

        // Home shows the same text without offering anything.
        let count = selected.count
        editor = try select(NSRange(location: 0, length: 4), in: home)
        XCTAssertEqual(items(home, editor).map(\.title), ["Copy"])
        XCTAssertEqual(selected.count, count)
        window.makeFirstResponder(nil)
    }
}
