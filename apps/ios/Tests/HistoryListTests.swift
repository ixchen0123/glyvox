import Synchronization
import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// Every dictation can be reached, whatever is searched, deleted or added meanwhile (AD-352).
@MainActor
final class HistoryListTests: XCTestCase {
    /// History, with a read the test can hold back or let fail.
    private final class Source: Sendable {
        let store: HistoryStore
        let fails = Mutex(false)
        let offsets = Mutex<[Int]>([])
        private let gate = Mutex<(semaphore: DispatchSemaphore, beforeReading: Bool)?>(nil)

        init(_ store: HistoryStore) { self.store = store }

        var read: HistoryList.Read {
            { [self] limit, query, offset in
                let held = gate.withLock { gate in defer { gate = nil }; return gate }
                offsets.withLock { $0.append(offset) }
                if fails.withLock({ $0 }) { throw CocoaError(.fileReadCorruptFile) }
                // Always with a limit.
                if let held, held.beforeReading { _ = held.semaphore.wait(timeout: .now() + 20) }
                let page = try store.recent(limit: limit, query: query, offset: offset)
                if let held, !held.beforeReading { _ = held.semaphore.wait(timeout: .now() + 20) }
                return page
            }
        }

        /// The next read waits for the semaphore: before it looks at the database, or with its answer.
        func holdNextRead(beforeReading: Bool) -> DispatchSemaphore {
            let semaphore = DispatchSemaphore(value: 0)
            gate.withLock { $0 = (semaphore, beforeReading) }
            return semaphore
        }
    }

    private func source(_ count: Int) throws -> Source {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let source = Source(try HistoryStore(directory: folder))
        for index in 0..<count { try add(index, to: source) }
        return source
    }

    /// Dictation 0 is the oldest. Every third one mentions a pear.
    @discardableResult
    private func add(_ index: Int, to source: Source) throws -> DictationRecord {
        let text = index % 3 == 0 ? "pear \(index)" : "plum \(index)"
        return try source.store.save(DictationRecord(createdAt: Date(timeIntervalSince1970: 1_000_000 + Double(index) * 60),
                                                     mode: "Clean", family: "other", rawTranscript: text, refinedText: text, finalText: text,
                                                     asrEngine: "apple-speech:en-US", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true))
    }

    private func names(_ list: HistoryList) -> [String] { list.records.map(\.finalText) }
    private func all(_ source: Source, query: String = "") throws -> [String] {
        try source.store.recent(limit: 10_000, query: query).map(\.finalText)
    }

    func testScrollingReachesTheOldestDictation() async throws {
        let source = try source(350), list = HistoryList()
        XCTAssertFalse(list.hasLoaded, "nothing may say that History is empty yet")
        await list.reload(query: "", read: source.read)
        XCTAssertTrue(list.hasLoaded)
        XCTAssertEqual(list.records.count, HistoryList.pageSize)
        var pages = 1
        while list.hasMore, pages < 10 {
            let revision = list.revision
            await list.readOlder(read: source.read)
            XCTAssertGreaterThan(list.revision, revision)
            pages += 1
        }
        XCTAssertEqual(pages, 4)
        XCTAssertEqual(names(list), try all(source))
        await list.readOlder(read: source.read)
        XCTAssertEqual(source.offsets.withLock { $0 }, [0, 100, 200, 300], "the end asks for nothing more")

        // Coming back to the page keeps everything that was read.
        try add(350, to: source)
        await list.reload(query: "", read: source.read)
        XCTAssertEqual(list.records.count, 350)
        XCTAssertEqual(list.records.first?.finalText, "plum 350")
        XCTAssertTrue(list.hasMore)
    }

    func testExactlyOnePageHasNoMoreAndAnEmptyHistorySaysSo() async throws {
        let full = HistoryList()
        await full.reload(query: "", read: try source(HistoryList.pageSize).read)
        XCTAssertFalse(full.hasMore)
        let empty = HistoryList()
        await empty.reload(query: "", read: try source(0).read)
        XCTAssertTrue(empty.hasLoaded && empty.isEmpty)
    }

    func testASearchStartsAtItsNewestAndPagesByItself() async throws {
        let source = try source(400), list = HistoryList()
        await list.reload(query: "", read: source.read)
        await list.readOlder(read: source.read)
        await list.reload(query: "pear", read: source.read)
        XCTAssertEqual(list.query, "pear")
        XCTAssertEqual(list.records.count, HistoryList.pageSize)
        await list.readOlder(read: source.read)
        XCTAssertFalse(list.hasMore)
        XCTAssertEqual(names(list), try all(source, query: "pear"))
        await list.reload(query: "", read: source.read)
        XCTAssertEqual(list.records.count, HistoryList.pageSize, "the search's length says nothing about the whole list")
    }

    func testALateAnswerToAnEarlierSearchIsDropped() async throws {
        let source = try source(30), list = HistoryList()
        let held = source.holdNextRead(beforeReading: false)
        async let early: Void = list.reload(query: "plum", read: source.read)
        while source.offsets.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
        await list.reload(query: "pear", read: source.read)
        held.signal()
        await early
        XCTAssertEqual(list.query, "pear")
        XCTAssertEqual(names(list), try all(source, query: "pear"))
    }

    func testDeletingLosesNoOlderDictation() async throws {
        let source = try source(250), list = HistoryList()
        await list.reload(query: "", read: source.read)
        let first = try XCTUnwrap(list.records[5].id)
        try source.store.delete(id: first)
        list.remove(id: first)
        XCTAssertEqual(list.records.count, 99)
        // Deleted just before the next page is read: that page starts one too late.
        let held = source.holdNextRead(beforeReading: true), asked = source.offsets.withLock { $0.count }
        async let page: Void = list.readOlder(read: source.read)
        while source.offsets.withLock({ $0.count }) == asked { try await Task.sleep(for: .milliseconds(5)) }
        let second = try XCTUnwrap(list.records[7].id)
        try source.store.delete(id: second)
        list.remove(id: second)
        held.signal()
        await page
        while list.hasMore { await list.readOlder(read: source.read) }
        XCTAssertEqual(names(list), try all(source))
        XCTAssertEqual(list.records.count, 248)

        // Deleted after the whole list was read again, but before the answer arrives.
        let again = source.holdNextRead(beforeReading: false), before = source.offsets.withLock { $0.count }
        async let reload: Void = list.reload(query: "", read: source.read)
        while source.offsets.withLock({ $0.count }) == before { try await Task.sleep(for: .milliseconds(5)) }
        let third = try XCTUnwrap(list.records[0].id)
        try source.store.delete(id: third)
        list.remove(id: third)
        again.signal()
        await reload
        XCTAssertEqual(names(list), try all(source))
    }

    func testAPageThatCannotBeReadLeavesTheOthers() async throws {
        let source = try source(150), list = HistoryList()
        await list.reload(query: "", read: source.read)
        source.fails.withLock { $0 = true }
        await list.readOlder(read: source.read)
        XCTAssertEqual(list.records.count, HistoryList.pageSize)
        XCTAssertNotNil(list.olderError)
        XCTAssertNil(list.error)
        let asked = source.offsets.withLock { $0.count }
        await list.readOlder(read: source.read)
        XCTAssertEqual(source.offsets.withLock { $0.count }, asked, "it waits for the person instead of trying again and again")
        source.fails.withLock { $0 = false }
        await list.reload(query: "", read: source.read)
        XCTAssertNil(list.olderError)
        await list.readOlder(read: source.read)
        XCTAssertEqual(list.records.count, 150)
    }

    // MARK: - What a dictation says about itself

    func testModelsGoByTheirNames() {
        XCTAssertEqual(DictationRecord.speechName(of: "apple-speech:zh-TW"), "Apple Speech")
        // Every model the iPhone offers, exactly as Speech model names it.
        for kind in ASRProviderKind.allCases where kind != .apple {
            for model in SpeechModelInfo.models(for: kind).map(\.id) {
                var speech = ASRConfig()
                speech.kind = kind
                speech.model = model
                XCTAssertEqual(DictationRecord.speechName(of: speech.engineID), speech.displayName)
            }
        }
        for kind in [ASRProviderKind.parakeet, .senseVoice, .senseVoiceMultilingual, .orukeet, .haasJa, .fireRed] {
            var speech = ASRConfig()
            speech.kind = kind
            XCTAssertEqual(DictationRecord.speechName(of: speech.engineID), speech.displayName)
        }
        for model in GGUFModelCatalog.models.map(\.id) {
            var speech = ASRConfig()
            speech.kind = .transcribeCpp
            speech.model = model
            XCTAssertEqual(DictationRecord.speechName(of: speech.engineID), speech.displayName)
        }
        for model in CoreMLSpeechModelCatalog.models.map(\.id) {
            var speech = ASRConfig()
            speech.kind = .fluidAudio
            speech.model = model
            XCTAssertEqual(DictationRecord.speechName(of: speech.engineID), speech.displayName)
        }
        XCTAssertEqual(DictationRecord.speechName(of: "openai-compatible:speech.example.com/org/whisper"), "org/whisper · speech.example.com")
        for unknown in ["", "something", "retired-engine:v1", "sherpa-onnx:retired"] {
            XCTAssertEqual(DictationRecord.speechName(of: unknown), unknown)
            XCTAssertEqual(DictationRecord.refinementName(of: unknown), unknown)
        }

        XCTAssertEqual(DictationRecord.refinementName(of: "apple-intelligence:system"), "Apple Intelligence")
        for kind in LLMProviderKind.allCases where kind.isCloud {
            let config = LLMConfig(kind: kind, model: "maker/model-4-5")
            let engine = switch kind {
            case .anthropic: "anthropic:maker/model-4-5"
            case .gemini: "gemini:maker/model-4-5"
            default: "openai-compatible:\(config.endpoint?.host() ?? "")/maker/model-4-5"
            }
            XCTAssertEqual(DictationRecord.refinementName(of: engine), config.displayName)
        }
        let own = DictationRecord.refinementName(of: "openai-compatible:192.168.1.20/gemma-4-26b")
        XCTAssertTrue(own.hasPrefix("192.168.1.20 · "), own)
    }

    func testOnlyAnUnconfirmedInsertionIsMarked() {
        func record(_ destination: String?, inserted: Bool) -> DictationRecord {
            DictationRecord(mode: "Clean", family: "other", rawTranscript: "x", refinedText: "x", finalText: "x", asrEngine: "x",
                            audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: inserted, outputDestination: destination, outputSucceeded: destination == nil ? nil : true)
        }
        XCTAssertTrue(record("cursor", inserted: false).isUnconfirmed)
        XCTAssertFalse(record("cursor", inserted: true).isUnconfirmed)
        XCTAssertFalse(record(DictationRecord.copyDestination, inserted: false).isUnconfirmed)
        XCTAssertFalse(record(nil, inserted: false).isUnconfirmed, "shown in Glyvox is where it was meant to go")
        XCTAssertEqual(Set([record("cursor", inserted: false), record("cursor", inserted: true), record("copy", inserted: false),
                            record(nil, inserted: false)].map(\.deliveryLabel)).count, 4)
    }

    func testEveryTimeInALongRecordingShowsHours() {
        func digits(_ seconds: Double, of duration: Double) -> [Int] {
            RecordingClock.text(seconds, of: duration).split { !$0.isNumber }.compactMap { Int($0) }
        }
        XCTAssertEqual(digits(4_512.9, of: 4_600), [1, 15, 12])
        XCTAssertEqual(digits(65, of: 4_600), [0, 1, 5])
        XCTAssertEqual(digits(65, of: 3_599), [1, 5])
        XCTAssertEqual(digits(3_600, of: 3_600), [1, 0, 0])
    }
}
