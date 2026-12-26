import XCTest
@testable import GlyvoxCore

final class SonioxMediaTests: XCTestCase {
    private let fileID = "11111111-1111-4111-8111-111111111111"
    private let jobID = "22222222-2222-4222-8222-222222222222"
    override func tearDown() { MediaHTTPFixture.handler = nil; super.tearDown() }
    private func session(_ handler: @escaping @Sendable (URLRequest) throws -> (Int, String)) -> URLSession {
        MediaHTTPFixture.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaHTTPFixture.self]
        return URLSession(configuration: configuration)
    }
    /// A resumed job neither uploads nor changes IDs and keeps speaker times; a new job
    /// opts into diarization and checkpoints its job ID before polling.
    func testResumedJobKeepsSpeakerTimesAndNewJobCheckpointsDiarizedJobID() async throws {
        var document = TranscriptDocument(recordingID: "asset", title: "Test", configuration: .init(engine: .soniox))
        document.remoteFileID = fileID; document.remoteJobID = jobID
        let id = jobID
        let session = session { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url!.path.hasSuffix("/transcript") {
                return (200, #"{"tokens":[{"text":"Hello","start_ms":1500,"end_ms":2100,"speaker":"2"},{"text":"<|end|>"}]}"#)
            }
            return (200, "{\"id\":\"\(id)\",\"status\":\"completed\"}")
        }
        let result = try await SonioxMediaTranscriber(key: "fixture", session: session)
            .transcribe(url: URL(fileURLWithPath: "/nonexistent"), stagingDirectory: URL(fileURLWithPath: "/nonexistent"), document: document) { _, _ in XCTFail("Resumed IDs must not change") }
        XCTAssertEqual(result, [.init(start: 1.5, end: 2.1, text: "Hello", speaker: "2")])

        var fresh = TranscriptDocument(recordingID: "asset", title: "Test", configuration: .init(engine: .soniox, identifySpeakers: true))
        fresh.remoteFileID = fileID
        let checkpoint = Checkpoint()
        let posting = self.session { request in
            if request.httpMethod == "POST" {
                var body = request.httpBody ?? Data()
                if let stream = request.httpBodyStream {
                    stream.open(); defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        if count <= 0 { break }; body.append(contentsOf: buffer.prefix(count))
                    }
                }
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(object["enable_speaker_diarization"] as? Bool, true)
                return (200, "{\"id\":\"\(id)\",\"status\":\"queued\"}")
            }
            if request.url!.path.hasSuffix("/transcript") { return (200, #"{"tokens":[]}"#) }
            return (200, "{\"id\":\"\(id)\",\"status\":\"completed\"}")
        }
        _ = try await SonioxMediaTranscriber(key: "fixture", session: posting)
            .transcribe(url: URL(fileURLWithPath: "/nonexistent"), stagingDirectory: URL(fileURLWithPath: "/nonexistent"), document: fresh) { file, job in await checkpoint.save(file, job) }
        let saved = await checkpoint.ids
        XCTAssertEqual(saved.0, fileID); XCTAssertEqual(saved.1, jobID)
    }
    /// Nothing could delete a copy later whose ID was not saved, also after cancelling (AD-322).
    func testAnUploadOrJobWhoseIDCannotBeSavedIsDeletedAtOnce() async throws {
        struct Refused: Error {}
        let staging = TestScratch.directory.appendingPathComponent("soniox-\(UUID().uuidString)")
        let audio = TestScratch.directory.appendingPathComponent("soniox-\(UUID().uuidString).wav")
        try Data([1, 2, 3]).write(to: audio)
        defer { try? FileManager.default.removeItem(at: staging); try? FileManager.default.removeItem(at: audio) }
        let ids = (file: fileID, job: jobID)
        for uploaded in [false, true] {
            var document = TranscriptDocument(recordingID: "asset", title: "Test", configuration: .init(engine: .soniox))
            if uploaded { document.remoteFileID = fileID }
            let deleted = Locked<[String]>([])
            let session = session { request in
                let path = request.url!.path
                if request.httpMethod == "DELETE" { deleted.withLock { $0.append(path) }; return (200, "{}") }
                return (200, path.hasSuffix("/files") ? "{\"id\":\"\(ids.file)\"}" : "{\"id\":\"\(ids.job)\",\"status\":\"queued\"}")
            }
            let work = Task { [document] in
                try await SonioxMediaTranscriber(key: "fixture", session: session)
                    .transcribe(url: audio, stagingDirectory: staging, document: document) { _, _ in
                        withUnsafeCurrentTask { $0?.cancel() }
                        throw Refused()
                    }
            }
            do { _ = try await work.value; XCTFail("The refusal was suppressed") } catch is Refused {}
            // The document still names a file that was uploaded before.
            XCTAssertEqual(deleted.withLock { $0 }, [uploaded ? "/v1/transcriptions/\(jobID)" : "/v1/files/\(fileID)"])
        }
    }
    // MARK: Jobs that ended without text (AD-412)

    private static let failed = #","status":"error","error_type":"internal_error","error_message":"Out of capacity"}"#
    private static let unreadable = #","status":"error","error_type":"invalid_audio_file","error_message":"No audio"}"#

    private func transcribe(_ soniox: FakeSoniox, file: String?, job: String?, copies: CloudCopies? = nil) async throws -> [TranscriptWord] {
        soniox.forgetSeen()
        let audio = TestScratch.directory.appendingPathComponent("soniox-\(UUID().uuidString).wav")
        let staging = TestScratch.directory.appendingPathComponent("soniox-\(UUID().uuidString)")
        try Data([1, 2, 3]).write(to: audio)
        defer { try? FileManager.default.removeItem(at: staging); try? FileManager.default.removeItem(at: audio) }
        var document = TranscriptDocument(recordingID: "asset", title: "Test", configuration: .init(engine: .soniox))
        document.remoteFileID = file; document.remoteJobID = job
        var engine = SonioxMediaTranscriber(key: "fixture", session: session { try soniox.answer($0) }, copies: copies)
        // Waits are over at once, and the clock moves by as much.
        let elapsed = Locked<TimeInterval>(0)
        engine.clock = CloudSpeechClock(now: { Date(timeIntervalSince1970: 1_767_225_600 + elapsed.value) },
                                        sleep: { seconds in elapsed.withLock { $0 += seconds } })
        return try await engine.transcribe(url: audio, stagingDirectory: staging, document: document) { file, job in
            try soniox.save(file, job)
        }
    }

    /// Resume used to read the failed job again, and again.
    func testAFailedJobIsReplacedOnResumeWithoutUploadingAgain() async throws {
        let soniox = FakeSoniox(jobs: [Self.failed])
        do { _ = try await transcribe(soniox, file: nil, job: nil); XCTFail("The failure was suppressed") } catch let error as TranscriberError {
            XCTAssertTrue(FailureText.reason(error).contains("Out of capacity"), FailureText.reason(error))
        }
        XCTAssertEqual(soniox.seen, ["POST files", "POST transcriptions", "GET transcriptions/1", "DELETE transcriptions/1"])
        XCTAssertEqual(soniox.ids, ["file 1", nil], "The upload is kept, the failed job is not")

        let words = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID)
        XCTAssertEqual(words.map(\.text), ["Hello"])
        XCTAssertEqual(soniox.seen, ["POST transcriptions", "GET transcriptions/2", "GET transcriptions/2/transcript"])
        XCTAssertEqual(soniox.ids, ["file 1", "job 2"])
    }

    /// What earlier versions left: a transcript that names a job Soniox will never finish.
    func testASavedJobThatEndedIsReplacedInTheSameResume() async throws {
        let ends: [(name: String, job: String?, transcript: Int)] = [
            ("failed", Self.failed, 200), ("deleted", nil, 200),
            ("its text was removed", FakeSoniox.completed, 409), ("its text is gone", FakeSoniox.completed, 404),
        ]
        for end in ends {
            let soniox = FakeSoniox(files: 1, jobs: [end.job], submitted: 1)
            soniox.transcriptStatus = [1: end.transcript]
            let words = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID)
            XCTAssertEqual(words.map(\.text), ["Hello"], end.name)
            XCTAssertEqual(soniox.seen.filter { !$0.hasPrefix("GET") }, ["DELETE transcriptions/1", "POST transcriptions"], end.name)
            XCTAssertEqual(soniox.ids, ["file 1", "job 2"], end.name)
        }

        // Only one more job for each Resume, also when that one fails.
        let soniox = FakeSoniox(files: 1, jobs: [Self.failed, Self.failed], submitted: 1)
        do { _ = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID); XCTFail("The failure was suppressed") } catch is TranscriberError {}
        XCTAssertEqual(soniox.seen.filter { $0.hasPrefix("POST") }, ["POST transcriptions"])
        XCTAssertEqual(soniox.ids, ["file 1", nil])
    }

    /// AD-431: another job may cost again, so the queue's own tries only let the ended one go.
    func testATryNobodyAskedForReplacesNoJob() async throws {
        for (job, transcript) in [(Self.failed as String?, 200), (nil, 200), (FakeSoniox.completed, 409)] {
            let soniox = FakeSoniox(files: 1, jobs: [job], submitted: 1), charges = SpeechUploads(mayOrderAgain: false)
            soniox.transcriptStatus = [1: transcript]
            do {
                _ = try await SpeechUploads.$current.withValue(charges) { try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID) }
                XCTFail("Another job was made")
            } catch is TranscriberError {}
            XCTAssertFalse(soniox.seen.contains { $0.hasPrefix("POST") }, "\(soniox.seen)")
            XCTAssertEqual(soniox.ids, ["file 1", nil])
            XCTAssertTrue(charges.mayHaveCharged)
            let words = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID)
            XCTAssertEqual(words.map(\.text), ["Hello"])
        }
    }

    func testARecordingSonioxNoLongerHasOrCannotReadIsUploadedAgain() async throws {
        do { // Deleted together with its job, or it belongs to another key
            let soniox = FakeSoniox(files: 1, jobs: [nil], submitted: 1)
            soniox.missingFiles = [1]
            let words = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID)
            XCTAssertEqual(words.map(\.text), ["Hello"])
            XCTAssertEqual(soniox.seen, ["GET transcriptions/1", "DELETE transcriptions/1", "POST transcriptions", "GET files/1",
                                         "POST files", "POST transcriptions", "GET transcriptions/2", "GET transcriptions/2/transcript"])
            XCTAssertEqual(soniox.ids, ["file 2", "job 2"])
        }
        do { // The upload itself is the problem
            let soniox = FakeSoniox(jobs: [Self.unreadable])
            do { _ = try await transcribe(soniox, file: nil, job: nil); XCTFail("The failure was suppressed") } catch is TranscriberError {}
            XCTAssertEqual(soniox.seen.suffix(2), ["DELETE transcriptions/1", "DELETE files/1"])
            XCTAssertEqual(soniox.ids, [nil, nil])
        }
        for status in [401, 402, 429, 500] { // AD-431: a refused upload says why, and only a clear refusal is free
            let soniox = FakeSoniox(), charges = SpeechUploads()
            soniox.uploadStatus = status
            do {
                _ = try await SpeechUploads.$current.withValue(charges) { try await transcribe(soniox, file: nil, job: nil) }
                XCTFail("The refusal was suppressed")
            } catch TranscriberError.http(let actual, _) { XCTAssertEqual(actual, status) }
            XCTAssertEqual(charges.mayHaveCharged, status == 500, "\(status)")
            XCTAssertEqual(soniox.seen, ["POST files"])
        }
        do { // A refusal that is not about the file uploads nothing
            let soniox = FakeSoniox(files: 1)
            soniox.submitStatus = 400
            do { _ = try await transcribe(soniox, file: soniox.fileID, job: nil); XCTFail("The refusal was suppressed") }
            catch TranscriberError.http(let status, _) { XCTAssertEqual(status, 400) }
            XCTAssertEqual(soniox.seen, ["POST transcriptions", "GET files/1"])
            XCTAssertEqual(soniox.ids, ["file 1", nil])
        }
    }

    /// Soniox may still be working on it, and another job would be paid for as well.
    func testAJobSonioxSaysNothingAboutIsKept() async throws {
        let unclear: [(name: String, reply: FakeSoniox.Trouble)] = [
            ("offline", .offline), ("server error", .status(500)), ("refused key", .status(401)),
            ("rate limit", .status(429)), ("still running for hours", .working), ("not a reply", .nonsense),
        ]
        for (name, trouble) in unclear {
            let soniox = FakeSoniox(files: 1, jobs: [FakeSoniox.completed], submitted: 1)
            soniox.trouble = trouble
            do { _ = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID); XCTFail(name) } catch {}
            XCTAssertEqual(Set(soniox.seen), ["GET transcriptions/1"], name)
            XCTAssertEqual(soniox.ids, ["file 1", "job 1"], name)

            soniox.trouble = nil
            let words = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID)
            XCTAssertEqual(words.map(\.text), ["Hello"], name)
            XCTAssertEqual(soniox.seen, ["GET transcriptions/1", "GET transcriptions/1/transcript"], name)
        }
    }

    /// The transcript names the failed job until something else does.
    func testAFailedJobIsNeverForgottenBeforeItsDeletionIsCertain() async throws {
        let folder = TestScratch.directory.appendingPathComponent("soniox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func copies(_ list: URL) -> CloudCopies { CloudCopies(file: list, credentialReader: { _ in nil }) }
        do { // The list takes it over. Without a key it stays there.
            let list = folder.appendingPathComponent("copies.json")
            let soniox = FakeSoniox(files: 1, jobs: [Self.failed], submitted: 1)
            let words = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID, copies: copies(list))
            XCTAssertEqual(words.map(\.text), ["Hello"])
            let saved = try String(contentsOf: list, encoding: .utf8)
            XCTAssertTrue(saved.contains(FakeSoniox.id(job: 1)))
            XCTAssertFalse(saved.contains(FakeSoniox.id(file: 1)), "The upload is still in use")
            XCTAssertFalse(soniox.seen.contains { $0.hasPrefix("DELETE") })
        }
        do { // No list on disk, and Soniox does not delete it
            let soniox = FakeSoniox(files: 1, jobs: [Self.failed], submitted: 1)
            soniox.deleteStatus = 500
            let nowhere = folder.appendingPathComponent("missing/copies.json")
            do { _ = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID, copies: copies(nowhere)); XCTFail("The failure was suppressed") }
            catch let error as TranscriberError { XCTAssertTrue(FailureText.reason(error).contains("Out of capacity")) }
            XCTAssertEqual(soniox.ids, ["file 1", "job 1"])
            XCTAssertFalse(soniox.seen.contains { $0.hasPrefix("POST") })
            // The next Resume gets through.
            soniox.deleteStatus = 200
            let words = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID)
            XCTAssertEqual(words.map(\.text), ["Hello"])
        }
        do { // The transcript cannot be saved
            let soniox = FakeSoniox(files: 1, jobs: [Self.failed], submitted: 1)
            soniox.savesIDs = false
            do { _ = try await transcribe(soniox, file: soniox.fileID, job: soniox.jobID); XCTFail("The failure was suppressed") }
            catch is TranscriberError {}
            XCTAssertEqual(soniox.ids, ["file 1", "job 1"])
            XCTAssertFalse(soniox.seen.contains { $0.hasPrefix("POST") })
        }
    }

    func testCleanupOnlyKnownIDsIsIdempotentAndReportsFailure() async throws {
        let session = session { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            return (404, "{}")
        }
        try await SonioxMediaTranscriber(key: "fixture", session: session).cleanup(fileID: fileID, jobID: jobID)
        do {
            try await SonioxMediaTranscriber(key: "fixture", session: session).cleanup(fileID: "../another-user", jobID: nil)
            XCTFail("Unsafe identifier accepted")
        } catch TranscriberError.invalidResponse {}
        let failing = self.session { _ in (500, "{}") }
        do {
            try await SonioxMediaTranscriber(key: "fixture", session: failing).cleanup(fileID: fileID, jobID: nil)
            XCTFail("Cleanup failure was suppressed")
        } catch TranscriberError.http(let status, _) { XCTAssertEqual(status, 500) }
    }
}
/// Soniox and the transcript that names its copies. Files and jobs are numbered from 1.
private final class FakeSoniox: Sendable {
    enum Trouble: Sendable { case offline, status(Int), working, nonsense }
    struct CannotSave: Error {}
    static let completed = #","status":"completed"}"#

    private struct State {
        var files: Int
        /// What each job answers after its ID; nil for one that is gone. Later jobs complete.
        var jobs: [String?]
        var submitted: Int
        var file: String?
        var job: String?
        var seen: [String] = []
        var trouble: Trouble?
        var transcriptStatus: [Int: Int] = [:]
        var missingFiles: Set<Int> = []
        var uploadStatus = 200
        var submitStatus = 200
        var deleteStatus = 200
        var savesIDs = true
    }
    private let state: Locked<State>

    init(files: Int = 0, jobs: [String?] = [], submitted: Int = 0) {
        state = Locked(State(files: files, jobs: jobs, submitted: submitted,
                             file: files > 0 ? Self.id(file: files) : nil, job: submitted > 0 ? Self.id(job: submitted) : nil))
    }

    static func id(file number: Int) -> String { "11111111-1111-4111-8111-11111111111\(number)" }
    static func id(job number: Int) -> String { "22222222-2222-4222-8222-22222222222\(number)" }

    var fileID: String? { state.value.file }
    var jobID: String? { state.value.job }
    /// The IDs the transcript names, by number.
    var ids: [String?] { [fileID.map { "file \($0.suffix(1))" }, jobID.map { "job \($0.suffix(1))" }] }
    /// Requests of the latest transcription.
    var seen: [String] { state.value.seen }
    var trouble: Trouble? { get { state.value.trouble } set { state.withLock { $0.trouble = newValue } } }
    var transcriptStatus: [Int: Int] { get { state.value.transcriptStatus } set { state.withLock { $0.transcriptStatus = newValue } } }
    var missingFiles: Set<Int> { get { state.value.missingFiles } set { state.withLock { $0.missingFiles = newValue } } }
    var uploadStatus: Int { get { state.value.uploadStatus } set { state.withLock { $0.uploadStatus = newValue } } }
    var submitStatus: Int { get { state.value.submitStatus } set { state.withLock { $0.submitStatus = newValue } } }
    var deleteStatus: Int { get { state.value.deleteStatus } set { state.withLock { $0.deleteStatus = newValue } } }
    var savesIDs: Bool { get { state.value.savesIDs } set { state.withLock { $0.savesIDs = newValue } } }

    func forgetSeen() { state.withLock { $0.seen = [] } }

    func save(_ file: String?, _ job: String?) throws {
        try state.withLock { state in
            guard state.savesIDs else { throw CannotSave() }
            state.file = file; state.job = job
        }
    }

    func answer(_ request: URLRequest) throws -> (Int, String) {
        let method = request.httpMethod ?? "GET"
        let parts = request.url!.path.split(separator: "/").dropFirst().map(String.init)
        let number = parts.count > 1 ? Int(parts[1].suffix(1))! : 0
        return try state.withLock { state in
            state.seen.append(([method + " " + parts[0]] + (number > 0 ? ["\(number)"] : []) + parts.dropFirst(2)).joined(separator: "/"))
            switch (method, parts[0]) {
            case ("DELETE", _): return (state.deleteStatus, "{}")
            case ("POST", "files"):
                guard state.uploadStatus == 200 else { return (state.uploadStatus, "{}") }
                state.files += 1
                return (200, "{\"id\":\"\(Self.id(file: state.files))\"}")
            case ("POST", _):
                if state.missingFiles.contains(state.files) { return (404, #"{"error_type":"file_not_found"}"#) }
                guard state.submitStatus == 200 else { return (state.submitStatus, "{}") }
                state.submitted += 1
                return (200, "{\"id\":\"\(Self.id(job: state.submitted))\",\"status\":\"queued\"}")
            case (_, "files"): return (state.missingFiles.contains(number) ? 404 : 200, "{}")
            default: break
            }
            switch state.trouble {
            case .offline: throw URLError(.notConnectedToInternet)
            case .status(let status): return (status, "{}")
            case .nonsense: return (200, "<html>")
            case .working: return (200, "{\"id\":\"\(Self.id(job: number))\",\"status\":\"processing\"}")
            case nil: break
            }
            if parts.count > 2 {
                return (state.transcriptStatus[number] ?? 200, #"{"tokens":[{"text":"Hello","start_ms":0,"end_ms":500}]}"#)
            }
            let reply = state.jobs.indices.contains(number - 1) ? state.jobs[number - 1] : Self.completed
            return reply.map { (200, "{\"id\":\"\(Self.id(job: number))\"" + $0) } ?? (404, "{}")
        }
    }
}

private actor Checkpoint {
    var ids: (String?, String?) = (nil, nil)
    func save(_ file: String?, _ job: String?) { ids = (file, job) }
}
private final class MediaHTTPFixture: URLProtocol {
    private static let callback = Locked<(@Sendable (URLRequest) throws -> (Int, String))?>(nil)
    static var handler: (@Sendable (URLRequest) throws -> (Int, String))? {
        get { callback.value }
        set { callback.value = newValue }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, body) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
