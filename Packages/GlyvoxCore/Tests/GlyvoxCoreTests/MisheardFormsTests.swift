import XCTest
@testable import GlyvoxCore

/// AD-351: the iPhone's one field for several misheard forms took only the ASCII comma, so a list
/// typed with a Chinese or Japanese keyboard became one form that never matched anything.
@MainActor
final class MisheardFormsTests: XCTestCase {
    func testEveryKeyboardsSeparatorsSplitTheList() {
        let lists = [
            "clip box, glee vox", "clip box，glee vox", "clip box、glee vox", "clip box;glee vox", "clip box；glee vox",
            "clip box\nglee vox", "clip box\r\nglee vox", " ，clip box ， 、\n glee vox；; ",
        ]
        for list in lists {
            XCTAssertEqual(DictionaryStore.misheardForms(in: list), ["clip box", "glee vox"], list.debugDescription)
        }
        XCTAssertEqual(DictionaryStore.misheardForms(in: "格利福斯、格力沃克斯，glee vox"), ["格利福斯", "格力沃克斯", "glee vox"])
        XCTAssertEqual(DictionaryStore.misheardForms(in: " ，、; \n"), [])
        // Marks that belong to a word stay.
        XCTAssertEqual(DictionaryStore.misheardForms(in: "node.js, C/C++, l'app"), ["node.js", "C/C++", "l'app"])
    }

    func testATypedListIsSavedWithoutRepeatsAndReplacesEachForm() throws {
        let folder = TestScratch.directory.appendingPathComponent("misheard-forms-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DictionaryStore(directory: folder)
        store.add(spelling: "Glyvox", misheardAs: DictionaryStore.misheardForms(in: "格利福斯、glee vox，Glyvox；glee vox"))
        XCTAssertEqual(DictionaryStore(directory: folder).entries.map(\.aliases), [["格利福斯", "glee vox"]])

        // What an earlier version saved as one form comes apart when it is saved again.
        let id = try XCTUnwrap(store.entries.first?.id)
        store.edit(id: id, spelling: "Glyvox", misheardAs: ["格利福斯、glee vox"])
        XCTAssertEqual(store.entries.first?.aliases, ["格利福斯、glee vox"])
        let shown = try XCTUnwrap(store.entries.first).aliases.joined(separator: ", ")
        store.edit(id: id, spelling: "Glyvox", misheardAs: DictionaryStore.misheardForms(in: shown))
        let saved = DictionaryStore(directory: folder).entries
        XCTAssertEqual(saved.map(\.aliases), [["格利福斯", "glee vox"]])
        XCTAssertEqual(DictionaryPostProcessor.apply("打開格利福斯", entries: saved), "打開Glyvox")
    }
}
