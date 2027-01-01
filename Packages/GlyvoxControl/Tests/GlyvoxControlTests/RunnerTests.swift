import Foundation
import Synchronization
import XCTest
@testable import GlyvoxControl

final class RunnerTests: XCTestCase {
    private var folder: URL!
    private var paths: ControlPaths { ControlPaths(dataDirectory: folder) }
    override func setUpWithError() throws {
        folder = try temporaryFolder()
        try paths.prepare()
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private final class Recorder: Sendable {
        let output = Mutex(Data()), error = Mutex(Data()), requests = Mutex<[ControlRequest]>([]), connections = Mutex(0)
        var text: String { output.withLock { String(decoding: $0, as: UTF8.self) } }
        var errorText: String { error.withLock { String(decoding: $0, as: UTF8.self) } }
        var json: JSONValue? { output.withLock { try? JSONDecoder().decode(JSONValue.self, from: $0) } }
    }

    /// Runs the tool against a scripted app, which first sends `events` and then answers or,
    /// with `hangsUp`, ends the connection as a crash would.
    private func run(_ words: [String], input: String? = nil, secret: String = "", terminal: Bool = false, recorder: Recorder = Recorder(),
                     events: [ControlEvent] = [], hangsUp: Bool = false, printsNothing: Bool = false,
                     reply: @escaping @Sendable (ControlRequest) -> ControlReply = { _ in .result(ControlResult()) })
        -> (ControlExitCode, Recorder) {
        let environment = CommandEnvironment(
            currentDirectory: folder, version: "1.0",
            writeOutput: { data in
                guard !printsNothing else { return false }
                recorder.output.withLock { $0 += data }
                return true
            },
            writeError: { data in recorder.error.withLock { $0 += data } },
            readInput: { Data((input ?? "").utf8) }, readSecret: { secret },
            inputIsTerminal: input == nil, errorIsTerminal: terminal, outputIsTerminal: terminal,
            connect: { () throws(ControlError) in
                recorder.connections.withLock { $0 += 1 }
                guard let (near, far) = try? ControlConnection.pair() else { throw ControlError(.internal, "pair") }
                DispatchQueue.global().async {
                    while let line = try? far.readLine(maximumBytes: 1 << 20),
                          let request = try? ControlLine.decode(ControlRequest.self, from: line) {
                        recorder.requests.withLock { $0.append(request) }
                        for event in events {
                            if let data = try? ControlLine.encode(ControlReplyLine(id: request.id, reply: .event(event))) { try? far.send(data) }
                        }
                        guard !hangsUp else { return far.finish() }
                        if let data = try? ControlLine.encode(ControlReplyLine(id: request.id, reply: reply(request))) { try? far.send(data) }
                    }
                }
                return near
            },
            staging: ControlStaging(directory: paths.staging),
            runLocally: { command throws(ControlError) in ControlResult(["ran": .string(command.spec.id)]) },
            describeClient: { ["version": "1.0"] })
        return (CommandRunner(environment: environment).run(words), recorder)
    }

    func testEnvelopesAndExitCodes() throws {
        var (code, recorder) = run(["profiles", "list", "--json"]) { _ in .result(ControlResult(["profiles": []])) }
        XCTAssertEqual(code, .success)
        XCTAssertEqual(recorder.json, ["schema": 1, "command": "profiles list", "data": ["profiles": []]])
        XCTAssertEqual(recorder.errorText, "")

        (code, recorder) = run(["profiles", "show", "x", "--json"]) { _ in .failure(.notFound("profile", "x", next: "glyvox profiles list")) }
        XCTAssertEqual(code, .notFound)
        XCTAssertEqual(recorder.json?["error"]?["code"], "not_found")
        XCTAssertEqual(recorder.json?["command"], "profiles show")

        (code, recorder) = run(["profiles", "show", "x"]) { _ in
            .failure(.ambiguous("profile", "x", candidates: [["id": "1", "name": "X"]]))
        }
        XCTAssertEqual(code, .usage)
        XCTAssertEqual(recorder.text, "")
        XCTAssertTrue(recorder.errorText.contains("1  X"))
        XCTAssertEqual(run(["nonsense"]).0, .usage)
        XCTAssertEqual(run(["status"], reply: { _ in .result(ControlResult(partial: true)) }).0, .partialFailure)
        (code, recorder) = run(["version", "--json"])
        XCTAssertEqual(recorder.json?["data"]?["ran"], "version")
        XCTAssertEqual(recorder.connections.withLock { $0 }, 0, "a local command needs no app")
        (_, recorder) = run(["doctor", "--json"])
        XCTAssertEqual(recorder.json?["data"]?["client"]?["version"], "1.0")
    }

    /// A file can be named so that printing its name clears the window or changes its title.
    func testNamesNeverCommandTheTerminal() throws {
        let name = "talk\u{1B}]0;title\u{07}\u{9B}2J.mp3"
        let shown = "talk?]0;title??2J.mp3"
        let notice = ControlEvent(event: "notice", message: name), progress = ControlEvent(event: "progress", message: name, fraction: 0.5)
        let reply: @Sendable (ControlRequest) -> ControlReply = { _ in .result(ControlResult(["profiles": [["name": .string(name)]]])) }
        var (_, recorder) = run(["profiles", "list"], terminal: true, events: [notice, progress], reply: reply)
        XCTAssertTrue(recorder.text.contains(shown), recorder.text)
        let clear = "\r\u{1B}[K"
        XCTAssertEqual(recorder.errorText, clear + shown + "\n" + clear + shown + " 50%" + clear)
        (_, recorder) = run(["profiles", "show", "x"], terminal: true) { _ in .failure(.notFound("profile", name)) }
        XCTAssertTrue(recorder.errorText.hasPrefix(clear) && recorder.errorText.contains(shown), recorder.errorText)
        XCTAssertFalse(recorder.errorText.dropFirst(clear.count).contains("\u{1B}"))

        // Line breaks and tabs stay, and so does everything that goes to a file or another tool.
        XCTAssertEqual(HumanOutput.printable("a\r\nb\tc\n\u{7F}語\rd👩‍👩‍👧"), "a\nb\tc\n?語?d👩‍👩‍👧")
        (_, recorder) = run(["profiles", "list"], events: [notice], reply: reply)
        XCTAssertTrue(recorder.text.contains(name) && recorder.errorText.contains(name))
    }

    func testTextComesFromArgumentsFilesOrStdin() throws {
        try Data("from a file".utf8).write(to: folder.appendingPathComponent("i.txt"))
        var (code, recorder) = run(["profiles", "create", "A", "--instructions-file", "i.txt"])
        XCTAssertEqual(code, .success)
        XCTAssertEqual(recorder.requests.withLock { $0.first?.args["instructions"] }, "from a file")
        (_, recorder) = run(["refine"], input: "spoken words")
        XCTAssertEqual(recorder.requests.withLock { $0.first?.args["text"] }, "spoken words")
        (code, recorder) = run(["refine"], input: "  \n")
        XCTAssertEqual(code, .usage)
        XCTAssertEqual(run(["refine"]).0, .usage, "a terminal with no text must not wait for input")
        XCTAssertEqual(recorder.connections.withLock { $0 }, 0)
    }

    /// Spreadsheets save UTF-16 as well, and the app never sees the name of the file (AD-458).
    func testListsOfWordsArriveAsText() throws {
        let words = "聽錯,正確\r\nglee vox,Glyvox\r\n"
        try (Data([0xEF, 0xBB, 0xBF]) + Data(words.utf8)).write(to: folder.appendingPathComponent("utf8.CSV"))
        try (Data([0xFF, 0xFE]) + XCTUnwrap(words.data(using: .utf16LittleEndian))).write(to: folder.appendingPathComponent("utf16.csv"))
        try (Data([0xFE, 0xFF]) + XCTUnwrap(words.data(using: .utf16BigEndian))).write(to: folder.appendingPathComponent("utf16.txt"))
        for (arguments, isCSV) in [(["utf8.CSV"], true), (["utf16.csv"], true), (["utf16.csv", "--no-csv"], false), (["utf16.txt"], nil), (["utf16.txt", "--csv"], true)]
            as [([String], Bool?)] {
            let (code, recorder) = run(["dictionary", "import"] + arguments)
            XCTAssertEqual(code, .success)
            let request = recorder.requests.withLock(\.first)
            XCTAssertEqual(request?.args["file"], .string(words), "\(arguments)")
            XCTAssertEqual(request?.args["csv"]?.boolValue, isCSV, "\(arguments)")
        }
        // No mark, half a character and another encoding could only be guessed.
        for bytes in [try XCTUnwrap(words.data(using: .utf16LittleEndian)), Data([0xFF, 0xFE, 0x41]), try XCTUnwrap("正確".data(using: .shiftJIS)), Data([0x41, 0, 0x42, 0])] {
            XCTAssertNil(TextFile.text(in: bytes))
        }
        XCTAssertEqual(TextFile.text(in: Data()), "")
    }

    func testKeysTravelOnlyInTheRequest() throws {
        var (code, recorder) = run(["keys", "set", "openai", "--json"], input: "", secret: "sk-hidden\n") { _ in
            .result(ControlResult(["provider": "openai", "state": "saved"]))
        }
        XCTAssertEqual(code, .success)
        XCTAssertEqual(recorder.requests.withLock { $0.first?.args["secret"] }, "sk-hidden")
        XCTAssertFalse((recorder.text + recorder.errorText).contains("hidden"))
        (code, recorder) = run(["keys", "set", "openai"], input: "", secret: " ")
        XCTAssertEqual(code, .usage)
        XCTAssertEqual(recorder.connections.withLock { $0 }, 0)
    }

    func testTranscribeStagesInputsAndWritesResults() throws {
        for name in ["a.mp3", "b.mp3"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        let staging = ControlStaging(directory: paths.staging)
        let answer: @Sendable (ControlRequest) -> ControlReply = { request in
            let inputs = (try? request.args["path"]?.decode([StagedInput].self)) ?? []
            guard inputs.allSatisfy({ (try? Data(contentsOf: staging.url(for: $0.staged))) == Data($0.name.utf8) }) else {
                return .failure(.invalid("not staged"))
            }
            return .result(ControlResult(["jobs": .int(inputs.count)],
                                         artifacts: inputs.map { ControlArtifact(name: "\($0.output).txt", text: "text of \($0.name)") }))
        }
        var (code, recorder) = run(["transcribe", "a.mp3", "b.mp3", "--output-dir", "out", "--json"], reply: answer)
        XCTAssertEqual(code, .success, recorder.text)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("out/b.txt"), encoding: .utf8), "text of b.mp3")
        XCTAssertEqual(recorder.json?["data"]?["files"]?.arrayValue?.count, 2)
        XCTAssertNil(recorder.requests.withLock { $0.first?.args["output-dir"] }, "the app never sees a destination")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.staging.path), [])

        // An existing result is refused before any work starts.
        (code, recorder) = run(["transcribe", "a.mp3", "--output-dir", "out"], reply: answer)
        XCTAssertEqual(code, .usage)
        XCTAssertEqual(recorder.connections.withLock { $0 }, 0)
        XCTAssertEqual(run(["transcribe", "a.mp3", "--output-dir", "out", "--overwrite"], reply: answer).0, .success)
        (_, recorder) = run(["transcribe", "a.mp3"], reply: answer)
        XCTAssertEqual(recorder.text, "text of a.mp3\n")
        XCTAssertEqual(run(["transcribe", "a.mp3", "--detach", "--output-dir", "z"], reply: answer).0, .usage)
    }

    /// The job goes on, or can be continued, whatever ended the command. Without its ID the
    /// caller would send the file again and pay twice (AD-359).
    func testAnInterruptedTranscriptionNamesItsJob() throws {
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.mp3"))
        let named = ControlEvent(event: "notice", message: "Job j-1", data: ["job": "j-1"])
        let words = ["transcribe", "a.mp3", "--format", "txt,srt", "--output-dir", "my results", "--json", "--progress", "none"]
        let collect = "glyvox jobs wait j-1 --format txt,srt --output-dir 'my results'"
        let quitting: @Sendable (ControlRequest) -> ControlReply = { _ in
            .failure(ControlError(.appUnavailable, "Glyvox is quitting.", details: ["mayHaveRun": true]))
        }

        var (code, recorder) = run(words, events: [named], reply: quitting)
        XCTAssertEqual(code, .appUnavailable)
        XCTAssertEqual(recorder.json?["error"]?["details"]?["job"]?["id"], "j-1")
        XCTAssertEqual(recorder.json?["error"]?["details"]?["mayHaveRun"], true)
        XCTAssertEqual(recorder.json?["error"]?["details"]?["next"], .string(collect))
        XCTAssertTrue(recorder.errorText.contains("Job j-1"), "The ID shows even without progress")

        (code, recorder) = run(words, events: [named], hangsUp: true)
        XCTAssertEqual(code, .appUnavailable)
        XCTAssertEqual(recorder.json?["error"]?["details"]?["job"]?["id"], "j-1")
        XCTAssertEqual(recorder.json?["error"]?["details"]?["mayHaveRun"], true)
        XCTAssertEqual(recorder.json?["error"]?["details"]?["next"], .string(collect))

        // Cut off before the job had a name: look before sending the file again.
        (code, recorder) = run(words, hangsUp: true)
        XCTAssertEqual(code, .appUnavailable)
        XCTAssertNil(recorder.json?["error"]?["details"]?["job"])
        XCTAssertEqual(recorder.json?["error"]?["details"]?["mayHaveRun"], true)
        XCTAssertEqual(recorder.json?["error"]?["details"]?["next"], "glyvox jobs list")

        (code, recorder) = run(words, events: [named]) { _ in .failure(ControlError(.cancelled, "Stopped.")) }
        XCTAssertEqual(code, .interrupted)
        XCTAssertEqual(recorder.json?["error"]?["details"]?["job"]?["id"], "j-1")

        // Waiting never cancels the job, so the same wait can be repeated.
        (_, recorder) = run(["jobs", "wait", "j-2", "--json"], hangsUp: true)
        XCTAssertEqual(recorder.json?["error"]?["details"]?["next"], "glyvox jobs wait j-2")

        // The text may already be where it belongs, in part or in full.
        for words in [["dictate", "stop"], ["dictate", "recordings", "retry"]] {
            (_, recorder) = run(words + ["--json"], hangsUp: true)
            XCTAssertEqual(recorder.json?["error"]?["details"]?["next"], "glyvox dictate last")
        }

        // A refusal before the request was read ran nothing.
        (code, recorder) = run(["status", "--json"]) { _ in .failure(ControlError(.busy, "Too many commands.")) }
        XCTAssertEqual(code, .busy)
        XCTAssertNil(recorder.json?["error"]?["details"]?["mayHaveRun"])
    }

    /// Control-C keeps what the app said about the work, and names the way on.
    func testControlCKeepsTheDetails() throws {
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.mp3"))
        for (words, next) in [(["transcribe", "a.mp3", "--json"], "glyvox jobs resume j-1"), (["jobs", "wait", "j-1", "--json"], "glyvox jobs wait j-1")] {
            let running = Mutex<CommandRunner?>(nil)
            let output = Mutex(Data())
            let environment = CommandEnvironment(
                currentDirectory: folder, version: "1.0",
                writeOutput: { data in output.withLock { $0 += data }; return true }, writeError: { _ in },
                readInput: { Data() }, readSecret: { "" }, inputIsTerminal: true, errorIsTerminal: false,
                connect: { () throws(ControlError) in
                    guard let (near, far) = try? ControlConnection.pair() else { throw ControlError(.internal, "pair") }
                    DispatchQueue.global().async {
                        guard let line = try? far.readLine(maximumBytes: 1 << 20),
                              let request = try? ControlLine.decode(ControlRequest.self, from: line) else { return }
                        func send(_ reply: ControlReply) {
                            if let data = try? ControlLine.encode(ControlReplyLine(id: request.id, reply: reply)) { try? far.send(data) }
                        }
                        send(.event(ControlEvent(event: "notice", message: "Job j-1", data: ["job": "j-1"])))
                        _ = running.withLock { $0 }?.interrupt()
                        _ = try? far.readLine(maximumBytes: 1 << 20)
                        send(.failure(ControlError(.busy, "Half done.", details: ["removed": ["x"]])))
                    }
                    return near
                },
                staging: ControlStaging(directory: paths.staging),
                runLocally: { _ throws(ControlError) in ControlResult() }, describeClient: { [:] })
            let runner = CommandRunner(environment: environment)
            running.withLock { $0 = runner }
            XCTAssertEqual(runner.run(words), .interrupted)
            let details = try JSONDecoder().decode(JSONValue.self, from: output.withLock { $0 })["error"]?["details"]
            XCTAssertEqual(details?["removed"], ["x"])
            XCTAssertEqual(details?["job"]?["id"], "j-1")
            XCTAssertEqual(details?["next"], .string(next))
        }
    }

    func testAFailedWriteNeverAsksForAnotherTranscription() throws {
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.mp3"))
        let folder = folder!
        // Someone else's file takes the place of the second result while the job runs.
        let answer: @Sendable (ControlRequest) -> ControlReply = { _ in
            let out = folder.appendingPathComponent("out")
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try? Data("mine".utf8).write(to: out.appendingPathComponent("a.srt"))
            return .result(ControlResult(["job": ["id": "j-1"]], artifacts: [ControlArtifact(name: "a.txt", text: "text"),
                                                                               ControlArtifact(name: "a.srt", text: "times")]))
        }
        let (code, recorder) = run(["transcribe", "a.mp3", "--format", "txt,srt", "--output-dir", "out", "--json"], reply: answer)
        XCTAssertEqual(code, .usage)
        let error = recorder.json?["error"]
        XCTAssertEqual(error?["message"]?.stringValue?.contains("do not run it again"), true)
        let details = error?["details"]
        XCTAssertEqual(details?["job"]?["id"], "j-1")
        XCTAssertEqual(details?["written"]?.arrayValue?.count, 1)
        XCTAssertEqual(details?["unwritten"]?.arrayValue?.compactMap { $0["code"] }, ["invalid_argument"])
        XCTAssertEqual(details?["unwritten"]?[0]?["path"]?.stringValue?.hasSuffix("out/a.srt"), true)
        // Replacing a file the command did not write is the caller's decision.
        XCTAssertEqual(details?["next"], "glyvox jobs export j-1 --format txt,srt --output-dir out")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("out/a.srt"), encoding: .utf8), "mine")
    }

    /// The command that comes next must work while the folder still takes no files.
    func testAFolderThatTakesNoFilesIsNotTriedAgain() throws {
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.mp3"))
        let out = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { chmod(out.path, 0o700) }
        // The folder was fine when the job began.
        let (code, recorder) = run(["transcribe", "a.mp3", "--format", "txt,srt", "--output-dir", "out", "--overwrite", "--json"]) { _ in
            chmod(out.path, 0o500)
            return .result(ControlResult(["job": ["id": "j-1"]], artifacts: [ControlArtifact(name: "a.txt", text: "text"),
                                                                               ControlArtifact(name: "a.srt", text: "times")]))
        }
        XCTAssertEqual(code, .failure)
        let error = recorder.json?["error"]
        XCTAssertEqual(error?["code"], "internal")
        let message = error?["message"]?.stringValue ?? ""
        for words in ["do not run it again", "no permission to write to “out”", "jobs export with --output-dir"] {
            XCTAssertTrue(message.contains(words), message)
        }
        XCTAssertFalse(message.contains("also add --overwrite"), "nothing was written")
        XCTAssertEqual(error?["details"]?["unwritten"]?.arrayValue?.compactMap { $0["code"] }, ["internal", "internal"])
        XCTAssertEqual(error?["details"]?["next"], "glyvox jobs export j-1 --format txt,srt")
    }

    /// Without --overwrite the files written before the disk was full stop the next try, but a file of
    /// the person's own must never be replaced on that advice.
    func testOverwriteIsSuggestedOnlyForFilesThisCommandWrote() throws {
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.mp3"))
        let out = folder.appendingPathComponent("out"), closed = out.appendingPathComponent("closed")
        let answer: @Sendable (ControlRequest) -> ControlReply = { _ in
            .result(ControlResult(["job": ["id": "j-1"]], artifacts: [ControlArtifact(name: "a.txt", text: "text"),
                                                                       ControlArtifact(name: "closed/a.srt", text: "times")]))
        }
        /// What is said when `closed` takes no files, with or without a file of the person's in it.
        func said(_ options: [String] = [], mode: mode_t = 0o500, own: Bool = false) throws -> String {
            chmod(closed.path, 0o700)
            try? FileManager.default.removeItem(at: out)
            try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
            if own { try Data("mine".utf8).write(to: closed.appendingPathComponent("a.srt")) }
            chmod(closed.path, mode)
            let (code, recorder) = run(["transcribe", "a.mp3", "--format", "txt,srt", "--output-dir", "out", "--json"] + options, reply: answer)
            chmod(closed.path, 0o700)
            XCTAssertNotEqual(code, .success)
            let error = recorder.json?["error"]
            XCTAssertEqual(error?["details"]?["written"]?.arrayValue?.count, 1)
            XCTAssertEqual(error?["details"]?["unwritten"]?.arrayValue?.count, 1)
            if own { XCTAssertEqual(try String(contentsOf: closed.appendingPathComponent("a.srt"), encoding: .utf8), "mine") }
            return error?["message"]?.stringValue ?? ""
        }
        defer { chmod(closed.path, 0o700) }
        let advice = "also add --overwrite: it replaces the files that this command has just written"
        let plain = try said()
        XCTAssertTrue(plain.contains("jobs export with --output-dir") && plain.contains(advice), plain)
        // The person's file is there, and in the last case cannot even be seen.
        for message in [try said(["--overwrite"], own: true), try said(mode: 0o600, own: true)] {
            XCTAssertTrue(message.contains("jobs export with --output-dir"), message)
            XCTAssertFalse(message.contains(advice), message)
        }
    }

    /// Every result gone is not an empty success: the list says that no file came.
    /// A full disk behind `> file` must not look like success, nor lead to the same work again.
    func testAnAnswerThatCannotBePrintedIsAFailure() throws {
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.mp3"))
        let done: @Sendable (ControlRequest) -> ControlReply = { _ in
            .result(ControlResult(["job": ["id": "j-1"]], artifacts: [ControlArtifact(name: "a.txt", text: "words")]))
        }
        for json in [[], ["--json"]] {
            var (code, recorder) = run(["transcribe", "a.mp3"] + json, printsNothing: true, reply: done)
            XCTAssertEqual(code, .failure)
            XCTAssertTrue(recorder.errorText.contains("has finished"))
            XCTAssertTrue(recorder.errorText.contains("Next: glyvox jobs wait j-1\n"), recorder.errorText)
            // The files are written, so only the list of them is lost.
            (code, recorder) = run(["transcribe", "a.mp3", "--output-dir", "out", "--overwrite"] + json, printsNothing: true, reply: done)
            XCTAssertEqual(code, .failure)
            XCTAssertTrue(recorder.errorText.contains("Next: glyvox jobs show j-1\n"), recorder.errorText)
            (code, recorder) = run(["profiles", "list"] + json, printsNothing: true)
            XCTAssertEqual(code, .failure)
            XCTAssertFalse(recorder.errorText.contains("Next:"))
            XCTAssertEqual(run(["help", "status"] + json, printsNothing: true).0, .failure)
        }
        // An error keeps its own code, and its message still arrives.
        let (code, recorder) = run(["profiles", "show", "x", "--json"], printsNothing: true) { _ in .failure(.notFound("profile", "x")) }
        XCTAssertEqual(code, .notFound)
        XCTAssertTrue(recorder.errorText.contains("No profile matches"))
    }

    func testMissingResultsLeaveAnEmptyFileList() {
        let (code, recorder) = run(["jobs", "export", "j-1", "--json"]) { _ in
            .result(ControlResult(["job": ["id": "j-1"]], partial: true))
        }
        XCTAssertEqual(code, .partialFailure)
        XCTAssertEqual(recorder.json?["data"]?["files"], [])
    }

    /// A job that waits for a person ends the command, never without the files that are done (AD-431).
    func testAJobThatWaitsStillDeliversWhatIsDone() throws {
        for name in ["a.mp3", "b.mp3"] { try Data("a".utf8).write(to: folder.appendingPathComponent(name)) }
        let out = folder.appendingPathComponent("out"), resume = "glyvox jobs resume j-1"
        /// `next` is nil for a job that goes on by itself.
        func run(_ words: [String], _ code: ControlErrorCode, next: String? = resume, mine: Bool = false) -> (ControlExitCode, Recorder) {
            self.run(words) { _ in
                if mine {
                    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                    try? Data("mine".utf8).write(to: out.appendingPathComponent("a.txt"))
                }
                return .result(ControlResult(["job": ["id": "j-1", "waiting": ["reason": "balance"]]],
                                             artifacts: [ControlArtifact(name: "a.txt", text: "words")], partial: true,
                                             stopped: ControlError(code, "Job j-1: 1 of 2 files done, 1 waiting.", next: next)))
            }
        }
        let transcribe = ["transcribe", "a.mp3", "b.mp3", "--output-dir", "out"]

        var (code, recorder) = run(transcribe + ["--json"], .setupRequired)
        XCTAssertEqual(code, .setupRequired)
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("a.txt"), encoding: .utf8), "words")
        XCTAssertNil(recorder.json?["data"], "One envelope holds data or an error, never both")
        var error = recorder.json?["error"], details = error?["details"]
        XCTAssertEqual(error?["code"], "setup_required")
        XCTAssertEqual(details?["files"]?[0]?["path"]?.stringValue?.hasSuffix("out/a.txt"), true)
        XCTAssertEqual(details?["job"]?["waiting"]?["reason"], "balance")
        XCTAssertEqual(details?["next"], .string(resume))
        // This command wrote the file, so collecting everything may replace it.
        XCTAssertEqual(error?["message"]?.stringValue?.contains("1 of 2 files done, 1 waiting."), true)
        XCTAssertEqual(error?["message"]?.stringValue?.hasSuffix("glyvox jobs wait j-1 --output-dir out --overwrite"), true)

        // Without a step for the person, the next one is to wait again.
        try FileManager.default.removeItem(at: out)
        (code, recorder) = run(transcribe, .busy, next: nil)
        XCTAssertEqual(code.rawValue, 6)
        XCTAssertTrue(recorder.text.hasSuffix("out/a.txt\n"), "A person sees the written files too")
        XCTAssertTrue(recorder.errorText.contains("glyvox jobs wait j-1 --output-dir out --overwrite"), recorder.errorText)

        // Someone else's file is neither replaced nor put at risk by the advice.
        try FileManager.default.removeItem(at: out)
        (code, recorder) = run(transcribe + ["--json"], .setupRequired, mine: true)
        XCTAssertEqual(code, .setupRequired)
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("a.txt"), encoding: .utf8), "mine")
        error = recorder.json?["error"]; details = error?["details"]
        XCTAssertEqual(details?["files"], [])
        XCTAssertEqual(details?["unwritten"]?[0]?["code"], "invalid_argument")
        XCTAssertEqual(error?["message"]?.stringValue?.hasSuffix("glyvox jobs wait j-1 --output-dir out"), true)

        // Without a folder the texts go where they always do.
        (code, recorder) = run(["jobs", "wait", "j-1"], .setupRequired)
        XCTAssertEqual(code, .setupRequired)
        XCTAssertTrue(recorder.text.contains("words"), recorder.text)
        XCTAssertFalse(recorder.text.contains("waiting"), "The reason is no result")
        (_, recorder) = run(["jobs", "wait", "j-1", "--json"], .setupRequired)
        XCTAssertEqual(recorder.json?["error"]?["details"]?["files"], [["name": "a.txt", "text": "words"]])
    }

    /// Older tools and apps leave the field out.
    func testAStoppedResultTravels() throws {
        var result = ControlResult(["job": ["id": "j-1"]], partial: true, stopped: ControlError(.busy, "Waits", next: "glyvox jobs resume j-1"))
        XCTAssertEqual(try ControlLine.decode(ControlResult.self, from: ControlLine.encode(result)), result)
        result.stopped = nil
        let line = try ControlLine.encode(result)
        XCTAssertFalse(String(decoding: line, as: UTF8.self).contains("stopped"))
        XCTAssertNil(try ControlLine.decode(ControlResult.self, from: line).stopped)
    }

    func testHumanOutput() {
        XCTAssertEqual(HumanOutput.text(["profiles": [["name": "Clean", "id": "1", "active": true], ["name": "清理", "id": "2", "active": false]]]),
                       "id  name   active\n1   Clean  yes\n2   清理   no")
        XCTAssertEqual(HumanOutput.text(["isReady": true, "items": []]), "is ready: yes\n\nitems: none")
        XCTAssertEqual(["speechModel", "baseURL", "bundleID", "URLCount"].map(HumanOutput.label), ["speech model", "base URL", "bundle ID", "URL count"])
        // One size column: what is on disk, or what a download would take.
        XCTAssertEqual(HumanOutput.text(["models": [["id": "a", "downloadSize": "1.6 GB", "sizeBytes": 528_000_000],
                                                    ["id": "b", "downloadSize": "240 MB", "sizeBytes": .null]]]),
                       "id  size\na   528 MB\nb   240 MB")
    }
}

final class TargetTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws { folder = try temporaryFolder() }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func app() throws -> AppLocation {
        let contents = folder.appendingPathComponent("Test.app/Contents")
        for part in ["Helpers", "MacOS"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent(part), withIntermediateDirectories: true)
        }
        let info: NSDictionary = ["CFBundleIdentifier": "com.ixchen.glyvox.test", "CFBundleExecutable": "Test",
                                  "CFBundleShortVersionString": "9.9.9", "CFBundleVersion": "7"]
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        let tool = contents.appendingPathComponent("Helpers/glyvox")
        try Data().write(to: tool)
        let link = folder.appendingPathComponent("glyvox")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
        return try AppLocation(tool: link)
    }

    func testTheToolFindsItsOwnAppThroughALink() throws {
        let location = try app()
        XCTAssertEqual(location.version, "9.9.9")
        XCTAssertEqual(location.bundle.lastPathComponent, "Test.app")
        XCTAssertThrowsError(try AppLocation(tool: folder.appendingPathComponent("loose"))) {
            XCTAssertEqual(($0 as? ControlError)?.code, .appUnavailable)
        }
    }

    /// `open` would make macOS ask the person at the Mac for access to the other disk.
    func testADebugBuildOnAnotherDiskIsNeverStarted() throws {
        XCTAssertTrue(ControlTarget.isOnStartupDisk(FileManager.default.temporaryDirectory))
        // The device files are a volume of their own on every Mac.
        XCTAssertFalse(ControlTarget.isOnStartupDisk(URL(fileURLWithPath: "/dev")))
        XCTAssertFalse(ControlTarget.isOnStartupDisk(folder.appendingPathComponent("missing")))
        var location = try app()
        location.bundle = URL(fileURLWithPath: "/dev")
        XCTAssertThrowsError(try ControlTarget(app: location, environment: [:]).launch()) {
            XCTAssertEqual(($0 as? ControlError)?.code, .appUnavailable)
            XCTAssertEqual(($0 as? ControlError)?.message.contains("startup disk"), true)
        }
    }

    func testTheAppStartsOnlyWithTheSwitchOnAndOnce() throws {
        let data = folder.appendingPathComponent("data")
        let target = ControlTarget(app: try app(), environment: ["GLYVOX_CONTROL_DATA_DIRECTORY": data.path])
        XCTAssertEqual(target.dataDirectory.path, data.path)
        XCTAssertEqual(target.preferences, data.standardizedFileURL.path + "/preferences")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: target.preferences))
        defer { defaults.removePersistentDomain(forName: target.preferences) }
        XCTAssertFalse(target.isEnabled)
        XCTAssertThrowsError(try target.connect(timeout: 0.1, launch: { _ throws(ControlError) in XCTFail("started with the switch off") },
                                                isRunning: { _ in false })) {
            XCTAssertEqual(($0 as? ControlError)?.code, .cliDisabled)
        }
        // Off, unreadable and not stored as the app stores it all mean off.
        for value: Any in [try JSONEncoder().encode(false), Data("nonsense".utf8), true] {
            defaults.set(value, forKey: ControlTarget.enabledKey)
            XCTAssertFalse(target.isEnabled)
        }
        defaults.set(try JSONEncoder().encode(true), forKey: ControlTarget.enabledKey)
        XCTAssertTrue(target.isEnabled)

        try target.paths.prepare()
        let listener = Mutex<ControlListener?>(nil)
        let path = target.paths.socket.path
        _ = try target.connect(timeout: 10, launch: { _ throws(ControlError) in
            listener.withLock { $0 = try? ControlListener(path: path) { _ in } }
        }, isRunning: { _ in false })
        // A sandboxed shell may not connect: say so at once, and start nothing.
        XCTAssertEqual(chmod(path, 0), 0)
        XCTAssertThrowsError(try target.connect(timeout: 10, launch: { _ throws(ControlError) in XCTFail("started without access") },
                                                isRunning: { _ in false })) {
            XCTAssertEqual(($0 as? ControlError)?.code, .appUnavailable)
            XCTAssertTrue(($0 as? ControlError)?.message.contains("not allowed to connect") == true)
        }
        listener.withLock { $0?.stop() }
        // Already running but not answering: wait, never start a second copy.
        XCTAssertThrowsError(try target.connect(timeout: 0.1, launch: { _ throws(ControlError) in XCTFail("started twice") },
                                                isRunning: { _ in true })) {
            XCTAssertEqual(($0 as? ControlError)?.code, .appUnavailable)
        }
        XCTAssertFalse(target.isAppRunning)
    }
}
