import GlyvoxControl
import XCTest

/// Settings > Command line and AI agents, with installers that touch only disposable folders.
@MainActor
final class CommandLineSetupTests: XCTestCase {
    private struct Refused: LocalizedError { var errorDescription: String? { "No writable folder" } }

    func testInstallingReplacesTheStatusAndAFailureStaysOnItsOwnRow() async {
        let setup = CommandLineSetup(installer: .init(
            status: { $0 == .codex ? .blocked(path: "/fixture/codex") : .notInstalled },
            install: { target in
                if target == .command { throw Refused() }
                return .installed(path: "/fixture/\(target.rawValue)")
            }))
        XCTAssertTrue(setup.statuses.isEmpty)

        await setup.refresh()
        XCTAssertEqual(setup.statuses, [.command: .notInstalled, .claudeCode: .notInstalled, .codex: .blocked(path: "/fixture/codex")])

        await setup.install(.claudeCode)
        XCTAssertEqual(setup.statuses[.claudeCode], .installed(path: "/fixture/claudeCode"))
        XCTAssertTrue(setup.failures.isEmpty)

        await setup.install(.command)
        XCTAssertEqual(setup.statuses[.command], .notInstalled)
        XCTAssertEqual(setup.failures, [.command: "No writable folder"])
        XCTAssertNil(setup.installing)

        // Looking again without a change on disk keeps the reason on screen.
        await setup.refresh()
        XCTAssertEqual(setup.failures, [.command: "No writable folder"])
    }

    // MARK: - The real installers, in a disposable folder

    private var folder: URL!

    override func setUp() async throws {
        // The system folder, not TestScratch: the installer refuses an app below /Volumes.
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("glyvox-command-line-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    @discardableResult
    private func file(_ path: String, _ text: String = "") throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Never the default folders: these tests write only inside `folder`.
    private func command(tool: URL, folders: [String]) -> CommandInstaller {
        var installer = CommandInstaller(tool: tool, home: folder.appendingPathComponent("home"), searchPath: [])
        installer.folders = folders.map { folder.appendingPathComponent($0, isDirectory: true) }
        return installer
    }

    func testTheCommandRowFollowsTheLinkOnDisk() async throws {
        let tool = try file("New/Glyvox.app/Contents/Helpers/glyvox")
        let old = try file("Old/Glyvox.app/Contents/Helpers/glyvox")
        let link = folder.appendingPathComponent("bin/glyvox")
        let setup = CommandLineSetup(installer: .init(command: command(tool: tool, folders: ["bin"])))
        XCTAssertEqual(setup.targets, [.command])

        await setup.refresh()
        XCTAssertEqual(setup.statuses, [.command: .notInstalled])
        XCTAssertFalse(FileManager.default.fileExists(atPath: link.deletingLastPathComponent().path), "Looking creates nothing")

        await setup.install(.command)
        XCTAssertEqual(setup.statuses[.command], .installed(path: link.path))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), tool.path)

        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old)
        await setup.refresh()
        XCTAssertEqual(setup.statuses[.command], .outdated(path: link.path))
        await setup.install(.command)
        XCTAssertEqual(setup.statuses[.command], .installed(path: link.path))

        // Another program's file stays, and the row offers to show it.
        try FileManager.default.removeItem(at: link)
        try file("bin/glyvox", "another program")
        await setup.refresh()
        await setup.install(.command)
        XCTAssertEqual(setup.statuses[.command], .blocked(path: link.path))
        XCTAssertTrue(setup.failures.isEmpty)
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "another program")
    }

    func testFailuresUseTheInterfacesOwnWords() async throws {
        let tool = try file("Glyvox.app/Contents/Helpers/glyvox")
        try file("file", "not a folder")
        let blocked = CommandLineSetup(installer: .init(command: command(tool: tool, folders: ["file/bin"])))
        await blocked.install(.command)
        XCTAssertEqual(blocked.failures[.command], CommandLineSetup.Installer.Failure.noCommandFolder.localizedDescription)

        let image = URL(fileURLWithPath: "/Volumes/Glyvox/Glyvox.app/Contents/Helpers/glyvox")
        let temporary = CommandLineSetup(installer: .init(command: command(tool: image, folders: ["bin"])))
        await temporary.install(.command)
        XCTAssertEqual(temporary.failures[.command], CommandLineSetup.Installer.Failure.temporaryCopy.localizedDescription)
    }

    func testOnlyWhatTheAppContainsIsOffered() async throws {
        let app = folder.appendingPathComponent("Glyvox.app")
        let nothing = await CommandLineSetup.bundled(app)
        XCTAssertNil(nothing)

        let info = ["CFBundleIdentifier": "fixture", "CFBundleExecutable": "Glyvox", "CFBundleShortVersionString": "1"]
        let plist = try file("Glyvox.app/Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
        let tool = try file("Glyvox.app/Contents/Helpers/glyvox")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let commandOnly = await CommandLineSetup.bundled(app)
        XCTAssertEqual(commandOnly?.targets, [.command])

        try file("Glyvox.app/Contents/Resources/skills/glyvox/SKILL.md")
        let everything = await CommandLineSetup.bundled(app)
        XCTAssertEqual(everything?.targets, CommandLineSetup.Target.allCases)
    }
}
