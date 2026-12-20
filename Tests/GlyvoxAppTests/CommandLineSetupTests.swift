import XCTest

/// Settings > Command line and AI agents, with an injected installer that never touches a folder.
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

    func testWithoutAnInstallerThereIsNothingToInstall() {
        XCTAssertNil(CommandLineSetup.initial())
    }
}
