#if os(macOS)
import XCTest
@testable import GlyvoxCore

/// Reset looks whether what it deleted is gone (AD-346). Everything here is disposable: settings
/// files in the test folder, never this Mac's preferences.
@MainActor
final class PreferenceResetTests: XCTestCase {
    private let marks = Set(AppResetAdapters.resetMarks.keys)

    /// A stand-in for macOS: what it answers and what the file holds.
    @MainActor
    private final class Settings {
        var live: Set<String> = ["settings.asr", "settings.llm"], file: Set<String> = ["settings.asr", "settings.llm"]
        var clears = 0
        /// What each clearing does. More of them work as they should.
        var effects: [(Settings) -> Void] = []
        /// Every wait asked for. None of them takes time here.
        var waits: [Duration] = []
        /// What happens during a wait, by its number.
        var onWait: (Settings, Int) -> Void = { _, _ in }
    }

    private func reset(_ settings: Settings) -> PreferenceReset {
        var reset = PreferenceReset()
        let marks = marks
        reset.clear = { _ in
            defer { settings.clears += 1 }
            if settings.clears < settings.effects.count { settings.effects[settings.clears](settings) } else { (settings.live, settings.file) = (marks, marks) }
        }
        reset.names = { _ in (settings.live, settings.file) }
        reset.pause = { settings.waits.append($0); settings.onWait(settings, settings.waits.count) }
        return reset
    }

    func testClearedSettingsAreClearedOnceWithoutWaiting() async throws {
        let settings = Settings()
        let found = try await reset(settings).run(["fixture"])
        XCTAssertEqual(found, [])
        XCTAssertEqual(settings.clears, 1)
        XCTAssertEqual(settings.waits, [])
    }

    func testSettingsLeftAreClearedOnceMoreAndReported() async throws {
        let marks = marks
        let cases: [(name: String, effect: (Settings) -> Void, left: Int)] = [
            ("no effect", { _ in }, 2 + marks.count),
            ("only the file stayed", { $0.live = marks }, 2),
            ("written back", { $0.live = marks.union(["settings.asr"]); $0.file = marks }, 1),
            ("the marks are missing", { $0.live = []; $0.file = [] }, marks.count),
        ]
        for (name, effect, left) in cases {
            let once = Settings()
            once.effects = [effect]
            let found = try await reset(once).run(["fixture"])
            XCTAssertEqual(found, [.init(domain: "fixture", atOnce: left, afterWaiting: left)], name)
            XCTAssertEqual(once.clears, 2, name)
            XCTAssertEqual(once.live.union(once.file), marks, name)

            let twice = Settings()
            twice.effects = [effect, effect]
            do {
                try await reset(twice).run(["fixture"])
                XCTFail(name)
            } catch { XCTAssertEqual(error.localizedDescription, CleanupError.settingsStay.localizedDescription, name) }
            XCTAssertEqual(twice.clears, 2, name)
            // Two rounds of half a second, or of the thirteen that only a file may be late.
            XCTAssertEqual(twice.waits.reduce(.zero, +), name == "only the file stayed" ? .seconds(26) : .seconds(1), name)
            // Retry.
            let retried = try await reset(twice).run(["fixture"])
            XCTAssertEqual(retried, [], name)
        }
    }

    /// macOS writes the file up to ten seconds after a change: that worked, and nothing is cleared twice.
    func testAFileWrittenLateIsNoFailure() async throws {
        let marks = marks
        let all = PreferenceReset.waits + PreferenceReset.fileWaits
        XCTAssertGreaterThan(all.reduce(.zero, +), .seconds(12), "The file may be ten seconds late")
        for last in [1, PreferenceReset.waits.count, all.count] {
            let settings = Settings()
            settings.effects = [{ $0.live = marks }]
            settings.onWait = { if $1 == last { $0.file = marks } }
            let found = try await reset(settings).run(["fixture"])
            XCTAssertEqual(found, [.init(domain: "fixture", atOnce: 2, afterWaiting: 0)])
            XCTAssertEqual(settings.clears, 1)
            XCTAssertEqual(settings.waits.count, last, "It goes on as soon as the file is clean")
        }
    }

    /// What a real settings file does: macOS answers at once and writes the file ten seconds after
    /// the change before. No time passes here.
    func testAFileTenSecondsLateCompletesReset() async throws {
        let settings = Settings(), marks = marks
        var clock = Duration.zero
        settings.effects = [{ $0.live = marks }]
        settings.onWait = { settings, _ in
            clock += settings.waits.last ?? .zero
            if clock >= .seconds(10) { settings.file = marks }
        }
        let found = try await reset(settings).run(["fixture"])
        XCTAssertEqual(found, [.init(domain: "fixture", atOnce: 2, afterWaiting: 0)])
        XCTAssertEqual(settings.clears, 1)
        XCTAssertGreaterThanOrEqual(clock, .seconds(10))
        XCTAssertLessThan(clock, .seconds(11), "It goes on as soon as the file is clean")
    }

    /// A file that never changes ends the step in time, keeps the cleanup's record and leaves Retry,
    /// which repeats this step alone, also in a copy opened later.
    func testAFileThatIsNeverWrittenOffersRetry() async {
        let folder = TestScratch.directory.appendingPathComponent("glyvox-reset-late-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = Settings(), marks = marks
        var clock = Duration.zero, filesRemoved = 0
        settings.effects = Array(repeating: { $0.live = marks }, count: 2)
        settings.onWait = { settings, _ in clock += settings.waits.last ?? .zero }
        let steps = [DataCleanupCoordinator.Step("files", title: "Files") { filesRemoved += 1 },
                     .init("settings", title: "Settings") { try await self.reset(settings).run(["fixture"]) }]

        let cleanup = DataCleanupCoordinator(directory: folder)
        await cleanup.execute(.reset, prepare: {}, steps: steps)
        XCTAssertEqual(cleanup.error, CleanupError.settingsStay.localizedDescription)
        XCTAssertEqual(cleanup.pendingScope, .reset, "Not complete before it was looked at")
        XCTAssertNil(cleanup.finishedScope)
        XCTAssertTrue(cleanup.canStop)
        XCTAssertLessThanOrEqual(clock, .seconds(26))

        // Retry, here in a copy opened later, which reads the record from disk.
        let next = DataCleanupCoordinator(directory: folder)
        XCTAssertEqual(next.pendingScope, .reset)
        XCTAssertEqual(next.completedSteps, ["files"])
        await next.execute(.reset, prepare: {}, steps: steps)
        XCTAssertNil(next.error)
        XCTAssertEqual(next.finishedScope, .reset)
        XCTAssertEqual(filesRemoved, 1)
        XCTAssertEqual(settings.file, marks)
    }

    /// AppKit saves the window's position while Glyvox stays open. It is not what Reset left behind.
    func testWhatIsWrittenAfterTheOldSettingsAreGoneIsNoFailure() async throws {
        let marks = marks, window = "NSWindow Frame main"
        let settings = Settings()
        settings.live.insert(window); settings.file.insert(window)
        settings.effects = [{ $0.live = marks; $0.file = marks.union(["settings.asr"]) }]
        settings.onWait = { settings, count in
            settings.live = marks.union([window])
            settings.file = count == 1 ? marks.union(["settings.asr", window]) : marks.union([window])
        }
        let found = try await reset(settings).run(["fixture"])
        XCTAssertEqual(found, [.init(domain: "fixture", atOnce: 1, afterWaiting: 0)])
        XCTAssertEqual(settings.clears, 1)
        // Retry begins by clearing it as well.
        settings.onWait = { _, _ in }
        let again = try await reset(settings).run(["fixture"])
        XCTAssertEqual(again, [])
        XCTAssertEqual(settings.live.union(settings.file), marks)
    }

    /// The same position, saved while its old one is still in the late file, in both rounds.
    func testAWindowMovedWhileTheFileIsLateIsNoFailure() async throws {
        let marks = marks, window = "NSWindow Frame main"
        for rounds in [1, 2] {
            let settings = Settings()
            var clock = Duration.zero
            settings.file.insert(window); settings.live.insert(window)
            // In the case with two rounds, macOS still answers with a setting after the first clearing.
            settings.effects = [{ $0.live = rounds == 1 ? marks : marks.union(["settings.asr"]) }, { $0.live = marks }]
            settings.onWait = { settings, _ in
                clock += settings.waits.last ?? .zero
                settings.live.insert(window)
                if clock >= .seconds(10) { settings.file = settings.live }
            }
            let found = try await reset(settings).run(["fixture"])
            XCTAssertEqual(settings.clears, rounds)
            // The two settings. The window's position is new.
            XCTAssertEqual(found, [.init(domain: "fixture", atOnce: 3, afterWaiting: rounds == 1 ? 0 : 2)])
            XCTAssertEqual(settings.file, marks.union([window]))
        }
    }

    /// Where the file could not be written, macOS may read the old settings from it again. They look
    /// gone at first and are not: Reset must not call that new.
    func testSettingsReadFromTheFileAgainAreAFailure() async throws {
        let settings = Settings(), marks = marks
        settings.effects = Array(repeating: { $0.live = marks }, count: 2)
        settings.onWait = { settings, _ in if settings.waits.count % 7 == 0 { settings.live = settings.file } }
        do {
            try await reset(settings).run(["fixture"])
            XCTFail("The old settings are still there")
        } catch { XCTAssertEqual(error.localizedDescription, CleanupError.settingsStay.localizedDescription) }
        XCTAssertEqual(settings.clears, 2)
        // Retry, once the file can be written.
        settings.onWait = { _, _ in }
        let retried = try await reset(settings).run(["fixture"])
        XCTAssertEqual(retried, [])
        XCTAssertEqual(settings.live.union(settings.file), marks)
    }

    /// One domain that stays keeps neither the others nor the person waiting longer.
    func testEveryDomainIsClearedWithinTheSameSecond() async {
        var cleared: [String] = [], waited = Duration.zero
        var reset = PreferenceReset()
        let marks = marks
        reset.clear = { cleared.append($0) }
        reset.names = { $0 == "goes" ? (marks, marks) : (["settings.asr"], []) }
        reset.pause = { waited += $0 }
        do {
            try await reset.run(["stays", "goes", "stays too"])
            XCTFail("Settings stayed")
        } catch {}
        XCTAssertEqual(cleared, ["stays", "goes", "stays too", "stays", "stays too"])
        XCTAssertEqual(waited, .seconds(1))
    }

    /// With the real `UserDefaults`: macOS reports no failure in any of these.
    func testAFileThatCannotBeWrittenIsNoticed() async throws {
        enum Trouble: CaseIterable { case none, lockedFile, lockedFolder }
        for trouble in Trouble.allCases {
            let suite = "glyvox-preference-reset-\(UUID().uuidString)", domain = TestScratch.domain(suite)
            let file = domain + ".plist", folder = (domain as NSString).deletingLastPathComponent
            defer { TestScratch.removeDefaults(suite) }
            let defaults = TestScratch.defaultsOnDisk(suite)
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
            var reset = PreferenceReset()
            if trouble != .none {
                reset.pause = { _ in }
                do {
                    try await reset.run([domain])
                    XCTFail("\(trouble)")
                } catch { XCTAssertEqual(error.localizedDescription, CleanupError.settingsStay.localizedDescription) }
                release()
                reset = PreferenceReset()
            }
            // At once, or as Retry.
            try await reset.run([domain])
            XCTAssertEqual(PreferenceReset.namesInFile(of: domain), marks, "\(trouble)")
            XCTAssertNil(TestScratch.defaultsOnDisk(suite).string(forKey: "settings.asr"), "\(trouble)")
        }
    }

    /// AD-358: a folder that cannot be entered may still hold the settings.
    func testAFileThatCannotBeReachedIsNotCleared() throws {
        let folder = TestScratch.directory.appendingPathComponent("glyvox-reset-blocked-\(UUID().uuidString)")
        let domain = folder.appendingPathComponent("fixture").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { chmod(folder.path, 0o700); try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(PreferenceReset.namesInFile(of: domain), [])
        try PropertyListSerialization.data(fromPropertyList: ["settings.asr": "private"], format: .binary, options: 0)
            .write(to: URL(fileURLWithPath: domain + ".plist"))
        XCTAssertEqual(PreferenceReset.namesInFile(of: domain), ["settings.asr"])
        XCTAssertEqual(chmod(folder.path, 0), 0)
        XCTAssertEqual(PreferenceReset.namesInFile(of: domain), ["unreadable file"])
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
