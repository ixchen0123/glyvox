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

    /// Runs the tool against a scripted app.
    private func run(_ words: [String], input: String? = nil, secret: String = "", terminal: Bool = false, recorder: Recorder = Recorder(),
                     reply: @escaping @Sendable (ControlRequest) -> ControlReply = { _ in .result(ControlResult()) })
        -> (ControlExitCode, Recorder) {
        let environment = CommandEnvironment(
            currentDirectory: folder, version: "1.0",
            writeOutput: { data in recorder.output.withLock { $0 += data } },
            writeError: { data in recorder.error.withLock { $0 += data } },
            readInput: { Data((input ?? "").utf8) }, readSecret: { secret },
            inputIsTerminal: input == nil, errorIsTerminal: terminal,
            connect: { () throws(ControlError) in
                recorder.connections.withLock { $0 += 1 }
                guard let (near, far) = try? ControlConnection.pair() else { throw ControlError(.internal, "pair") }
                DispatchQueue.global().async {
                    while let line = try? far.readLine(maximumBytes: 1 << 20),
                          let request = try? ControlLine.decode(ControlRequest.self, from: line) {
                        recorder.requests.withLock { $0.append(request) }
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
