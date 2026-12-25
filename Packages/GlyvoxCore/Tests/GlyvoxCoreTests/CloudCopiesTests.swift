import XCTest
@testable import GlyvoxCore

/// AD-324: a copy of a dictation that a provider still has is deleted later when the first try
/// fails. AD-325: its text never waits for that. Time, keys and providers are injected.
final class CloudCopiesTests: XCTestCase {
    private static let fileID = "11111111-1111-4111-8111-111111111111"
    private static let jobID = "22222222-2222-4222-8222-222222222222"
    private static let providers: [ASRProviderKind] = [.soniox, .assemblyAI, .speechmatics, .gemini]
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("cloud-copies.json") }

    override func setUpWithError() throws {
        directory = TestScratch.directory.appendingPathComponent("CloudCopies-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() {
        CopiesURLProtocol.handler = nil
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    // MARK: - From dictation

    func testARefusedDeletionIsRepeatedAfterARelaunch() async throws {
        for provider in Self.providers {
            let time = Time(), deletions = Locked<[String]>([]), listedWhileRunning = Locked("")
            let refuses = Locked(true), file = file
            let session = Self.session(provider, deletions: deletions, onPoll: {
                listedWhileRunning.withLock { $0 = (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
            }) { refuses.value ? 409 : 200 }
            let copies = list(session, time)
            let text = try await Self.engine(provider, session, copies).transcribe(samples: Self.samples, hints: Self.hints).text
            XCTAssertEqual(text, "Hello", "\(provider): a refused deletion must not cost the text")
            await copies.worker?.value
            let expected = Self.paths(provider)
            XCTAssertEqual(deletions.value, expected, "\(provider)")

            // Listed before the first check, so a crash there loses no ID.
            for id in expected.map({ $0.split(separator: "/").last! }) where provider != .gemini {
                XCTAssertTrue(listedWhileRunning.value.contains(id), "\(provider) \(id)")
            }
            let saved = try String(contentsOf: file, encoding: .utf8)
            for secret in ["fixture-key", "Hello", "Glossary", "https"] { XCTAssertFalse(saved.contains(secret), "\(provider) \(secret)") }
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)

            // Too early, then after the first delay, in a new process.
            refuses.withLock { $0 = false }
            let relaunched = list(session, time)
            await relaunched.start()
            await relaunched.runDue()
            XCTAssertEqual(deletions.value.count, expected.count, "\(provider): not before its time")
            time.pass(CloudCopies.delay(afterRefusals: 1))
            await relaunched.runDue()
            XCTAssertEqual(deletions.value, expected + expected, "\(provider)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "\(provider): nothing is left to delete")
            session.invalidateAndCancel()
        }
    }

    func testASuccessfulDictationLeavesNoList() async throws {
        for provider in Self.providers {
            for status in [200, 404, 410] {
                let deletions = Locked<[String]>([])
                let session = Self.session(provider, deletions: deletions) { status }
                let copies = list(session, Time())
                _ = try await Self.engine(provider, session, copies).transcribe(samples: Self.samples, hints: Self.hints)
                await copies.worker?.value
                await copies.deleteNow()
                XCTAssertEqual(deletions.value, Self.paths(provider), "\(provider) \(status)")
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "\(provider) \(status)")
                session.invalidateAndCancel()
            }
        }
    }

    // MARK: - In the background (AD-325)

    /// No deletion is answered here, so waiting for one takes two seconds for each copy.
    func testTextAndTheNextDictationNeverWaitForADeletion() async throws {
        for provider in Self.providers {
            let deletions = Locked<[String]>([]), isDone = Locked(false), polled = expectation(description: "\(provider) runs")
            polled.assertForOverFulfill = false
            let session = Self.session(provider, deletions: deletions, onPoll: { polled.fulfill() }, isDone: { isDone.value }) { nil }
            let copies = list(session, Time())
            let factory = EngineFactory(status: await EngineStatus(), credentialReader: { _ in nil }, transcriberBuilder: { _ in
                Self.engine(provider, session, copies)
            })
            var config = ASRConfig(kind: provider)
            config.model = "fixture"
            let chosen = config

            // Cancelled while the provider still works on it. The next dictation needs the same lease.
            let first = Task { try await factory.transcribe(Self.samples, hints: Self.hints, config: chosen) }
            await fulfillment(of: [polled], timeout: 10)
            first.cancel()
            isDone.withLock { $0 = true }
            let second = try await factory.transcribe(Self.samples, hints: Self.hints, config: chosen)
            XCTAssertEqual(second.text, "Hello", "\(provider)")
            // Includes the wait for the lease, as History and Home show it.
            XCTAssertLessThan(second.latencyMs, 1_900, "\(provider)")
            do { _ = try await first.value; XCTFail("\(provider): not cancelled") } catch {}

            // Still tried at once, and still listed until the provider answers.
            try await until("\(provider) is asked") { CopiesURLProtocol.unanswered > 0 }
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "\(provider)")
            try await answerUntilEmpty()
            session.invalidateAndCancel()
        }
    }

    func testAFailedTranscriptionDoesNotWaitEither() async throws {
        for provider in Self.providers {
            let deletions = Locked<[String]>([])
            let session = Self.session(provider, deletions: deletions, fails: true) { nil }
            let copies = list(session, Time()), started = ContinuousClock.now
            do {
                _ = try await Self.engine(provider, session, copies).transcribe(samples: Self.samples, hints: Self.hints)
                XCTFail("\(provider): the failure was suppressed")
            } catch {}
            XCTAssertLessThan(started.duration(to: .now), .seconds(1.9), "\(provider)")
            try await answerUntilEmpty()
            session.invalidateAndCancel()
        }
    }

    /// After a crash nobody would know the ID, so these delete before the text is returned.
    func testWithoutAListOnDiskTheDeletionComesFirst() async throws {
        let folder = directory.appendingPathComponent("missing/cloud-copies.json")
        for provider in Self.providers {
            let deletions = Locked<[String]>([])
            let session = Self.session(provider, deletions: deletions) { 200 }
            let closed = list(session, Time())
            _ = await closed.finishForReset()
            let unsaved = CloudCopies(file: folder, credentialReader: { _ in "fixture-key" }, session: session, clock: Time().still)
            let notOwner = CloudCopies(file: nil, credentialReader: { _ in "fixture-key" }, session: session, clock: Time().still)
            for copies in [nil, notOwner, unsaved, closed] {
                deletions.withLock { $0 = [] }
                _ = try await Self.engine(provider, session, copies).transcribe(samples: Self.samples, hints: Self.hints)
                XCTAssertEqual(deletions.value, Self.paths(provider), "\(provider)")
            }
            session.invalidateAndCancel()
        }
    }

    func testQuittingDuringADeletionLeavesItToTheNextLaunch() async throws {
        let time = Time(), copy = CloudCopy(.sonioxFile, Self.fileID), requests = Locked(0)
        let first = list(Self.session { _ in nil }, time)
        await first.add(copy)
        let isTaken = await first.release([copy])
        XCTAssertTrue(isTaken)
        try await until("asked") { CopiesURLProtocol.unanswered == 1 }

        // The process ends here; its request is never answered.
        let relaunched = list(Self.session { _ in requests.withLock { $0 += 1 }; return 404 }, time)
        await relaunched.start()
        await relaunched.runDue()
        XCTAssertEqual(requests.value, 1, "Due at once, not after a delay")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testManyDictationsShareOneDeletionAtATime() async throws {
        let copies = list(Self.session { _ in nil }, Time())
        CopiesURLProtocol.resetPeak()
        for _ in 0..<30 {
            let copy = CloudCopy(.assemblyAIJob, UUID().uuidString)
            await copies.add(copy)
            let isTaken = await copies.release([copy])
            XCTAssertTrue(isTaken)
        }
        try await until("asked") { CopiesURLProtocol.unanswered == 1 }
        try await answerUntilEmpty()
        XCTAssertEqual(CopiesURLProtocol.peak, 1)
    }

    /// The keys go right after, so Reset cannot leave a copy to a deletion still under way.
    func testResetDeletesWhatADictationOrADeletionStillHolds() async throws {
        for status in [200, 409] {
            let time = Time(), asked = Locked<[String: Int]>([:])
            let background = CloudCopy(.sonioxFile, Self.fileID), cancelled = CloudCopy(.speechmaticsJob, "fixture-job")
            let copies = list(Self.session { request in
                let count = asked.withLock { $0[request.url!.path, default: 0] += 1; return $0[request.url!.path]! }
                // The background deletion gets no answer; the one Reset sends does.
                return request.url!.host!.contains("soniox") && count == 1 ? nil : status
            }, time)
            await copies.add(cancelled)
            await copies.add(background)
            let isTaken = await copies.release([background])
            XCTAssertTrue(isTaken)
            try await until("asked") { CopiesURLProtocol.unanswered == 1 }
            let left = await copies.finishForReset()
            XCTAssertEqual(asked.value, ["/v1/files/\(Self.fileID)": 2, "/v2/jobs/fixture-job": 1])
            XCTAssertEqual(left.map { $0.contains("Soniox") }, status == 200 ? [] : [true, false])

            // The late answer writes nothing into the emptied folder.
            try? FileManager.default.removeItem(at: file)
            CopiesURLProtocol.answer(500)
            await copies.worker?.value
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    /// Transcribe could not save the job's ID, and Soniox deletes no job that still runs.
    func testATranscriptionThatCannotSaveItsJobDeletesItLater() async throws {
        struct Refused: Error {}
        let time = Time(), deletions = Locked<[String]>([]), runs = Locked(true)
        let session = Self.session(.soniox, deletions: deletions) { runs.value ? 409 : 200 }
        var document = TranscriptDocument(recordingID: "asset", title: "Test", configuration: .init(engine: .soniox))
        document.remoteFileID = Self.fileID
        let copies = list(session, time)
        do {
            _ = try await SonioxMediaTranscriber(key: "fixture-key", session: session, copies: copies)
                .transcribe(url: file, stagingDirectory: directory, document: document) { _, _ in throw Refused() }
            XCTFail("The refusal was suppressed")
        } catch is Refused {}
        // The document still names the file.
        XCTAssertEqual(deletions.value, ["/v1/transcriptions/\(Self.jobID)"])
        runs.withLock { $0 = false }
        time.pass(CloudCopies.delay(afterRefusals: 1))
        await copies.runDue()
        XCTAssertEqual(deletions.value.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: - After a crash, and while offline

    func testACopyACrashLeftIsDeletedByTheTimerAtLaunch() async throws {
        let time = Time()
        await list(Self.session { _ in 200 }, time).add(.init(.assemblyAIJob, Self.jobID))

        let deleted = expectation(description: "Deleted")
        let session = Self.session { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.absoluteString, "https://api.assemblyai.com/v2/transcript/\(Self.jobID)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "asr.assemblyai fixture-key")
            deleted.fulfill()
            return 200
        }
        let relaunched = CloudCopies(file: file, credentialReader: { "\($0) fixture-key" }, session: session, clock: time.jumping)
        await relaunched.start()
        await fulfillment(of: [deleted], timeout: 10)
    }

    func testBeingOfflineNeverUsesUpTheTries() async throws {
        let time = Time(), requests = Locked(0), isOffline = Locked(true)
        let session = Self.session { _ in
            requests.withLock { $0 += 1 }
            if isOffline.value { throw URLError(.notConnectedToInternet) }
            return 204
        }
        let copies = list(session, time)
        await copies.add(.init(.sonioxFile, Self.fileID))
        await copies.tried(.init(.sonioxFile, Self.fileID), .unanswered)
        for _ in 0..<(CloudCopies.maximumRefusals * 2) {
            time.pass(CloudCopies.unansweredDelay)
            await copies.runDue()
        }
        XCTAssertEqual(requests.value, CloudCopies.maximumRefusals * 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        isOffline.withLock { $0 = false }
        time.pass(CloudCopies.unansweredDelay)
        await copies.runDue()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testTriesEnd() async throws {
        // After twelve refusals, further and further apart.
        let time = Time(), requests = Locked(0)
        let session = Self.session { _ in requests.withLock { $0 += 1 }; return 403 }
        let copies = list(session, time)
        await copies.add(.init(.sonioxJob, Self.jobID))
        await copies.tried(.init(.sonioxJob, Self.jobID), .refused)
        for refusals in 1..<CloudCopies.maximumRefusals {
            time.pass(CloudCopies.delay(afterRefusals: refusals) - 1)
            await copies.runDue()
            XCTAssertEqual(requests.value, refusals - 1, "too early")
            time.pass(1)
            await copies.runDue()
            XCTAssertEqual(requests.value, refusals)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        time.pass(86400)
        await copies.runDue()
        XCTAssertEqual(requests.value, CloudCopies.maximumRefusals - 1)

        // Once the provider has deleted it by itself, nothing is sent.
        for kind in CloudCopy.Kind.allCases {
            let copy = CloudCopy(kind, kind == .geminiFile ? "files/fixture" : Self.jobID)
            await copies.add(copy)
            await copies.tried(copy, .unanswered)
            time.pass(Double(copy.daysKept) * 86400)
            await copies.runDue()
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "\(kind)")
        }
        XCTAssertEqual(requests.value, CloudCopies.maximumRefusals - 1)
    }

    // MARK: - Keys

    func testAMissingOrRefusedKeySendsNothingAndTheKeySavedNowIsUsed() async throws {
        let time = Time(), key = Locked<Result<String?, Keychain.AccessError>>(.success(nil)), used = Locked<[String?]>([])
        let session = Self.session { request in
            used.withLock { $0.append(request.value(forHTTPHeaderField: "x-goog-api-key")) }
            return 200
        }
        let copies = CloudCopies(file: file, credentialReader: { reference in
            XCTAssertEqual(reference, "asr.gemini")
            return try key.value.get()
        }, session: session, clock: time.still)
        await copies.add(.init(.geminiFile, "files/fixture"))
        await copies.tried(.init(.geminiFile, "files/fixture"), .unanswered)
        for state in [Result<String?, Keychain.AccessError>.success(nil), .success(""), .failure(.authorizationRequired)] {
            key.withLock { $0 = state }
            time.pass(CloudCopies.unansweredDelay)
            await copies.runDue()
        }
        XCTAssertEqual(used.value, [])
        key.withLock { $0 = .success("new-key") }
        time.pass(CloudCopies.unansweredDelay)
        await copies.runDue()
        XCTAssertEqual(used.value, ["new-key"])
    }

    func testEveryKindGoesToItsOwnProviderOnly() throws {
        let expected: [CloudCopy.Kind: (String, String, String)] = [
            .sonioxJob: ("https://api.soniox.com/v1/transcriptions/\(Self.jobID)", "Authorization", "Bearer key"),
            .sonioxFile: ("https://api.soniox.com/v1/files/\(Self.jobID)", "Authorization", "Bearer key"),
            .assemblyAIJob: ("https://api.assemblyai.com/v2/transcript/\(Self.jobID)", "Authorization", "key"),
            .speechmaticsJob: ("https://eu1.asr.api.speechmatics.com/v2/jobs/\(Self.jobID)?force=true", "Authorization", "Bearer key"),
            .geminiFile: ("https://generativelanguage.googleapis.com/v1beta/files/\(Self.jobID)", "x-goog-api-key", "key")
        ]
        for kind in CloudCopy.Kind.allCases {
            let copy = CloudCopy(kind, (kind == .geminiFile ? "files/" : "") + Self.jobID)
            let request = try copy.deletion(key: "key", deadline: Date().addingTimeInterval(2))
            let (url, header, value) = try XCTUnwrap(expected[kind])
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.absoluteString, url)
            XCTAssertEqual(request.value(forHTTPHeaderField: header), value)
            for id in ["", "../\(Self.jobID)", "files/../x", "a/b", "x?y=1", "https://example.com"] {
                XCTAssertNil(CloudCopy(kind, id).url, "\(kind) \(id)")
            }
        }
    }

    // MARK: - The list

    func testACopyInUseIsLeftToItsDictation() async throws {
        let requests = Locked(0)
        let copies = list(Self.session { _ in requests.withLock { $0 += 1 }; return 200 }, Time())
        await copies.add(.init(.speechmaticsJob, "running"))
        await copies.runDue()
        await copies.deleteNow()
        XCTAssertEqual(requests.value, 0)
        await copies.tried(.init(.speechmaticsJob, "running"), .unanswered)
        await copies.deleteNow()
        XCTAssertEqual(requests.value, 1)
    }

    func testAnEditedNewerOrDamagedListIsSafe() async throws {
        let requests = Locked<[String]>([])
        let session = Self.session { request in requests.withLock { $0.append(request.url!.path) }; return 200 }
        try Data("""
        {"version":2,"copies":[
          {"copy":{"kind":"laterProvider","id":"x"},"since":0,"next":0},
          {"copy":{"kind":"sonioxFile","id":"../v1/other"},"since":0,"refusals":0,"next":0},
          {"copy":{"kind":"speechmaticsJob","id":"mine"},"since":\(Time.start.timeIntervalSinceReferenceDate),"refusals":0,"next":0}]}
        """.utf8).write(to: file)
        await list(session, Time()).deleteNow()
        XCTAssertEqual(requests.value, ["/v2/jobs/mine"])
        let left = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(left.contains("laterProvider"), "A newer version's entry stays for it")
        XCTAssertFalse(left.contains("mine"))

        try Data("damaged".utf8).write(to: file)
        let copies = list(session, Time())
        await copies.add(.init(.speechmaticsJob, "next"))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("next"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("unreadable") }.count, 1)
    }

    /// AD-358: a list that cannot be reached is not an empty one. Its IDs are the only way to delete those copies.
    func testAListThatCannotBeReachedIsNeverReplacedAndIsReadLater() async throws {
        let requests = Locked<[String]>([]), time = Time()
        let session = Self.session { request in requests.withLock { $0.append(request.url!.lastPathComponent) }; return 200 }
        func permit(_ mode: Int, _ url: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        let folder = directory!
        defer { try? permit(0o700, folder) }
        for (index, blocked) in [folder, file].enumerated() {
            let earlier = CloudCopy(.speechmaticsJob, "earlier\(index)"), meanwhile = CloudCopy(.speechmaticsJob, "meanwhile\(index)")
            await list(session, time).add(earlier)
            let saved = try Data(contentsOf: file)
            try permit(0, blocked)
            let copies = list(session, time)
            await copies.start()
            await copies.add(meanwhile)
            let tookOver = await copies.release([meanwhile])
            XCTAssertFalse(tookOver, "Not on disk, so its dictation deletes it before it ends")
            try permit(blocked == folder ? 0o700 : 0o600, blocked)
            XCTAssertEqual(try Data(contentsOf: file), saved, blocked.lastPathComponent)

            // The next use reads it again, and both are on disk.
            await copies.add(.init(.speechmaticsJob, "later\(index)"))
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in ["earlier", "meanwhile", "later"] { XCTAssertTrue(text.contains("\(name)\(index)"), name) }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [file.lastPathComponent], "Nothing was damaged")
            requests.withLock { $0 = [] }
            await copies.deleteNow()
            XCTAssertEqual(requests.value, ["earlier\(index)"], "The others are still in use")
            try FileManager.default.removeItem(at: file)
        }
    }

    func testACopyOfTheAppWithoutTheDataFolderWritesNothing() async throws {
        let copies = CloudCopies(file: nil, credentialReader: { _ in "fixture-key" }, session: Self.session { _ in 200 }, clock: Time().still)
        await copies.start()
        await copies.add(.init(.speechmaticsJob, "fixture"))
        await copies.tried(.init(.speechmaticsJob, "fixture"), .refused)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    // MARK: - Reset

    func testResetTriesOnceMoreAndNamesWhoMayStillHoldACopy() async throws {
        let isOffline = Locked(false), time = Time()
        let session = Self.session { request in
            if isOffline.value || request.url!.host!.contains("soniox") { throw URLError(.notConnectedToInternet) }
            return 200
        }
        for offline in [false, true] {
            isOffline.withLock { $0 = offline }
            let copies = list(session, time)
            for copy in [CloudCopy(.sonioxFile, Self.fileID), .init(.sonioxJob, Self.jobID), .init(.speechmaticsJob, "fixture")] {
                await copies.add(copy)
                await copies.tried(copy, .unanswered)
            }
            let left = await copies.finishForReset()
            XCTAssertEqual(left.map { $0.contains("Soniox") }, offline ? [true, false] : [true])
            XCTAssertTrue(left[0].contains("30 days"), left[0])
            if offline { XCTAssertTrue(left[1].contains("Speechmatics") && left[1].contains("7 days"), left[1]) }

            // Reset then empties the folder, and nothing may come back.
            try? FileManager.default.removeItem(at: file)
            await copies.add(.init(.speechmaticsJob, "late"))
            await copies.tried(.init(.speechmaticsJob, "fixture"), .refused)
            await copies.start()
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    // MARK: - Fixtures

    private func list(_ session: URLSession, _ time: Time) -> CloudCopies {
        CloudCopies(file: file, credentialReader: { _ in "fixture-key" }, session: session, clock: time.still)
    }

    private func until(_ what: String, _ isTrue: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(20)
        while !isTrue() {
            guard ContinuousClock.now < end else { XCTFail("Never: \(what)"); throw TranscriberError.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func answerUntilEmpty() async throws {
        try await until("the list is empty") {
            CopiesURLProtocol.answer(200)
            return !FileManager.default.fileExists(atPath: file.path)
        }
    }

    /// Nil leaves a request unanswered until `CopiesURLProtocol.answer`.
    private static func session(_ answer: @escaping @Sendable (URLRequest) throws -> Int?) -> URLSession {
        CopiesURLProtocol.handler = { (try answer($0), [:], "{}") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CopiesURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// A provider that transcribes "Hello" and answers deletions with `status`.
    private static func session(_ provider: ASRProviderKind, deletions: Locked<[String]>, onPoll: @escaping @Sendable () -> Void = {},
                                isDone: @escaping @Sendable () -> Bool = { true }, fails: Bool = false,
                                status: @escaping @Sendable () -> Int?) -> URLSession {
        let session = session { _ in 200 }
        CopiesURLProtocol.handler = { request in
            let path = request.url!.path
            if request.httpMethod == "DELETE" { deletions.withLock { $0.append(path) }; return (status(), [:], "{}") }
            if request.httpMethod == "GET" || path == "/v1beta/interactions" {
                onPoll()
                if fails { return (400, [:], "{}") }
            }
            let isDone = isDone()
            if !isDone, path == "/v1beta/interactions" { return (nil, [:], "") }
            let body = switch path {
            case "/v2/upload": #"{"upload_url":"https://cdn.assemblyai.com/upload/fixture"}"#
            case "/v1/files": #"{"id":"\#(fileID)"}"#
            case "/upload/v1beta/files" where request.value(forHTTPHeaderField: "X-Goog-Upload-Command") == "start": "{}"
            case "/upload/v1beta/files":
                #"{"file":{"name":"files/fixture","uri":"https://generativelanguage.googleapis.com/v1beta/files/fixture","state":"ACTIVE"}}"#
            case "/v1beta/interactions": #"{"status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":"Hello"}]}]}"#
            case _ where path.hasSuffix("/transcript") && request.httpMethod == "GET":
                provider == .speechmatics ? "Hello" : #"{"text":"Hello"}"#
            case _ where provider == .speechmatics: request.httpMethod == "POST" ? #"{"id":"fixture-job"}"# : #"{"job":{"id":"fixture-job","status":"\#(isDone ? "done" : "running")"}}"#
            default: #"{"id":"\#(jobID)","status":"\#(request.httpMethod == "POST" || !isDone ? "queued" : "completed")","text":"Hello"}"#
            }
            return (200, ["X-Goog-Upload-URL": "https://generativelanguage.googleapis.com/upload/v1beta/files?upload_id=fixture"], body)
        }
        return session
    }

    private static func paths(_ provider: ASRProviderKind) -> [String] {
        switch provider {
        case .soniox: ["/v1/transcriptions/\(jobID)", "/v1/files/\(fileID)"]
        case .assemblyAI: ["/v2/transcript/\(jobID)"]
        case .speechmatics: ["/v2/jobs/fixture-job"]
        default: ["/v1beta/files/fixture"]
        }
    }

    private static let samples: [Float] = [0, 0.2, -0.2]
    private static let hints = TranscriptionHints(language: "en", vocabulary: ["Glossary"])

    private static func engine(_ provider: ASRProviderKind, _ session: URLSession, _ copies: CloudCopies?) -> any Transcriber {
        switch provider {
        case .soniox: SonioxTranscriber(apiKey: "fixture-key", session: session, pollInterval: 0.01, copies: copies)
        case .assemblyAI: AssemblyAITranscriber(apiKey: "fixture-key", session: session, pollInterval: 0.01, copies: copies)
        case .speechmatics: SpeechmaticsTranscriber(apiKey: "fixture-key", session: session, pollInterval: 0.01, copies: copies)
        default: GeminiTranscriber(apiKey: "fixture-key", session: session, pollInterval: 0.01, copies: copies)
        }
    }

    private final class Time: Sendable {
        static let start = Date(timeIntervalSince1970: 1_767_225_600)
        private let elapsed = Locked<TimeInterval>(0)
        func pass(_ seconds: TimeInterval) { elapsed.withLock { $0 += seconds } }
        private var now: Date { Self.start.addingTimeInterval(elapsed.value) }
        /// The timer never fires: tests call `runDue()`.
        var still: CloudSpeechClock { .init(now: { self.now }, sleep: { _ in throw CancellationError() }) }
        /// Each wait is over at once.
        var jumping: CloudSpeechClock { .init(now: { self.now }, sleep: { self.pass($0) }) }
    }
}

private final class CopiesURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (Int?, [String: String], String)
    private struct State: Sendable {
        var handler: Handler?
        var waiting: [ObjectIdentifier: Waiting] = [:]
        var peak = 0
    }
    /// URLSession lets a protocol object answer from any thread; the test answers it once.
    private struct Waiting: @unchecked Sendable { let request: CopiesURLProtocol }
    private static let state = Locked(State())
    static var handler: Handler? {
        get { state.withLock { $0.handler } }
        set { state.withLock { $0.handler = newValue; $0.waiting = [:] } }
    }
    static var unanswered: Int { state.withLock { $0.waiting.count } }
    /// The most requests that had no answer at the same time.
    static var peak: Int { state.withLock { $0.peak } }
    static func resetPeak() { state.withLock { $0.peak = 0 } }
    static func answer(_ status: Int) {
        let waiting = state.withLock { state in
            defer { state.waiting = [:] }
            return state.waiting
        }
        for item in waiting.values { item.request.reply(status, [:], "{}") }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.resourceUnavailable) }
            let (status, headers, body) = try handler(request)
            if let status { return reply(status, headers, body) }
            let item = Waiting(request: self), id = ObjectIdentifier(self)
            Self.state.withLock { $0.waiting[id] = item; $0.peak = max($0.peak, $0.waiting.count) }
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {
        let id = ObjectIdentifier(self)
        Self.state.withLock { $0.waiting[id] = nil }
    }

    private func reply(_ status: Int, _ headers: [String: String], _ body: String) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
