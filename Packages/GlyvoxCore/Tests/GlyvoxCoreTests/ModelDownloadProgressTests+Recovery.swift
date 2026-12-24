import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-243: a dropped connection continues by itself, and nothing unverified is ever installed.
extension ModelDownloadProgressTests {
    private struct Fixture {
        let root: URL
        let data: Data
        var partials: URL { root.appendingPathComponent(".downloads") }
        var file: ModelDownloadTransfer.File {
            .init(url: URL(string: "https://example.invalid/weights")!, destination: root.appendingPathComponent("model/weights"),
                  size: Int64(data.count), sha256: data.testDigest)
        }
        var partial: URL { PartialFile.location(of: file.sha256, in: partials) }
        var installed: Data? { try? Data(contentsOf: file.destination) }

        init(bytes: Int = 1_000) throws {
            root = TestScratch.directory.appendingPathComponent("recovery-\(UUID())")
            data = Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func savePartial(_ bytes: Data) throws {
            try FileManager.default.createDirectory(at: partials, withIntermediateDirectories: true)
            try bytes.write(to: partial)
        }

        /// The error and every progress update of one download.
        func install(from source: FakeDownloadSource, hasBackup: Bool = false, free: Int64? = nil) async -> (error: (any Error)?, updates: [ModelDownloader.Progress]) {
            let updates = Locked<[ModelDownloader.Progress]>([])
            do {
                try await ModelDownloadTransfer.install([file], context: source.context(in: partials, free: free), hasBackup: hasBackup) { update in
                    updates.withLock { $0.append(update) }
                }
                return (nil, updates.value)
            } catch { return (error, updates.value) }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    func testADroppedConnectionContinuesWhereItStoppedAndSoDoesALaterDownload() async throws {
        do { // Within one download
            let fixture = try Fixture()
            defer { fixture.remove() }
            let source = FakeDownloadSource { request, index in .part(of: fixture.data, for: request, limit: index < 2 ? 300 : .max) }
            let (error, updates) = await fixture.install(from: source)
            XCTAssertNil(error)
            XCTAssertEqual(source.ranges, [nil, "bytes=300-", "bytes=600-"])
            XCTAssertEqual(source.waits.value, [2, 2], "New data starts the pauses over")
            XCTAssertTrue(source.requests.allSatisfy { $0.value(forHTTPHeaderField: "Accept-Encoding") == "identity" })
            XCTAssertEqual(fixture.installed, fixture.data)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.partial.path))
            let bytes = updates.compactMap(\.receivedBytes), fractions = updates.compactMap(\.fraction)
            XCTAssertEqual(bytes, bytes.sorted())
            XCTAssertEqual(fractions, fractions.sorted())
            XCTAssertEqual(fractions.last, 1)
            XCTAssertFalse(updates.contains { $0.phase == .restarting })
            XCTAssertEqual(updates.filter { $0.phase == .connecting }.count, 1, "A reconnection is not announced here")
        }

        do { // After giving up, as after quitting
            let fixture = try Fixture()
            defer { fixture.remove() }
            let first = FakeDownloadSource { request, index in
                index == 0 ? .part(of: fixture.data, for: request, limit: 420) : .failure(URLError(.notConnectedToInternet))
            }
            let interrupted = await fixture.install(from: first)
            XCTAssertEqual((interrupted.error as? URLError)?.code, .notConnectedToInternet)
            XCTAssertNil(fixture.installed)
            XCTAssertEqual(PartialFile.savedBytes(of: fixture.file.sha256, size: fixture.file.size, in: fixture.partials), 420)
            XCTAssertEqual(try XCTUnwrap(ModelDownloader.savedFraction(files: [fixture.file], archives: [], in: fixture.partials)), 0.42, accuracy: 0.0001)

            let second = FakeDownloadSource { request, _ in .part(of: fixture.data, for: request) }
            let resumed = await fixture.install(from: second)
            XCTAssertNil(resumed.error)
            XCTAssertEqual(second.ranges, ["bytes=420-"])
            XCTAssertEqual(try XCTUnwrap(resumed.updates.first?.fraction), 0.42, accuracy: 0.0001)
            XCTAssertEqual(fixture.installed, fixture.data)
        }

        do { // All bytes arrived, but the app quit before checking them
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.savePartial(fixture.data)
            let source = FakeDownloadSource([.failure(URLError(.badURL))])
            let (error, _) = await fixture.install(from: source)
            XCTAssertNil(error)
            XCTAssertEqual(source.requests.count, 0)
            XCTAssertEqual(fixture.installed, fixture.data)
        }
    }

    func testOnlyPassingFailuresAreTriedAgainAndFourWithoutNewDataEndIt() async throws {
        let defaults = ModelDownloadTransfer.Context(partials: TestScratch.directory)
        XCTAssertEqual(defaults.retryDelays, [2, 5, 15, 30])
        XCTAssertEqual(defaults.responseSeconds, 15)
        XCTAssertEqual(defaults.dataSeconds, 30)

        // A server that never answered gets two retries, one that did gets four.
        for (reply, waits) in [(FakeDownloadSource.Reply.failure(URLError(.networkConnectionLost)), [2.0, 5]),
                               (.failure(URLError(.timedOut)), [2, 5]), (.failure(URLError(.notConnectedToInternet)), [2, 5]),
                               (.refusal(429), [2, 5, 15, 30]), (.refusal(500), [2, 5, 15, 30]), (.refusal(503), [2, 5, 15, 30])] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let source = FakeDownloadSource([reply])
            let (error, _) = await fixture.install(from: source)
            XCTAssertNotNil(error)
            XCTAssertEqual(source.waits.value, waits)
            XCTAssertEqual(source.requests.count, waits.count + 1)
            XCTAssertNil(fixture.installed)
        }

        do { // New data counts the failures from the start
            let fixture = try Fixture()
            defer { fixture.remove() }
            let source = FakeDownloadSource { request, index in
                index == 2 ? .part(of: fixture.data, for: request, limit: 100) : .failure(URLError(.networkConnectionLost))
            }
            let (error, _) = await fixture.install(from: source)
            XCTAssertNotNil(error)
            XCTAssertEqual(source.waits.value, [2, 5, 2, 5, 15, 30])
        }

        for reply in [FakeDownloadSource.Reply.refusal(403), .refusal(404), .failure(URLError(.cancelled)),
                      .failure(CancellationError()), .failure(CocoaError(.fileWriteOutOfSpace))] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let source = FakeDownloadSource([reply])
            let (error, _) = await fixture.install(from: source)
            XCTAssertNotNil(error)
            XCTAssertEqual(source.waits.value, [])
            XCTAssertEqual(source.requests.count, 1)
        }

        // What the person reads names something they can do.
        func explained(_ error: any Error) -> ModelDownloader.DownloadError? { ModelDownloader.explained(error) as? ModelDownloader.DownloadError }
        guard case .offline? = explained(URLError(.notConnectedToInternet)), case .unreachable? = explained(URLError(.timedOut)),
              case .busy? = explained(ModelDownloader.DownloadError.download(file: "weights", status: 429)),
              case .download(_, 404)? = explained(ModelDownloader.DownloadError.download(file: "weights", status: 404)) else {
            return XCTFail("Wrong explanation")
        }
    }

    func testBytesThatDoNotBelongTogetherStartOver() async throws {
        // The host ignores Range, or cannot continue at that place in that file.
        let refusals: [(FakeDownloadSource.Reply, [String?])] = [
            (.init(status: 416), ["bytes=300-", nil]),
            (.init(status: 206, headers: ["Content-Range": "bytes 300-1999/2000"]), ["bytes=300-", nil]),
            (.init(status: 206, headers: ["Content-Range": "bytes 0-999/1000"]), ["bytes=300-", nil]),
            (.init(status: 206), ["bytes=300-", nil])
        ]
        for (refusal, ranges) in refusals {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.savePartial(fixture.data.prefix(300))
            let source = FakeDownloadSource { request, index in index == 0 ? refusal : .part(of: fixture.data, for: request) }
            let (error, updates) = await fixture.install(from: source)
            XCTAssertNil(error)
            XCTAssertEqual(source.ranges, ranges)
            XCTAssertEqual(source.waits.value, [])
            XCTAssertTrue(updates.contains { $0.phase == .restarting })
            XCTAssertEqual(fixture.installed, fixture.data)
        }
        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.savePartial(fixture.data.prefix(300))
            let source = FakeDownloadSource([.whole(fixture.data)])
            let (error, updates) = await fixture.install(from: source)
            XCTAssertNil(error)
            XCTAssertEqual(source.ranges, ["bytes=300-"])
            XCTAssertTrue(updates.contains { $0.phase == .restarting })
            XCTAssertTrue(updates.allSatisfy { ($0.receivedBytes ?? 0) <= fixture.file.size })
            XCTAssertEqual(fixture.installed, fixture.data)
        }

        do { // Saved bytes were wrong: one whole download settles it
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.savePartial(Data(repeating: 9, count: 300))
            let source = FakeDownloadSource { request, _ in .part(of: fixture.data, for: request) }
            let (error, updates) = await fixture.install(from: source)
            XCTAssertNil(error)
            XCTAssertEqual(source.ranges, ["bytes=300-", nil])
            XCTAssertTrue(updates.contains { $0.phase == .restarting })
            XCTAssertEqual(fixture.installed, fixture.data)
        }

        do { // The file itself was replaced: twice wrong ends it and leaves nothing behind
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.savePartial(fixture.data.prefix(300))
            let replaced = Data(repeating: 7, count: fixture.data.count)
            let source = FakeDownloadSource { request, _ in .part(of: replaced, for: request) }
            let (error, _) = await fixture.install(from: source)
            guard case ModelDownloader.DownloadError.checksumMismatch? = error else { return XCTFail("\(String(describing: error))") }
            XCTAssertEqual(source.ranges, ["bytes=300-", nil])
            XCTAssertNil(fixture.installed)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.partial.path))
        }
    }

    /// A company network or a proxy answers with its own page. That proves nothing about the
    /// bytes already saved, so they stay and the next attempt continues them.
    func testAPageInsteadOfTheFileKeepsWhatWasDownloaded() async throws {
        typealias Reply = FakeDownloadSource.Reply
        let page = Data("<html>Blocked</html>".utf8)
        let refused = Reply(status: 416)
        for replies in [[Reply.whole(page)],
                        [Reply(headers: ["Content-Type": "text/html"], body: page)],
                        [Reply(headers: ["Content-Type": "application/json"], body: page)],
                        [Reply(status: 403, headers: ["Content-Type": "text/html"], body: page)],
                        [refused, .whole(page)]] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.savePartial(fixture.data.prefix(300))
            let blocked = FakeDownloadSource(replies)
            let (error, _) = await fixture.install(from: blocked)
            guard case ModelDownloader.DownloadError.unexpectedContent? = error else { return XCTFail("\(String(describing: error))") }
            XCTAssertEqual((error as? ModelDownloader.DownloadError)?.retryCanHelp, true)
            XCTAssertEqual(blocked.waits.value, [])
            XCTAssertEqual(try Data(contentsOf: fixture.partial), Data(fixture.data.prefix(300)))
            XCTAssertNil(fixture.installed)

            let open = FakeDownloadSource { request, _ in .part(of: fixture.data, for: request) }
            let resumed = await fixture.install(from: open)
            XCTAssertNil(resumed.error)
            XCTAssertEqual(open.ranges, ["bytes=300-"])
            XCTAssertEqual(fixture.installed, fixture.data)
        }

        // Without anything saved, the page is not written either.
        let fixture = try Fixture()
        defer { fixture.remove() }
        let (error, _) = await fixture.install(from: FakeDownloadSource([Reply(headers: ["Content-Type": "text/html"], body: page)]))
        guard case ModelDownloader.DownloadError.unexpectedContent? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.partial.path))
    }

    /// Every Whisper model shares one tokenizer; having it is not a part of another model.
    func testASharedFileDoesNotMakeAModelLookUnfinished() throws {
        let shared = try Fixture(bytes: 100), model = try Fixture(bytes: 300)
        defer { shared.remove(); model.remove() }
        try FileManager.default.createDirectory(at: shared.file.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try shared.data.write(to: shared.file.destination)
        func fraction() -> Double? {
            ModelDownloader.savedFraction(files: [shared.file, model.file], archives: [], in: model.partials,
                                          model: model.file.destination.deletingLastPathComponent())
        }
        XCTAssertNil(fraction())
        try model.savePartial(model.data.prefix(100))
        XCTAssertEqual(try XCTUnwrap(fraction()), 0.5, accuracy: 0.0001)
    }

    func testASourceThatNeverAnswersIsLeftAtOnceOnlyWhenThereIsAnother() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let blocked = FakeDownloadSource([.silence])
        let withBackup = await fixture.install(from: blocked, hasBackup: true)
        XCTAssertEqual((withBackup.error as? URLError)?.code, .timedOut)
        XCTAssertEqual(blocked.requests.count, 1)
        XCTAssertEqual(blocked.waits.value, [])

        let alone = FakeDownloadSource([.silence])
        let withoutBackup = await fixture.install(from: alone)
        XCTAssertEqual((withoutBackup.error as? URLError)?.code, .timedOut)
        // Parakeet and most models: under a minute of Connecting, then a reason and Retry.
        XCTAssertEqual(alone.waits.value, [2, 5])

        // One that answered before gets its retries, and keeps its bytes.
        let dropped = FakeDownloadSource { request, index in index == 0 ? .part(of: fixture.data, for: request, limit: 300) : .silence }
        let answered = await fixture.install(from: dropped, hasBackup: true)
        XCTAssertEqual((answered.error as? URLError)?.code, .timedOut)
        XCTAssertEqual(dropped.waits.value, [2, 5, 15, 30])
        XCTAssertEqual(PartialFile.savedBytes(of: fixture.file.sha256, size: fixture.file.size, in: fixture.partials), 300)
    }

    func testTooLittleSpaceIsReportedBeforeAnyRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let reserve = ModelDownloadTransfer.Context.reserve
        XCTAssertEqual(reserve, 500_000_000)
        let source = FakeDownloadSource { request, _ in .part(of: fixture.data, for: request) }
        let short = await fixture.install(from: source, free: reserve + 990)
        guard case ModelDownloader.DownloadError.insufficientSpace(let required, let missing)? = short.error else {
            return XCTFail("\(String(describing: short.error))")
        }
        XCTAssertEqual(required, reserve + 1_000)
        XCTAssertEqual(missing, 10)
        XCTAssertEqual(source.requests.count, 0)
        XCTAssertEqual(source.waits.value, [])

        // Only what is still missing has to fit.
        try fixture.savePartial(fixture.data.prefix(300))
        let enough = await fixture.install(from: source, free: reserve + 700)
        XCTAssertNil(enough.error)
        XCTAssertEqual(source.ranges, ["bytes=300-"])

        // An archive also needs room for what it unpacks to.
        let archive = SherpaTranscriber.Model.Archive(url: fixture.file.url, bytes: 1_000, sha256: String(repeating: "0", count: 64))
        let unused = FakeDownloadSource([.failure(URLError(.badURL))])
        do {
            try await ModelDownloader.downloadSherpaArchive(archive, model: .orukeet, root: fixture.root,
                                                            context: unused.context(in: fixture.partials, free: reserve + 2_499)) { _ in }
            XCTFail("One byte is missing")
        } catch ModelDownloader.DownloadError.insufficientSpace(let required, let missing) {
            XCTAssertEqual(required, reserve + 2_500)
            XCTAssertEqual(missing, 1)
        }
        XCTAssertEqual(unused.requests.count, 0)
    }

    func testUnfinishedFilesAreRemovedWithTheirModelAndAfterAWeek() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let restore = TestScratch.useModels(in: fixture.root)
        defer { restore() }
        let config = ASRConfig(kind: .senseVoice)
        let digests = try ModelDownloader.files(for: config).map(\.sha256) + ModelDownloader.archives(for: config).map(\.sha256)
        XCTAssertGreaterThan(digests.count, 2)
        let other = PartialFile.location(of: String(repeating: "a", count: 64), in: fixture.partials)
        try fixture.savePartial(Data([1]))
        try Data([1]).write(to: other)
        let own = digests.map { PartialFile.location(of: $0, in: fixture.partials) }
        for url in own { try Data([1]).write(to: url) }
        ModelDownloader.removePartials(of: config, in: fixture.partials)
        XCTAssertTrue(own.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))

        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 86_400)], ofItemAtPath: other.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-6 * 86_400)], ofItemAtPath: fixture.partial.path)
        PartialFile.removeStale(in: fixture.partials, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.partial.path))

        // One being written stays, and a second download of the same file gets its own copy.
        let first = try PartialFile(fixture.file, in: fixture.partials), second = try PartialFile(fixture.file, in: fixture.partials)
        XCTAssertNotEqual(first.url, second.url)
        PartialFile.remove(first.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.url.path))
        second.close(keeping: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.url.path), "Nobody would continue a private copy")
        first.close(keeping: true)
        PartialFile.remove(first.url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
    }

    func testTimeLeftNeedsRecentSpeed() throws {
        func update(_ bytes: Int64, _ phase: ModelDownloader.Progress.Phase = .downloading) -> ModelDownloader.Progress {
            .init(phase, received: bytes, total: 1_000, name: "weights")
        }
        var rate = DownloadRate(now: 0)
        rate.add(update(400, .connecting), at: 0)
        rate.add(update(400), at: 1)
        rate.add(update(420), at: 3)
        XCTAssertNil(rate.secondsRemaining(of: 1_000, at: 3), "Two seconds say too little")
        rate.add(update(440), at: 5)
        XCTAssertEqual(try XCTUnwrap(rate.secondsRemaining(of: 1_000, at: 5)), 56, accuracy: 0.001)
        XCTAssertNil(rate.secondsRemaining(of: nil, at: 5))
        XCTAssertFalse(rate.isStalled(at: 14.9))
        XCTAssertTrue(rate.isStalled(at: 15))
        XCTAssertNil(rate.secondsRemaining(of: 1_000, at: 15))
        // The gap and the speed before it do not count.
        rate.add(update(450), at: 20)
        XCTAssertFalse(rate.isStalled(at: 20))
        XCTAssertNil(rate.secondsRemaining(of: 1_000, at: 20))
        rate.add(update(500), at: 25)
        XCTAssertEqual(try XCTUnwrap(rate.secondsRemaining(of: 1_000, at: 25)), 50, accuracy: 0.001)
        // Only the last ten seconds count.
        for second in 26...45 { rate.add(update(500 + Int64(second - 25)), at: Double(second)) }
        XCTAssertEqual(try XCTUnwrap(rate.secondsRemaining(of: 1_000, at: 45)), 480, accuracy: 0.001)
        rate.add(update(0, .restarting), at: 46)
        XCTAssertNil(rate.secondsRemaining(of: 1_000, at: 46))
    }

    /// The interface mentions a gap only after ten seconds, and stops when data arrives.
    @MainActor func testStoreMarksADownloadThatReceivesNothing() async throws {
        let clock = Locked(0.0), sent = Locked<Int64>(100), finish = Locked(false)
        let store = ModelDownloadStore(download: { _, progress in
            var last: Int64 = 0
            while !finish.value {
                let bytes = sent.value
                if bytes != last { progress(.init(.downloading, received: bytes, total: 1_000, name: "weights")) }
                last = bytes
                try await Task.sleep(for: .milliseconds(1))
            }
        }, installed: { _ in true }, now: { clock.value }, sleep: { seconds in
            let end = clock.value + seconds
            while clock.value < end { try await Task.sleep(for: .milliseconds(1)) }
        })
        let config = ASRConfig(kind: .parakeet)
        func wait(_ condition: (ModelDownloadStore.Job?) -> Bool) async throws {
            for _ in 0..<5_000 where !condition(store.jobs[config.engineID]) { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertTrue(condition(store.jobs[config.engineID]))
        }
        store.start(config)
        try await wait { $0?.progress?.receivedBytes == 100 }
        clock.value = 5
        sent.value = 200
        try await wait { $0?.progress?.receivedBytes == 200 }
        XCTAssertEqual(try XCTUnwrap(store.jobs[config.engineID]?.secondsRemaining), 40, accuracy: 0.001)
        XCTAssertEqual(store.jobs[config.engineID]?.isStalled, false)
        clock.value = 15.5
        try await wait { $0?.isStalled == true }
        XCTAssertNil(store.jobs[config.engineID]?.secondsRemaining)
        sent.value = 300
        try await wait { $0?.progress?.receivedBytes == 300 }
        XCTAssertEqual(store.jobs[config.engineID]?.isStalled, false)
        finish.value = true
        try await wait { $0?.progress == nil }
        XCTAssertNil(store.jobs[config.engineID]?.error)
    }

    /// Stopping a download is not a failure, and a failure waits until a page has shown it.
    @MainActor func testStoreTellsFailuresFromStoppedDownloads() async throws {
        typealias Failure = ModelDownloader.DownloadError
        let config = ASRConfig(kind: .parakeet)
        func store(received: Int64, _ error: any Error) async throws -> ModelDownloadStore {
            let store = ModelDownloadStore(download: { _, progress in
                progress(.init(.connecting, received: received, total: 1_000, name: "weights"))
                throw error
            }, installed: { _ in false })
            store.start(config)
            for _ in 0..<5_000 where store.isBusy { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertFalse(store.isBusy)
            return store
        }
        let kept = try await store(received: 420, Failure.offline)
        XCTAssertEqual(kept.jobs[config.engineID]?.failure, Failure.offline.localizedDescription)
        XCTAssertEqual(kept.unseenFailures, [config.engineID])
        kept.markFailuresSeen()
        XCTAssertEqual(kept.unseenFailures, [])
        XCTAssertNotNil(kept.jobs[config.engineID]?.failure, "Seeing a failure does not remove it from its row")

        let nothing = try await store(received: 0, Failure.offline)
        XCTAssertEqual(nothing.jobs[config.engineID]?.failure, "You’re offline.")

        // Deleting the unfinished files leaves nothing to report. A model that arrived is not deleted.
        for isInstalled in [false, true] {
            let removed = Locked(0)
            let store = ModelDownloadStore(download: { _, _ in }, installed: { _ in isInstalled }, remove: { _ in removed.withLock { $0 += 1 } })
            store.setPreviewFailure(Failure.busy, for: config)
            try store.discard(config)
            XCTAssertEqual(removed.value, isInstalled ? 0 : 1)
            XCTAssertEqual(store.jobs[config.engineID] == nil, !isInstalled)
            XCTAssertEqual(store.unseenFailures.isEmpty, !isInstalled)
        }

        let stopped = try await store(received: 420, CancellationError())
        XCTAssertEqual(stopped.jobs[config.engineID]?.isCancelled, true)
        XCTAssertNil(stopped.jobs[config.engineID]?.failure)
        XCTAssertEqual(stopped.unseenFailures, [])
    }

    /// AD-252: the button's download uses the second source and shows its size from the start; a
    /// retry goes back to asking the first one.
    @MainActor func testADownloadFromTheBackupNamesItsOwnSizeAtOnce() async throws {
        let config = ASRConfig(kind: .senseVoiceMultilingual)
        let bytes = try XCTUnwrap(ModelDownloader.backupBytes(for: config))
        XCTAssertNil(ModelDownloader.backupBytes(for: ASRConfig(kind: .parakeet)))
        let used = Locked<[String]>([])
        let store = ModelDownloadStore(download: { _, _ in used.withLock { $0.append("main") } },
                                       downloadBackup: { _, _ in
                                           used.withLock { $0.append("backup") }
                                           throw ModelDownloader.DownloadError.unreachable
                                       },
                                       installed: { _ in true })
        store.start(config, fromBackup: true)
        XCTAssertEqual(store.jobs[config.engineID]?.progress?.phase, .preparing)
        XCTAssertEqual(store.jobs[config.engineID]?.progress?.totalBytes, bytes)
        for _ in 0..<1_000 where store.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.jobs[config.engineID]?.isSourceUnreachable, true)
        store.start(config)
        XCTAssertNil(store.jobs[config.engineID]?.progress?.totalBytes)
        for _ in 0..<1_000 where store.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(used.value, ["backup", "main"])
        XCTAssertNil(store.jobs[config.engineID]?.error)
    }
}
