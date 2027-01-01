import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import SQLite3
import Synchronization
import XCTest

/// Transcription, library, dictionary, recording and cleanup commands, run through the
/// router with a fake speech engine and a disposable data directory.
@MainActor
final class ControlLibraryTests: XCTestCase {
    private var fixture: IsolatedContainer!
    private var container: AppContainer { fixture.container }
    private var history: HistoryStore { get throws { try XCTUnwrap(container.history) } }
    private var staging: ControlStaging { ControlStaging(directory: ControlPaths(dataDirectory: container.dataDirectory).staging) }

    /// What the fake engine hears; each test starts with "glide vox".
    private final class Heard: Sendable {
        let text = Mutex("glide vox")
        /// What the engine does with each file: nil gives words, as does an empty list.
        let failures = Mutex<[Failure?]>([])
        let asked = Mutex(0)
        let isOffline = Mutex(false)
    }
    private struct Failure: Sendable {
        let error: any Error & Sendable
        var retryAfter: TimeInterval?
    }
    private var heard: Heard!

    private struct Speech: Transcriber {
        let id = "command-speech"
        let heard: Heard
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            heard.asked.withLock { $0 += 1 }
            if let failure = heard.failures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                SpeechUploads.current?.asksToWait(failure.retryAfter)
                throw failure.error
            }
            return Transcript(text: heard.text.withLock { $0 }, engine: id, latencyMs: 1)
        }
    }

    override func setUp() async throws {
        let heard = Heard()
        self.heard = heard
        fixture = IsolatedContainer(transcriber: { _ in Speech(heard: heard) }, offline: {
            AsyncStream { $0.yield(heard.isOffline.withLock { $0 }) }
        })
        container.settings.commandLineEnabled = true
        container.settings.asr = ASRConfig(kind: .parakeet, language: "en")
        container.settings.llm = LLMConfig(kind: .none)
        container.pipeline.mediaPreflight = { _, _, _ in }
        try ControlPaths(dataDirectory: container.dataDirectory).prepare()
        container.mediaQueue?.start()
    }

    override func tearDown() async throws {
        await container.mediaQueue?.suspendWork()
        fixture.tearDown()
        fixture = nil
    }

    private func run(_ command: String, _ args: [String: JSONValue] = [:],
                     report: @escaping @Sendable (ControlEvent) -> Void = { _ in }) async throws -> ControlResult {
        let reply = await ControlRouter(container: container, staging: staging)
            .perform(ControlRequest(v: ControlProtocol.version, command: command, args: args), cancellation: ControlCancellation(), report: report)
        switch reply {
        case .result(let result): return result
        case .failure(let error): throw error
        case .event: throw ControlError(.internal, "An event is not a reply.")
        }
    }

    private func error(_ command: String, _ args: [String: JSONValue] = [:]) async -> ControlError? {
        do { _ = try await run(command, args); return nil } catch { return error as? ControlError }
    }

    private static let samples = (0..<16_000).map { sinf(Float($0) * 0.09) * 0.3 }

    /// A file the tool would have put in staging.
    private func staged(_ name: String, output: String? = nil) throws -> JSONValue {
        let file = fixture.root.appendingPathComponent("\(UUID().uuidString).wav")
        let asset = try history.saveRecording(samples: Self.samples)
        try history.openForExport(id: asset.id, to: file).copy()
        try history.deleteRecording(id: asset.id)
        let value = StagedInput(staged: try staging.add(file), name: name, output: output ?? (name as NSString).deletingPathExtension, bytes: 32_044)
        return try JSONValue(encoding: value)
    }

    private func text(_ result: ControlResult) -> [String: String] {
        Dictionary(result.artifacts.map { ($0.name, $0.text ?? "") }, uniquingKeysWith: { $1 })
    }

    // MARK: Transcribing

    func testTranscribeReturnsFilesAndKeepsTheTranscript() async throws {
        container.dictionary.add(DictionaryEntry(term: "Glyvox", aliases: ["glide vox"]))
        let notices = Mutex<[String]>([])
        let result = try await run("transcribe", ["path": [try staged("a/one.wav", output: "a/one"), try staged("two.wav", output: "two")],
                                                  "format": ["txt", "json"]]) { event in
            if event.event == "notice", let job = event.data?["job"]?.stringValue { notices.withLock { $0.append(job) } }
        }
        XCTAssertFalse(result.partial)
        XCTAssertEqual(result.artifacts.map(\.name), ["a/one.txt", "a/one.json", "two.txt", "two.json"])
        XCTAssertEqual(text(result)["two.txt"], "Glyvox\n", "The dictionary applies as it does in the app")
        let job = try XCTUnwrap(result.data["job"]?.objectValue)
        XCTAssertEqual(job["state"], "done")
        let id = try XCTUnwrap(job["id"]?.stringValue)
        XCTAssertEqual(notices.withLock { $0 }, [id], "The caller learns the job before it finishes")
        let item = try XCTUnwrap(job["items"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(item["text"], "Glyvox")
        XCTAssertNil(item["error"])

        // The same transcript is in the library, under the ID the job gave.
        let transcript = try XCTUnwrap(item["transcript"])
        let shown = try await run("transcripts show", ["transcript": transcript]).data["transcript"]?.objectValue
        XCTAssertEqual(shown?["text"], "Glyvox")
        XCTAssertEqual(shown?["hasAudio"], true)
        let total = try await run("transcripts list").data["total"]
        XCTAssertEqual(total, 2)
        let staging = try FileManager.default.contentsOfDirectory(atPath: staging.directory.path)
        XCTAssertEqual(staging, [], "Nothing sent by the tool stays behind")

        // Jobs: a prefix finds it, an export repeats it, times it never had are refused.
        let prefix = JSONValue.string(String(id.prefix(8)))
        let listed = try await run("jobs list", ["state": ["done"]]).data["jobs"]?.arrayValue
        XCTAssertEqual(listed?.first?.objectValue?["doneCount"], 2)
        let failed = try await run("jobs list", ["state": ["failed"]]).data["jobs"]?.arrayValue
        XCTAssertEqual(failed, [])
        let exported = try await run("jobs export", ["job": prefix, "format": ["txt"]])
        XCTAssertEqual(exported.artifacts.map(\.name), ["a/one.txt", "two.txt"])
        var refusal = await error("jobs export", ["job": prefix, "format": ["srt"]])
        XCTAssertEqual(refusal?.code, .unsupported)
        refusal = await error("jobs remove", ["job": prefix])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        // The preview says what goes with the job: here nothing only it holds.
        let removal = refusal?.details["preview"]?["removed"]?[0]
        XCTAssertEqual(removal?["results"], 0)
        XCTAssertEqual(removal?["retryFiles"], 0)
        XCTAssertEqual(removal?["kept"]?["transcripts"], 2)
        XCTAssertEqual(container.mediaQueue?.jobs.count, 1)
        _ = try await run("jobs remove", ["job": prefix, "yes": true])
        refusal = await error("jobs show", ["job": .string(id)])
        XCTAssertEqual(refusal?.code, .notFound)
    }

    func testAFileWithoutWordsSaysSo() async throws {
        heard.text.withLock { $0 = "" }
        let notices = Mutex<[String]>([])
        let result = try await run("transcribe", ["path": [try staged("quiet.wav")], "format": ["txt"]]) { event in
            if event.event == "notice", event.data?["item"] != nil { notices.withLock { $0.append(event.message ?? "") } }
        }
        let item = try XCTUnwrap(result.data["job"]?.objectValue?["items"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(item["state"], "done")
        XCTAssertEqual(item["notice"], "No speech was recognized.")
        XCTAssertEqual(notices.withLock { $0 }, ["quiet.wav: No speech was recognized."])
    }

    func testBatchUsesTheNamedProfileAndModelWithoutChangingTheApp() async throws {
        let made = container.profiles.add(RefinementProfile(name: "Interviews", instructions: "Tidy."))
        let active = container.profiles.activeProfile.id
        let job = try await run("transcribe", ["path": [try staged("a.wav")], "profile": "interviews", "refine": false, "keep": "none", "detach": true])
            .data["job"]?.objectValue
        XCTAssertEqual(job?["profile"]?.objectValue?["id"], .string(made.id.uuidString))
        let id = try XCTUnwrap(job?["id"])
        let waited = try await run("jobs wait", ["job": id])
        XCTAssertEqual(waited.artifacts.map(\.name), ["a.txt"])
        XCTAssertNil(waited.data["job"]?.objectValue?["items"]?.arrayValue?.first?.objectValue?["transcript"], "Nothing was kept in Transcribe")
        let total = try await run("transcripts list").data["total"]
        XCTAssertEqual(total, 0)
        XCTAssertEqual(container.profiles.activeProfile.id, active)
        // The only copy of this text would go with the job.
        let removal = try await run("jobs remove", ["job": id, "dry-run": true]).data["removed"]?[0]
        XCTAssertEqual(removal?["results"], 1)
        XCTAssertEqual(removal?["kept"]?["transcripts"], 0)
        XCTAssertEqual(container.mediaQueue?.jobs.count, 1)

        var refusal = await error("transcribe", ["path": [try staged("b.wav")], "profile": "missing"])
        XCTAssertEqual(refusal?.code, .notFound)
        refusal = await error("transcribe", ["path": [try staged("b.wav")], "language": "!!"])
        XCTAssertEqual(refusal?.code, .invalidArgument)
        refusal = await error("transcribe", ["path": [try staged("b.wav")], "speakers": true])
        XCTAssertEqual(refusal?.code, .unsupported)
        refusal = await error("transcribe", ["path": [try staged("b.wav")], "refine": true])
        XCTAssertEqual(refusal?.code, .setupRequired, "No refinement provider is chosen")
        container.pipeline.mediaPreflight = { _, _, _ in throw RecordingPrerequisiteError("The model is not installed.", kind: .modelMissing) }
        refusal = await error("transcribe", ["path": [try staged("b.wav")]])
        XCTAssertEqual(refusal?.code, .setupRequired)
        XCTAssertEqual(container.mediaQueue?.jobs.count, 1, "Nothing is queued when setup is missing")
    }

    func testJobControlsWhileDictationHoldsTheQueue() async throws {
        container.pipeline.isCapturingMeeting = true
        let started = try await run("transcribe", ["path": [try staged("a.wav")], "detach": true])
        let id = try XCTUnwrap(started.data["job"]?.objectValue?["id"])
        let model = try XCTUnwrap(SpeechModelResolver(container).choices.first { $0.config.kind == .parakeet })
        let other = try XCTUnwrap(SpeechModelResolver(container).choices.first { $0.config.kind == .fireRed })
        container.settings.asr = ASRConfig(kind: .fireRed)
        XCTAssertTrue(ModelHandlers.isQueued(other, container), "The job follows its profile's model")
        XCTAssertFalse(ModelHandlers.isQueued(model, container))
        container.settings.asr = ASRConfig(kind: .parakeet, language: "en")
        XCTAssertTrue(ModelHandlers.isQueued(model, container))
        var refusal = await error("jobs wait", ["job": id, "timeout": 1])
        XCTAssertEqual(refusal?.code, .busy)
        XCTAssertEqual(refusal?.details["job"]?.objectValue?["id"], id)
        refusal = await error("jobs export", ["job": id])
        XCTAssertEqual(refusal?.code, .busy)
        refusal = await error("jobs remove", ["job": id, "yes": true])
        XCTAssertEqual(refusal?.code, .busy)
        var state = try await run("jobs cancel", ["job": id]).data["job"]?.objectValue?["state"]
        XCTAssertEqual(state, "cancelled")
        XCTAssertFalse(ModelHandlers.isQueued(model, container), "A finished job needs no model")
        let removal = try await run("jobs remove", ["job": id, "dry-run": true]).data["removed"]?[0]
        XCTAssertEqual(removal?["retryFiles"], 1, "Its audio waits for a retry")
        let retried = try await run("jobs retry", ["job": id]).data
        state = retried["job"]?.objectValue?["state"]
        XCTAssertNotEqual(state, "cancelled")
        XCTAssertEqual(retried["requeued"], 1)
        let nothing = try await run("jobs resume", ["job": id]).data
        XCTAssertEqual(nothing["requeued"], 0, "Nothing was cancelled, which is not a failure")
        container.pipeline.isCapturingMeeting = false
        let finished = try await run("jobs wait", ["job": id])
        XCTAssertEqual(finished.data["job"]?.objectValue?["state"], "done")
    }

    /// A refused key would fail every file, so the rest waits and the command says what to do (AD-431).
    func testFilesThatWaitForAPersonEndTheCommandWithWhatIsDone() async throws {
        container.settings.asr = ASRConfig(kind: .groq)
        heard.failures.withLock { $0 = [nil, Failure(error: TranscriberError.http(status: 401, body: ""))] }
        let result = try await run("transcribe", ["path": [try staged("a.wav"), try staged("b.wav"), try staged("c.wav")]])
        XCTAssertEqual(heard.asked.withLock { $0 }, 2, "The third file was not tried")
        XCTAssertEqual(result.artifacts.map(\.name), ["a.txt"])
        let id = try XCTUnwrap(result.data["job"]?["id"]?.stringValue)
        XCTAssertEqual(result.data["job"]?["items"]?.arrayValue?.compactMap { $0["state"] }, ["done", "paused", "queued"], "The refused file had begun")
        let stopped = try XCTUnwrap(result.stopped)
        XCTAssertEqual(stopped.code, .setupRequired)
        XCTAssertTrue(stopped.message.hasPrefix("Job \(id): 1 of 3 files done, 2 waiting. The speech service refused the API key"), stopped.message)
        XCTAssertEqual(stopped.next, "glyvox jobs resume \(id)")

        let waiting = try await run("jobs show", ["job": .string(id)]).data["job"]?["waiting"]
        XCTAssertEqual(waiting?["reason"], "api_key")
        XCTAssertEqual(waiting?["needsPerson"], true)
        XCTAssertNil(waiting?["nextTry"])
        let listed = try await run("jobs list").data["jobs"]?[0]?["waiting"]
        XCTAssertEqual(listed, waiting)
        let again = try await run("jobs wait", ["job": .string(id)])
        XCTAssertEqual(again.stopped?.code, .setupRequired, "Waiting for a person never hangs")

        let resumed = try await run("jobs resume", ["job": .string(id)])
        XCTAssertEqual(resumed.data["requeued"], 2)
        let finished = try await run("jobs wait", ["job": .string(id)])
        XCTAssertNil(finished.stopped)
        XCTAssertFalse(finished.partial)
        XCTAssertEqual(finished.artifacts.map(\.name), ["a.txt", "b.txt", "c.txt"])
        XCTAssertNil(finished.data["job"]?["waiting"])
        XCTAssertEqual(heard.asked.withLock { $0 }, 4, "A finished file is not transcribed again")
    }

    /// A service that asks for more time than the queue waits by itself is worth another try later, not a new setup.
    func testAServiceThatStaysBusyEndsTheCommandAsBusy() async throws {
        container.settings.asr = ASRConfig(kind: .groq)
        let limited = TranscriberError.http(status: 429, body: "")
        heard.failures.withLock { $0 = [Failure(error: limited, retryAfter: 3 * 60 * 60), Failure(error: limited)] }
        let result = try await run("transcribe", ["path": [try staged("a.wav"), try staged("b.wav")]])
        let id = try XCTUnwrap(result.data["job"]?["id"])
        XCTAssertEqual(result.stopped?.code, .busy)
        XCTAssertEqual(result.stopped?.message.contains("0 of 2 files done, 2 waiting"), true)
        XCTAssertEqual(result.stopped?.next, "glyvox jobs resume \(try XCTUnwrap(id.stringValue))")
        XCTAssertEqual(result.data["job"]?["waiting"]?["reason"], "rate_limit")

        // An ordinary limit is waited out. It is said once, with the time of the next try.
        let retried = try await run("jobs retry", ["job": id])
        XCTAssertEqual(retried.data["requeued"], 2)
        // On a busy Mac the caller's limit could otherwise end before the service answered.
        let job = try XCTUnwrap(id.stringValue)
        try await waitUntil { self.container.mediaQueue?.hold(jobID: job) != nil }
        let notices = Mutex<[JSONValue]>([])
        let refusal: ControlError?
        do {
            _ = try await run("jobs wait", ["job": id, "timeout": 2]) { event in
                if event.event == "notice", let waiting = event.data?["waiting"] { notices.withLock { $0.append(waiting) } }
            }
            refusal = nil
        } catch { refusal = error as? ControlError }
        XCTAssertEqual(refusal?.code, .busy, "The caller's own limit ended it")
        let said = notices.withLock { $0 }
        XCTAssertEqual(said.count, 1)
        XCTAssertEqual(said.first?["needsPerson"], false)
        XCTAssertNotNil(said.first?["nextTry"])
        XCTAssertEqual(refusal?.details["job"]?["waiting"]?["reason"], "rate_limit")
    }

    func testACommandDoesNotWaitForeverForTheNetwork() async throws {
        container.settings.asr = ASRConfig(kind: .groq)
        heard.isOffline.withLock { $0 = true }
        heard.failures.withLock { $0 = [Failure(error: URLError(.notConnectedToInternet))] }
        let started = try await run("transcribe", ["path": [try staged("a.wav")], "detach": true])
        let id = try XCTUnwrap(started.data["job"]?["id"]?.stringValue)
        let arguments = ControlArguments(values: ["job": .string(id)])
        let context = ControlContext(container: container, spec: try XCTUnwrap(CommandCatalog.command("jobs wait")), arguments: arguments,
                                     staging: staging, cancellation: ControlCancellation(), report: { _ in })
        let result = try await TranscriptionHandlers.collect(id, output: TranscriptOutput.Options(arguments), context: context,
                                                             cancelsOnInterrupt: false, timeout: nil, offlineWait: .zero)
        XCTAssertEqual(result.stopped?.code, .busy)
        XCTAssertNil(result.stopped?.next, "The job goes on by itself")
        XCTAssertEqual(result.data["job"]?["waiting"]?["reason"], "offline")
        XCTAssertEqual(result.data["job"]?["waiting"]?["needsPerson"], false)
        XCTAssertEqual(result.data["job"]?["items"]?[0]?["state"], "paused", "It had begun")
        heard.isOffline.withLock { $0 = false }
        let resumed = try await run("jobs resume", ["job": .string(id)])
        XCTAssertEqual(resumed.data["requeued"], 1)
        let finished = try await run("jobs wait", ["job": .string(id)])
        XCTAssertEqual(finished.data["job"]?["state"], "done")
    }

    /// A finished job whose text is gone: named file by file, never an empty success (AD-359).
    func testMissingResultsAreNamed() async throws {
        let queue = try XCTUnwrap(container.mediaQueue)
        let result = try await run("transcribe", ["path": [try staged("a.wav"), try staged("b.wav")], "keep": "none"])
        let id = try XCTUnwrap(result.data["job"]?["id"])
        let job = try XCTUnwrap(queue.jobs.first)
        try queue.discardResults(jobID: job.id, itemIDs: [job.items[0].id])
        let reasons = Mutex<[JSONValue?]>([])
        let export = try await run("jobs export", ["job": id]) { event in
            if event.event == "notice" { reasons.withLock { $0.append(event.data?["reason"]) } }
        }
        XCTAssertTrue(export.partial)
        XCTAssertEqual(export.artifacts.map(\.name), ["b.txt"])
        XCTAssertEqual(reasons.withLock { $0 }, ["expired"])
        let item = export.data["job"]?["items"]?[0]
        XCTAssertEqual(item?["state"], "done", "The transcription itself did not fail")
        XCTAssertEqual(item?["error"]?["code"], "not_found")
        XCTAssertEqual(item?["error"]?["reason"], "expired")
        let shown = try await run("jobs show", ["job": id])
        XCTAssertFalse(shown.partial)
        XCTAssertEqual(shown.data["job"]?["items"]?[0]?["error"]?["reason"], "expired")

        // A transcript deleted since then has its own reason.
        let kept = try await run("transcribe", ["path": [try staged("c.wav")]])
        let transcript = try XCTUnwrap(kept.data["job"]?["items"]?[0]?["transcript"])
        _ = try await run("transcripts delete", ["transcript": [transcript], "yes": true])
        let gone = try await run("jobs export", ["job": try XCTUnwrap(kept.data["job"]?["id"])])
        XCTAssertTrue(gone.partial)
        XCTAssertEqual(gone.artifacts.count, 0)
        XCTAssertEqual(gone.data["job"]?["items"]?[0]?["error"]?["reason"], "deleted")
    }

    // MARK: Deletions

    /// The first failure ends the command. Its error says what is gone, so the caller neither
    /// repeats an ID that no longer exists nor believes that everything is still there (AD-359).
    func testAStoppedDeletionSaysWhatIsGone() async throws {
        await container.mediaQueue?.suspendWork()
        fixture.tearDown()
        fixture = IsolatedContainer(remoteCleanup: { document in
            if document.remoteFileID == "refused" { throw URLError(.notConnectedToInternet) }
        }, transcriber: { [heard = heard!] _ in Speech(heard: heard) })
        container.settings.commandLineEnabled = true
        let updates = Mutex(0)
        let observer = NotificationCenter.default.addObserver(forName: .historyEntriesChanged, object: nil, queue: nil) { _ in
            updates.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        var assets: [RecordingAsset] = []
        for title in ["One", "Two", "Three"] {
            let asset = try history.saveRecording(samples: Self.samples, source: .imported)
            _ = try history.createDocument(asset: asset, title: title, configuration: MediaConfiguration())
            assets.append(asset)
        }
        var held = try history.createDocument(asset: assets[1], title: "Two", configuration: MediaConfiguration(), createdAt: Date() - 60)
        held.remoteFileID = "refused"
        _ = try history.updateDocument(held)
        updates.withLock { $0 = 0 }
        let ids = assets.map(\.id)
        var stopped = await error("transcripts delete", ["transcript": .strings(ids), "yes": true])
        XCTAssertNotEqual(stopped?.code, .notFound)
        XCTAssertEqual(stopped?.details["removed"]?.arrayValue?.compactMap { $0["id"]?.stringValue }, [ids[0]])
        XCTAssertEqual(stopped?.details["failed"]?["id"], .string(ids[1]))
        XCTAssertEqual(stopped?.details["failed"]?["title"], "Two")
        XCTAssertEqual(stopped?.details["remaining"], .strings([ids[1], ids[2]]))
        XCTAssertEqual(stopped?.next, "glyvox transcripts delete \(ids[1]) \(ids[2])")
        XCTAssertGreaterThan(updates.withLock { $0 }, 0, "The page shows what is gone")
        XCTAssertNil(try history.transcript(id: ids[0]))
        XCTAssertNotNil(try history.transcript(id: ids[2]), "Nothing after the failure is touched")
        let left = try XCTUnwrap(try history.transcript(id: ids[1]))
        XCTAssertEqual(stopped?.details["failed"]?["versionsRemoved"]?.intValue, 2 - left.documents.count)
        XCTAssertTrue(left.audioAvailable)

        // History: the first entry has no audio, and the folder refuses to give up the second one's.
        var records: [String] = []
        for (text, samples) in [("one", nil), ("two", Self.samples), ("three", nil)] as [(String, [Float]?)] {
            let record = DictationRecord(createdAt: Date(), mode: "Clean", family: "other", rawTranscript: text, refinedText: text, finalText: text,
                                         asrEngine: "fixture", audioSeconds: 1, asrMs: 1, llmMs: 1, inserted: true)
            records.append(String(try XCTUnwrap(try history.save(record, samples: samples).id)))
        }
        let folder = container.dataDirectory.appendingPathComponent("Recordings").path
        XCTAssertEqual(chmod(folder, 0o500), 0)
        defer { chmod(folder, 0o700) }
        updates.withLock { $0 = 0 }
        stopped = await error("history delete", ["id": .strings(records), "yes": true])
        XCTAssertEqual(stopped?.details["removed"]?.arrayValue?.compactMap { $0["id"]?.stringValue }, [records[0]])
        XCTAssertEqual(stopped?.details["failed"]?["id"], .string(records[1]))
        XCTAssertEqual(stopped?.details["remaining"], .strings([records[1], records[2]]))
        XCTAssertEqual(stopped?.next, "glyvox history delete \(records[1]) \(records[2])")
        XCTAssertGreaterThan(updates.withLock { $0 }, 0)
        XCTAssertEqual(try history.dictations(DictationFilter()).total, 2)
        stopped = await error("history delete", ["id": [.string(records[1])], "audio-only": true, "yes": true])
        XCTAssertEqual(stopped?.details["removed"], [])
        XCTAssertEqual(stopped?.next, "glyvox history delete \(records[1]) --audio-only", "Never with --yes")
    }

    func testAMistypedIDDeletesNothing() async throws {
        let asset = try history.saveRecording(samples: Self.samples, source: .imported)
        var refusal = await error("transcripts delete", ["transcript": [.string(asset.id), "nope", "neither"], "yes": true])
        XCTAssertEqual(refusal?.code, .notFound)
        XCTAssertEqual(refusal?.details["missing"], ["nope", "neither"])
        XCTAssertEqual(refusal?.message.contains("Nothing was deleted"), true)
        XCTAssertNotNil(try history.recording(id: asset.id))
        refusal = await error("history delete", ["id": ["998", "999"], "yes": true])
        XCTAssertEqual(refusal?.code, .notFound)
        XCTAssertEqual(refusal?.details["missing"], ["998", "999"])
    }

    // MARK: History

    func testHistoryReadsExportsRetranscribesAndDeletes() async throws {
        func add(_ text: String, samples: [Float]? = nil) throws -> JSONValue {
            let record = DictationRecord(createdAt: Date(), appBundleId: "com.apple.Notes", appName: "Notes", mode: "Clean", family: "other",
                                         rawTranscript: "raw " + text, refinedText: text, finalText: text, asrEngine: "fixture",
                                         audioSeconds: 1, asrMs: 1, llmMs: 1, inserted: true)
            return .string(String(try XCTUnwrap(try history.save(record, samples: samples).id)))
        }
        let plain = try add("one, \"two\"")
        let heard = try add("three", samples: Self.samples)

        let found = try await run("history search", ["query": "two"]).data
        XCTAssertEqual(found["total"], 1)
        XCTAssertEqual(found["dictations"]?.arrayValue?.first?.objectValue?["id"], plain)
        let shown = try await run("history show", ["id": heard]).data["dictation"]?.objectValue
        XCTAssertEqual(shown?["rawText"], "raw three")
        XCTAssertEqual(shown?["hasAudio"], true)
        let csv = try await run("history export", ["format": "csv", "id": [plain]])
        XCTAssertEqual(csv.artifacts.first?.name, "history.csv")
        XCTAssertTrue(try XCTUnwrap(csv.artifacts.first?.text).contains("\"one, \"\"two\"\"\""))
        let everything = try await run("history export").data["count"]
        XCTAssertEqual(everything, 2)
        // A paste its app could not confirm counts as delivered, and only the status says so.
        var unconfirmed = DictationRecord(createdAt: Date(), mode: "Clean", family: "other", rawTranscript: "four", refinedText: "four",
                                          finalText: "four", asrEngine: "fixture", audioSeconds: 1, asrMs: 1, llmMs: 1, inserted: false)
        unconfirmed.outputDestination = TextOutputDestination.cursor.rawValue
        unconfirmed.outputSucceeded = true
        let sent = try XCTUnwrap(try history.save(unconfirmed, samples: nil).id)
        let status = try await run("history show", ["id": .string(String(sent))]).data["dictation"]
        XCTAssertEqual(status?["delivered"], true)
        XCTAssertEqual(status?["deliveryStatus"], "sentUnverified")
        let latest = try await run("dictate last").data
        XCTAssertEqual(latest["deliveryStatus"], "sentUnverified")
        XCTAssertNil(latest["issue"])
        try history.delete(id: sent)
        // After a lost connection only History can say that the text may already be in a file.
        var broken = unconfirmed
        (broken.id, broken.outputDestination, broken.outputSucceeded) = (nil, DictationRecord.fileDestination, false)
        broken.error = "The text may already be in the file."
        let unsure = try XCTUnwrap(try history.save(broken, samples: nil).id)
        let last = try await run("dictate last").data
        XCTAssertEqual(last["deliveryStatus"], "notDelivered")
        XCTAssertEqual(last["issue"], .optional(broken.error))
        let detail = try await run("history show", ["id": .string(String(unsure))]).data["dictation"]
        XCTAssertEqual(detail?["issue"], .optional(broken.error))
        try history.delete(id: unsure)
        var refusal = await error("history export", ["id": [plain], "app": "Notes"])
        XCTAssertEqual(refusal?.code, .invalidArgument)

        // Audio whose text was deleted is listed by its recording ID.
        let bare = JSONValue.string(try history.saveRecording(samples: Self.samples).id)
        let recordings = try await run("history list", ["recordings": true]).data
        XCTAssertEqual(recordings["total"], 2)
        XCTAssertEqual(Set(recordings["dictations"]?.arrayValue?.compactMap { $0.objectValue?["id"]?.stringValue } ?? []),
                       [heard.stringValue, bare.stringValue])
        let silent = try await run("history show", ["id": bare]).data["dictation"]?.objectValue
        XCTAssertEqual(silent?["text"], .null)
        let spoken = try await run("history retranscribe", ["id": bare]).text
        XCTAssertEqual(spoken, "glide vox")
        _ = try await run("history delete", ["id": [bare], "yes": true])

        // A retranscription returns text and changes nothing.
        let again = try await run("history retranscribe", ["id": heard])
        XCTAssertEqual(again.text, "glide vox")
        XCTAssertEqual(try history.dictations(DictationFilter()).total, 2)
        XCTAssertEqual(try history.dictation(id: 2)?.finalText, "three")
        refusal = await error("history retranscribe", ["id": plain])
        XCTAssertEqual(refusal?.code, .notFound)

        let audio = try await run("history audio", ["id": heard])
        let name = try XCTUnwrap(audio.artifacts.first?.staged)
        XCTAssertGreaterThan(try Data(contentsOf: staging.directory.appendingPathComponent(name)).count, 32_000)

        // Stopped halfway, it answers so and hands nothing over (AD-406).
        let gate = CopyGate()
        container.audioExports.open = gate.open
        let handedOver = try FileManager.default.contentsOfDirectory(atPath: staging.directory.path).sorted()
        let stopped = Task { await self.error("history audio", ["id": heard]) }
        try await waitUntil { gate.hasBegun }
        XCTAssertEqual(QuitReview.pending(in: container), [.savingAudio])
        stopped.cancel(); gate.release()
        let answer = await stopped.value
        XCTAssertEqual(answer?.code, .cancelled)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.directory.path).sorted(), handedOver)
        XCTAssertTrue(container.audioExports.items.isEmpty)

        // One missing ID leaves everything in place.
        refusal = await error("history delete", ["id": [heard, "999"], "yes": true])
        XCTAssertEqual(refusal?.code, .notFound)
        XCTAssertEqual(try history.dictations(DictationFilter()).total, 2)
        let preview = try await run("history delete", ["id": [plain, heard], "dry-run": true, "audio-only": true]).data["removed"]?.arrayValue
        XCTAssertEqual(preview?.count, 1, "Only the dictation with audio")
        XCTAssertEqual(preview?.first?.objectValue?["kept"], ["text": true])
        let some = try await run("history delete", ["id": [plain, heard], "audio-only": true, "yes": true])
        XCTAssertEqual(some.data["removed"]?.arrayValue?.count, 1)
        XCTAssertEqual(some.data["notice"], .string("No recording to delete for: \(plain.stringValue ?? "")."))
        XCTAssertEqual(try history.dictation(id: 2)?.finalText, "three")
        XCTAssertEqual(try history.recordings().entries.count, 0)
        _ = try await run("history delete", ["id": [plain, heard], "yes": true])
        XCTAssertEqual(try history.dictations(DictationFilter()).total, 0)
    }

    /// The command that asked for a copy of a recording can end before it takes the copy.
    func testRemovingAudioRemovesACopyThatNoCommandTook() async throws {
        for scope in [DataCleanupScope.audio, .historyAndAudio] {
            let asset = try history.saveRecording(samples: Self.samples)
            let audio = try await run("history audio", ["id": .string(asset.id)])
            let name = try XCTUnwrap(audio.artifacts.first?.staged)
            let copy = staging.directory.appendingPathComponent(name)
            XCTAssertGreaterThan(try history.cleanupPreview().unfinishedAudioBytes, 32_000, "The size names all that is removed")
            await container.performCleanup(.history)
            XCTAssertNil(container.cleanup.error)
            XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "Removing History keeps the audio")
            await container.performCleanup(scope)
            XCTAssertNil(container.cleanup.error)
            XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), scope.rawValue)
        }
        // A copy that cannot be removed is not reported as gone.
        let asset = try history.saveRecording(samples: Self.samples)
        _ = try await run("history audio", ["id": .string(asset.id)])
        XCTAssertEqual(chmod(staging.directory.path, 0o500), 0)
        await container.performCleanup(.audio)
        XCTAssertNotNil(container.cleanup.error)
        XCTAssertEqual(chmod(staging.directory.path, 0o700), 0)
        await container.performCleanup(.audio)
        XCTAssertNil(container.cleanup.error)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.directory.path), [])
    }

    // MARK: Transcripts

    /// AD-319: a version this app cannot read is counted, named and never replaced by another.
    func testATranscriptThatCannotBeReadIsReportedAndKept() async throws {
        let asset = try history.saveRecording(samples: Self.samples, source: .imported)
        let readable = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration())
        let damaged = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration(), createdAt: Date() + 1)
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(container.dataDirectory.appendingPathComponent("history.sqlite").path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_exec(database, "UPDATE mediaDocument SET payload = CAST('{}' AS BLOB) WHERE id = '\(damaged.id)'", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_changes(database), 1)

        let listed = try await run("transcripts list").data["transcripts"]?.arrayValue?.first?.objectValue
        XCTAssertEqual(listed?["versions"], 1)
        XCTAssertEqual(listed?["unreadableVersions"], 1)
        for arguments: [String: JSONValue] in [["transcript": .string(damaged.id)], ["transcript": "Weekly", "version": .string(damaged.id)]] {
            let refusal = await error("transcripts show", arguments)
            XCTAssertEqual(refusal?.code, .unsupported)
        }
        let removal = try await run("transcripts delete", ["transcript": [.string(asset.id)], "version": .string(readable.id), "yes": true])
        XCTAssertEqual(removal.data["removed"]?.arrayValue?.first?.objectValue?["kept"], ["versions": 1, "audio": true])
        let shown = try await run("transcripts show", ["transcript": .string(asset.id)]).data["transcript"]?.objectValue
        XCTAssertEqual(shown?["state"], "unreadable")
        let export = await error("transcripts export", ["transcript": .string(asset.id)])
        XCTAssertEqual(export?.code, .unsupported)
        // Deleting the recording keeps it, on its own; then its ID deletes it.
        let whole = try await run("transcripts delete", ["transcript": [.string(asset.id)], "yes": true])
        XCTAssertEqual(whole.data["removed"]?.arrayValue?.first?.objectValue?["kept"], ["versions": 1, "audio": false])
        XCTAssertEqual(try history.meetings().map(\.unreadableDocumentIDs), [[damaged.id]])
        let last = try await run("transcripts delete", ["transcript": [.string(damaged.id)], "yes": true])
        let removed = last.data["removed"]?.arrayValue?.first?.objectValue
        XCTAssertEqual(removed?["versions"], 1)
        XCTAssertNil(removed?["providerCopyMayRemain"])
        XCTAssertEqual(try history.transcripts().total, 0)
    }

    func testTranscriptsEditExportAndDelete() async throws {
        let asset = try history.saveRecording(samples: Self.samples, source: .imported)
        var document = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration(identifySpeakers: true))
        document.words = [.init(start: 0, end: 0.4, text: "Hello", speaker: "1"), .init(start: 0.5, end: 0.9, text: "there", speaker: "2")]
        document.rebuildTurns()
        document.stage = .completed
        document.transcriptionComplete = true
        document.completedSeconds = 1
        _ = try history.updateDocument(document)

        let renamed = try await run("transcripts speakers", ["transcript": "weekly", "rename": ["Speaker 1=Ana"]]).data["speakers"]?.arrayValue
        XCTAssertEqual(renamed?.first?.objectValue?["name"], "Ana")
        let shown = try await run("transcripts show", ["transcript": .string(asset.id)]).data["transcript"]?.objectValue
        let passage = try XCTUnwrap(shown?["passages"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(passage["speaker"], "Ana")
        // A speaker without a name has its English label in JSON, and answers to the interface's too.
        let listed = try await run("transcripts speakers", ["transcript": "Weekly"]).data["speakers"]?.arrayValue
        XCTAssertEqual(listed?.compactMap { $0.objectValue?["name"] }, ["Ana", "Speaker 2"])
        // A refused change saves none of them.
        var speakerRefusal = await error("transcripts speakers", ["transcript": "Weekly", "add": ["Bo"], "assign": ["99=Ana"]])
        XCTAssertEqual(speakerRefusal?.code, .notFound)
        let added = try await run("transcripts speakers", ["transcript": "Weekly", "add": ["Bo"], "merge": ["Speaker 2=Ana"],
                                                           "assign": [.string("\(passage["id"]?.stringValue ?? "")=Bo")]])
        let speakers = added.data["speakers"]?.arrayValue?.compactMap(\.objectValue) ?? []
        XCTAssertEqual(speakers.first { $0["name"] == "Bo" }?["passages"], 1)
        XCTAssertEqual(speakers.first { $0["name"] == "Ana" }?["passages"], 1)
        let names = try await run("transcripts speaker-names list").data["names"]?.arrayValue ?? []
        XCTAssertEqual(Set(names.compactMap(\.stringValue)), ["Ana", "Bo"])
        speakerRefusal = await error("transcripts speaker-names forget")
        XCTAssertEqual(speakerRefusal?.code, .confirmationRequired)
        _ = try await run("transcripts speaker-names forget", ["yes": true])
        XCTAssertEqual(try history.speakerNameCount(), 0)
        _ = try await run("transcripts edit", ["transcript": "Weekly", "passage": try XCTUnwrap(passage["id"]), "text": "Hi"])
        let files = text(try await run("transcripts export", ["transcript": "Weekly", "format": ["txt", "srt"]]))
        XCTAssertEqual(files["Weekly.txt"]?.contains("Hi"), true)
        XCTAssertEqual(files["Weekly.txt"]?.contains("00:"), false, "Times only when asked")
        XCTAssertEqual(files["Weekly.srt"]?.contains("-->"), true)
        let original = text(try await run("transcripts export", ["transcript": "Weekly", "original": true]))
        XCTAssertEqual(original["Weekly.txt"]?.contains("Hello"), true)

        // SRT cannot say that speech is missing, so the answer does (AD-394).
        var damaged = try XCTUnwrap(try history.document(id: document.id))
        damaged.gaps = [.init(start: 1, end: 11)]
        damaged = try history.updateDocument(damaged)
        let subtitles = try await run("transcripts export", ["transcript": "Weekly", "format": ["srt"]])
        XCTAssertEqual(subtitles.data["notice"], "The SRT file has no mark where speech could not be transcribed: 0:01–0:11.")
        XCTAssertEqual(subtitles.artifacts.count, 1)
        let marked = try await run("transcripts export", ["transcript": "Weekly", "format": ["vtt"]])
        XCTAssertNil(marked.data["notice"], "VTT has a comment")

        // Continuing a transcription writes its passages again, so a change would be lost.
        damaged.gaps = nil
        damaged.stage = .paused
        damaged = try history.updateDocument(damaged)
        let unfinished = await error("transcripts edit", ["transcript": .string(document.id), "passage": try XCTUnwrap(passage["id"]), "text": "Hey"])
        XCTAssertEqual(unfinished?.code, .unsupported)
        damaged.stage = .completed
        XCTAssertEqual(try history.updateDocument(damaged).turns.first?.text, "Hi")

        let title = try await run("transcripts rename", ["transcript": "Weekly", "title": "Monday"]).data["transcript"]?.objectValue?["title"]
        XCTAssertEqual(title, "Monday")
        XCTAssertEqual(try history.transcript(id: asset.id)?.asset?.title, "Monday")
        // One version that changed meanwhile leaves every title as it was.
        let current = try XCTUnwrap(try history.document(id: document.id))
        var stale = current
        stale.revision -= 1
        XCTAssertThrowsError(try history.renameTranscript([current, stale], recordingID: asset.id, title: "Friday"))
        XCTAssertEqual(try history.document(id: document.id)?.title, "Monday")
        XCTAssertEqual(try history.transcript(id: asset.id)?.asset?.title, "Monday")
        var refusal = await error("transcripts show", ["transcript": "Weekly"])
        XCTAssertEqual(refusal?.code, .notFound)
        refusal = await error("transcripts summarize", ["transcript": "Monday"])
        XCTAssertEqual(refusal?.code, .setupRequired)

        // A new version comes from the same recording.
        let job = try await run("transcripts transcribe", ["transcript": "Monday"]).data["job"]?.objectValue
        XCTAssertEqual(job?["items"]?.arrayValue?.first?.objectValue?["transcript"], .string(asset.id))
        XCTAssertEqual(try history.transcript(id: asset.id)?.documents.count, 2)

        let removal = try await run("transcripts delete", ["transcript": [.string(asset.id)], "version": .string(document.id), "dry-run": true])
        XCTAssertEqual(removal.data["removed"]?.arrayValue?.first?.objectValue?["kept"], ["versions": 1, "audio": true])
        _ = try await run("transcripts delete", ["transcript": [.string(asset.id)], "version": .string(document.id), "yes": true])
        XCTAssertEqual(try history.transcript(id: asset.id)?.documents.count, 1)
        _ = try await run("transcripts delete", ["transcript": [.string(asset.id)], "audio-only": true, "yes": true])
        let remaining = try XCTUnwrap(try history.transcripts().entries.first)
        XCTAssertFalse(remaining.audioAvailable)
        let nothing = try await run("transcripts delete", ["transcript": [.string(remaining.recordID)], "audio-only": true, "yes": true])
        XCTAssertEqual(nothing.data["removed"], [])
        XCTAssertEqual(nothing.data["notice"], .string("No recording to delete for: \(remaining.recordID)."))
        _ = try await run("transcripts delete", ["transcript": [.string(remaining.recordID)], "yes": true])
        XCTAssertEqual(try history.transcripts().total, 0)
    }

    /// AD-413: words that wait for refinement can be edited, and Resume leaves that edit alone.
    func testEditingAPassageThatWaitsForRefinementSettlesIt() async throws {
        let asset = try history.saveRecording(samples: Self.samples, source: .imported)
        var configuration = MediaConfiguration(identifySpeakers: false)
        configuration.dictation = container.pipeline.mediaDictation(refine: false).selection
        var document = try history.createDocument(asset: asset, title: "Weekly", configuration: configuration)
        document.turns = [.init(id: 0, start: 0, end: 0.5, originalText: "Hello", overlapping: false),
                          .init(id: 1, start: 0.5, end: 1, originalText: "there", overlapping: false)]
        document.unrefinedTurn = 1
        document.refinedPart = .init(turn: 1, end: 3, text: "The")
        document.stage = .paused
        document = try history.updateDocument(document)

        let shown = try await run("transcripts show", ["transcript": "Weekly"]).data["transcript"]?.objectValue
        XCTAssertEqual(shown?["passages"]?.arrayValue?.compactMap { $0.objectValue?["text"] }, ["Hello", "there"])
        _ = try await run("transcripts edit", ["transcript": "Weekly", "passage": "0", "text": "Hi"])
        XCTAssertEqual(try history.document(id: document.id)?.unrefinedTurn, 1)
        _ = try await run("transcripts edit", ["transcript": "Weekly", "passage": "1", "text": "you"])
        let edited = try XCTUnwrap(try history.document(id: document.id))
        XCTAssertNil(edited.unrefinedTurn)
        XCTAssertNil(edited.refinedPart, "Nothing of the replaced words stays behind (AD-440)")
        XCTAssertEqual(edited.turns.map(\.text), ["Hi", "you"])
    }

    /// What a person typed in the open editor could not be saved any more once a command had
    /// changed the same transcript (AD-359).
    func testATranscriptBeingEditedIsLeftAlone() async throws {
        let asset = try history.saveRecording(samples: Self.samples, source: .imported)
        var document = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration(identifySpeakers: true))
        document.words = [.init(start: 0, end: 0.4, text: "Hello", speaker: "1")]
        document.rebuildTurns()
        document.stage = .completed
        document.transcriptionComplete = true
        document = try history.updateDocument(document)
        let passage = JSONValue.string(String(try XCTUnwrap(document.turns.first).id))
        container.settings.llm = LLMConfig(kind: .openAICompatible, baseURL: "http://127.0.0.1:9/v1", model: "fixture")
        container.navigation.page = .meetings
        let drafts = container.navigation.drafts
        drafts.changeTranscript(document) { document, _ in document.turns[0].editedText = "Typed" }

        let commands: [(String, [String: JSONValue])] = [
            ("transcripts edit", ["transcript": "Weekly", "passage": passage, "text": "Hi"]),
            ("transcripts rename", ["transcript": "Weekly", "title": "Monday"]),
            ("transcripts speakers", ["transcript": "Weekly", "rename": ["Speaker 1=Ana"]]),
            ("transcripts summarize", ["transcript": "Weekly"]),
            ("transcripts delete", ["transcript": ["Weekly"], "yes": true]),
        ]
        for (command, arguments) in commands {
            let refusal = await error(command, arguments)
            XCTAssertEqual(refusal?.code, .busy, command)
            XCTAssertEqual(refusal?.message.contains("not saved"), true, command)
        }
        let kept = try XCTUnwrap(try history.document(id: document.id))
        XCTAssertEqual(kept.revision, document.revision)
        XCTAssertEqual(try history.transcript(id: asset.id)?.asset?.title, asset.title)
        // Another page takes the editor away, but not the changes (AD-363).
        _ = try await run("cleanup request", ["scope": "audio"])
        XCTAssertEqual(container.navigation.page, .configuration)
        XCTAssertEqual(drafts.transcripts[document.id]?.document.turns.first?.text, "Typed")
        // Reading goes on, and nothing calls this a disk problem.
        _ = try await run("transcripts show", ["transcript": "Weekly"])
        let status = try await run("status").data["unsaved"]
        XCTAssertEqual(status, ["transcript"])
        XCTAssertEqual(GeneralHandlers.unsaved(container), [])

        drafts.discardTranscript(document.id)
        _ = try await run("transcripts edit", ["transcript": "Weekly", "passage": passage, "text": "Hi"])
        XCTAssertEqual(try history.document(id: document.id)?.turns.first?.text, "Hi")
    }

    // MARK: Dictionary

    func testDictionaryEditsAndImportsAreAllOrNothing() async throws {
        let added = try await run("dictionary add", ["term": "Glyvox", "misheard": ["glide vox"]]).data["entry"]?.objectValue
        XCTAssertEqual(added?["misheard"], ["glide vox"])
        var refusal = await error("dictionary add", ["term": "glyvox"])
        XCTAssertEqual(refusal?.code, .invalidArgument)
        let edited = try await run("dictionary edit", ["entry": "glyvox", "case-sensitive": true]).data["entry"]?.objectValue
        XCTAssertEqual(edited?["misheard"], ["glide vox"], "What is not given stays")
        XCTAssertEqual(edited?["caseSensitive"], true)

        let exported = try await run("dictionary export")
        let file = try XCTUnwrap(exported.artifacts.first?.text)
        let more = file.replacingOccurrences(of: "glide vox", with: "gly box")
        refusal = await error("dictionary import", ["file": .string(more), "on-conflict": "error"])
        XCTAssertEqual(refusal?.code, .invalidArgument)
        XCTAssertEqual(container.dictionary.entries.first?.aliases, ["glide vox"])
        let imported = try await run("dictionary import", ["file": .string(more)]).data["imported"]?.arrayValue
        XCTAssertEqual(imported?.first?.objectValue?["action"], "merged")
        XCTAssertEqual(container.dictionary.entries.first?.aliases, ["glide vox", "gly box"])
        XCTAssertEqual(container.dictionary.entries.map(\.imported), [nil], "It was there before the import")
        refusal = await error("dictionary import", ["file": "{}"])
        XCTAssertEqual(refusal?.code, .invalidArgument)
        _ = try await run("dictionary remove", ["entry": ["Glyvox"], "yes": true])
        XCTAssertEqual(container.dictionary.entries, [])
    }

    /// The command and the Import window read a list alike (AD-458).
    func testDictionaryImportsAListOfWords() async throws {
        _ = try await run("dictionary add", ["term": "Glyvox", "misheard": ["glide vox"]])
        let list = "glee vox → glyvox\nGlyvox\n陳 → 陳先生\nglide vox → Kestrel\nglyvox → Box\nTypeScript\ntypescript\nfoo →\n\(String(repeating: "x", count: 101))"
        let rows = try await run("dictionary import", ["file": .string(list)]).data["imported"]?.arrayValue?.compactMap(\.objectValue) ?? []
        XCTAssertEqual(rows.map { $0["action"]?.stringValue }, ["merged", "skipped", "skipped", "skipped", "skipped", "created", "skipped", "skipped", "skipped"])
        XCTAssertEqual(rows.map { $0["reason"]?.stringValue }, [nil, "known", "too_short", "already_replaced", "preferred_spelling", nil, "repeated", "incomplete", "too_long"])
        XCTAssertEqual(rows.first, ["id": .optional(container.dictionary.entries.first?.id.uuidString), "term": "Glyvox", "action": "merged", "misheard": "glee vox"])
        XCTAssertEqual(container.dictionary.entries.map(\.term), ["Glyvox", "TypeScript"])
        XCTAssertEqual(container.dictionary.entries.first?.aliases, ["glide vox", "glee vox"])

        let csv: JSONValue = "Word,Replacement,Note\r\n\"super, base\",Supabase,a\r\n"
        let columns = try await run("dictionary import", ["file": csv, "csv": true]).data["imported"]?.arrayValue?.map { $0.objectValue?["reason"] }
        XCTAssertEqual(columns, ["column_name", nil])
        XCTAssertEqual(container.dictionary.entries.last?.aliases, ["super, base"])

        // Only the words that came with a file are marked, until one of them is changed (AD-471).
        let json = #"{"kind":"glyvox-dictionary","version":1,"entries":[{"term":"glyvox","misheard":["g box"]},{"term":"Swift","misheard":["sweet"]},{"term":"Rust"}]}"#
        _ = try await run("dictionary import", ["file": .string(json)])
        func marked() -> [String] { container.dictionary.entries.filter { $0.imported == true }.map(\.term) }
        XCTAssertEqual(marked(), ["TypeScript", "Supabase", "Swift", "Rust"])
        _ = try await run("dictionary edit", ["entry": "Swift", "misheard": ["sweet"]])
        XCTAssertEqual(marked(), ["TypeScript", "Supabase", "Swift", "Rust"], "Nothing was changed")
        _ = try await run("dictionary edit", ["entry": "Swift", "misheard": ["sweet", "swift t"]])
        _ = try await run("dictionary add", ["term": "Alone"])
        XCTAssertEqual(marked(), ["TypeScript", "Supabase", "Rust"])
        let shown = try await run("dictionary list").data["entries"]?.arrayValue?.compactMap(\.objectValue) ?? []
        XCTAssertEqual(Set(shown.flatMap(\.keys)), ["id", "term", "misheard", "caseSensitive"], "No answer mentions it")
        let exported = try await run("dictionary export").artifacts.first?.text
        XCTAssertEqual(exported?.contains("imported"), false)

        let before = container.dictionary.entries
        for (file, policy) in [("Kestrel\nglyvox", "error"), ("[\"Kestrel\"]", "merge"), ("{ Kestrel", "merge"), ("\n", "merge")] {
            let refusal = await error("dictionary import", ["file": .string(file), "on-conflict": .string(policy)])
            XCTAssertEqual(refusal?.code, .invalidArgument, file)
        }
        XCTAssertEqual(container.dictionary.entries, before)
    }

    /// A word that a file holds twice is treated as if Vocabulary had it already.
    func testADictionaryFileWithRepeatedWordsImportsInEveryWay() async throws {
        let file = #"{"kind":"glyvox-dictionary","version":1,"entries":[{"term":"glyvox","misheard":["g box","glide vox"]},{"term":"Swift","misheard":["sweet"]},"#
            + #"{"term":"ＳＷＩＦＴ","misheard":["sweet","swift t"],"caseSensitive":true},{"term":"año"},{"term":"ano"}]}"#
        // Older versions could save one spelling twice: the first one counts.
        let before = [DictionaryEntry(term: "Glyvox", aliases: ["glide vox"]), DictionaryEntry(term: "GLYVOX")]
        func imported(_ policy: String) async throws -> [[String?]] {
            XCTAssertNil(container.dictionary.replaceAll(with: before))
            let rows = try await run("dictionary import", ["file": .string(file), "on-conflict": .string(policy)]).data["imported"]?.arrayValue ?? []
            XCTAssertEqual(rows.map { $0.objectValue?["id"]?.stringValue }, [0, 2, 2, 3, 4].map { container.dictionary.entries[$0].id.uuidString })
            XCTAssertEqual(container.dictionary.entries.map(\.imported), [nil, nil, true, true, true])
            XCTAssertEqual(container.dictionary.entries[1], before[1])
            return rows.map { row in ["action", "term", "reason"].map { row.objectValue?[$0]?.stringValue } }
        }
        func words() -> [String] { container.dictionary.entries.map { "\($0.term): \($0.aliases.joined(separator: ", "))\($0.caseSensitive ? " (case)" : "")" } }

        var rows = try await imported("merge")
        XCTAssertEqual(rows, [["merged", "Glyvox", nil], ["created", "Swift", nil], ["merged", "Swift", nil], ["created", "año", nil], ["created", "ano", nil]])
        XCTAssertEqual(words(), ["Glyvox: glide vox, g box", "GLYVOX: ", "Swift: sweet, swift t", "año: ", "ano: "])
        rows = try await imported("skip")
        XCTAssertEqual(rows, [["skipped", "Glyvox", "known"], ["created", "Swift", nil], ["skipped", "Swift", "known"], ["created", "año", nil], ["created", "ano", nil]])
        XCTAssertEqual(words(), ["Glyvox: glide vox", "GLYVOX: ", "Swift: sweet", "año: ", "ano: "])
        rows = try await imported("replace")
        XCTAssertEqual(rows, [["replaced", "glyvox", nil], ["created", "ＳＷＩＦＴ", nil], ["replaced", "ＳＷＩＦＴ", nil], ["created", "año", nil], ["created", "ano", nil]])
        XCTAssertEqual(words(), ["glyvox: g box, glide vox", "GLYVOX: ", "ＳＷＩＦＴ: sweet, swift t (case)", "año: ", "ano: "])

        for (known, word) in [(before, "glyvox"), ([], "ＳＷＩＦＴ")] {
            XCTAssertNil(container.dictionary.replaceAll(with: known))
            let refusal = await error("dictionary import", ["file": .string(file), "on-conflict": "error"])
            XCTAssertEqual(refusal?.code, .invalidArgument)
            XCTAssertEqual(refusal?.message.contains("“\(word)”"), true, refusal?.message ?? "")
            XCTAssertEqual(container.dictionary.entries, known)
        }
    }

    func testAnImportThatCannotBeSavedAddsNothing() async throws {
        _ = try await run("dictionary add", ["term": "Glyvox"])
        let before = container.dictionary.entries
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: container.dataDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: container.dataDirectory.path) }
        for file in ["Kestrel", #"{"kind": "glyvox-dictionary", "entries": [{"term": "Kestrel"}]}"#] {
            let refusal = await error("dictionary import", ["file": .string(file)])
            XCTAssertEqual(refusal?.code, .internal)
            XCTAssertEqual(refusal?.message.contains("Nothing was imported"), true)
            XCTAssertEqual(container.dictionary.entries, before)
            XCTAssertNil(container.dictionary.persistenceError)
        }
    }

    // MARK: Recording and cleanup

    func testCleanupStopsTheBatchAndClearsWhatItHolds() async throws {
        // A cleanup restarts model upkeep, which has nothing to load for a cloud model.
        container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
        let queue = try XCTUnwrap(container.mediaQueue)
        _ = try await run("transcribe", ["path": [try staged("done.wav")], "keep": "none"])
        container.pipeline.isCapturingMeeting = true
        let waiting = try await run("transcribe", ["path": [try staged("waiting.wav")], "detach": true])
        let id = try XCTUnwrap(waiting.data["job"]?.objectValue?["id"]?.stringValue)
        await container.performCleanup(.history)
        XCTAssertNotNil(container.cleanup.error, "A recording refuses the cleanup")
        XCTAssertFalse(container.cleanup.blocksWork)
        XCTAssertEqual(queue.jobs.count, 2)
        let results = container.dataDirectory.appendingPathComponent("TranscriptionResults")
        XCTAssertTrue(FileManager.default.fileExists(atPath: results.path))

        container.pipeline.isCapturingMeeting = false
        await container.performCleanup(.history)
        XCTAssertEqual(container.cleanup.finishedScope, .history, container.cleanup.error ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: results.path), "Text the queue held goes with History")
        XCTAssertEqual(queue.jobs.map(\.id), [id], "A file still to be transcribed stays")
        let finished = try await run("jobs wait", ["job": .string(id)])
        XCTAssertEqual(finished.data["job"]?.objectValue?["state"], "done", "The batch continues after the cleanup")

        await container.performCleanup(.reset)
        XCTAssertEqual(container.cleanup.finishedScope, .reset, container.cleanup.error ?? "")
        XCTAssertTrue(queue.jobs.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: container.dataDirectory.path)
        XCTAssertEqual(left.filter { $0.lowercased().contains("transcription") }, [])
        XCTAssertThrowsError(try queue.submit([.staged("a.wav", name: "a.wav")], options: .init(profileID: RefinementProfile.cleanID)),
                             "Nothing starts after a reset")
        // What still runs until the person quits writes no queue file back.
        queue.purgeExpired()
        try queue.removeContent(history: true, audio: true)
        await queue.suspendWork()
        XCTAssertThrowsError(try queue.prepareInputsDirectory())
        let after = try FileManager.default.contentsOfDirectory(atPath: container.dataDirectory.path)
        XCTAssertEqual(after.filter { $0.lowercased().contains("transcription") }, [])
    }

    func testCommandsSayWhenTheTextIsNotRefined() async throws {
        let profile = container.profiles.add(RefinementProfile(name: "Interviews", instructions: "Tidy."))
        heard.text.withLock { $0 = "these words are long enough to refine" }
        let recording = JSONValue.string(try history.saveRecording(samples: Self.samples, source: .imported).id)
        // Audio whose dictation text is gone; `history` never reads imported files.
        let dictation = JSONValue.string(try history.saveRecording(samples: Self.samples).id)
        let file = try staged("a.wav")
        func noticed(_ command: String, _ args: [String: JSONValue]) async throws -> (shown: [String], result: ControlResult) {
            let seen = Mutex<[String]>([])
            let result = try await run(command, args) { event in
                if event.event == "notice", event.data?["item"] != nil || event.data?["job"] == nil { seen.withLock { $0.append(event.message ?? "") } }
            }
            return (seen.withLock { $0 }, result)
        }
        let off = "Refinement is off, so the text is as recognized. To choose a provider, see glyvox refinement providers."
        let timed = "Transcripts with times or speakers keep the recognized words, so refinement is not applied."

        // A named profile that refines is refused before anything is queued.
        for (command, args) in [("transcribe", ["path": [file]]), ("transcripts transcribe", ["transcript": recording]),
                                ("history retranscribe", ["id": dictation])] as [(String, [String: JSONValue])] {
            let refusal = await error(command, args.merging(["profile": "interviews"]) { $1 })
            XCTAssertEqual(refusal?.code, .setupRequired, command)
            XCTAssertEqual(refusal?.next, "glyvox refinement providers", command)
            XCTAssertEqual(refusal?.message.contains("--no-refine"), true, command)
        }
        XCTAssertEqual(container.mediaQueue?.jobs.count, 0)

        // Raw text on request says nothing; the active profile says it in both places.
        var outcome = try await noticed("transcripts transcribe", ["transcript": recording, "profile": "interviews", "refine": false])
        XCTAssertEqual(outcome.shown, [])
        XCTAssertNil(outcome.result.data["notice"])
        for (command, args) in [("transcripts transcribe", ["transcript": recording]),
                                ("history retranscribe", ["id": dictation])] as [(String, [String: JSONValue])] {
            outcome = try await noticed(command, args)
            XCTAssertEqual(outcome.shown, [off], command)
            XCTAssertEqual(outcome.result.data["notice"], .string(off), command)
            XCTAssertEqual(outcome.result.text?.trimmingCharacters(in: .newlines), "these words are long enough to refine", command)
        }

        // Refinement that fails leaves the recognized words and the reason, file by file.
        container.settings.llm = LLMConfig(kind: .openAICompatible, baseURL: "", model: "fixture-model")
        outcome = try await noticed("transcribe", ["path": [try staged("b.wav")], "profile": "interviews"])
        let item = try XCTUnwrap(outcome.result.data["job"]?.objectValue?["items"]?.arrayValue?.first?.objectValue)
        let reason = try XCTUnwrap(item["notice"]?.stringValue)
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(item["state"], "done")
        XCTAssertEqual(item["text"], "these words are long enough to refine")
        XCTAssertEqual(outcome.shown, ["b.wav: \(reason)"])
        outcome = try await noticed("history retranscribe", ["id": dictation, "profile": "interviews"])
        XCTAssertEqual(outcome.shown, [reason])
        XCTAssertEqual(outcome.result.data["notice"], .string(reason))

        // Timed output never refines, whatever the provider.
        container.pipeline.isCapturingMeeting = true
        defer { container.pipeline.isCapturingMeeting = false }
        outcome = try await noticed("transcribe", ["path": [try staged("c.wav")], "format": ["txt", "srt"], "detach": true])
        XCTAssertEqual(outcome.shown, [timed])
        XCTAssertEqual(outcome.result.data["notice"], .string(timed))
        container.settings.llm = LLMConfig(kind: .none)
        outcome = try await noticed("transcribe", ["path": [try staged("d.wav")], "timestamps": true, "profile": .string(profile.name), "detach": true])
        XCTAssertEqual(outcome.shown, [timed])
        outcome = try await noticed("transcribe", ["path": [try staged("e.wav")], "timestamps": true, "detach": true])
        XCTAssertEqual(outcome.shown, [])
    }

    func testRecordingNeedsTheSecondSwitchAndNeverAsks() async throws {
        let meeting = try XCTUnwrap(container.meeting)
        meeting.mayCaptureApps = { false }
        meeting.sourceProvider = { XCTFail("Listing apps would ask for permission"); return [] }
        var refusal = await error("record start")
        XCTAssertEqual(refusal?.code, .recordingDisabled)
        container.settings.commandLineRecordingEnabled = true
        refusal = await error("record start")
        XCTAssertEqual(refusal?.code, .setupRequired)
        XCTAssertEqual(meeting.state, .idle)
        let sources = try await run("record sources").data
        XCTAssertEqual(sources["available"], false)
        let status = try await run("record status").data
        XCTAssertEqual(status["state"], "idle")
        refusal = await error("record stop")
        XCTAssertEqual(refusal?.code, .notFound)
        // Where the text may already be, never a command that opens the microphone (AD-359).
        for command in ["dictate stop", "dictate cancel"] {
            refusal = await error(command)
            XCTAssertEqual(refusal?.code, .notFound)
            XCTAssertEqual(refusal?.next, "glyvox dictate last")
        }
        refusal = await error("dictate last")
        XCTAssertEqual(refusal?.code, .notFound)
        XCTAssertEqual(refusal?.next, "glyvox dictate recordings list")
        // Waiting is all it takes, so this is no setup step (AD-360).
        let loading = ControlRouter.controlError(RecordingPrerequisiteError("Still loading", kind: .loading))
        XCTAssertEqual(loading.code, .busy)
        XCTAssertEqual(loading.next, "glyvox status")
    }

    /// A recording that ended by itself is saved. The command that comes to stop it says where,
    /// instead of leaving the caller to record again (AD-359).
    func testStoppingARecordingThatEndedFindsIt() async throws {
        let meeting = try XCTUnwrap(container.meeting)
        meeting.mayCaptureApps = { true }
        container.settings.commandLineRecordingEnabled = true
        let fail = Mutex<(@Sendable (String) -> Void)?>(nil)
        let mayEnd = Mutex(true)
        meeting.captureFactory = { directory, microphone, _, onFailure in
            fail.withLock { $0 = onFailure }
            return try CommandCapture(directory: directory, microphone: microphone) { mayEnd.withLock { $0 } }
        }
        var status = try await run("record status").data
        XCTAssertEqual(status["lastRecording"], .null)

        _ = try await run("record start", ["title": "Standup", "microphone": false])
        fail.withLock { $0 }?("The input went away.")
        let deadline = ContinuousClock.now + .seconds(20)
        while meeting.isBusy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let ended = try XCTUnwrap(meeting.saved)
        let refusal = await error("record stop")
        XCTAssertEqual(refusal?.code, .notFound)
        XCTAssertEqual(refusal?.details["lastRecording"]?["id"], .string(ended.id))
        XCTAssertEqual(refusal?.details["lastRecording"]?["title"], "Standup")
        XCTAssertEqual(refusal?.details["lastRecording"]?["reason"]?.stringValue?.contains("The input went away."), true)
        XCTAssertEqual(refusal?.next, "glyvox transcripts show \(ended.id)")
        status = try await run("record status").data
        XCTAssertEqual(status["lastRecording"]?["id"], .string(ended.id))

        // The save that is already under way is the answer, with what went wrong.
        _ = try await run("record start", ["title": "Review", "microphone": false])
        status = try await run("record status").data
        XCTAssertEqual(status["lastRecording"], .null, "Only the one in progress")
        mayEnd.withLock { $0 = false }
        fail.withLock { $0 }?("The input went away.")
        while meeting.state == .recording, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(meeting.state, .finishing)
        // The save ends only once the command had time to arrive.
        let opening = Task {
            try await Task.sleep(for: .milliseconds(500))
            mayEnd.withLock { $0 = true }
        }
        let stopped = try await run("record stop").data
        try await opening.value
        XCTAssertEqual(stopped["transcript"]?["title"], "Review")
        XCTAssertEqual(stopped["issue"]?.stringValue?.contains("The input went away."), true)

        // The recording is safe even when its transcription cannot start, and the reason is in the result.
        container.pipeline.mediaPreflight = { _, _, _ in throw RecordingPrerequisiteError("The speech model is not downloaded.") }
        _ = try await run("record start", ["title": "Later", "microphone": false])
        let unqueued = try await run("record stop", ["transcribe": true])
        XCTAssertTrue(unqueued.partial)
        XCTAssertEqual(unqueued.data["transcript"]?["title"], "Later")
        XCTAssertNil(unqueued.data["job"])
        XCTAssertEqual(unqueued.data["transcribeError"]?["code"], "setup_required")
        XCTAssertNotNil(unqueued.data["transcribeError"]?["message"]?.stringValue)
        container.pipeline.mediaPreflight = { _, _, _ in }

        // An ordinary stop has nothing to add.
        _ = try await run("record start", ["microphone": false])
        let plain = try await run("record stop").data
        XCTAssertNotNil(plain["transcript"]?["id"])
        XCTAssertNil(plain["issue"])

        // One deleted since then is not offered.
        _ = try await run("transcripts delete", ["transcript": [try XCTUnwrap(plain["transcript"]?["id"])], "yes": true])
        status = try await run("record status").data
        XCTAssertEqual(status["lastRecording"], .null)
    }

    /// AD-379: a command has no setup sheet, so its result says what a call may miss.
    func testRecordStartSaysThatACallMayMissTheOtherPerson() async throws {
        let meeting = try XCTUnwrap(container.meeting)
        meeting.mayCaptureApps = { true }
        container.settings.commandLineRecordingEnabled = true
        meeting.captureFactory = { directory, microphone, _, _ in try CommandCapture(directory: directory, microphone: microphone) { true } }
        meeting.sourceProvider = { [MeetingAudioSource(id: 1, name: "FaceTime", bundleID: "com.apple.FaceTime"),
                                    MeetingAudioSource(id: 2, name: "Zoom", bundleID: "us.zoom.xos")] }
        let running = Mutex<Set<String>>([])
        meeting.readCallApps = { running.withLock { $0 } }
        func notice(_ options: [String: JSONValue]) async throws -> JSONValue? {
            let data = try await run("record start", options.merging(["microphone": false]) { $1 }).data
            _ = try await run("record stop")
            return data["notice"]
        }
        let expected = JSONValue.string(CallRecordingNotice.command())
        var said = try await notice([:])
        XCTAssertNil(said)
        said = try await notice(["app": "1"])
        XCTAssertEqual(said, expected)
        running.withLock { $0 = ["com.apple.mobilephone"] }
        said = try await notice([:])
        XCTAssertEqual(said, expected)
        said = try await notice(["app": "2"])
        XCTAssertNil(said)
    }

    func testKeptDictationsAreRetriedOrDiscarded() async throws {
        // A file in the fixture's folder, so the retry never touches the clipboard.
        let notes = fixture.root.appendingPathComponent("notes.txt")
        let output = DictationPipeline.OutputSnapshot(destination: .cursor, scriptPath: "", insertionMethod: container.settings.insertionMethod,
                                                      profileOutput: ProfileOutput(kind: .file, filePath: notes.path))
        let pipeline = container.pipeline
        for issue in ["First failure", "Second failure"] {
            pipeline.retain(Self.samples, context: .empty, target: nil, output: output, issue: issue)
        }
        let listed = try await run("dictate recordings list").data["recordings"]?.arrayValue
        XCTAssertEqual(listed?.compactMap { $0.objectValue?["reason"] }, ["Second failure", "First failure"])
        let oldest = try XCTUnwrap(listed?.last?.objectValue?["id"])
        var refusal = await error("dictate recordings discard", ["recording": [oldest]])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        XCTAssertEqual(pipeline.pendingRecordings.count, 2)
        _ = try await run("dictate recordings discard", ["recording": [oldest], "yes": true])
        XCTAssertEqual(pipeline.pendingRecordings.map(\.issue), ["Second failure"])
        // The last dictation in History would be an older one.
        refusal = await error("dictate stop")
        XCTAssertEqual(refusal?.next, "glyvox dictate recordings list")
        refusal = await error("dictate recordings retry", ["recording": oldest])
        XCTAssertEqual(refusal?.code, .notFound)
        let retried = try await run("dictate recordings retry")
        XCTAssertEqual(retried.text, "glide vox")
        XCTAssertEqual(retried.data["delivered"], true)
        XCTAssertEqual(retried.data["deliveryStatus"], "delivered")
        XCTAssertEqual(retried.data["scriptMayHaveRun"], false)
        XCTAssertEqual(retried.data["fileMayHaveText"], false)
        XCTAssertNil(retried.data["issue"])
        XCTAssertEqual(try String(contentsOf: notes, encoding: .utf8).contains("glide vox"), true)
        XCTAssertEqual(pipeline.pendingRecordings, [])

        // Nothing was written, and the reason comes with the text.
        let missing = DictationPipeline.OutputSnapshot(destination: .cursor, scriptPath: "", insertionMethod: container.settings.insertionMethod,
            profileOutput: ProfileOutput(kind: .file, filePath: fixture.root.appendingPathComponent("gone/notes.txt").path))
        pipeline.retain(Self.samples, context: .empty, target: nil, output: missing, issue: "Third failure")
        let undelivered = try await run("dictate recordings retry")
        XCTAssertEqual(undelivered.text, "glide vox")
        XCTAssertEqual(undelivered.data["delivered"], false)
        XCTAssertEqual(undelivered.data["fileMayHaveText"], false)
        XCTAssertEqual(undelivered.data["issue"]?.stringValue?.isEmpty, false)
    }

    func testInterruptedRecordingIsSaved() async throws {
        let meeting = try XCTUnwrap(container.meeting)
        var drafts = try await run("record drafts").data["drafts"]?.arrayValue
        XCTAssertEqual(drafts, [])
        let refusal = await error("record recover")
        XCTAssertEqual(refusal?.code, .notFound)
        let writer = try MeetingAudioWriter(directory: meeting.directory, microphone: true)
        try writer.append(Self.samples, track: .microphone, at: 0)
        _ = try writer.finish()
        drafts = try await run("record drafts").data["drafts"]?.arrayValue
        XCTAssertEqual(drafts?.count, 1)
        let saved = try await run("record recover").data["transcript"]?.objectValue
        XCTAssertNotNil(try history.recording(id: try XCTUnwrap(saved?["id"]?.stringValue)))
        XCTAssertEqual(meeting.drafts.count, 0)
        // One without any audio is removed instead, and only that one (AD-313).
        let empty = try MeetingAudioWriter(directory: meeting.directory, microphone: true)
        let other = try MeetingAudioWriter(directory: meeting.directory, microphone: true)
        try other.append(Self.samples, track: .microphone, at: 0)
        let nothing = await error("record recover", ["draft": .string(empty.id)])
        XCTAssertEqual(nothing?.code, .notFound)
        XCTAssertEqual(nothing?.message, "Nothing was recorded, so this empty recording was removed.")
        XCTAssertEqual(meeting.drafts.map(\.id), [other.id])
    }

    func testCleanupOnlyCountsAndAsks() async throws {
        let asset = try history.saveRecording(samples: Self.samples)
        _ = try history.createDocument(asset: asset, title: "Weekly", configuration: MediaConfiguration())
        let preview = try await run("cleanup preview", ["scope": "history-and-audio"]).data
        XCTAssertEqual(preview["countsAvailable"], true)
        XCTAssertEqual(preview["notice"], .null)
        let items = preview["items"]?.arrayValue
        XCTAssertEqual(items?.compactMap { $0.objectValue?["kind"] }, ["history", "audio"])
        XCTAssertEqual(items?.last?.objectValue?["count"], 1)
        XCTAssertEqual(items?.first?.objectValue?["count"], 1)
        XCTAssertEqual(items?.first?.objectValue?["dictations"], 0)
        XCTAssertEqual(items?.first?.objectValue?["transcripts"], 1)
        let requested = try await run("cleanup request", ["scope": "audio"]).data
        XCTAssertEqual(requested["requested"], true)
        XCTAssertEqual(container.navigation.requestedCleanup, .audio)
        XCTAssertEqual(try history.recordings().entries.count, 1, "Only a person deletes")
    }
}

/// Two seconds of sound and no real device.
private actor CommandCapture: MeetingCapturing {
    nonisolated let id: String
    private let writer: MeetingAudioWriter
    private let mayEnd: @Sendable () -> Bool

    init(directory: URL, microphone: Bool, mayEnd: @escaping @Sendable () -> Bool) throws {
        self.mayEnd = mayEnd
        writer = try MeetingAudioWriter(directory: directory, microphone: microphone)
        id = writer.id
    }

    func start(applicationID: Int32?, microphoneID: String?, includeMicrophone: Bool, microphoneChannel: Int?) async throws {
        try writer.append([Float](repeating: 0.2, count: 32_000), track: .system, at: 0)
    }

    func stop(reason: String?) async throws -> MeetingDraft {
        while !mayEnd() { try await Task.sleep(for: .milliseconds(5)) }
        return try writer.finish(reason: reason)
    }
}
