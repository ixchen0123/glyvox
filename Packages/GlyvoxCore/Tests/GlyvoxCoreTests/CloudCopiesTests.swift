import XCTest
@testable import GlyvoxCore

/// AD-324: a copy of a dictation that a provider still has is deleted later when the first try
/// fails. Time, keys and providers are injected; nothing here waits, asks or connects.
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
            let text = try await Self.dictate(provider, session: session, copies: list(session, time))
            XCTAssertEqual(text, "Hello", "\(provider): a refused deletion must not cost the text")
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
                _ = try await Self.dictate(provider, session: session, copies: copies)
                await copies.deleteNow()
                XCTAssertEqual(deletions.value, Self.paths(provider), "\(provider) \(status)")
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "\(provider) \(status)")
                session.invalidateAndCancel()
            }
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

    private static func session(_ answer: @escaping @Sendable (URLRequest) throws -> Int) -> URLSession {
        CopiesURLProtocol.handler = { (try answer($0), [:], "{}") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CopiesURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// A provider that transcribes "Hello" and answers deletions with `status`.
    private static func session(_ provider: ASRProviderKind, deletions: Locked<[String]>, onPoll: @escaping @Sendable () -> Void = {},
                                status: @escaping @Sendable () -> Int) -> URLSession {
        let session = session { _ in 200 }
        CopiesURLProtocol.handler = { request in
            let path = request.url!.path
            if request.httpMethod == "DELETE" { deletions.withLock { $0.append(path) }; return (status(), [:], "{}") }
            if request.httpMethod == "GET" { onPoll() }
            let body = switch path {
            case "/v2/upload": #"{"upload_url":"https://cdn.assemblyai.com/upload/fixture"}"#
            case "/v1/files": #"{"id":"\#(fileID)"}"#
            case "/upload/v1beta/files" where request.value(forHTTPHeaderField: "X-Goog-Upload-Command") == "start": "{}"
            case "/upload/v1beta/files":
                #"{"file":{"name":"files/fixture","uri":"https://generativelanguage.googleapis.com/v1beta/files/fixture","state":"ACTIVE"}}"#
            case "/v1beta/interactions": #"{"status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":"Hello"}]}]}"#
            case _ where path.hasSuffix("/transcript") && request.httpMethod == "GET":
                provider == .speechmatics ? "Hello" : #"{"text":"Hello"}"#
            case _ where provider == .speechmatics: request.httpMethod == "POST" ? #"{"id":"fixture-job"}"# : #"{"job":{"id":"fixture-job","status":"done"}}"#
            default: #"{"id":"\#(jobID)","status":"\#(request.httpMethod == "POST" ? "queued" : "completed")","text":"Hello"}"#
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

    private static func dictate(_ provider: ASRProviderKind, session: URLSession, copies: CloudCopies) async throws -> String {
        let engine: any Transcriber = switch provider {
        case .soniox: SonioxTranscriber(apiKey: "fixture-key", session: session, pollInterval: 0.01, copies: copies)
        case .assemblyAI: AssemblyAITranscriber(apiKey: "fixture-key", session: session, pollInterval: 0.01, copies: copies)
        case .speechmatics: SpeechmaticsTranscriber(apiKey: "fixture-key", session: session, pollInterval: 0.01, copies: copies)
        default: GeminiTranscriber(apiKey: "fixture-key", session: session, pollInterval: 0.01, copies: copies)
        }
        return try await engine.transcribe(samples: [0, 0.2, -0.2], hints: TranscriptionHints(language: "en", vocabulary: ["Glossary"])).text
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
    typealias Handler = @Sendable (URLRequest) throws -> (Int, [String: String], String)
    private static let callback = Locked<Handler?>(nil)
    static var handler: Handler? {
        get { callback.value }
        set { callback.value = newValue }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.resourceUnavailable) }
            let (status, headers, body) = try handler(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
