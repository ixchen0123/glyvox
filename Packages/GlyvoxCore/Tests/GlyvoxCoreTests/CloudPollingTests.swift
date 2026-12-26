import XCTest
@testable import GlyvoxCore

/// AD-290: one refused or lost status check must not end a transcription the provider
/// is still working on. Time is injected, so nothing here waits or reaches a provider.
final class CloudPollingTests: XCTestCase {
    private static let samples: [Float] = [0, 0.2, -0.2]
    private static let fileID = "11111111-1111-4111-8111-111111111111"
    private static let jobID = "22222222-2222-4222-8222-222222222222"

    override func tearDown() { PollingURLProtocol.handler = nil; super.tearDown() }

    private enum Provider: CaseIterable { case assemblyAI, gemini, speechmatics, soniox, sonioxMedia }

    /// A provider's answer to one status check or result download.
    private enum Answer: Sendable {
        case working, done, status(Int, retryAfter: String? = nil), offline(URLError.Code = .networkConnectionLost)
    }

    private struct Outcome {
        var text: String?
        var error: (any Error)?
        /// When each status check was sent, in seconds since the start.
        var checks: [TimeInterval]
        var waits: [TimeInterval]
        var posts: Int
        var deletes: Int
        var results: Int
    }

    /// Runs one transcription. `answer` gets the number of the status check, from 0.
    /// The Mac sleeps for `nap.seconds` while the request with that number is on its way, or, with
    /// `nap.wait`, during the wait with that number.
    private func run(_ provider: Provider, timeout: TimeInterval = 180, nap: Nap? = nil,
                     result: @escaping @Sendable (Int) -> Answer = { _ in .done },
                     answer: @escaping @Sendable (Int) -> Answer) async -> Outcome {
        let time = ManualTime(nap: nap)
        let checks = Locked<[TimeInterval]>([]), results = Locked(0), posts = Locked(0), deletes = Locked(0)
        PollingURLProtocol.handler = { request in
            let path = request.url!.path
            switch request.httpMethod {
            case "DELETE": deletes.withLock { $0 += 1 }; return .init()
            case "POST": posts.withLock { $0 += 1 }; return Self.created(provider, path: path, request)
            default: break
            }
            let isResult = path.hasSuffix("/transcript")
            let reply: Answer
            if isResult {
                let number = results.withLock { $0 += 1; return $0 - 1 }
                if case .result(number)? = nap?.during { time.sleepThrough() }
                reply = result(number)
            } else {
                let elapsed = time.elapsed
                let number = checks.withLock { $0.append(elapsed); return $0.count - 1 }
                if case .check(number)? = nap?.during { time.sleepThrough() }
                reply = answer(number)
            }
            switch reply {
            case .status(let status, let retryAfter):
                return .init(status: status, headers: retryAfter.map { ["Retry-After": $0] } ?? [:], body: #"{"error":"refused"}"#)
            case .offline(let code): throw URLError(code)
            case .working: return .init(body: Self.job(provider, isDone: false))
            case .done: return .init(body: isResult ? Self.transcript(provider) : Self.job(provider, isDone: true))
            }
        }
        let session = Self.session()
        defer { session.invalidateAndCancel() }
        var outcome = Outcome(checks: [], waits: [], posts: 0, deletes: 0, results: 0)
        do { outcome.text = try await Self.transcribe(provider, timeout: timeout, session: session, clock: time.clock) }
        catch { outcome.error = error }
        (outcome.checks, outcome.waits) = (checks.value, time.waits)
        (outcome.posts, outcome.deletes, outcome.results) = (posts.value, deletes.value, results.value)
        return outcome
    }

    private static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PollingURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func transcribe(_ provider: Provider, timeout: TimeInterval, session: URLSession, clock: CloudSpeechClock) async throws -> String {
        let hints = TranscriptionHints(language: "en")
        switch provider {
        case .assemblyAI:
            var engine = AssemblyAITranscriber(apiKey: "key", timeout: timeout, session: session); engine.clock = clock
            return try await engine.transcribe(samples: samples, hints: hints).text
        case .gemini:
            var engine = GeminiTranscriber(apiKey: "key", timeout: timeout, session: session); engine.clock = clock
            return try await engine.transcribe(samples: samples, hints: hints).text
        case .speechmatics:
            var engine = SpeechmaticsTranscriber(apiKey: "key", timeout: timeout, session: session); engine.clock = clock
            return try await engine.transcribe(samples: samples, hints: hints).text
        case .soniox:
            var engine = SonioxTranscriber(apiKey: "key", timeout: timeout, session: session); engine.clock = clock
            return try await engine.transcribe(samples: samples, hints: hints).text
        case .sonioxMedia:
            var engine = SonioxMediaTranscriber(key: "key", session: session); engine.clock = clock
            var document = TranscriptDocument(recordingID: "asset", title: "Test", configuration: .init(engine: .soniox))
            document.remoteFileID = fileID; document.remoteJobID = jobID
            let nowhere = URL(fileURLWithPath: "/nonexistent")
            return try await engine.transcribe(url: nowhere, stagingDirectory: nowhere, document: document) { _, _ in }.map(\.text).joined()
        }
    }

    private static func created(_ provider: Provider, path: String, _ request: URLRequest) -> PollingURLProtocol.Reply {
        if path == "/v2/upload" { return .init(body: #"{"upload_url":"https://cdn.assemblyai.com/upload/fixture"}"#) }
        if path == "/v1/files" { return .init(body: "{\"id\":\"\(fileID)\"}") }
        if request.value(forHTTPHeaderField: "X-Goog-Upload-Command") == "start" {
            return .init(headers: ["X-Goog-Upload-URL": "https://generativelanguage.googleapis.com/upload/v1beta/files?upload_id=fixture"])
        }
        if path == "/upload/v1beta/files" { return .init(body: "{\"file\":\(job(provider, isDone: false))}") }
        if path == "/v1beta/interactions" {
            return .init(body: #"{"status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":"Hello"}]}]}"#)
        }
        if provider == .speechmatics { return .init(status: 201, body: #"{"id":"fixture-job"}"#) }
        return .init(status: 201, body: job(provider, isDone: false))
    }

    private static func job(_ provider: Provider, isDone: Bool) -> String {
        switch provider {
        case .assemblyAI: "{\"id\":\"\(jobID)\",\"status\":\"\(isDone ? "completed" : "processing")\",\"text\":\"Hello\"}"
        case .gemini: "{\"name\":\"files/fixture\",\"uri\":\"https://generativelanguage.googleapis.com/v1beta/files/fixture\",\"state\":\"\(isDone ? "ACTIVE" : "PROCESSING")\"}"
        case .speechmatics: "{\"job\":{\"id\":\"fixture-job\",\"status\":\"\(isDone ? "done" : "running")\"}}"
        case .soniox, .sonioxMedia: "{\"id\":\"\(jobID)\",\"status\":\"\(isDone ? "completed" : "processing")\"}"
        }
    }

    private static func transcript(_ provider: Provider) -> String {
        provider == .speechmatics ? "Hello" : #"{"text":"Hello","tokens":[{"text":"Hello","start_ms":0,"end_ms":500}]}"#
    }

    /// The remote resources each provider's failure or success deletes. Transcribe keeps its
    /// job, whose ID is saved in the document, so the user can resume it.
    private func deletions(_ provider: Provider) -> Int {
        switch provider {
        case .soniox: 2
        case .sonioxMedia: 0
        default: 1
        }
    }

    /// Uploads and job creation of one successful transcription.
    private func posts(_ provider: Provider) -> Int {
        switch provider {
        case .assemblyAI, .soniox: 2
        case .gemini: 3
        case .speechmatics: 1
        case .sonioxMedia: 0
        }
    }

    private func assertSucceeded(_ outcome: Outcome, _ provider: Provider, _ message: String, line: UInt = #line) {
        XCTAssertNil(outcome.error, "\(provider) \(message)", line: line)
        XCTAssertEqual(outcome.text, "Hello", "\(provider) \(message)", line: line)
        XCTAssertEqual(outcome.posts, posts(provider), "\(provider) \(message): nothing is uploaded or created twice", line: line)
        XCTAssertEqual(outcome.deletes, deletions(provider), "\(provider) \(message)", line: line)
    }

    func testRefusedAndLostChecksAreRepeatedUntilTheTranscriptIsReady() async {
        let interruptions: [(String, Answer)] = [
            ("429", .status(429)), ("408", .status(408)), ("500", .status(500)), ("503", .status(503)),
            ("lost connection", .offline()), ("offline", .offline(.notConnectedToInternet)), ("timed out", .offline(.timedOut)),
        ]
        for provider in Provider.allCases {
            for (name, answer) in interruptions {
                let outcome = await run(provider) { $0 == 1 ? answer : $0 < 3 ? .working : .done }
                assertSucceeded(outcome, provider, name)
                XCTAssertEqual(outcome.checks.count, 4, "\(provider) \(name)")
            }
            // Failures count in a row, so a long job may meet more of them than the limit.
            let scattered = await run(provider) { $0 >= 24 ? .done : $0.isMultiple(of: 2) ? .status(503) : .working }
            assertSucceeded(scattered, provider, "scattered failures")
        }
    }

    /// The finished transcript is read the same way; only these providers fetch it separately.
    func testDownloadingTheResultIsRepeatedToo() async {
        for provider in [Provider.speechmatics, .soniox, .sonioxMedia] {
            for answer in [Answer.status(429, retryAfter: "3"), .status(502), .offline()] {
                let outcome = await run(provider, result: { $0 == 0 ? answer : .done }) { _ in .done }
                assertSucceeded(outcome, provider, "result")
                XCTAssertEqual(outcome.results, 2, "\(provider)")
            }
            let refused = await run(provider, result: { _ in .status(404) }) { _ in .done }
            // Transcribe tries one more job when the saved one has no text any more (AD-412).
            XCTAssertEqual(refused.results, provider == .sonioxMedia ? 2 : 1, "\(provider)")
            guard case TranscriberError.http(404, _)? = refused.error else { XCTFail("\(provider) \(String(describing: refused.error))"); continue }
        }
    }

    func testRetryAfterIsHonouredAsSecondsAndAsDate() async {
        // ManualTime starts at this instant.
        for (header, seconds) in [("7", 7.0), ("Thu, 01 Jan 2026 00:00:30 GMT", nil), ("0", 1.0), ("soon", 1.0)] as [(String, Double?)] {
            for provider in Provider.allCases {
                let outcome = await run(provider) { $0 == 0 ? .status(429, retryAfter: header) : .done }
                assertSucceeded(outcome, provider, "Retry-After \(header)")
                guard outcome.checks.count == 2 else { XCTFail("\(provider) \(header): \(outcome.checks)"); continue }
                if let seconds { XCTAssertEqual(outcome.checks[1] - outcome.checks[0], seconds, accuracy: 0.01, "\(provider) \(header)") }
                else { XCTAssertEqual(outcome.checks[1], 30, accuracy: 0.01, "\(provider) \(header)") }
            }
        }
        let now = ManualTime.start
        XCTAssertEqual(CloudSpeechReader.retryAfter(" 12 ", now: now), 12)
        XCTAssertEqual(CloudSpeechReader.retryAfter("Thu, 01 Jan 2026 00:01:00 GMT", now: now), 60)
        XCTAssertEqual(CloudSpeechReader.retryAfter("Wed, 31 Dec 2025 23:00:00 GMT", now: now), 0, "A past date means now")
        for invalid in [nil, "", "-5", "nan", "inf", "later"] as [String?] {
            XCTAssertNil(CloudSpeechReader.retryAfter(invalid, now: now), invalid ?? "nil")
        }
    }

    /// Repeated failures back off and stop, delete what the provider holds and say why.
    func testFailuresInARowAreBoundedAndExplained() async {
        for provider in Provider.allCases {
            let limited = await run(provider) { _ in .status(429) }
            XCTAssertEqual(limited.checks.count, CloudSpeechReader.maximumRetries + 1, "\(provider)")
            XCTAssertEqual(Array(limited.waits.suffix(4)), [1, 2, 4, 8], "\(provider)")
            XCTAssertEqual(limited.deletes, deletions(provider), "\(provider)")
            XCTAssertEqual(limited.error?.localizedDescription,
                           "The provider's rate or quota limit was reached. Check your account and try again later.", "\(provider)")

            let offline = await run(provider) { _ in .offline(.notConnectedToInternet) }
            XCTAssertEqual(offline.checks.count, CloudSpeechReader.maximumRetries + 1, "\(provider)")
            XCTAssertEqual((offline.error as? URLError)?.code, .notConnectedToInternet, "\(provider)")
            XCTAssertEqual(offline.deletes, deletions(provider), "\(provider)")
        }
    }

    func testOtherRefusalsFailAtOnce() async {
        for provider in Provider.allCases {
            for status in [400, 401, 403, 404] {
                let uploads = SpeechUploads()
                let outcome = await SpeechUploads.$current.withValue(uploads) { await run(provider) { _ in .status(status, retryAfter: "1") } }
                // Only 404 says that this one job is gone, and not the model (AD-431).
                XCTAssertEqual(uploads.hasLostJob, status == 404, "\(provider) \(status)")
                // Transcribe replaces a saved job that is gone with one more (AD-412).
                let isReplaced = provider == .sonioxMedia && status == 404
                XCTAssertEqual(outcome.checks.count, isReplaced ? 2 : 1, "\(provider) \(status)")
                XCTAssertEqual(outcome.deletes, isReplaced ? 2 : deletions(provider), "\(provider) \(status)")
                guard case TranscriberError.http(let actual, _)? = outcome.error else { XCTFail("\(provider) \(status)"); continue }
                XCTAssertEqual(actual, status)
            }
        }
    }

    /// AD-415: a long recording gets more time than the provider's own limit, and a short one the same.
    func testTheDeadlineFollowsTheLengthOfTheRecording() async {
        let long = [Float](repeating: 0.2, count: 200 * 16_000), hints = TranscriptionHints(language: "en")
        for provider in Provider.allCases where provider != .sonioxMedia {
            let time = ManualTime()
            PollingURLProtocol.handler = { request in
                switch request.httpMethod {
                case "DELETE": .init()
                case "POST": Self.created(provider, path: request.url!.path, request)
                default: .init(body: Self.job(provider, isDone: false))
                }
            }
            let session = Self.session()
            defer { session.invalidateAndCancel() }
            let engine: any Transcriber
            switch provider {
            case .assemblyAI:
                var made = AssemblyAITranscriber(apiKey: "key", timeout: 40, session: session); made.clock = time.clock; engine = made
            case .gemini:
                var made = GeminiTranscriber(apiKey: "key", timeout: 40, session: session); made.clock = time.clock; engine = made
            case .speechmatics:
                var made = SpeechmaticsTranscriber(apiKey: "key", timeout: 40, session: session); made.clock = time.clock; engine = made
            case .soniox:
                var made = SonioxTranscriber(apiKey: "key", timeout: 40, session: session); made.clock = time.clock; engine = made
            case .sonioxMedia: continue
            }
            do {
                _ = try await engine.transcribe(samples: long, hints: hints)
                XCTFail("\(provider) must fail")
            } catch { assertTimedOut(error, provider) }
            XCTAssertEqual(time.waits.reduce(0, +), 90, accuracy: 0.01, "\(provider)")
        }
    }

    /// No upload or job creation is repeated, whatever the failure.
    func testUploadsAndJobCreationAreNeverRepeated() async {
        for provider in Provider.allCases where provider != .sonioxMedia {
            for refused in 0..<posts(provider) {
                let count = Locked(0), time = ManualTime()
                PollingURLProtocol.handler = { request in
                    if request.httpMethod == "DELETE" { return .init() }
                    guard request.httpMethod == "POST" else { return .init(body: Self.job(provider, isDone: true)) }
                    let index = count.withLock { $0 += 1; return $0 - 1 }
                    if index == refused { return .init(status: 503, headers: ["Retry-After": "1"], body: "{}") }
                    return Self.created(provider, path: request.url!.path, request)
                }
                let session = Self.session()
                do {
                    _ = try await Self.transcribe(provider, timeout: 180, session: session, clock: time.clock)
                    XCTFail("\(provider) must fail")
                } catch TranscriberError.http(let status, _) { XCTAssertEqual(status, 503) } catch { XCTFail("\(provider) \(error)") }
                XCTAssertEqual(count.value, refused + 1, "\(provider)")
                session.invalidateAndCancel()
            }
        }
    }

    /// The deadline covers waits and retries, and a wait that cannot fit ends with its reason.
    func testDeadlineBoundsPollingAndRetries() async {
        for provider in Provider.allCases where provider != .sonioxMedia {
            let slow = await run(provider, timeout: 40) { _ in .working }
            assertTimedOut(slow.error, provider)
            XCTAssertEqual(slow.waits.reduce(0, +), 40, accuracy: 0.01, "\(provider)")
            XCTAssertEqual(slow.deletes, deletions(provider), "\(provider)")

            let late = await run(provider, timeout: 40) { _ in .status(429, retryAfter: "41") }
            XCTAssertEqual(late.checks.count, 1, "\(provider)")
            guard case TranscriberError.http(429, _)? = late.error else { XCTFail("\(provider) \(String(describing: late.error))"); continue }
            XCTAssertEqual(late.deletes, deletions(provider), "\(provider)")
        }
        // Long waits keep the two hours to a few requests.
        let media = await run(.sonioxMedia) { $0 < 16 && $0.isMultiple(of: 2) ? .status(429, retryAfter: "890") : .working }
        guard case TranscriberError.timedOut? = media.error else { return XCTFail("\(String(describing: media.error))") }
        XCTAssertEqual(media.waits.reduce(0, +), 7200, accuracy: 0.01)
    }

    /// AD-410: the provider goes on while the Mac sleeps, so a job that outlasted the deadline
    /// asleep is asked about once more, and only that. Nothing is uploaded or created again.
    func testAJobIsAskedAboutOnceMoreAfterTheMacSlept() async {
        // Gemini writes the transcript in a request of its own, which the deadline still ends.
        for provider in Provider.allCases where provider != .gemini {
            // Those whose first answer comes with the job wait before the first check.
            let firstWait = provider == .speechmatics || provider == .sonioxMedia ? 0 : 1
            for during in [Nap.During.check(1), .wait(firstWait)] {
                let nap = Nap(during: during)
                // The request under way is lost with its connection; a wait ends without one.
                let lost = if case .check = during { 1 } else { 0 }
                let finished = await run(provider, nap: nap) { $0 == 0 ? .working : $0 <= lost ? .offline(.timedOut) : .done }
                assertSucceeded(finished, provider, "\(during)")
                XCTAssertEqual(finished.checks.count, 2 + lost, "\(provider) \(during)")

                // The network needs a moment.
                let offline = await run(provider, nap: nap) { $0 == 0 ? .working : $0 <= lost + 2 ? .offline(.notConnectedToInternet) : .done }
                assertSucceeded(offline, provider, "\(during) offline")
                XCTAssertEqual(offline.checks.count, 4 + lost, "\(provider) \(during)")

                let working = await run(provider, nap: nap) { $0 == 0 || $0 > lost ? .working : .offline(.timedOut) }
                assertTimedOut(working.error, provider)
                XCTAssertEqual(working.checks.count, 2 + lost, "\(provider) \(during): asked once")
                XCTAssertEqual(working.posts, posts(provider), "\(provider)")
                XCTAssertEqual(working.deletes, deletions(provider), "\(provider)")
            }
        }
        for provider in [Provider.speechmatics, .soniox, .sonioxMedia] {
            let outcome = await run(provider, nap: Nap(during: .result(0)), result: { $0 == 0 ? .offline(.timedOut) : .done }) { _ in .done }
            assertSucceeded(outcome, provider, "asleep during the download")
            XCTAssertEqual(outcome.results, 2, "\(provider)")
        }
    }

    /// AssemblyAI refuses more than 60 checks of one transcript a minute, repeated ones included.
    /// Requests here take no time at all, so a real connection always makes fewer.
    func testChecksStayBelowSixtyAMinuteAndStartCloseTogether() async {
        // Long enough to pass a full minute at every provider, Transcribe's two-hour limit included.
        let steady: @Sendable (Int) -> Answer = { $0 < 120 ? .working : .done }
        let interrupted: @Sendable (Int) -> Answer = { $0 >= 120 ? .done : $0.isMultiple(of: 2) ? .status(503) : .working }
        let limited: @Sendable (Int) -> Answer = { $0 >= 120 ? .done : $0 % 5 == 4 ? .working : .status(429, retryAfter: "1") }
        for provider in Provider.allCases {
            for (name, answer) in [("steady", steady), ("interrupted", interrupted), ("limited", limited)] {
                let checks = await run(provider, answer: answer).checks
                var busiest = 0
                for start in checks { busiest = max(busiest, checks.filter { $0 >= start && $0 < start + 60 }.count) }
                XCTAssertLessThanOrEqual(busiest, 43, "\(provider) \(name)")
                XCTAssertGreaterThan(busiest, 20, "\(provider) \(name)")
            }
            let quick = await run(provider) { $0 < 3 ? .working : .done }
            XCTAssertLessThanOrEqual(quick.checks.last ?? .infinity, 2, "\(provider): a short recording waits no longer than before")
        }
    }

    /// AD-431: a refused first step or job costs nothing, also when the recording was stored before.
    /// Deleting that copy, which succeeds, does not hide how long to wait. A job that was made counts.
    func testWhatARefusalAtEachStepMayHaveCost() async {
        for provider in Provider.allCases where provider != .sonioxMedia {
            let last = posts(provider) - 1
            for step in 0...last {
                // These two say that only a transcription is charged. Soniox does not say it of an upload.
                let isStorage = step < last && [.gemini, .assemblyAI].contains(provider)
                for (status, isFree) in [(429, true), (402, true), (500, isStorage)] {
                    let count = Locked(0)
                    PollingURLProtocol.handler = { request in
                        guard request.httpMethod == "POST" else {
                            return .init(body: Self.job(provider, isDone: true))
                        }
                        guard count.withLock({ $0 += 1; return $0 - 1 }) == step else {
                            return Self.created(provider, path: request.url!.path, request)
                        }
                        return .init(status: status, headers: ["Retry-After": "30"], body: #"{"error":"refused"}"#)
                    }
                    let session = Self.session(), charges = SpeechUploads(), clock = ManualTime().clock
                    defer { session.invalidateAndCancel() }
                    do {
                        _ = try await SpeechUploads.$current.withValue(charges) {
                            try await Self.transcribe(provider, timeout: 180, session: session, clock: clock)
                        }
                        XCTFail("\(provider) \(step) \(status)")
                    } catch TranscriberError.http(let actual, _) { XCTAssertEqual(actual, status) } catch { XCTFail("\(provider) \(error)") }
                    XCTAssertEqual(charges.mayHaveCharged, !isFree, "\(provider) step \(step) \(status)")
                    XCTAssertEqual(charges.retryAfter, 30, "\(provider) step \(step) \(status)")
                    XCTAssertEqual(count.value, step + 1, "\(provider): nothing is sent again")
                }
            }
        }
        // The job exists: whatever a later check answers, it may cost something.
        for provider in Provider.allCases where provider != .gemini {
            let charges = SpeechUploads()
            let outcome = await SpeechUploads.$current.withValue(charges) { await run(provider) { _ in .status(429, retryAfter: "9") } }
            XCTAssertNotNil(outcome.error, "\(provider)")
            XCTAssertTrue(charges.mayHaveCharged, "\(provider)")
            XCTAssertEqual(charges.retryAfter, 9, "\(provider)")
        }
    }

    /// AssemblyAI refuses an empty account with 400, before it makes a job.
    func testAnEmptyAssemblyAIAccountCostsNothing() async {
        for (message, isFree) in [("Your current account balance is negative. Please top up to continue using the API.", true), ("The audio is not valid.", false)] {
            PollingURLProtocol.handler = { request in
                let path = request.url!.path
                guard request.httpMethod == "POST", path.hasSuffix("/transcript") else { return Self.created(.assemblyAI, path: path, request) }
                return .init(status: 400, body: "{\"error\":\"\(message)\"}")
            }
            let session = Self.session(), charges = SpeechUploads(), clock = ManualTime().clock
            defer { session.invalidateAndCancel() }
            do {
                _ = try await SpeechUploads.$current.withValue(charges) {
                    try await Self.transcribe(.assemblyAI, timeout: 180, session: session, clock: clock)
                }
                XCTFail(message)
            } catch {
                XCTAssertEqual(error.localizedDescription == TranscriberError.http(status: 402, body: "").localizedDescription, isFree, message)
            }
            XCTAssertEqual(charges.mayHaveCharged, !isFree, message)
        }
    }

    /// Gemini still prepares the file it stores, and nothing was ordered yet.
    func testWaitingForAStoredFileCostsNothing() async {
        let charges = SpeechUploads()
        let slow = await SpeechUploads.$current.withValue(charges) { await run(.gemini, timeout: 40) { _ in .working } }
        assertTimedOut(slow.error, .gemini)
        XCTAssertFalse(charges.mayHaveCharged)
    }

    /// AD-415: a provider that was told to transcribe the recording may charge for it. Gemini was not yet,
    /// and Transcribe keeps its job for Resume.
    private func assertTimedOut(_ error: (any Error)?, _ provider: Provider, line: UInt = #line) {
        switch error {
        case TranscriberError.timedOut? where [.gemini, .sonioxMedia].contains(provider): break
        case TranscriberError.timedOutAfterUpload? where ![.gemini, .sonioxMedia].contains(provider): break
        default: XCTFail("\(provider) \(String(describing: error))", line: line)
        }
    }

    /// Cancelling during a wait ends it at once and still deletes the provider's copy.
    func testCancellationInterruptsAWaitAndCleansUp() async {
        for provider in Provider.allCases {
            for answer in [Answer.working, .status(429, retryAfter: "50"), .offline()] {
                let deletes = Locked(0), checks = Locked(0)
                PollingURLProtocol.handler = { request in
                    switch request.httpMethod {
                    case "DELETE": deletes.withLock { $0 += 1 }; return .init()
                    case "POST": return Self.created(provider, path: request.url!.path, request)
                    default: checks.withLock { $0 += 1 }
                    }
                    switch answer {
                    case .status(let status, let retryAfter): return .init(status: status, headers: ["Retry-After": retryAfter ?? "1"])
                    case .offline(let code): throw URLError(code)
                    default: return .init(body: Self.job(provider, isDone: false))
                    }
                }
                let waiting = expectation(description: "Waiting after a check")
                waiting.assertForOverFulfill = false
                // Real time that never moves on by itself: only cancellation ends this wait.
                let clock = CloudSpeechClock(now: { Date() }, sleep: { _ in
                    if checks.value > 0 { waiting.fulfill(); try await Task.sleep(for: .seconds(3600)) }
                })
                let session = Self.session()
                let task = Task { try await Self.transcribe(provider, timeout: 180, session: session, clock: clock) }
                await fulfillment(of: [waiting], timeout: 10)
                let cancelled = Date()
                task.cancel()
                do { _ = try await task.value; XCTFail("\(provider) must cancel") }
                catch { XCTAssertTrue(error is CancellationError, "\(provider) \(error)") }
                XCTAssertLessThan(Date().timeIntervalSince(cancelled), 5, "\(provider)")
                XCTAssertEqual(checks.value, 1, "\(provider)")
                XCTAssertEqual(deletes.value, deletions(provider), "\(provider)")
                session.invalidateAndCancel()
            }
        }
    }
}

/// Three hours asleep, longer than any deadline.
private struct Nap: Sendable {
    enum During: Sendable { case check(Int), wait(Int), result(Int) }
    let during: During
    static let seconds: TimeInterval = 3 * 60 * 60
}

/// A clock that jumps to the end of each wait.
private final class ManualTime: Sendable {
    private let nap: Nap?
    private let asleep = Locked<TimeInterval>(0)
    init(nap: Nap? = nil) { self.nap = nap }
    func sleepThrough() { asleep.withLock { $0 += Nap.seconds } }

    /// 2026-01-01 00:00:00 UTC.
    static let start = Date(timeIntervalSince1970: 1_767_225_600)
    private let state = Locked<[TimeInterval]>([])

    var waits: [TimeInterval] { state.value }
    var elapsed: TimeInterval { state.value.reduce(0, +) + asleep.value }
    var clock: CloudSpeechClock {
        .init(now: { Self.start.addingTimeInterval(self.elapsed) }, sleep: { seconds in
            try Task.checkCancellation()
            let count = self.state.withLock { $0.append(seconds); return $0.count }
            if case .wait(count - 1)? = self.nap?.during { self.sleepThrough() }
        })
    }
}

private final class PollingURLProtocol: URLProtocol {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = "{}"
    }
    typealias Handler = @Sendable (URLRequest) throws -> Reply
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
            let reply = try handler(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil,
                                                                  headerFields: reply.headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
