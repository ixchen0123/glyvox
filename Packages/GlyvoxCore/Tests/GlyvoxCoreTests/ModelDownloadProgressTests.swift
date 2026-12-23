import Foundation
import Network
import CryptoKit
import XCTest
@testable import GlyvoxCore

final class ModelDownloadProgressTests: XCTestCase {
    /// Bytes arrive before a file completes, unknown lengths report bytes without a percentage,
    /// the aggregate includes tokenizer and cached bytes, and failed or wrong-size downloads
    /// never install.
    func testTransferReportsLiveBytesAggregatesFilesAndRejectsFailedDownloads() async throws {
        do { // ReportsBytesBeforeFileCompletes, also without a declared length
            for path in ["weights", "unknown"] {
                let server = try await SlowModelServer.start()
                defer { server.stop() }
                let root = try scratch()
                defer { try? FileManager.default.removeItem(at: root) }
                let updates = DownloadUpdates(), file = weights(server.url(path), at: root)
                try await ModelDownloadTransfer.install([file], context: loopback(root)) { updates.append($0) }
                let partial = updates.values.filter { ($0.fraction ?? 0) > 0 && ($0.fraction ?? 1) < 1 }
                XCTAssertGreaterThan(partial.count, 2, "Progress must arrive during a single large file, not only at completion")
                XCTAssertEqual(partial.first?.totalBytes, Int64(SlowModelServer.size))
                XCTAssertEqual(updates.values.compactMap(\.receivedBytes), updates.values.compactMap(\.receivedBytes).sorted())
                XCTAssertEqual(try Data(contentsOf: file.destination), SlowModelServer.body)
            }
        }

        do { // ContinuesOverARealConnectionThatDropped, through a redirect
            let server = try await SlowModelServer.start()
            defer { server.stop() }
            let root = try scratch()
            defer { try? FileManager.default.removeItem(at: root) }
            let updates = DownloadUpdates(), file = weights(server.url("moved"), at: root)
            try await ModelDownloadTransfer.install([file], context: loopback(root)) { updates.append($0) }
            XCTAssertEqual(try Data(contentsOf: file.destination), SlowModelServer.body)
            XCTAssertEqual(server.ranges.value, ["", "", "bytes=\(SlowModelServer.size / 2)-", "bytes=\(SlowModelServer.size / 2)-"])
            XCTAssertFalse(updates.values.contains { $0.phase == .restarting })
        }

        do { // AggregateIncludesTokenizerAndCachedBytes
            let server = try await SlowModelServer.start()
            defer { server.stop() }
            let root = try scratch()
            defer { try? FileManager.default.removeItem(at: root) }
            let cached = root.appendingPathComponent("cached")
            try Data(repeating: 3, count: 32).write(to: cached)
            let updates = DownloadUpdates()
            try await ModelDownloadTransfer.install([
                .init(url: server.url("missing"), destination: cached, size: 32, sha256: Data(repeating: 3, count: 32).testDigest),
                weights(server.url("weights"), at: root),
                weights(server.url("tokenizer"), at: root)
            ], context: loopback(root)) { updates.append($0) }
            let values = updates.values
            XCTAssertTrue(values.filter { $0.currentFile == "weights" }.allSatisfy { ($0.fraction ?? 1) < 1 })
            XCTAssertTrue(values.filter { $0.currentFile == "tokenizer" }.contains { ($0.fraction ?? 1) < 1 })
            XCTAssertEqual(values.last?.fraction, 1)
            XCTAssertEqual(values.last?.receivedBytes, Int64(32 + 2 * SlowModelServer.size))
            let fractions = values.compactMap(\.fraction)
            XCTAssertEqual(fractions, fractions.sorted())
        }

        do { // FailedAndWrongSizeDownloadsNeverInstall
            let server = try await SlowModelServer.start()
            defer { server.stop() }
            let root = try scratch()
            defer { try? FileManager.default.removeItem(at: root) }
            for (path, size) in [("missing", SlowModelServer.size), ("weights", 7)] {
                let destination = root.appendingPathComponent(path)
                do {
                    try await ModelDownloadTransfer.install([
                        .init(url: server.url(path), destination: destination, size: Int64(size), sha256: SlowModelServer.body.testDigest)
                    ], context: loopback(root)) { _ in }
                    XCTFail("Must reject HTTP errors and incomplete manifest sizes")
                } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path)) }
            }
        }
    }

    func testDigestVerificationGatesCacheReuseAndReplacement() async throws {
        do { // SameSizeCorruptCacheIsReplacedOnlyAfterDigestVerification
            let root = try scratch()
            defer { try? FileManager.default.removeItem(at: root) }
            let destination = root.appendingPathComponent("model.gguf")
            let valid = Data("valid-model".utf8)
            try Data(repeating: 0, count: valid.count).write(to: destination)
            let digest = SHA256.hash(data: valid).map { String(format: "%02x", $0) }.joined()
            let file = ModelDownloadTransfer.File(url: URL(string: "https://example.invalid/model")!,
                                                 destination: destination, size: Int64(valid.count), sha256: digest)
            let partials = root.appendingPathComponent("partials"), source = FakeDownloadSource([.whole(valid)])
            try await ModelDownloadTransfer.install([file], context: source.context(in: partials)) { _ in }
            XCTAssertEqual(try Data(contentsOf: destination), valid)
            try await ModelDownloadTransfer.install([file], context: source.context(in: partials)) { _ in }
            XCTAssertEqual(source.requests.count, 1, "A verified cache must not download again")
        }

        do { // WrongDigestNeverReplacesExistingFiles
            let root = try scratch()
            defer { try? FileManager.default.removeItem(at: root) }
            let destination = root.appendingPathComponent("model.gguf")
            let original = Data("old".utf8)
            try original.write(to: destination)
            let file = ModelDownloadTransfer.File(url: URL(string: "https://example.invalid/model")!,
                                                 destination: destination, size: 3, sha256: String(repeating: "0", count: 64))
            let partials = root.appendingPathComponent("partials")
            do {
                try await ModelDownloadTransfer.install([file], context: FakeDownloadSource([.whole(Data("bad".utf8))]).context(in: partials)) { _ in }
                XCTFail("Must reject a same-size response with a wrong digest")
            } catch ModelDownloader.DownloadError.checksumMismatch {}
            XCTAssertEqual(try Data(contentsOf: destination), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: partials.path), [])
        }
    }

    @MainActor
    func testStorePublishesLiveBytesAndCancellationCannotInstall() async throws {
        let server = try await SlowModelServer.start()
        defer { server.stop() }
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = weights(server.url("weights"), at: root), destination = file.destination, context = loopback(root)
        let store = ModelDownloadStore(download: { _, progress in
            try await ModelDownloadTransfer.install([file], context: context, progress: progress)
        }, installed: { _ in FileManager.default.fileExists(atPath: destination.path) })
        let config = ASRConfig(kind: .whisperKit)
        var completed = false
        store.start(config) { completed = true }
        for _ in 0..<200 {
            if (store.jobs[config.engineID]?.progress?.receivedBytes ?? 0) > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let live = try XCTUnwrap(store.jobs[config.engineID]?.progress)
        XCTAssertGreaterThan(live.receivedBytes ?? 0, 0)
        XCTAssertLessThan(live.fraction ?? 1, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        store.cancel(config)
        for _ in 0..<200 {
            if !store.isBusy { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(store.isBusy)
        XCTAssertFalse(completed)
        XCTAssertNil(store.jobs[config.engineID]?.progress)
        XCTAssertTrue(store.jobs[config.engineID]?.error?.contains("cancelled") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testProgressLabelsForUnknownStagesStartupTinyAndNearCompleteTransfers() {
        XCTAssertEqual(ModelDownloader.Progress(fraction: nil, currentFile: "Unpacking…").detail, "")
        XCTAssertTrue(ModelDownloader.Progress(fraction: 0.99999, currentFile: "weights").detail.hasPrefix("99.9%"))
        XCTAssertTrue(ModelDownloader.Progress(fraction: 0.001, currentFile: "weights").detail.hasPrefix("0.1%"))
        XCTAssertNil(ModelDownloader.Progress(fraction: .nan, currentFile: "weights").fraction)

        XCTAssertEqual(ModelDownloader.Progress(fraction: 0, currentFile: "Connecting…",
                                               receivedBytes: 0, totalBytes: 1_000_000_000).detail, "")
        let tiny = ModelDownloader.Progress(fraction: 0.0000005, currentFile: "config.json",
                                             receivedBytes: 500, totalBytes: 1_000_000_000)
        XCTAssertTrue(tiny.detail.hasPrefix("<0.1%"))
        XCTAssertTrue(tiny.detail.contains("500"), "Received bytes remain visible before 0.1%")
        XCTAssertEqual(ModelDownloader.Progress(fraction: 0.000999, currentFile: "weights").detail, "<0.1%")
        XCTAssertEqual(ModelDownloader.Progress(fraction: 0.001, currentFile: "weights").detail, "0.1%")
        XCTAssertEqual(ModelDownloader.Progress(fraction: 1, currentFile: "weights").detail, "100.0%")
    }

    private func weights(_ url: URL, at root: URL) -> ModelDownloadTransfer.File {
        .init(url: url, destination: root.appendingPathComponent(url.lastPathComponent),
              size: Int64(SlowModelServer.size), sha256: SlowModelServer.body.testDigest)
    }

    /// Real requests, but no pauses between them.
    private func loopback(_ root: URL) -> ModelDownloadTransfer.Context {
        .init(partials: root.appendingPathComponent("partials"), retryDelays: [0], sleep: { try await Task.sleep(for: .seconds($0)) })
    }

    private func scratch() throws -> URL {
        let root = TestScratch.directory.appendingPathComponent("glyvox-transfer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

private final class DownloadUpdates: Sendable {
    private let items = Locked<[ModelDownloader.Progress]>([])
    func append(_ item: ModelDownloader.Progress) { items.withLock { $0.append(item) } }
    var values: [ModelDownloader.Progress] { items.value }
}

/// Real loopback HTTP, deliberately sending a file over several delegate callback intervals.
/// Does not use URLProtocol, whose synthetic responses can bypass URLSession's disk writer.
/// Unchecked: `connections` and `started` are touched only on `queue`, the
/// NWListener/NWConnection callback queue; NWListener itself is not Sendable.
private final class SlowModelServer: @unchecked Sendable {
    static let size = 1_048_576
    static let body = Data(repeating: 42, count: size)
    /// The Range of each request for the file that moved, empty for a whole one.
    let ranges = Locked<[String]>([])
    private let listener: NWListener
    private let queue = DispatchQueue(label: "glyvox.test.download-server")
    private var connections: [NWConnection] = []
    private var started = false
    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    static func start() async throws -> SlowModelServer {
        let server = try SlowModelServer()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            server.listener.stateUpdateHandler = { state in
                guard !server.started else { return }
                if case .ready = state { server.started = true; continuation.resume() }
                if case .failed(let error) = state { server.started = true; continuation.resume(throwing: error) }
            }
            server.listener.newConnectionHandler = { connection in
                server.connections.append(connection)
                connection.start(queue: server.queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    let request = String(decoding: data ?? Data(), as: UTF8.self)
                    if request.contains("/missing") {
                        connection.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                                        completion: .contentProcessed { _ in connection.cancel() })
                        return
                    }
                    let range = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("range: ") }.map { String($0.dropFirst(7)) } ?? ""
                    if request.contains("/moved") {
                        server.ranges.withLock { $0.append(range) }
                        connection.send(content: Data("HTTP/1.1 302 Found\r\nLocation: /dropping\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                                        completion: .contentProcessed { _ in connection.cancel() })
                        return
                    }
                    if request.contains("/dropping") {
                        // Half the file, then the connection ends; the rest when asked for it.
                        server.ranges.withLock { $0.append(range) }
                        let half = size / 2
                        let headers = range == "bytes=\(half)-"
                            ? "HTTP/1.1 206 Partial Content\r\nContent-Length: \(half)\r\nContent-Range: bytes \(half)-\(size - 1)/\(size)\r\n"
                            : "HTTP/1.1 200 OK\r\nContent-Length: \(size)\r\n"
                        connection.send(content: Data((headers + "Connection: close\r\n\r\n").utf8), completion: .contentProcessed { error in
                            if error == nil { server.sendChunk(connection, remaining: 4) }
                        })
                        return
                    }
                    let length = request.contains("/unknown") ? "" : "Content-Length: \(size)\r\n"
                    let headers = "HTTP/1.1 200 OK\r\n\(length)Connection: close\r\nContent-Type: application/octet-stream\r\n\r\n"
                    connection.send(content: Data(headers.utf8), completion: .contentProcessed { error in
                        if error == nil { server.sendChunk(connection, remaining: 8) }
                    })
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }
    private func sendChunk(_ connection: NWConnection, remaining: Int) {
        guard remaining > 0 else { connection.cancel(); return }
        queue.asyncAfter(deadline: .now() + 0.15) {
            connection.send(content: Data(repeating: 42, count: Self.size / 8), completion: .contentProcessed { error in
                if error == nil { self.sendChunk(connection, remaining: remaining - 1) }
            })
        }
    }
    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/\(path)")! }
    func stop() {
        queue.async { self.listener.cancel(); self.connections.forEach { $0.cancel() }; self.connections.removeAll() }
    }
}
