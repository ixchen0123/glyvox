import Foundation
import Network
import XCTest
@testable import GlyvoxCore

final class ProviderTransportTests: XCTestCase {
    /// Origin comparison normalizes case and default ports; relative same-origin 307/308
    /// keep a harmless POST; cross host, port and scheme redirects never reach the destination.
    func testRedirectsStayOnTheNormalizedOrigin() async throws {
        for (source, destination) in [
            ("HTTP://EXAMPLE.TEST/a", "http://example.test:80/b"),
            ("https://example.test:443/a", "https://EXAMPLE.TEST/b"),
            ("https://[::1]:8443/a", "https://[::1]:8443/b"),
        ] {
            XCTAssertTrue(ProviderTransport.allowsRedirect(from: URL(string: source), to: URL(string: destination)))
        }
        for destination in ["https://other.test/b", "https://example.test:444/b", "http://example.test/b",
                            "file:///tmp/example", "/relative-without-base"] {
            XCTAssertFalse(ProviderTransport.allowsRedirect(from: URL(string: "https://example.test/a"),
                                                            to: URL(string: destination)), destination)
        }
        XCTAssertFalse(ProviderTransport.allowsRedirect(from: nil, to: URL(string: "https://example.test")))

        let server = try await TransportServer.start(routes: [
            "/307": .init(status: 307, location: "/destination"),
            "/308": .init(status: 308, location: "/destination"),
        ])
        defer { server.stop() }
        let sameOrigin = ProviderTransport.makeSession()
        defer { sameOrigin.invalidateAndCancel() }
        for path in ["307", "308"] {
            let (_, response) = try await sameOrigin.data(for: markerRequest(server.url(path)))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        let destinations = server.requests.filter { $0.path == "/destination" }
        XCTAssertEqual(destinations.count, 2)
        for request in destinations {
            XCTAssertEqual(request.method, "POST")
            XCTAssertTrue(request.headers.lowercased().contains("x-glyvox-audit: harmless-marker"))
            XCTAssertEqual(request.body, Data("harmless synthetic content".utf8))
        }

        let destination = try await TransportServer.start()
        defer { destination.stop() }
        let portURL = destination.url("destination")
        let locations = [portURL.absoluteString, "http://localhost:{port}/destination", "https://127.0.0.1:{port}/destination"]
        let routes = locations.enumerated().reduce(into: [String: TransportServer.Response]()) { result, pair in
            for status in [307, 308] { result["/\(pair.offset)-\(status)"] = .init(status: status, location: pair.element) }
        }
        let origin = try await TransportServer.start(routes: routes)
        defer { origin.stop() }
        let session = ProviderTransport.makeSession()
        defer { session.invalidateAndCancel() }
        for path in routes.keys.sorted() {
            let (_, response) = try await session.data(for: markerRequest(origin.url(String(path.dropFirst()))))
            XCTAssertTrue([307, 308].contains((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        XCTAssertEqual(destination.connectionCount, 0)
        XCTAssertTrue(destination.requests.isEmpty)
        XCTAssertEqual(origin.connectionCount, routes.count, "Host/scheme redirects must not open another connection")
        XCTAssertEqual(origin.requests.count, routes.count)
    }

    /// No cache, cookie or credential state is retained; cancellation and the wall-clock deadline stay bounded.
    func testSessionRetainsNoStateAndStaysBounded() async throws {
        let server = try await TransportServer.start(routes: ["/cache": .init(status: 200,
            headers: "Cache-Control: public, max-age=600\r\nSet-Cookie: audit=ordinary; Path=/\r\n")])
        defer { server.stop() }
        let session = ProviderTransport.makeSession()
        defer { session.invalidateAndCancel() }
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertNil(session.configuration.urlCredentialStorage)
        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        for _ in 0..<2 { _ = try await session.data(from: server.url("cache")) }
        XCTAssertEqual(server.requests.count, 2, "A cacheable response must still make another request")
        XCTAssertTrue(server.requests.allSatisfy { !$0.headers.lowercased().contains("\r\ncookie:") })

        let waiting = try await TransportServer.start(routes: ["/wait": .init(status: 200, withholdResponse: true)])
        defer { waiting.stop() }
        let bounded = ProviderTransport.makeSession()
        defer { bounded.invalidateAndCancel() }
        let task = Task { try await bounded.data(from: waiting.url("wait")) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled transport must throw") }
        catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled) }
        var request = URLRequest(url: waiting.url("wait"))
        request.timeoutInterval = 0.1
        let started = Date()
        do {
            _ = try await HTTPDeadline.data(for: request, session: bounded,
                                            timeoutError: FixtureError.deadline, invalidResponse: FixtureError.invalid)
            XCTFail("Withheld response must time out")
        } catch { XCTAssertEqual(error as? FixtureError, .deadline) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    /// AD-415: only a timeout after the whole recording was sent says that it may be charged, and
    /// watching the upload leaves the redirect rule in force.
    func testATimeoutSaysWhetherTheRecordingWasUploaded() async throws {
        struct Reply: Decodable {}
        let destination = try await TransportServer.start()
        defer { destination.stop() }
        let server = try await TransportServer.start(routes: [
            "/wait": .init(status: 200, withholdResponse: true),
            "/away": .init(status: 307, location: destination.url("destination").absoluteString),
        ])
        defer { server.stop() }
        let session = ProviderTransport.makeSession()
        defer { session.invalidateAndCancel() }
        let http = TranscriptionHTTP(session: session)
        var recording = markerRequest(server.url("wait"))
        recording.timeoutInterval = 1
        do { _ = try await http.upload(Reply.self, recording); XCTFail("Must time out") }
        catch TranscriberError.timedOutAfterUpload {} catch { XCTFail("\(error)") }
        XCTAssertEqual(server.requests.map(\.body), [recording.httpBody], "Sent once")

        var nothing = URLRequest(url: server.url("wait"))
        nothing.timeoutInterval = 0.1
        do { _ = try await http.upload(Reply.self, nothing); XCTFail("Must time out") }
        catch TranscriberError.timedOut {} catch { XCTFail("\(error)") }

        do { _ = try await http.upload(Reply.self, markerRequest(server.url("away"))); XCTFail("Must be refused") }
        catch TranscriberError.http(let status, _) { XCTAssertEqual(status, 307) } catch { XCTFail("\(error)") }
        XCTAssertEqual(destination.connectionCount, 0)
    }

    /// AD-423: a dictation waits for a section only once all of its audio was sent, and nothing more is
    /// sent meanwhile.
    func testASectionIsHeldOnlyOnceItsAudioWasSent() async throws {
        struct Reply: Decodable {}
        let server = try await TransportServer.start(routes: ["/wait": .init(status: 200, withholdResponse: true)])
        defer { server.stop() }
        let session = ProviderTransport.makeSession()
        defer { session.invalidateAndCancel() }
        let http = TranscriptionHTTP(session: session), recording = markerRequest(server.url("wait"))
        let uploads = SpeechUploads(), told = Locked(0)
        uploads.whenHeld { told.withLock { $0 += 1 } }
        XCTAssertFalse(uploads.hold(), "Nothing was sent")
        let waiting = Task { try await SpeechUploads.$current.withValue(uploads) { try await http.upload(Reply.self, recording) } }
        defer { waiting.cancel() }
        let deadline = Date().addingTimeInterval(20)
        while !uploads.hold(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(uploads.hold(), "The server has all of it and has not answered")
        XCTAssertEqual(told.value, 1)
        uploads.whenHeld { told.withLock { $0 += 1 } }
        XCTAssertEqual(told.value, 2, "Also when it is held already")

        XCTAssertFalse(uploads.hasRefused)
        do {
            _ = try await SpeechUploads.$current.withValue(uploads) { try await http.upload(Reply.self, recording) }
            XCTFail("Nothing more is sent")
        } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertTrue(uploads.hasRefused)
        waiting.cancel()
        _ = await waiting.result
        XCTAssertEqual(server.requests.count, 1)

        // One request of several still on its way.
        let parts = SpeechUploads(), first = try parts.begin(), second = try parts.begin()
        parts.sent(first)
        XCTAssertFalse(parts.hold())
        parts.sent(second)
        XCTAssertTrue(parts.hold())
        // A request that ends before all of it was sent holds nothing.
        let lost = SpeechUploads()
        lost.ended(try lost.begin())
        XCTAssertFalse(lost.hold())
    }

    /// AD-431: only a request that never left completely, or that was refused because of the key, the
    /// balance or the rate limit, certainly cost nothing.
    func testOnlyAClearRefusalOrAnUnfinishedUploadIsFree() async throws {
        struct Reply: Decodable {}
        let refused = [401, 402, 403, 429], unclear = [200, 307, 400, 404, 408, 413, 500, 503]
        var routes = ["/wait": TransportServer.Response(status: 200, withholdResponse: true)]
        for status in refused + unclear { routes["/\(status)"] = .init(status: status, headers: "Retry-After: 7\r\n") }
        let server = try await TransportServer.start(routes: routes)
        defer { server.stop() }
        let session = ProviderTransport.makeSession()
        defer { session.invalidateAndCancel() }
        let http = TranscriptionHTTP(session: session)
        let send: [(name: String, @Sendable (URLRequest) async throws -> Void)] = [
            ("upload", { _ = try await http.upload(Reply.self, $0) }), ("order", { _ = try await http.order(Reply.self, $0) }),
        ]
        for (name, send) in send {
            for status in refused + unclear {
                let charges = SpeechUploads()
                try? await SpeechUploads.$current.withValue(charges) { try await send(markerRequest(server.url("\(status)"))) }
                XCTAssertEqual(charges.mayHaveCharged, unclear.contains(status), "\(name) \(status)")
                XCTAssertEqual(charges.retryAfter, 7, "\(name) \(status)")
            }
            // Everything arrived and no answer came.
            let silent = SpeechUploads()
            var request = markerRequest(server.url("wait"))
            request.timeoutInterval = 1
            try? await SpeechUploads.$current.withValue(silent) { [request] in try await send(request) }
            XCTAssertTrue(silent.mayHaveCharged, name)
            XCTAssertNil(silent.retryAfter, name)
        }
        // Storing a recording costs nothing until something is ordered. Where the provider does not say so,
        // an upload whose answer is lost counts.
        for storage in [TranscriptionHTTP.Storage.free, .freeOnceAnswered] {
            for path in ["200", "429", "503", "wait"] {
                let stored = SpeechUploads()
                var request = markerRequest(server.url(path))
                if path == "wait" { request.timeoutInterval = 1 }
                do {
                    _ = try await SpeechUploads.$current.withValue(stored) { [request] in
                        try await http.upload(Reply.self, request, storage: storage)
                    }
                } catch {
                    if path == "wait" {
                        switch error {
                        case TranscriberError.timedOut where storage == .free: break
                        case TranscriberError.timedOutAfterUpload where storage == .freeOnceAnswered: break
                        default: XCTFail("\(storage) \(error)")
                        }
                    }
                }
                XCTAssertTrue(stored.hasSent, "\(storage) \(path)")
                XCTAssertEqual(stored.mayHaveCharged, storage == .freeOnceAnswered && ["503", "wait"].contains(path), "\(storage) \(path)")
            }
            // The connection is lost after all of it arrived.
            let gone = try await TransportServer.start(routes: ["/wait": .init(status: 200, withholdResponse: true)])
            let lost = SpeechUploads(), recording = markerRequest(gone.url("wait"))
            let sending = Task { try await SpeechUploads.$current.withValue(lost) { _ = try await http.upload(Reply.self, recording, storage: storage) } }
            let deadline = Date().addingTimeInterval(20)
            while !lost.hasSent || gone.requests.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            gone.stop()
            if case .success = await sending.result { XCTFail("The connection was lost") }
            XCTAssertEqual(lost.mayHaveCharged, storage == .freeOnceAnswered, "\(storage)")
        }
        // An earlier part stays charged when a later one is refused.
        let parts = SpeechUploads()
        for status in [200, 429] {
            try? await SpeechUploads.$current.withValue(parts) { _ = try await http.upload(Reply.self, markerRequest(server.url("\(status)"))) }
        }
        XCTAssertTrue(parts.mayHaveCharged)

        // Nothing listens on this port.
        let address = try XCTUnwrap(URL(string: "http://127.0.0.1:1/gone"))
        for (name, send) in send {
            let charges = SpeechUploads()
            try? await SpeechUploads.$current.withValue(charges) { try await send(markerRequest(address)) }
            XCTAssertFalse(charges.mayHaveCharged, name)
        }
        // A request still on its way counts as charged, since nobody knows yet.
        let sending = SpeechUploads(), id = try sending.begin()
        XCTAssertTrue(sending.mayHaveCharged)
        sending.ended(id)
        XCTAssertFalse(sending.mayHaveCharged)
    }

    /// AD-423: a server a dictation may need itself is never left at work.
    func testSomeServersAreNeverHeld() throws {
        let uploads = SpeechUploads()
        uploads.neverHold()
        uploads.sent(try uploads.begin())
        XCTAssertFalse(uploads.hold())
        XCTAssertFalse(uploads.hasRefused)
        XCTAssertNoThrow(try uploads.begin())
        XCTAssertTrue(uploads.mayHaveCharged)
    }

    /// AD-423: a service that has no room for the dictation refuses it once, and goes on with the section.
    func testARefusedDictationIsSentOnceAndLeavesTheSectionWaiting() async throws {
        struct Reply: Decodable {}
        let server = try await TransportServer.start(routes: [
            "/section": .init(status: 200, withholdResponse: true), "/dictation": .init(status: 429, headers: "Retry-After: 1\r\n"),
        ])
        defer { server.stop() }
        let session = ProviderTransport.makeSession()
        defer { session.invalidateAndCancel() }
        let http = TranscriptionHTTP(session: session), section = markerRequest(server.url("section"))
        let uploads = SpeechUploads(), hasEnded = Locked(false)
        let waiting = Task {
            defer { hasEnded.value = true }
            _ = try await SpeechUploads.$current.withValue(uploads) { try await http.upload(Reply.self, section) }
        }
        defer { waiting.cancel() }
        let deadline = Date().addingTimeInterval(20)
        while !uploads.hold(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(uploads.hold())

        do { _ = try await http.upload(Reply.self, markerRequest(server.url("dictation"))); XCTFail("Must be refused") }
        catch TranscriberError.http(let status, _) { XCTAssertEqual(status, 429) } catch { XCTFail("\(error)") }
        XCTAssertEqual(server.requests.map(\.path).sorted(), ["/dictation", "/section"], "Each is sent once")
        XCTAssertFalse(hasEnded.value)
        XCTAssertFalse(uploads.hasRefused)
        waiting.cancel()
        _ = await waiting.result
    }

    /// AD-361: opening Cloud in Models connected to OpenRouter for people who never chose it.
    func testOpenRouterIsAskedForItsListOnlyWhenChosenOrInUse() {
        for (provider, inUse, expected) in [
            (nil, [.whisperKit, .soniox], false), (nil, [.openRouter, .whisperKit], true), (nil, [.whisperKit, .openRouter], true),
            (.openRouter, [.whisperKit], true), (.deepgram, [.openRouter, .openRouter], false),
        ] as [(ASRProviderKind?, [ASRProviderKind], Bool)] {
            XCTAssertEqual(OpenRouterSpeechCatalog.isNeeded(browsing: provider, inUse: inUse), expected, "\(String(describing: provider)) \(inUse)")
        }
    }

    private enum FixtureError: Error, Equatable { case deadline, invalid }

    private func markerRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("harmless synthetic content".utf8)
        request.setValue("harmless-marker", forHTTPHeaderField: "X-Glyvox-Audit")
        return request
    }
}

/// Loopback HTTP exercises Foundation's real redirect/cache behavior without
/// provider adapters, credentials, app storage, or any audio device.
/// Unchecked: `connections` and `started` are touched only on `queue`, the
/// NWListener/NWConnection callback queue; test-visible counters use `lock`.
private final class TransportServer: @unchecked Sendable {
    struct Response: Sendable {
        var status: Int
        var location: String? = nil
        var headers = ""
        var withholdResponse = false
    }
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: String
        let body: Data
    }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "glyvox.test.private-transport")
    private let lock = NSLock()
    private let routes: [String: Response]
    private var connections: [NWConnection] = []
    private var received: [Request] = []
    private var accepted = 0
    private var started = false
    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return received }
    var connectionCount: Int { lock.lock(); defer { lock.unlock() }; return accepted }

    private init(routes: [String: Response]) throws {
        self.routes = routes
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start(routes: [String: Response] = [:]) async throws -> TransportServer {
        let server = try TransportServer(routes: routes)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            server.listener.stateUpdateHandler = { state in
                guard !server.started else { return }
                if case .ready = state { server.started = true; continuation.resume() }
                if case .failed(let error) = state { server.started = true; continuation.resume(throwing: error) }
            }
            server.listener.newConnectionHandler = { connection in
                server.connections.append(connection)
                server.lock.lock(); server.accepted += 1; server.lock.unlock()
                connection.start(queue: server.queue)
                server.receive(connection, bytes: Data())
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    private func receive(_ connection: NWConnection, bytes: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, complete, error in
            var bytes = bytes
            bytes.append(data ?? Data())
            guard bytes.count < 65_536, error == nil else { connection.cancel(); return }
            guard let divider = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                if !complete { self.receive(connection, bytes: bytes) }
                return
            }
            let headers = String(decoding: bytes[..<divider.lowerBound], as: UTF8.self)
            let fields = headers.components(separatedBy: "\r\n")
            let length = fields.first(where: { $0.lowercased().hasPrefix("content-length:") })
                .flatMap { Int($0.split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = Data(bytes[divider.upperBound...])
            guard body.count >= length else {
                if !complete { self.receive(connection, bytes: bytes) }
                return
            }
            let start = (fields.first ?? "").split(separator: " ").map(String.init)
            guard start.count >= 2 else { connection.cancel(); return }
            let request = Request(method: start[0], path: start[1], headers: headers, body: body)
            self.lock.lock(); self.received.append(request); self.lock.unlock()
            let response = self.routes[request.path] ?? Response(status: 200)
            guard !response.withholdResponse else { return }
            let location = response.location.map {
                "Location: \($0.replacingOccurrences(of: "{port}", with: String(self.listener.port!.rawValue)))\r\n"
            } ?? ""
            let reply = "HTTP/1.1 \(response.status) Fixture\r\n\(location)\(response.headers)Content-Length: 2\r\nConnection: close\r\n\r\nOK"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/\(path)")! }
    func stop() {
        queue.async { self.listener.cancel(); self.connections.forEach { $0.cancel() }; self.connections.removeAll() }
    }
}
