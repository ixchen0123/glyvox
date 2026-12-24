import XCTest

final class TestScratchTests: XCTestCase {
    private let standard = FileManager.default.temporaryDirectory
    private let bundle = Bundle(for: TestScratchTests.self).bundleURL

    func testFilesStayInTheSystemFolderWhenEverythingSharesItsVolume() {
        XCTAssertNil(TestScratch.folder(standard: standard, anchors: [bundle, standard]) { _ in "internal" })
        XCTAssertNil(TestScratch.folder(standard: standard, anchors: [bundle]) { $0 == self.standard ? "internal" : nil },
                     "A path that no longer exists has no volume")
    }

    func testFilesFollowABundleOrCheckoutOnAnotherVolume() throws {
        let checkout = URL(fileURLWithPath: #filePath)
        let folder = try XCTUnwrap(TestScratch.folder(standard: standard, anchors: [bundle, checkout]) {
            $0 == checkout ? "external" : "internal"
        })
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(TestScratch.volume(folder), TestScratch.volume(checkout))
        XCTAssertTrue(FileManager.default.isWritableFile(atPath: folder.path))
    }

    /// AD-302: settings are really saved and found again, and never reach ~/Library/Preferences.
    func testSettingsAreSavedInTheScratchFolderAndGoWithIt() async throws {
        let suite = "glyvox.scratch-test.\(UUID().uuidString)"
        let file = URL(fileURLWithPath: TestScratch.domain(suite) + ".plist")
        XCTAssertTrue(file.path.hasPrefix(TestScratch.directory.path + "/"))
        TestScratch.defaults(suite).set("kept", forKey: "key")
        XCTAssertEqual(TestScratch.defaults(suite).string(forKey: "key"), "kept")
        XCTAssertNil(TestScratch.defaults(suite + ".other").string(forKey: "key"))
        // macOS writes the file on its own time, within a second or so.
        let deadline = ContinuousClock.now + .seconds(20)
        while !FileManager.default.fileExists(atPath: file.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(NSDictionary(contentsOf: file)?["key"] as? String, "kept")
        TestScratch.removeDefaults(suite)
        TestScratch.removeDefaults(suite + ".other")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        XCTAssertNil(TestScratch.defaults(suite).string(forKey: "key"))
        TestScratch.removeDefaults(suite)
        let library = try FileManager.default.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("Preferences/\(suite).plist").path))
    }

    func testOnlyFoldersOfEndedProcessesAreAbandoned() throws {
        let files = FileManager.default
        let root = TestScratch.directory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let links = root.appendingPathComponent("links"), running = String(getpid()), crashed = String(ended.processIdentifier)
        try files.createDirectory(at: links, withIntermediateDirectories: true)
        for name in [running, crashed, "notes"] {
            let folder = root.appendingPathComponent("folder-" + name)
            try files.createDirectory(at: folder.appendingPathComponent("data"), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: links.appendingPathComponent(name), withDestinationURL: folder)
        }
        TestScratch.removeAbandoned(in: links)
        XCTAssertEqual(try Set(files.contentsOfDirectory(atPath: links.path)), [running, "notes"])
        XCTAssertEqual(try Set(files.contentsOfDirectory(atPath: root.path)), ["links", "folder-" + running, "folder-notes"])
    }
}
