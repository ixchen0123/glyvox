#if os(macOS)
import XCTest
@testable import GlyvoxCore

/// Reset looks whether what it deleted is gone (AD-346). Everything here is disposable: settings
/// files in the test folder, never this Mac's preferences.
final class PreferenceResetTests: XCTestCase {
    private let marks = Set(AppResetAdapters.resetMarks.keys)

    /// A stand-in for macOS: what it answers and what the file holds.
    private final class Settings {
        var live: Set<String> = ["settings.asr", "settings.llm"], file: Set<String> = ["settings.asr", "settings.llm"]
        var clears = 0
        /// What each clearing does. More of them work as they should.
        var effects: [(Settings) -> Void] = []
        var looks = 0
        var onLook: (Settings, Int) -> Void = { _, _ in }
    }

    private func reset(_ settings: Settings) -> PreferenceReset {
        var reset = PreferenceReset()
        let marks = marks
        reset.clear = { _ in
            defer { settings.clears += 1 }
            if settings.clears < settings.effects.count { settings.effects[settings.clears](settings) } else { (settings.live, settings.file) = (marks, marks) }
        }
        reset.names = { _ in
            settings.looks += 1
            settings.onLook(settings, settings.looks)
            return (settings.live, settings.file)
        }
        return reset
    }

    func testClearedSettingsAreClearedOnce() throws {
        let settings = Settings()
        XCTAssertEqual(try reset(settings).run(["fixture"]), [])
        XCTAssertEqual(settings.clears, 1)
    }

    func testSettingsLeftAreClearedOnceMoreAndReported() throws {
        let nothing: (Settings) -> Void = { _ in }
        let marks = marks
        let cases: [(name: String, effect: (Settings) -> Void, left: Int)] = [
            ("no effect", nothing, 2 + marks.count),
            ("only the file stayed", { $0.live = marks }, 2),
            ("written back", { $0.live = marks.union(["settings.asr"]); $0.file = marks }, 1),
            ("the marks are missing", { $0.live = []; $0.file = [] }, marks.count),
        ]
        for (name, effect, left) in cases {
            let once = Settings()
            once.effects = [effect]
            XCTAssertEqual(try reset(once).run(["fixture"]), [.init(domain: "fixture", left: left, leftOnSecondLook: left)], name)
            XCTAssertEqual(once.clears, 2, name)
            XCTAssertEqual(once.live.union(once.file), marks, name)

            let twice = Settings()
            twice.effects = [effect, effect]
            XCTAssertThrowsError(try reset(twice).run(["fixture"]), name) {
                XCTAssertEqual($0.localizedDescription, CleanupError.settingsStay.localizedDescription)
            }
            XCTAssertEqual(twice.clears, 2, name)
            // Retry.
            XCTAssertEqual(try reset(twice).run(["fixture"]), [], name)
        }
    }

    /// Tells a look that was too early from settings that stayed.
    func testASecondLookIsReported() throws {
        let settings = Settings()
        let marks = marks
        settings.effects = [{ _ in }]
        settings.onLook = { settings, look in if look == 2 { (settings.live, settings.file) = (marks, marks) } }
        XCTAssertEqual(try reset(settings).run(["fixture"]), [.init(domain: "fixture", left: 2 + marks.count, leftOnSecondLook: 0)])
    }

    /// One domain that stays does not keep the others.
    func testEveryDomainIsCleared() {
        var cleared: [String] = []
        var reset = PreferenceReset()
        let marks = marks
        reset.clear = { cleared.append($0) }
        reset.names = { $0 == "stays" ? (["settings.asr"], []) : (marks, marks) }
        XCTAssertThrowsError(try reset.run(["stays", "goes"]))
        XCTAssertEqual(cleared, ["stays", "stays", "goes"])
    }

    /// With the real `UserDefaults`: macOS reports no failure in any of these.
    func testAFileThatCannotBeWrittenIsNoticed() throws {
        enum Trouble: CaseIterable { case none, lockedFile, lockedFolder }
        for trouble in Trouble.allCases {
            let suite = "glyvox-preference-reset-\(UUID().uuidString)", domain = TestScratch.domain(suite)
            let file = domain + ".plist", folder = (domain as NSString).deletingLastPathComponent
            defer { TestScratch.removeDefaults(suite) }
            let defaults = TestScratch.defaults(suite)
            defaults.set("private", forKey: "settings.asr")
            CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            XCTAssertEqual(PreferenceReset.namesInFile(of: domain), ["settings.asr"])
            func release() {
                chflags(file, 0)
                chmod(folder, 0o700)
            }
            defer { release() }
            switch trouble {
            case .none: break
            case .lockedFile: XCTAssertEqual(chflags(file, UInt32(UF_IMMUTABLE)), 0)
            case .lockedFolder: XCTAssertEqual(chmod(folder, 0o500), 0)
            }
            if trouble == .none {
                XCTAssertEqual(try PreferenceReset().run([domain]), [])
            } else {
                XCTAssertThrowsError(try PreferenceReset().run([domain]), "\(trouble)")
                release()
                XCTAssertNoThrow(try PreferenceReset().run([domain]), "Retry after \(trouble)")
            }
            XCTAssertEqual(PreferenceReset.namesInFile(of: domain), marks, "\(trouble)")
            XCTAssertNil(TestScratch.defaults(suite).string(forKey: "settings.asr"), "\(trouble)")
        }
    }

    /// Files written while the folder is emptied go too, and what stays is not called gone.
    func testTheFolderIsLookedAtAgain() throws {
        // (files that come back after a deletion, whether the folder is empty in the end)
        for (count, isEmpty) in [(0, true), (1, true), (9, false)] {
            let folder = TestScratch.directory.appendingPathComponent("glyvox-reset-files-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["profiles.json", "cleanup.json", ".glyvox-data.lock"] { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
            var left = count
            let remove: (URL) throws -> Void = { url in
                try FileManager.default.removeItem(at: url)
                if left > 0 { left -= 1; try Data("x".utf8).write(to: url) }
            }
            if isEmpty {
                XCTAssertNoThrow(try ManagedDataFiles.resetContents(in: folder, remove: remove))
            } else {
                XCTAssertThrowsError(try ManagedDataFiles.resetContents(in: folder, remove: remove)) {
                    XCTAssertEqual($0.localizedDescription, CleanupError.filesStay.localizedDescription)
                }
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            XCTAssertEqual(names, [".glyvox-data.lock", "cleanup.json"] + (isEmpty ? [] : ["profiles.json"]))
        }
    }

    /// Copies of an unreadable file hold what people said. A folder that cannot be listed is not one without them.
    func testCopiesThatCannotBeListedAreNotCalledGone() throws {
        let folder = TestScratch.directory.appendingPathComponent("glyvox-reset-copies-\(UUID().uuidString)")
        defer { chmod(folder.path, 0o700); try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("list.json")
        XCTAssertNoThrow(try UnreadableFile.removeCopies(of: file), "No folder, no copies")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("list.unreadable-1.json")
        try Data("x".utf8).write(to: copy)
        chmod(folder.path, 0o300)
        XCTAssertThrowsError(try UnreadableFile.removeCopies(of: file))
        chmod(folder.path, 0o700)
        XCTAssertNoThrow(try UnreadableFile.removeCopies(of: file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }
}
#endif
