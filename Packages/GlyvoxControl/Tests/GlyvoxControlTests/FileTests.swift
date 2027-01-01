import Foundation
import XCTest
@testable import GlyvoxControl

final class FileTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws { folder = try temporaryFolder() }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    @discardableResult private func file(_ path: String, _ text: String = "x") throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testStagingAcceptsOnlyItsOwnPlainFiles() throws {
        let paths = ControlPaths(dataDirectory: folder)
        try paths.prepare()
        let staging = ControlStaging(directory: paths.staging)
        let source = try file("Talk.MP3", "sound")
        let name = try staging.add(source)
        XCTAssertTrue(name.hasSuffix(".mp3"))
        XCTAssertEqual(try Data(contentsOf: staging.url(for: name)), Data("sound".utf8))
        for wrong in ["../Talk.MP3", source.path, "", "Talk.MP3", "\(UUID().uuidString)/a.mp3", UUID().uuidString] {
            XCTAssertThrowsError(try staging.url(for: wrong), wrong)
        }
        let link = UUID().uuidString + ".mp3"
        try FileManager.default.createSymbolicLink(at: paths.staging.appendingPathComponent(link), withDestinationURL: source)
        XCTAssertThrowsError(try staging.url(for: link), "a link could point anywhere")
        XCTAssertThrowsError(try staging.add(folder))

        let adopted = folder.appendingPathComponent("adopted.mp3")
        try staging.adopt(name, to: adopted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: adopted.path))
        try staging.removeAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.staging.path), [])
        XCTAssertNoThrow(try ControlStaging(directory: folder.appendingPathComponent("never made")).removeAll())
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    /// "Could not be read" sends people looking at their file while the disk is what is full.
    func testAFullDiskIsNotAFileThatCannotBeRead() {
        for error: any Error in [SocketError.system("copyfile", ENOSPC), SocketError.system("clonefile", EDQUOT), CocoaError(.fileWriteOutOfSpace)] {
            XCTAssertTrue(FileCloner.isDiskFull(error), "\(error)")
        }
        for error: any Error in [SocketError.system("copyfile", EACCES), CocoaError(.fileReadNoSuchFile), SocketError.closed] {
            XCTAssertFalse(FileCloner.isDiskFull(error), "\(error)")
        }
    }

    func testOutputsNeverReplaceWithoutOverwriteOrLeaveTheFolder() throws {
        let target = folder.appendingPathComponent("new/out.txt")
        try OutputWriter(overwrite: false).write("one", to: target)
        XCTAssertThrowsError(try OutputWriter(overwrite: false).write("two", to: target)) {
            XCTAssertEqual(($0 as? ControlError)?.code, .invalidArgument)
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "one")
        try OutputWriter(overwrite: true).write("two", to: target)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "two")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path), ["out.txt"])
        XCTAssertThrowsError(try OutputWriter(overwrite: true).write("x", to: folder))
        for wrong in ["../a.txt", "/etc/a", "a//b", "a/../b", "", "."] {
            XCTAssertThrowsError(try OutputWriter.destination(wrong, in: folder), wrong)
        }
        XCTAssertEqual(try OutputWriter.destination("a/b.txt", in: folder).path, folder.path + "/a/b.txt")
    }

    /// AD-408: FAT and exFAT disks answer ENOTSUP to a rename that must not replace anything, so
    /// every new result failed there.
    func testNewResultsReachDisksThatCannotRefuseARename() throws {
        let unsupported: (String, String) -> Int32 = { _, _ in errno = ENOTSUP; return -1 }
        let target = folder.appendingPathComponent("out.txt")
        XCTAssertEqual(OutputWriter.moveToFreeName(try file("pending", "one"), target, exclusiveRename: unsupported), 0)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "one")

        // What is already there stays, a link to nowhere included.
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("gone"))
        for taken in [target, link] {
            XCTAssertEqual(OutputWriter.moveToFreeName(try file("pending", "two"), taken, exclusiveRename: unsupported), EEXIST)
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "one")

        // A failure leaves no empty file behind, and other errors are not tried again.
        let new = folder.appendingPathComponent("new.txt")
        XCTAssertEqual(OutputWriter.moveToFreeName(folder.appendingPathComponent("missing"), new, exclusiveRename: unsupported), ENOENT)
        XCTAssertEqual(OutputWriter.moveToFreeName(try file("pending"), new) { _, _ in errno = EACCES; return -1 }, EACCES)
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.path))
    }

    /// "Could not be written" left people guessing, and a command that would fail again came next.
    func testAFailedWriteSaysWhyAndWhatHelps() throws {
        let target = URL(fileURLWithPath: "/Volumes/Stick/out/a.txt")
        func said(_ code: Int32?, missing: Bool = false) -> ControlError { OutputWriter.failure(code, target) { _ in missing } }
        for (code, words) in [(ENOSPC, "no room for “a.txt”"), (EDQUOT, "no room"), (EROFS, "“out” is read-only"),
                              (EACCES, "no permission to write to “out”"), (EPERM, "no permission")] {
            XCTAssertTrue(said(code).message.contains(words), said(code).message)
            XCTAssertTrue(said(code).message.contains("hoose a"), "says what helps")
            XCTAssertTrue(said(code).isLasting)
        }
        // A disk that is gone answers with whatever its missing folder causes.
        for code in [EACCES, ENOENT, nil] {
            XCTAssertTrue(said(code, missing: true).message.contains("“Stick” is no longer connected"))
        }
        for code in [EIO, ENOENT, nil] {
            XCTAssertEqual(said(code).message, "“a.txt” could not be written.")
            XCTAssertFalse(said(code).isLasting)
        }
        for error in [said(ENOSPC), said(EIO), said(EACCES, missing: true)] {
            XCTAssertEqual(error.code, .internal)
            XCTAssertEqual(error.details, ["path": .string(target.path)])
            XCTAssertEqual(Set(try JSONValue(encoding: error).objectValue?.keys.map { $0 } ?? []), ["code", "message", "details"])
        }
        let home = OutputWriter.failure(EIO, URL(fileURLWithPath: "/Users/Shared/a.txt")) { _ in true }
        XCTAssertEqual(home.message, "“a.txt” could not be written.", "only a path under /Volumes names a disk")

        // What Foundation and the copy really report.
        let source = try file("source.wav")
        let locked = folder.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        defer { chmod(locked.path, 0o700) }
        let writer = OutputWriter(overwrite: false)
        for write in [{ try writer.write("x", to: locked.appendingPathComponent("a.txt")) },
                      { try writer.write("x", to: locked.appendingPathComponent("new/a.txt")) },
                      { try writer.copy(source, to: locked.appendingPathComponent("a.wav")) }] {
            XCTAssertThrowsError(try write()) {
                XCTAssertEqual(($0 as? ControlError)?.message.contains("no permission"), true, "\($0)")
            }
        }
        XCTAssertThrowsError(try writer.copy(folder.appendingPathComponent("gone.wav"), to: folder.appendingPathComponent("b.wav"))) {
            XCTAssertEqual(($0 as? ControlError)?.message, "“b.wav” could not be written.", "the source is what is missing")
        }
        for (error, code) in [(CocoaError(.fileWriteOutOfSpace), ENOSPC), (CocoaError(.fileWriteVolumeReadOnly), EROFS),
                              (CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.EDQUOT)]), EDQUOT)] {
            XCTAssertEqual(OutputWriter.systemCode(error), code)
        }
        XCTAssertNil(OutputWriter.systemCode(CocoaError(.fileWriteUnknown)))
    }

    /// Found out before the transcription, not after it was paid for (AD-359).
    func testAFolderThatCannotBeWrittenIsRefusedEarly() throws {
        let inTheWay = try file("results")
        let locked = folder.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        defer { chmod(locked.path, 0o700) }
        let nowhere = folder.appendingPathComponent("nowhere")
        try FileManager.default.createSymbolicLink(at: nowhere, withDestinationURL: folder.appendingPathComponent("gone"))
        for refused in [inTheWay, inTheWay.appendingPathComponent("deep"), locked, locked.appendingPathComponent("new/deep"), nowhere] {
            XCTAssertThrowsError(try OutputWriter.checkFolder(refused), refused.path) {
                XCTAssertEqual(($0 as? ControlError)?.code, .invalidArgument)
                XCTAssertEqual(($0 as? ControlError)?.details["path"], .string(refused.path))
            }
        }
        let new = folder.appendingPathComponent("new/deep")
        XCTAssertNoThrow(try OutputWriter.checkFolder(new))
        XCTAssertNoThrow(try OutputWriter.checkFolder(folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("new").path), "Checking creates nothing")
    }

    func testFoldersExpandToMediaWithUniqueResultNames() throws {
        for name in ["in/b.mp3", "in/a.wav", "in/a.mp3", "in/notes.txt", "in/.hidden.mp3", "in/deep/c.m4a", "odd.xyz"] { try file(name) }
        func names(_ paths: [String], recursive: Bool = false) throws -> [String] {
            try InputExpansion.expand(paths, recursive: recursive, currentDirectory: folder).map(\.output)
        }
        XCTAssertEqual(try names(["in"]), ["a.mp3", "a.wav", "b"])
        XCTAssertEqual(try names(["in"], recursive: true), ["a.mp3", "a.wav", "b", "deep/c"])
        // A file named directly is sent whatever its extension, and only once.
        XCTAssertEqual(try names(["odd.xyz", "./odd.xyz", "in/b.mp3"]), ["odd", "b"])
        try file("other/B.mp3")
        XCTAssertEqual(try names(["in/b.mp3", "other/B.mp3"]), ["b.mp3", "B.mp3 2"])
        XCTAssertThrowsError(try names(["missing.mp3"])) { XCTAssertEqual(($0 as? ControlError)?.code, .notFound) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("empty"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try names(["empty"]))
    }

    func testInstallLinksUpdatesAndLeavesOtherProgramsAlone() throws {
        let tool = try file("A/Glyvox.app/Contents/Helpers/glyvox")
        let old = try file("B/Glyvox.app/Contents/Helpers/glyvox")
        let first = folder.appendingPathComponent("first"), second = folder.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        var installer = CommandInstaller(tool: tool, searchPath: [second.path])
        installer.folders = [first, second]
        try file("first/glyvox", "another program")

        XCTAssertEqual(installer.status(), .notInstalled)
        var outcome = try installer.install()
        XCTAssertEqual(installer.status(), .installed(outcome.path))
        XCTAssertEqual(outcome.path, second.appendingPathComponent("glyvox"))
        XCTAssertEqual(outcome.state, .installed)
        XCTAssertTrue(outcome.isOnPath)
        XCTAssertEqual(try String(contentsOf: first.appendingPathComponent("glyvox"), encoding: .utf8), "another program")
        XCTAssertEqual(try installer.install().state, .unchanged)
        XCTAssertEqual(AppLocationProbe.resolve(outcome.path), tool.path)

        // A moved app's link is refreshed in place.
        try FileManager.default.removeItem(at: outcome.path)
        try FileManager.default.createSymbolicLink(at: outcome.path, withDestinationURL: old)
        XCTAssertEqual(installer.status(), .outdated(outcome.path))
        outcome = try installer.install()
        XCTAssertEqual(outcome.state, .installed)
        XCTAssertEqual(AppLocationProbe.resolve(outcome.path), tool.path)

        XCTAssertThrowsError(try installer.install(in: first))
        XCTAssertEqual(try installer.remove(from: first).state, .notInstalled)
        XCTAssertEqual(try installer.remove().state, .removed)
        XCTAssertEqual(try installer.remove().state, .notInstalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.appendingPathComponent("glyvox").path))
        installer.folders = [first]
        XCTAssertEqual(installer.status(), .blocked(first.appendingPathComponent("glyvox")))
        XCTAssertThrowsError(try CommandInstaller(tool: URL(fileURLWithPath: "/Volumes/Glyvox/Glyvox.app/Contents/Helpers/glyvox")).install())
    }

    func testSkillCopiesUpdateOnlyTheirOwnFolder() throws {
        try file("skill/SKILL.md", "v1")
        try file("skill/references/commands.md", "commands")
        let home = folder.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        var installer = SkillInstaller(source: folder.appendingPathComponent("skill"), version: "1", home: home, environment: [:])
        XCTAssertEqual(installer.status(agent: "claude"), .notInstalled)
        XCTAssertEqual(try installer.install(agents: [], directory: nil).map(\.state), ["installed"])
        XCTAssertEqual(try installer.install(agents: [], directory: nil).map(\.state), ["unchanged"])
        try file("skill/SKILL.md", "v2")
        installer.version = "2"
        let copy = home.appendingPathComponent(".claude/skills/glyvox", isDirectory: true)
        XCTAssertEqual(installer.status(agent: "claude"), .outdated(copy))
        XCTAssertEqual(try installer.install(agents: ["claude"], directory: nil).map(\.state), ["updated"])
        XCTAssertEqual(installer.status(agent: "claude"), .installed(copy))
        try file("home/.claude/skills/glyvox/.DS_Store", "Finder was here")
        XCTAssertEqual(installer.status(agent: "claude"), .installed(copy))
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("SKILL.md"), encoding: .utf8), "v2")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: copy.deletingLastPathComponent().path), ["glyvox"])

        try file("home/.codex/skills/glyvox/SKILL.md", "my own")
        XCTAssertEqual(installer.status(agent: "codex"), .blocked(home.appendingPathComponent(".codex/skills/glyvox", isDirectory: true)))
        XCTAssertThrowsError(try installer.install(agents: ["codex"], directory: nil))
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent(".codex/skills/glyvox/SKILL.md"), encoding: .utf8), "my own")
        XCTAssertEqual(installer.references(), ["commands"])
        XCTAssertEqual(try installer.text("commands"), "commands")
        XCTAssertEqual(try installer.text(nil), "v2")
        XCTAssertThrowsError(try installer.text("../SKILL"))
    }
}

enum AppLocationProbe {
    static func resolve(_ link: URL) -> String { (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) ?? "" }
}
