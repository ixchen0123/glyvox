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
    func testSettingsOnDiskAreSavedInTheScratchFolderAndGoWithIt() async throws {
        let suite = "glyvox.scratch-test.\(UUID().uuidString)"
        let file = URL(fileURLWithPath: TestScratch.domain(suite) + ".plist")
        XCTAssertTrue(file.path.hasPrefix(TestScratch.directory.path + "/"))
        TestScratch.defaultsOnDisk(suite).set("kept", forKey: "key")
        XCTAssertEqual(TestScratch.defaultsOnDisk(suite).string(forKey: "key"), "kept")
        XCTAssertNil(TestScratch.defaultsOnDisk(suite + ".other").string(forKey: "key"))
        // macOS writes the file on its own time, within a second or so.
        let deadline = ContinuousClock.now + .seconds(20)
        while !FileManager.default.fileExists(atPath: file.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(NSDictionary(contentsOf: file)?["key"] as? String, "kept")
        TestScratch.removeDefaults(suite)
        TestScratch.removeDefaults(suite + ".other")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        XCTAssertNil(TestScratch.defaultsOnDisk(suite).string(forKey: "key"))
        TestScratch.removeDefaults(suite)
        let library = try FileManager.default.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("Preferences/\(suite).plist").path))
    }

    /// AD-356: a test must not pass or fail because its settings are in memory.
    func testSettingsInMemoryAnswerLikeThoseOnDisk() throws {
        /// Everything a caller can see, as text.
        func answers(_ open: (String) -> UserDefaults) -> [String] {
            let suite = "glyvox.scratch-test.\(UUID().uuidString)", defaults = open(suite)
            defer { TestScratch.removeDefaults(suite); TestScratch.removeDefaults(suite + ".other") }
            let changed = NSMutableArray(array: ["a"])
            defaults.set(changed, forKey: "changed later")
            changed.add("b")
            defaults.set(true, forKey: "bool")
            defaults.set(7, forKey: "integer")
            defaults.set(0.25, forKey: "double")
            defaults.set(Float(1.5), forKey: "float")
            defaults.set(URL(string: "https://example.com/a"), forKey: "url")
            let values: [(String, Any)] = [
                ("yes", "YES"), ("true", "true"), ("one", "1"), ("no", "no"), ("number as text", "12"),
                ("words", "twelve"), ("empty", ""), ("data", Data([1, 2])), ("no data", Data()), ("date", Date(timeIntervalSince1970: 1.5)), ("list", ["a", "b"]),
                ("numbers", [1, 2]), ("mixed", ["a", 1] as [Any]), ("nested", ["a": ["b": [1, true]]]),
            ]
            for (key, value) in values { defaults.set(value, forKey: key) }
            defaults.set("old", forKey: "replaced")
            defaults.set("new", forKey: "replaced")
            for key in ["set to nil", "removed"] { defaults.set(1, forKey: key) }
            defaults.set(nil as Any?, forKey: "set to nil")
            defaults.removeObject(forKey: "removed")
            defaults.removeObject(forKey: "never there")
            defaults.register(defaults: ["glyvox.scratch-test.registered": 3, "integer": 9])

            let own = ["changed later", "bool", "integer", "double", "float", "url", "replaced", "set to nil", "removed", "never there"] + values.map(\.0)
            func text(_ value: Any?) -> String {
                guard let value, let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) else { return "none" }
                return String(decoding: data, as: UTF8.self)
            }
            func read(_ defaults: UserDefaults) -> [String] {
                (own + ["glyvox.scratch-test.registered", "AppleLanguages"]).map { key in
                    let url = key == "url" ? "\(String(describing: defaults.url(forKey: key)))" : ""
                    // How a URL is archived is macOS's own business.
                    let object = key == "url" ? "" : text(defaults.object(forKey: key))
                    return "\(key): \(defaults.bool(forKey: key)) \(defaults.integer(forKey: key)) \(defaults.float(forKey: key)) "
                        + "\(defaults.double(forKey: key)) \(String(describing: defaults.string(forKey: key))) \(String(describing: defaults.data(forKey: key))) "
                        + "\(String(describing: defaults.array(forKey: key))) \(String(describing: defaults.stringArray(forKey: key))) "
                        + "\(text(defaults.dictionary(forKey: key))) \(url) \(object)"
                }
            }
            let all = defaults.dictionaryRepresentation()
            var found = read(defaults) + ["again"] + read(open(suite)) + ["another suite"] + read(open(suite + ".other"))
            found.append("all: \(own.filter { all[$0] != nil }) \(all["AppleLanguages"] != nil)")
            TestScratch.removeDefaults(suite)
            return found + ["emptied"] + read(open(suite))
        }
        let memory = answers { MemoryDefaults($0) }, disk = answers { TestScratch.defaultsOnDisk($0) }
        XCTAssertEqual(memory.count, disk.count)
        for (memory, disk) in zip(memory, disk) { XCTAssertEqual(memory, disk) }
        XCTAssertTrue(memory.contains { $0.hasPrefix("integer: true 7 7.0 7.0 ") }, "\(memory)")
    }

    func testOneSuiteIsEitherInMemoryOrOnDisk() {
        let suite = "glyvox.scratch-test.\(UUID().uuidString)"
        _ = MemoryDefaults(suite)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TestScratch.domain(suite) + ".plist"))
        XCTExpectFailure("The same name on disk is another set of settings") { _ = TestScratch.defaultsOnDisk(suite) }
        TestScratch.removeDefaults(suite)
        XCTExpectFailure("Only macOS has domains") { MemoryDefaults(suite).removePersistentDomain(forName: TestScratch.domain(suite)) }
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
