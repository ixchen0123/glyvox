import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// Retry opens a History that could not be opened, which makes a database where there is none
/// (AD-345). It must not do that where Reset deleted one, while a cleanup is unfinished, or in a
/// folder that another copy of Glyvox holds.
@MainActor
final class HistoryReopeningTests: ControlTestCase {
    private struct Refusal: Error {}
    private struct Speech: Transcriber {
        let id: String
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { throw Refusal() }
    }

    private func use(_ next: IsolatedContainer) {
        fixture.tearDown()
        fixture = next
        container.settings.commandLineEnabled = true
    }

    private func databaseFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: container.dataDirectory.path).filter { $0.hasPrefix("history.sqlite") }.sorted()
    }

    /// Every way that can open History again, from the window, from the command and at quit.
    private func assertNothingOpensHistory(_ moment: String, line: UInt = #line) async throws {
        func check(_ way: String) throws {
            XCTAssertNil(container.history, "\(moment): \(way)", line: line)
            XCTAssertEqual(try databaseFiles(), [], "\(moment): \(way)", line: line)
        }
        try check("before")
        // Retry Saving on Home and in History, and Retry in Transcribe.
        await container.pipeline.retryHistorySave()
        try check("Retry")
        for scope in DataCleanupScope.allCases {
            await container.cleanupRequest.ask(scope, in: container)
            try check("asking for \(scope)")
            _ = try? await container.cleanupPreview(allowUnavailable: scope == .reset)
            try check("counting for \(scope)")
        }
        for scope in ["history", "reset-app"] {
            _ = await run("cleanup preview", ["scope": .string(scope)])
            try check("glyvox cleanup preview \(scope)")
        }
        if let error = await error("doctor", ["retry": true]) { XCTFail("\(moment): doctor did not run: \(error)", line: line) }
        try check("glyvox doctor --retry")
        await container.pipeline.finishDeliveryForQuit()
        try check("quitting")
    }

    func testAFinishedResetStaysEmpty() async throws {
        XCTAssertNotNil(container.history)
        XCTAssertNotEqual(try databaseFiles(), [])
        await container.performCleanup(.reset)
        XCTAssertEqual(container.cleanup.finishedScope, .reset)
        try await assertNothingOpensHistory("after Reset")
    }

    func testAResetThatDidNotFinishStaysEmpty() async throws {
        var actions = ResetActions.none
        actions.removeKeys = { throw Refusal() }
        use(IsolatedContainer(resetActions: actions))
        await container.performCleanup(.reset)
        // The database is gone; the keys could not be removed.
        XCTAssertEqual(container.cleanup.pendingScope, .reset)
        XCTAssertTrue(container.cleanup.completedSteps.contains("files"))
        try await assertNothingOpensHistory("Reset failed halfway")

        container.stopCleanup()
        XCTAssertNil(container.cleanup.pendingScope)
        try await assertNothingOpensHistory("Reset was stopped")
    }

    /// Found at launch, with a database that could not be opened then and could be now.
    func testACleanupFromBeforeThisLaunchOpensNothingUntilItIsGivenUp() async throws {
        for scope in DataCleanupScope.allCases {
            use(IsolatedContainer(seed: { data in
                try FileManager.default.createDirectory(at: data.appendingPathComponent("history.sqlite"), withIntermediateDirectories: true)
                try Data(#"{"version":1,"scope":"\#(scope.rawValue)","completed":["pending"]}"#.utf8)
                    .write(to: data.appendingPathComponent("cleanup.json"))
            }, transcriber: { Speech(id: $0.engineID) })) // Once the cleanup is given up, the model loads as at launch.
            XCTAssertEqual(container.cleanup.pendingScope, scope)
            try FileManager.default.removeItem(at: container.dataDirectory.appendingPathComponent("history.sqlite"))
            try await assertNothingOpensHistory("\(scope) was interrupted")

            container.stopCleanup()
            if scope == .reset {
                try await assertNothingOpensHistory("an interrupted Reset was stopped")
            } else {
                // Glyvox works again, so Retry does too.
                await container.pipeline.retryHistorySave()
                XCTAssertNotNil(container.history, "\(scope)")
                XCTAssertNotEqual(try databaseFiles(), [], "\(scope)")
            }
        }
    }

    func testACopyWithoutTheDataFolderOpensNothing() async throws {
        var owner: DataDirectoryLease?
        use(IsolatedContainer(seed: { owner = try DataDirectoryLease(directory: $0) }))
        XCTAssertNotNil(owner)
        XCTAssertNil(container.dataLease)
        try await assertNothingOpensHistory("another copy holds the folder")
        // Neither may let it work again.
        container.stopCleanup()
        await container.performCleanup(.reset)
        try await assertNothingOpensHistory("a cleanup was refused")
        owner = nil
        try await assertNothingOpensHistory("the other copy left")
    }
}
