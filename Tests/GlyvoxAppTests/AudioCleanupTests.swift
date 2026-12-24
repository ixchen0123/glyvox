import Foundation
@testable import GlyvoxCore
import Synchronization
import XCTest

/// Saved audio is removed at launch, every hour and when the choice changes (AD-319). These
/// run the app's own schedule on disposable data; only the hour between passes is injected.
@MainActor
final class AudioCleanupTests: XCTestCase {
    private var fixture: IsolatedContainer!
    private var container: AppContainer { fixture.container }
    private let passes = Passes()
    private static let key = "settings.audioRetention"
    private var hours: AsyncStream<Void>.Continuation?

    /// Passes that have ended and wait for the next hour.
    private final class Passes: Sendable { let ended = Mutex(0) }

    override func tearDown() async throws { close() }

    private func close() {
        hours?.finish()
        hours = nil
        fixture?.tearDown()
        fixture = nil
    }

    /// Dictations from today, 40 days ago and 4,000 days ago, each with audio.
    private func open(retention: Data? = nil) throws {
        close()
        passes.ended.withLock { $0 = 0 }
        fixture = IsolatedContainer(preferences: { if let retention { $0.set(retention, forKey: Self.key) } })
        for days in [0.0, 40, 4_000] { try save(daysAgo: days) }
        XCTAssertEqual(try files(), 3)
    }

    private func save(daysAgo days: Double) throws {
        let record = DictationRecord(createdAt: Date().addingTimeInterval(-days * 86_400), mode: "clean", family: "document",
                                     rawTranscript: "words", refinedText: "Words.", finalText: "Words.", asrEngine: "test",
                                     audioSeconds: 0.5, asrMs: 1, llmMs: 1, inserted: true)
        try XCTUnwrap(container.history).save(record, samples: [0, 0.5])
    }

    private func files() throws -> Int {
        let folder = fixture.root.appendingPathComponent("data/Recordings")
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".wav") }.count
    }

    private func launch() async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        hours = continuation
        container.startAudioCleanup(hour: { [passes] in
            passes.ended.withLock { $0 += 1 }
            for await _ in stream { return }
            throw CancellationError()
        })
        try await until("the pass at launch ends") { passes.ended.withLock { $0 } == 1 }
    }

    private func anHourPasses() async throws {
        let before = passes.ended.withLock { $0 }
        hours?.yield()
        try await until("the hourly pass ends") { passes.ended.withLock { $0 } == before + 1 }
    }

    private func until(_ what: String, _ condition: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while try !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testLostPreferencesDeleteNoRecordingsAtLaunchOrLater() async throws {
        // The file is gone, or holds a choice this version cannot read.
        for saved in [nil, Data(#""year""#.utf8)] {
            try open(retention: saved)
            try await launch()
            XCTAssertEqual(try files(), 3, "Launch deletes nothing nobody chose to delete")
            try await anHourPasses()
            XCTAssertEqual(try files(), 3, "Neither does the hourly pass")
            XCTAssertEqual(fixture.defaults.data(forKey: Self.key), saved, "Cleaning up saves no choice")
            XCTAssertNil(container.pipeline.audioStorageError)

            // Choosing again takes effect at once, and the text stays.
            container.settings.audioRetention = .month
            try await until("a month is kept") { try files() == 1 }
            container.settings.audioRetention = .off
            try await until("nothing is kept") { try files() == 0 }
            XCTAssertEqual(try container.history?.count(), 3)
        }
    }

    func testASavedChoiceStillDeletesAtLaunchAndEveryHour() async throws {
        for (choice, left) in [(AudioRetention.off, 0), (.month, 1), (.forever, 3)] {
            try open()
            container.settings.audioRetention = choice
            try await launch()
            XCTAssertEqual(try files(), left, choice.rawValue)
            try save(daysAgo: 50)
            XCTAssertEqual(try files(), left + 1, "Only a pass deletes")
            try await anHourPasses()
            XCTAssertEqual(try files(), choice == .forever ? left + 1 : left, choice.rawValue)
        }
    }
}
