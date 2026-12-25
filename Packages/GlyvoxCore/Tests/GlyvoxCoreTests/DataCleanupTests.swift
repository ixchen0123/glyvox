import XCTest
@testable import GlyvoxCore

@MainActor
final class DataCleanupTests: XCTestCase {
    private func root() throws -> URL {
        let url = TestScratch.directory.appendingPathComponent("glyvox-cleanup-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Interrupted scopes resume after relaunch, busy preparation deletes nothing, a corrupt journal blocks work.
    func testCoordinatorResumesOnlyIncompleteStepsAndFailsClosed() async throws {
        // InterruptedScopeResumesOnlyIncompleteStepsAfterRelaunch
        do {
            let directory = try root()
            defer { try? FileManager.default.removeItem(at: directory) }
            let first = DataCleanupCoordinator(directory: directory)
            var dataCalls = 0, permissionCalls = 0
            let data = DataCleanupCoordinator.Step("data", title: "Data") { dataCalls += 1 }
            await first.execute(.reset, prepare: {}, steps: [data, .init("permissions", title: "Permissions") {
                permissionCalls += 1; throw PermissionResetError(message: "Injected refusal")
            }])
            XCTAssertTrue(first.blocksWork)
            XCTAssertEqual(first.completedSteps, ["data"])
            let resumed = DataCleanupCoordinator(directory: directory)
            await resumed.execute(.audio, prepare: {}, steps: [])
            XCTAssertEqual(resumed.pendingScope, .reset, "Retry cannot broaden or replace the recorded scope")
            await resumed.execute(.reset, prepare: {}, steps: [data, .init("permissions", title: "Permissions") { permissionCalls += 1 }])
            XCTAssertEqual(dataCalls, 1)
            XCTAssertEqual(permissionCalls, 2)
            XCTAssertEqual(resumed.finishedScope, .reset)
            XCTAssertTrue(resumed.needsReopening, "This copy still holds in memory what was deleted")
            XCTAssertTrue(resumed.blocksWork)
            XCTAssertFalse(resumed.canStop)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("cleanup.json").path))
        }
        // BusyPreparationNeverExecutesDeletionOrCreatesJournal
        do {
            let directory = try root()
            defer { try? FileManager.default.removeItem(at: directory) }
            let cleanup = DataCleanupCoordinator(directory: directory)
            var called = false
            await cleanup.execute(.history, prepare: { throw CleanupError.busy }, steps: [.init("data", title: "Data") { called = true }])
            XCTAssertFalse(called)
            XCTAssertFalse(cleanup.blocksWork)
            XCTAssertNil(cleanup.finishedScope)
            XCTAssertNotNil(cleanup.error)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("cleanup.json").path))
        }
        // CorruptJournalFailsClosed
        do {
            let directory = try root()
            defer { try? FileManager.default.removeItem(at: directory) }
            try Data("not JSON".utf8).write(to: directory.appendingPathComponent("cleanup.json"))
            let cleanup = DataCleanupCoordinator(directory: directory)
            var called = false
            await cleanup.execute(.reset, prepare: { called = true }, steps: [])
            XCTAssertTrue(cleanup.blocksWork)
            XCTAssertFalse(called)
        }
    }

    /// AD-358: what cannot be reached is not gone, so it neither lets new work begin nor counts as removed.
    func testAFolderThatCannotBeEnteredIsNotAnEmptyOne() async throws {
        let parent = try root()
        let directory = parent.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func permit(_ mode: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: directory.path)
        }
        defer { try? permit(0o700); try? FileManager.default.removeItem(at: parent) }
        let interrupted = DataCleanupCoordinator(directory: directory)
        await interrupted.execute(.history, prepare: {}, steps: [.init("data", title: "Data") { throw CleanupError.busy }])
        XCTAssertEqual(interrupted.pendingScope, .history)
        try Data("nothing remote".utf8).write(to: directory.appendingPathComponent("history.sqlite"))
        XCTAssertFalse(HistoryStore.mayNameRemoteCopies(in: directory))

        try permit(0)
        let blocked = DataCleanupCoordinator(directory: directory)
        XCTAssertTrue(blocked.blocksWork)
        XCTAssertNotNil(blocked.error)
        blocked.stop()
        XCTAssertTrue(blocked.blocksWork, "The record is still there")
        XCTAssertNil(blocked.stopped)
        XCTAssertTrue(HistoryStore.mayNameRemoteCopies(in: directory))
        XCTAssertThrowsError(try UnreadableFile.removeCopies(of: directory.appendingPathComponent("Inner/list.json")))
        try permit(0o700)
        XCTAssertEqual(DataCleanupCoordinator(directory: directory).pendingScope, .history)

        // What really is not there is no error.
        let absent = parent.appendingPathComponent("Absent")
        XCTAssertFalse(DataCleanupCoordinator(directory: absent).blocksWork)
        XCTAssertFalse(HistoryStore.mayNameRemoteCopies(in: absent))
        XCTAssertNoThrow(try UnreadableFile.removeCopies(of: absent.appendingPathComponent("list.json")))
    }

    /// Reset contents keeps journal, lock and symlink targets; leases exclude a second writer per directory; preference reset blocks legacy reimport.
    func testResetKeepsJournalLockAndLeasesWhilePreferencesResetOnlyTheirDomain() throws {
        // ResetContentsPreservesJournalLockAndExternalSymlinkTarget
        do {
            let directory = try root(), outside = try root()
            defer { try? FileManager.default.removeItem(at: directory); try? FileManager.default.removeItem(at: outside) }
            for name in ["history.sqlite", "dictionary.json", "cleanup.json", ".glyvox-data.lock"] {
                try Data(name.utf8).write(to: directory.appendingPathComponent(name))
            }
            let original = outside.appendingPathComponent("original.wav")
            try Data([1, 2, 3]).write(to: original)
            try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("external"), withDestinationURL: outside)
            try ManagedDataFiles.resetContents(in: directory)
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), Set(["cleanup.json", ".glyvox-data.lock"]))
            XCTAssertEqual(try Data(contentsOf: original), Data([1, 2, 3]))
            let link = directory.appendingPathComponent("root-link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            XCTAssertThrowsError(try ManagedDataFiles.resetContents(in: link))
        }
        // LifetimeLeaseRejectsSecondWriterUntilOwnerIsReleased
        do {
            let directory = try root()
            defer { try? FileManager.default.removeItem(at: directory) }
            var owner: DataDirectoryLease? = try DataDirectoryLease(directory: directory)
            XCTAssertEqual(owner?.holdsLease, true)
            XCTAssertThrowsError(try DataDirectoryLease(directory: directory))
            try ManagedDataFiles.resetContents(in: directory)
            XCTAssertThrowsError(try DataDirectoryLease(directory: directory), "Reset must retain the same exclusive lock inode")
            owner = nil
            let replacement = try DataDirectoryLease(directory: directory)
            XCTAssertTrue(replacement.holdsLease)
            XCTAssertThrowsError(try DataDirectoryLease(directory: directory))
        }
        // DistinctDirectoriesCanHaveIndependentWriters
        do {
            let firstRoot = try root(), secondRoot = try root()
            defer { try? FileManager.default.removeItem(at: firstRoot); try? FileManager.default.removeItem(at: secondRoot) }
            let first = try DataDirectoryLease(directory: firstRoot)
            let second = try DataDirectoryLease(directory: secondRoot)
            XCTAssertTrue(first.holdsLease && second.holdsLease)
        }
        // PreferenceResetUsesOnlyDisposableDomainAndBlocksLegacyReimport
        do {
            let suite = "glyvox.cleanup-test.\(UUID())"
            let defaults = TestScratch.defaultsOnDisk(suite)
            defer { TestScratch.removeDefaults(suite) }
            defaults.set("private settings", forKey: "settings.asr")
            defaults.set("window location", forKey: "NSWindow Frame Test")
            AppResetAdapters.resetPreferences(in: defaults, domains: [TestScratch.domain(suite)])
            AppIdentity.importLegacyDefaults(into: defaults, legacy: ["settings.asr": "must not return"])
            XCTAssertEqual(defaults.persistentDomain(forName: TestScratch.domain(suite))?.keys.sorted(), ["glyvox.legacyDefaultsImported", "refinement.startsOff", "speech.modelsKept", "speech.soleModelsNamed"])
        }
    }

}
