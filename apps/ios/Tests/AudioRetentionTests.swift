import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// Keep recordings deletes only what someone asked it to (AD-320, AD-319).
@MainActor
final class AudioRetentionTests: XCTestCase {
    private var defaults: UserDefaults!
    private var container: MobileContainer!
    private var history: HistoryStore!

    /// Opens the app's data after `prepare` has written its preferences.
    private func open(_ prepare: (UserDefaults) -> Void = { _ in }) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Retention-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        prepare(defaults)
        container = MobileContainer(defaults: defaults, directory: folder)
        history = try XCTUnwrap(container.history)
    }

    private func dictate(daysAgo: Double) throws -> Int64 {
        let record = DictationRecord(createdAt: Date(timeIntervalSinceNow: -daysAgo * 86_400), mode: "clean", family: "document",
                                     rawTranscript: "words", refinedText: "words", finalText: "words", asrEngine: "test",
                                     audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true)
        return try XCTUnwrap(history.save(record, samples: Array(repeating: 0.5, count: 16_000)).id)
    }

    private func withAudio() throws -> Set<Int64> {
        Set(try history.recent().filter { history.audioURL(for: $0) != nil }.compactMap(\.id))
    }

    func testTheSavedChoiceIsApplied() async throws {
        try open()
        let old = try dictate(daysAgo: 10), new = try dictate(daysAgo: 1)
        let long = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000), source: .meeting,
                                             createdAt: Date(timeIntervalSinceNow: -100 * 86_400))
        let steps: [(AudioRetention, Set<Int64>)] = [(.month, [old, new]), (.week, [new]), (.off, [])]
        for (retention, kept) in steps {
            container.settings.audioRetention = retention
            await container.applyAudioRetention()
            XCTAssertEqual(try withAudio(), kept, retention.rawValue)
        }
        XCTAssertEqual(try history.recent().count, 2, "The text stays")
        XCTAssertNotNil(history.audioURL(for: long), "Transcribe's recordings are not dictation audio")
        XCTAssertNil(container.audioCleanupIssue)
    }

    /// Lost or unreadable preferences are not a request to delete anything.
    func testNothingExpiresWithoutAReadableChoice() async throws {
        let key = "settings.audioRetention"
        for prepare in [{ _ in }, { $0.set(Data("?".utf8), forKey: key) }, { $0.set("week", forKey: key) }] as [(UserDefaults) -> Void] {
            try open(prepare)
            let kept: Set<Int64> = [try dictate(daysAgo: 400), try dictate(daysAgo: 1)]
            await container.applyAudioRetention()
            XCTAssertEqual(try withAudio(), kept)
        }
    }

    func testTheFirstChoiceAsksBeforeItDeletesRecordings() async throws {
        try open()
        let old = try dictate(daysAgo: 10), new = try dictate(daysAgo: 1)
        await container.chooseRetention(.week).value
        XCTAssertEqual(container.pendingRetention, .week)
        container.pendingRetention = nil // Cancel
        await container.applyAudioRetention()
        XCTAssertNil(defaults.object(forKey: "settings.audioRetention"), "Cancel saves nothing")
        XCTAssertEqual(container.settings.audioRetention, .off)
        XCTAssertEqual(try withAudio(), [old, new])
        // Off reads the same before and after a yes, and still deletes only then.
        await container.chooseRetention(.off).value
        XCTAssertEqual(container.pendingRetention, .off)
        XCTAssertEqual(try withAudio(), [old, new])
        await container.confirmRetention(.off)
        XCTAssertEqual(try withAudio(), [])
        XCTAssertNotNil(defaults.object(forKey: "settings.audioRetention"))
    }

    func testAFirstChoiceThatDeletesNothingIsNotAsked() async throws {
        try open()
        _ = try dictate(daysAgo: 10)
        // Nothing is older than 30 days, so there is nothing to ask about.
        await container.chooseRetention(.month).value
        XCTAssertNil(container.pendingRetention)
        XCTAssertEqual(container.settings.audioRetention, .month)
        // Shortening a saved choice always asks, and only the last of two quick choices counts.
        let first = container.chooseRetention(.off), second = container.chooseRetention(.day)
        await first.value
        await second.value
        XCTAssertEqual(container.pendingRetention, .day)
        XCTAssertEqual(container.settings.audioRetention, .month)
    }

    func testANewUserIsNotAsked() async throws {
        try open()
        await container.chooseRetention(.week).value
        XCTAssertNil(container.pendingRetention)
        XCTAssertEqual(container.settings.audioRetention, .week)
    }
}
