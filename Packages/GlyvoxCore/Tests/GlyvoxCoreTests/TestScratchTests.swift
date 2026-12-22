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
