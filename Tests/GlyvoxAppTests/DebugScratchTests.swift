import XCTest

final class DebugScratchTests: XCTestCase {
    /// AD-343: what a stopped Debug tool left goes; an open preview and unknown files stay.
    func testOnlyFoldersOfEndedProcessesAreRemoved() throws {
        let files = FileManager.default
        let root = TestScratch.directory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let anotherUsers = "1", running = String(getpid())
        for name in [running, anotherUsers, String(ended.processIdentifier), "notes", "-1", "0"] {
            try files.createDirectory(at: root.appendingPathComponent(name + "/preview"), withIntermediateDirectories: true)
        }
        DebugScratch.removeAbandoned(in: root)
        XCTAssertEqual(try Set(files.contentsOfDirectory(atPath: root.path)), [running, anotherUsers, "notes", "-1", "0"])
        DebugScratch.removeAbandoned(in: root.appendingPathComponent("missing"))
    }

    func testSampleDataAndSettingsShareTheFolderOfTheProcess() {
        let own = "/glyvox-debug/\(getpid())/"
        XCTAssertTrue(DebugScratch.directory("preview").path.hasSuffix(own + "preview"))
        XCTAssertTrue(DebugScratch.domain("suite").hasSuffix(own + "settings/suite/preferences"))
    }
}
