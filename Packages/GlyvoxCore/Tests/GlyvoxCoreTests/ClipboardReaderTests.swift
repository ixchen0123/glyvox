#if os(macOS)
import AppKit
import XCTest
@testable import GlyvoxCore

/// AD-447: reading what another app copied waits for that app, and macOS sets no limit. All on
/// clipboards of their own; no test touches the one in use.
@MainActor
final class ClipboardReaderTests: XCTestCase {
    private typealias Kind = NSPasteboard.PasteboardType
    private let marker = Kind("glyvox.test.marker")

    private func clipboard() -> NSPasteboard {
        let clipboard = TestScratch.clipboard()
        addTeardownBlock { @MainActor in clipboard.releaseGlobally() }
        return clipboard
    }

    private func app(_ text: String = "Produced at last") -> UnansweredCopy {
        let copy = UnansweredCopy(text)
        addTeardownBlock { copy.answer() }
        return copy
    }

    private func write(_ text: String, to clipboard: NSPasteboard) {
        clipboard.clearContents()
        XCTAssertTrue(clipboard.setString(text, forType: .string))
    }

    private func texts(_ contents: ClipboardReader.Contents?) -> [[String]]? {
        contents?.items.map { $0.map { String(decoding: $0.data, as: UTF8.self) } }
    }

    func testOrdinaryContentsAreReadWithoutWaiting() async throws {
        let clipboard = clipboard()
        let items = (1...3).map { number in
            let item = NSPasteboardItem()
            for type: Kind in [.html, .string, .fileURL] { item.setString("\(number) \(type.rawValue)", forType: type) }
            return item
        }
        XCTAssertTrue(clipboard.writeObjects(items))
        let time = ClipboardSteps { _ in false }
        let reader = ClipboardReader(pasteboard: clipboard, pause: time.pause)
        let contents = await reader.read(within: 5)
        XCTAssertEqual(contents?.items.map { $0.map(\.type) }, [[Kind]](repeating: [.html, .string, .fileURL], count: 3))
        XCTAssertEqual(texts(contents)?[1], ["2 public.html", "2 public.utf8-plain-text", "2 public.file-url"])
        XCTAssertEqual(contents?.isIncomplete, false)
        let text = await reader.read(.string, within: 1)
        XCTAssertEqual(texts(text), (1...3).map { ["\($0) public.utf8-plain-text"] })

        clipboard.clearContents()
        let nothing = await reader.read(within: 5)
        XCTAssertEqual(nothing?.items.isEmpty, true)
        XCTAssertEqual(nothing?.isIncomplete, false, "There was nothing to lose")
        XCTAssertEqual(time.count, 0)
    }

    /// Nothing of a picture or a table arrives, and a mark beside it is no content.
    func testAnAppThatNeverAnswersIsGivenUpAfterFiveSeconds() async {
        for types: [(Kind, String?)] in [[(.string, nil)], [(marker, ""), (.string, nil)]] {
            let clipboard = clipboard(), app = app()
            app.copy(to: clipboard, [types])
            let time = ClipboardSteps { _ in app.waiting == 1 }
            let contents = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: ClipboardReader.pasteLimit)
            XCTAssertEqual(time.count, 50)
            XCTAssertEqual(contents?.isIncomplete, true)
            XCTAssertEqual(contents?.items.flatMap { $0 }.allSatisfy(\.data.isEmpty), true)

            // Its thread still waits. The next reading has one of its own, and a late answer changes nothing.
            write("Copied next", to: clipboard)
            let idle = ClipboardSteps { _ in false }
            let next = await ClipboardReader(pasteboard: clipboard, pause: idle.pause).read(within: 5)
            XCTAssertEqual(texts(next), [["Copied next"]])
            XCTAssertEqual(app.waiting, 1)
            app.answer()
            XCTAssertEqual(clipboard.string(forType: .string), "Copied next")
        }
    }

    /// Text in system fields comes with a format that is produced only on request. Without it nothing is lost.
    func testWhatArrivedIsKeptInItsOrder() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard, [[(.tiff, nil), (.rtf, "Rich"), (.string, "Plain"), (.html, nil), (marker, nil)]])
        // A step that brought nothing adds a thread. The second one still brings the rich text.
        let time = ClipboardSteps { app.waiting == min(3, 1 + $0 / 2) }
        let contents = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5)
        XCTAssertEqual(time.count, 50)
        XCTAssertEqual(contents?.items.map { $0.map(\.type) }, [[.rtf, .string, marker]], "The mark comes back without content (AD-416)")
        XCTAssertEqual(texts(contents), [["Rich", "Plain", ""]])
        XCTAssertEqual(contents?.isIncomplete, false)
    }

    /// Several files copied at once: each one counts.
    func testOneItemWithoutAnyContentIsMissed() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard, [[(.string, "One"), (.tiff, nil)], [(.tiff, nil)], [(.tiff, nil), (.string, "Three")]])
        let time = ClipboardSteps { app.waiting == min(3, max(1, $0)) }
        let contents = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5)
        XCTAssertEqual(texts(contents), [["One"], ["Three"]])
        XCTAssertEqual(contents?.isIncomplete, true)
    }

    func testAnAppIsNeverAskedByMoreThanEightThreads() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard, [(0..<20).map { (Kind("glyvox.test.\($0)"), nil) }])
        let time = ClipboardSteps { app.waiting == min(8, $0 + 1) }
        _ = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5)
        XCTAssertEqual(app.waiting, ClipboardReader.maximumReaders)
    }

    func testAnAppThatAnswersInTimeIsReadInFull() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard, [[(.tiff, nil), (.string, "Plain")]])
        let time = ClipboardSteps(onStep: { if $0 == 20 { app.answer() } }, whileStuck: { _ in app.waiting == 1 })
        let contents = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5)
        XCTAssertEqual(time.count, 20)
        XCTAssertEqual(texts(contents), [["Produced at last", "Plain"]])
        XCTAssertEqual(contents?.isIncomplete, false)
    }

    /// The thread that waits does not notice that something else was copied, so the reader looks.
    func testSomethingCopiedMeanwhileIsReadInstead() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard)
        let time = ClipboardSteps(onStep: { if $0 == 3 { self.write("Newer", to: clipboard) } }, whileStuck: { _ in app.changeCount == clipboard.changeCount && app.waiting == 1 })
        let reader = ClipboardReader(pasteboard: clipboard, pause: time.pause)
        let contents = await reader.read(within: 5)
        XCTAssertEqual(texts(contents), [["Newer"]])
        XCTAssertEqual(contents?.isIncomplete, false)
        XCTAssertEqual(time.count, 3)
    }

    func testAReadingThatDoesNotFollowEndsWithTheChange() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard)
        let time = ClipboardSteps(onStep: { if $0 == 3 { self.write("Newer", to: clipboard) } }, whileStuck: { _ in app.waiting == 1 })
        let contents = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5, followsChanges: false)
        XCTAssertEqual(contents?.items.isEmpty, true)
        XCTAssertEqual(contents?.isIncomplete, false)
        XCTAssertEqual(time.count, 3)
    }

    func testTheLimitCoversEverythingCopiedMeanwhile() async {
        let clipboard = clipboard(), first = app(), second = app()
        first.copy(to: clipboard)
        var current = first
        let time = ClipboardSteps(onStep: { if $0 == 30 { second.copy(to: clipboard); current = second } }, whileStuck: { _ in current.waiting == 1 })
        let contents = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5)
        XCTAssertEqual(contents?.isIncomplete, true)
        XCTAssertEqual(time.count, 50)
    }

    /// What was copied in the last moment is still read, and needs no answer from anyone.
    func testSomethingCopiedInTheLastMomentIsStillRead() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard)
        let time = ClipboardSteps(onStep: { if $0 == 50 { self.write("Newer", to: clipboard) } }, whileStuck: { _ in app.changeCount == clipboard.changeCount && app.waiting == 1 })
        let contents = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5)
        XCTAssertEqual(texts(contents), [["Newer"]])
        XCTAssertEqual(time.count, 50)
    }

    func testAProgramThatKeepsCopyingCannotHoldUpTheReading() async {
        let clipboard = clipboard()
        var apps = [app()]
        apps[0].copy(to: clipboard)
        let time = ClipboardSteps(onStep: { _ in
            apps.append(self.app())
            apps[apps.count - 1].copy(to: clipboard)
        }, whileStuck: { _ in apps[apps.count - 1].waiting == 1 })
        let contents = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5)
        XCTAssertEqual(contents?.isIncomplete, true)
        XCTAssertLessThanOrEqual(time.count, 51)
    }

    func testCancellingEndsTheReadingAtOnce() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard)
        var reading: Task<ClipboardReader.Contents?, Never>?
        let time = ClipboardSteps(onStep: { if $0 == 2 { reading?.cancel() } }, whileStuck: { _ in app.waiting == 1 })
        reading = Task { await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5) }
        let contents = await reading?.value
        XCTAssertTrue(contents == nil)
        XCTAssertEqual(time.count, 2)
        XCTAssertEqual(clipboard.changeCount, app.changeCount)
    }

    /// Eight threads wait for an app for as long as it hangs. On threads that Swift tasks share, nothing
    /// else in Glyvox would go on, and a small Mac has no more than eight (AD-332).
    func testAnAppThatNeverAnswersHoldsNoSharedThread() async {
        let clipboard = clipboard(), app = app()
        app.copy(to: clipboard, [(0..<10).map { (Kind("glyvox.test.\($0)"), nil) }])
        let time = ClipboardSteps { app.waiting == min(8, $0 + 1) }
        await FewThreads.leave(1, atMost: 20) {
            _ = await ClipboardReader(pasteboard: clipboard, pause: time.pause).read(within: 5)
            await Task.detached {}.value
        }
        XCTAssertEqual(time.count, 50)
        XCTAssertEqual(app.waiting, 8)
    }

    /// AppKit does not promise that a clipboard may be read on one thread while another one empties and
    /// writes it. Glyvox relies on it, so this does it 1,000 times: no crash, and never old and new mixed.
    func testReadingWhileTheClipboardIsWritten() async {
        let clipboard = clipboard()
        let types: [Kind] = [.html, .string, marker]
        func write(_ round: Int) {
            clipboard.clearContents()
            XCTAssertTrue(clipboard.writeObjects((0..<2).map { index in
                let item = NSPasteboardItem()
                for type in types { item.setString("\(round).\(index).\(type.rawValue)." + String(repeating: "x", count: 2_000), forType: type) }
                return item
            }))
        }
        let reader = ClipboardReader(pasteboard: clipboard, pause: { try? await OperationDeadline.sleep($0) })
        var overlapping = 0, round = 0
        while overlapping < 1_000 {
            round += 1
            guard round <= 5_000 else { return XCTFail("Only \(overlapping) readings met a change") }
            var last = round * 10, hasEnded = false
            write(last)
            let reading = Task {
                defer { hasEnded = true }
                return await reader.read(within: 5)
            }
            // Lets the reading begin, then changes what it reads once or twice, unless it has ended.
            await Task.yield()
            if !hasEnded {
                overlapping += 1
                for _ in 0...(round % 2) { last += 1; write(last) }
            }
            let contents = await reading.value
            let expected = (0..<2).map { index in types.map { "\(last).\(index).\($0.rawValue)." + String(repeating: "x", count: 2_000) } }
            guard texts(contents) == expected, contents?.isIncomplete == false else {
                return XCTFail("Round \(round) read \(texts(contents)?.map { $0.map { String($0.prefix(40)) } } ?? [])")
            }
        }
    }
}
#endif
