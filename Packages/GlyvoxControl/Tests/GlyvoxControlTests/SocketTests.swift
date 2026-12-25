import Foundation
import Synchronization
import XCTest
@testable import GlyvoxControl

/// A short folder: a socket path holds 103 bytes, and `TMPDIR` alone uses about half.
func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gc-" + UUID().uuidString.prefix(8))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.resolvingSymlinksInPath()
}

final class SocketTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws { folder = try temporaryFolder() }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    func testFramingKeepsLinesApartAndRefusesLongOnes() throws {
        let (near, far) = try ControlConnection.pair()
        try near.send(Data("one\ntwo\nthr".utf8))
        XCTAssertEqual(try far.readLine(maximumBytes: 10), Data("one".utf8))
        XCTAssertEqual(try far.readLine(maximumBytes: 10), Data("two".utf8))
        try near.send(Data("ee\n".utf8))
        XCTAssertEqual(try far.readLine(maximumBytes: 10), Data("three".utf8))
        try near.send(Data(repeating: 65, count: 50))
        XCTAssertThrowsError(try far.readLine(maximumBytes: 10)) { XCTAssertEqual($0 as? SocketError, .lineTooLong) }
        near.finish()
        let (silent, waiting) = try ControlConnection.pair()
        waiting.setReadTimeout(0.05)
        XCTAssertThrowsError(try waiting.readLine(maximumBytes: 10)) { XCTAssertEqual($0 as? SocketError, .timedOut) }
        silent.finish()
        XCTAssertNil(try waiting.readLine(maximumBytes: 10))
    }

    func testListenerIsPrivateReplacesAStaleSocketAndCleansUp() throws {
        let paths = ControlPaths(dataDirectory: folder)
        try FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        try paths.prepare()
        XCTAssertEqual(try mode(paths.directory), 0o700)
        XCTAssertEqual(try mode(paths.staging), 0o700)

        let first = try ControlListener(path: paths.socket.path) { _ in }
        XCTAssertEqual(try mode(paths.socket), 0o600)
        // A copy that crashed leaves its socket; the next one takes its place.
        let second = try ControlListener(path: paths.socket.path) { connection in
            try? connection.send(Data("hello\n".utf8))
        }
        first.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.socket.path), "the old copy removed the new socket")
        let connection = try ControlConnection.connect(to: paths.socket.path)
        XCTAssertEqual(try connection.readLine(maximumBytes: 10), Data("hello".utf8))
        second.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.socket.path))
        XCTAssertThrowsError(try ControlConnection.connect(to: paths.socket.path))
    }

    func testListenerRefusesToReplaceAnotherKindOfFileOrALongPath() throws {
        let file = folder.appendingPathComponent("control.sock")
        try Data("mine".utf8).write(to: file)
        XCTAssertThrowsError(try ControlListener(path: file.path) { _ in })
        XCTAssertEqual(try Data(contentsOf: file), Data("mine".utf8))
        XCTAssertThrowsError(try ControlListener(path: "/tmp/" + String(repeating: "a", count: 120)) { _ in }) {
            XCTAssertEqual($0 as? SocketError, .pathTooLong)
        }
    }

    /// A long data folder, such as a long home folder name, still gets a socket.
    func testALongDataFolderUsesTheUsersTemporaryFolder() throws {
        let short = ControlPaths(dataDirectory: URL(fileURLWithPath: "/tmp/data"))
        XCTAssertEqual(short.socket.path, "/tmp/data/Control/control.sock")
        let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "long", count: 40))
        let socket = ControlPaths(dataDirectory: long).socket
        XCTAssertEqual(socket, ControlPaths(dataDirectory: long).socket)
        XCTAssertNotEqual(socket, ControlPaths(dataDirectory: long.appendingPathComponent("b")).socket)
        XCTAssertLessThan(socket.path.utf8.count, 104)
        var info = stat()
        XCTAssertEqual(stat(socket.deletingLastPathComponent().path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o077, 0)
        XCTAssertEqual(info.st_uid, geteuid())
    }

    func testClientReadsEventsResultsAndErrorsAndSendsCancel() throws {
        let (near, far) = try ControlConnection.pair()
        let received = Mutex<[ControlRequest]>([])
        let done = expectation(description: "server")
        DispatchQueue.global().async {
            do {
                for _ in 0..<2 {
                    guard let line = try far.readLine(maximumBytes: 1 << 20) else { return }
                    let request = try ControlLine.decode(ControlRequest.self, from: line)
                    received.withLock { $0.append(request) }
                    guard !request.cancel else {
                        try far.send(ControlLine.encode(ControlReplyLine(id: request.id, reply: .failure(ControlError(.cancelled, "Stopped.")))))
                        continue
                    }
                    try far.send(ControlLine.encode(ControlReplyLine(id: "someone else", reply: .result(ControlResult()))))
                    try far.send(ControlLine.encode(ControlReplyLine(id: request.id, reply: .event(.progress("Half", fraction: 0.5)))))
                }
            } catch { XCTFail("\(error)") }
            done.fulfill()
        }
        let client = ControlClient(connection: near)
        var events: [ControlEvent] = []
        XCTAssertThrowsError(try client.perform(command: "status", args: [:], version: "1") { event in
            events.append(event)
            client.cancel()
        }) { XCTAssertEqual(($0 as? ControlError)?.code, .cancelled) }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(events.map(\.fraction), [0.5])
        XCTAssertEqual(received.withLock { $0.map(\.cancel) }, [false, true])
        far.finish()
        XCTAssertThrowsError(try client.perform(command: "status", args: [:], version: "1") { _ in }) {
            XCTAssertEqual(($0 as? ControlError)?.code, .appUnavailable)
        }
        // An end that stopped listening still takes the request, so nobody knows. Once the tool's own end
        // is closed, nothing can leave.
        let (closed, other) = try ControlConnection.pair()
        closed.finish()
        defer { other.finish() }
        XCTAssertThrowsError(try ControlClient(connection: closed).perform(command: "status", args: [:], version: "1") { _ in }) {
            XCTAssertEqual(($0 as? ControlError)?.code, .appUnavailable)
            XCTAssertNil(($0 as? ControlError)?.details["mayHaveRun"], "The request never left")
        }
    }

    /// Only a request that arrived can have done something (AD-359).
    func testALostConnectionSaysWhetherTheCommandMayHaveRun() throws {
        // `hangsUp` ends the connection, as a crash does; otherwise the reply makes no sense.
        for (hangsUp, code) in [(true, ControlErrorCode.appUnavailable), (false, .versionMismatch)] {
            let (near, far) = try ControlConnection.pair()
            DispatchQueue.global().async {
                _ = try? far.readLine(maximumBytes: 1 << 20)
                if !hangsUp { try? far.send(Data("nonsense\n".utf8)) }
                far.finish()
            }
            XCTAssertThrowsError(try ControlClient(connection: near).perform(command: "status", args: [:], version: "1") { _ in }) {
                XCTAssertEqual(($0 as? ControlError)?.code, code)
                XCTAssertEqual(($0 as? ControlError)?.details["mayHaveRun"], true)
            }
        }
        // Turned away before the request was read: the reason arrives, and nothing ran.
        let (near, far) = try ControlConnection.pair()
        try far.send(ControlLine.encode(ControlReplyLine(id: "", reply: .failure(ControlError(.busy, "Too many commands.")))))
        far.finish()
        XCTAssertThrowsError(try ControlClient(connection: near).perform(command: "status", args: [:], version: "1") { _ in }) {
            XCTAssertEqual(($0 as? ControlError)?.code, .busy)
            XCTAssertNil(($0 as? ControlError)?.details["mayHaveRun"])
        }
    }

    func testRepliesSurviveTheWire() throws {
        let error = ControlError(.ambiguous, "Two match.", next: "glyvox profiles list", details: ["candidates": ["a", "b"]])
        let result = ControlResult(["n": 1, "d": 0.5, "none": .null], text: "x",
                                   artifacts: [ControlArtifact(name: "a.txt", text: "é\n")], partial: true)
        for reply in [ControlReply.failure(error), .result(result), .event(.progress("Working", fraction: 0.25))] {
            let line = try ControlLine.encode(ControlReplyLine(id: "1", reply: reply))
            XCTAssertEqual(line.filter { $0 == 0x0A }.count, 1)
            XCTAssertEqual(try ControlLine.decode(ControlReplyLine.self, from: line), ControlReplyLine(id: "1", reply: reply))
        }
        // A newer app may add a code; an older tool still fails cleanly.
        let future = Data(#"{"code":"brand_new","message":"m","details":{}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ControlError.self, from: future).code, .internal)
    }
}
