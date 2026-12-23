import CryptoKit
import Foundation
@testable import GlyvoxCore

extension Data {
    var testDigest: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

/// A scripted download server without a network. It records what was asked for, and nothing
/// waits: pauses are written down, and the wait for an answer ends only when it stays silent.
final class FakeDownloadSource: Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Ends the connection after the body, or instead of an answer.
        var error: (any Error)?
        var answers = true

        static let silence = Reply(answers: false)
        static func failure(_ error: any Error) -> Reply { Reply(error: error, answers: false) }
        static func refusal(_ status: Int) -> Reply { Reply(status: status, body: Data("error page".utf8)) }
        /// The whole file, whatever was asked for.
        static func whole(_ data: Data) -> Reply { Reply(headers: ["Content-Length": String(data.count)], body: data) }
        /// The part asked for, like the real hosts. The connection drops after `limit` bytes.
        static func part(of data: Data, for request: URLRequest, limit: Int = .max) -> Reply {
            let start = request.value(forHTTPHeaderField: "Range")
                .flatMap { Int($0.dropFirst("bytes=".count).dropLast()) } ?? 0
            let rest = Data(data.dropFirst(start))
            var reply = whole(rest)
            if start > 0 {
                reply.status = 206
                reply.headers["Content-Range"] = "bytes \(start)-\(data.count - 1)/\(data.count)"
            }
            if rest.count > limit {
                reply.body = Data(rest.prefix(limit))
                reply.error = URLError(.networkConnectionLost)
            }
            return reply
        }
    }

    private let answer: @Sendable (URLRequest, Int) -> Reply
    private let log = Locked<[URLRequest]>([])
    private let silent = Locked(false)
    /// Pauses before trying again.
    let waits = Locked<[Double]>([])

    /// `answer` gets each request and its number, from zero.
    init(_ answer: @escaping @Sendable (URLRequest, Int) -> Reply) { self.answer = answer }
    convenience init(_ replies: [Reply]) { self.init { _, index in replies[min(index, replies.count - 1)] } }

    var requests: [URLRequest] { log.value }
    /// The Range of every request, nil for a whole file.
    var ranges: [String?] { requests.map { $0.value(forHTTPHeaderField: "Range") } }

    func fetch(_ request: URLRequest, _ receiver: ModelDownloadTransfer.Receiver) async throws {
        let index = log.withLock { requests -> Int in
            requests.append(request)
            return requests.count - 1
        }
        let reply = answer(request, index)
        if !reply.answers {
            if let error = reply.error { throw error }
            silent.value = true
            // Cancelled as soon as the wait for an answer runs out.
            try await Task.sleep(for: .seconds(3_600))
        }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil,
                                                                    headerFields: reply.headers) else { throw URLError(.badURL) }
        try receiver.begin(response)
        let step = max(1, (reply.body.count + 3) / 4)
        for start in stride(from: 0, to: reply.body.count, by: step) {
            try receiver.append(Data(reply.body.dropFirst(start).prefix(step)))
        }
        if let error = reply.error { throw error }
    }

    func context(in partials: URL, free: Int64? = nil) -> ModelDownloadTransfer.Context {
        let answerSeconds = 1_000.0
        return ModelDownloadTransfer.Context(partials: partials, fetch: { [self] in try await fetch($0, $1) },
                                             responseSeconds: answerSeconds, sleep: { [self] seconds in
            guard seconds == answerSeconds else {
                waits.withLock { $0.append(seconds) }
                return
            }
            while true {
                let ranOut = silent.withLock { silent -> Bool in
                    defer { silent = false }
                    return silent
                }
                if ranOut { return }
                try await Task.sleep(for: .milliseconds(1))
            }
        }, freeSpace: { _ in free })
    }
}
