import Foundation
import os

/// Shared requests and resource deletion, independent of provider payloads.
enum CloudSpeechResources {
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "cloud-speech")

    static func request(_ url: URL, method: String = "GET", key: String, header: String = "Authorization",
                        prefix: String = "Bearer ", deadline: Date, now: Date = Date()) throws -> URLRequest {
        try Task.checkCancellation()
        let remaining = deadline.timeIntervalSince(now)
        guard remaining > 0 else { throw TranscriberError.timedOut }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = remaining
        request.setValue(prefix + key, forHTTPHeaderField: header)
        return request
    }

    static func isResourceID(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil
    }

    /// Ends a transcription's use of its copies, whether it has the text, failed or was cancelled.
    /// `copies` deletes them in the background (AD-325). Without a list on disk this waits.
    static func release(_ list: [CloudCopy], key: String, http: TranscriptionHTTP, copies: CloudCopies?) async {
        guard !list.isEmpty else { return }
        if let copies, await copies.release(list) { return }
        await delete(list, key: key, http: http, copies: copies)
    }

    /// Tries once to delete copies at their provider, with two seconds for each, and tells
    /// `copies` how that went. `CloudCopies` tries the others again later.
    static func delete(_ list: [CloudCopy], key: String, http: TranscriptionHTTP, copies: CloudCopies?) async {
        // Cancellation of the recording must not cancel its cleanup attempt.
        await Task.detached {
            for copy in list {
                let outcome: CloudCopies.Outcome
                do {
                    _ = try await http.send(copy.deletion(key: key, deadline: Date().addingTimeInterval(2)))
                    outcome = .gone
                } catch TranscriberError.http(let status, _) {
                    outcome = status == 404 || status == 410 ? .gone : .refused
                    if outcome == .refused { log.notice("\(copy.provider.rawValue, privacy: .public) did not delete a copy: HTTP \(status, privacy: .public)") }
                } catch {
                    outcome = .unanswered
                    log.notice("\(copy.provider.rawValue, privacy: .public) could not be asked to delete a copy")
                }
                await copies?.tried(copy, outcome)
            }
        }.value
    }
}

/// The time polling runs on. Tests move it forward instead of waiting.
struct CloudSpeechClock: Sendable {
    var now: @Sendable () -> Date
    var sleep: @Sendable (TimeInterval) async throws -> Void

    static let live = Self(now: { Date() }, sleep: { try await Task.sleep(for: .seconds($0)) })
}

/// Asks a provider about a job it already has, and fetches the result (AD-290).
///
/// One rate limit, server error or lost connection must not end a transcription the
/// provider is still working on, because failing also deletes that job. These reads
/// are repeated; uploads and job creation never are, since a repeat could be billed
/// twice. It takes only a URL and always sends GET, so it cannot repeat anything else.
struct CloudSpeechReader: Sendable {
    let http: TranscriptionHTTP
    let key: String
    var header = "Authorization"
    var prefix = "Bearer "
    var deadline: Date
    /// The wait between the first checks. Later ones are further apart.
    var pollInterval: TimeInterval = 0.5
    /// One read that hangs, as after a silent disconnection, must leave time for another.
    var attemptTimeout: TimeInterval = 20
    var clock = CloudSpeechClock.live

    /// Failures in a row that are tried again; the next one ends the transcription.
    static let maximumRetries = 4
    /// No answer for this long means that the Mac slept: checks are at most two seconds apart.
    private static let longestSilence: TimeInterval = 10
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "cloud-speech")

    /// Short recordings finish within the first, closely spaced checks. Repeated checks
    /// count and wait at least this long too, so with the default interval no minute
    /// holds more than 43 of them; AssemblyAI allows 60 per transcript.
    static func pollDelay(after checks: Int, interval: TimeInterval) -> TimeInterval {
        switch checks {
        case ..<10: interval
        case ..<20: interval * 2
        default: interval * 4
        }
    }

    /// 1, 2, 4 and 8 seconds, or longer when the provider asks for it.
    static func retryDelay(after failures: Int, retryAfter: TimeInterval?) -> TimeInterval {
        retryAfter.map { max(1, $0) } ?? pow(2, Double(max(1, failures) - 1))
    }

    /// `Retry-After` holds whole seconds or an HTTP date.
    static func retryAfter(_ value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Double(value) { return seconds.isFinite && seconds >= 0 ? seconds : nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }

    static func isTransient(_ error: any Error) -> Bool {
        switch error {
        case TranscriberError.http(let status, _): return status == 408 || status == 429 || (500..<600).contains(status)
        case TranscriberError.timedOut: return true
        case let error as URLError:
            return [.timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed,
                    .notConnectedToInternet, .secureConnectionFailed].contains(error.code)
        default: return false
        }
    }

    /// Checks `url` until `isDone` accepts the reply. `isDone` throws for a failed job.
    /// A reply that creating the job already returned can be passed as `first`.
    func poll<Reply: Decodable>(_ type: Reply.Type, _ url: URL, first: Reply? = nil,
                                until isDone: (Reply) throws -> Bool) async throws -> Reply {
        if let first, try isDone(first) { return first }
        var checks = 0
        var answered = clock.now()
        do {
            while true {
                if checks > 0 || first != nil { try await wait(Self.pollDelay(after: checks, interval: pollInterval)) }
                let reply = try Self.reply(type, from: await data(url, checks: &checks))
                answered = clock.now()
                if try isDone(reply) { return reply }
            }
        } catch {
            guard let late = afterSleep(error, since: answered) else { throw error }
            let reply = try Self.reply(type, from: await late.data(url, checks: &checks))
            guard try isDone(reply) else { throw TranscriberError.timedOut }
            return reply
        }
    }

    /// The provider goes on while the Mac sleeps, so a deadline that passed then says nothing about
    /// the job: it is asked once more, with time for the network to come back (AD-410). Nil when it
    /// answered shortly before; then the deadline stands.
    private func afterSleep(_ error: any Error, since answered: Date) -> Self? {
        let now = clock.now()
        guard Self.isTransient(error), now >= deadline, now.timeIntervalSince(answered) > Self.longestSilence else { return nil }
        return extended
    }
    private var extended: Self {
        var reader = self
        reader.deadline = clock.now().addingTimeInterval(attemptTimeout)
        return reader
    }

    func decode<Reply: Decodable>(_ type: Reply.Type, _ url: URL) async throws -> Reply {
        try Self.reply(type, from: await data(url))
    }

    func data(_ url: URL) async throws -> Data {
        var checks = 0
        let asked = clock.now()
        // Only a job that is finished has a result, so one found finished after the deadline is read too.
        let reader = asked < deadline ? self : extended
        do { return try await reader.data(url, checks: &checks) } catch {
            guard let late = reader.afterSleep(error, since: asked) else { throw error }
            return try await late.data(url, checks: &checks)
        }
    }

    private static func reply<Reply: Decodable>(_ type: Reply.Type, from data: Data) throws -> Reply {
        guard let reply = try? JSONDecoder().decode(type, from: data) else { throw TranscriberError.invalidResponse }
        return reply
    }

    private func data(_ url: URL, checks: inout Int) async throws -> Data {
        var failures = 0
        while true {
            var request = try CloudSpeechResources.request(url, key: key, header: header, prefix: prefix, deadline: deadline, now: clock.now())
            request.timeoutInterval = min(request.timeoutInterval, attemptTimeout)
            var retryAfter: TimeInterval?
            SpeechUploads.current?.asksToWait(nil)
            checks += 1
            do {
                let (data, response) = try await http.exchange(request)
                retryAfter = Self.retryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: clock.now())
                SpeechUploads.current?.asksToWait(retryAfter)
                if [404, 410].contains(response.statusCode) { SpeechUploads.current?.lostJob() }
                try http.check(response, data)
                return data
            } catch {
                // URLSession reports a cancelled task as its own error.
                if Task.isCancelled { throw CancellationError() }
                guard Self.isTransient(error) else { throw error }
                failures += 1
                let delay = max(Self.retryDelay(after: failures, retryAfter: retryAfter),
                                Self.pollDelay(after: checks, interval: pollInterval))
                // Waiting past the deadline would only replace this reason with a timeout.
                guard failures <= Self.maximumRetries, clock.now().addingTimeInterval(delay) < deadline else { throw error }
                Self.log.notice("Speech status check failed; retry \(failures, privacy: .public) in \(delay, privacy: .public) s: \(Self.reason(error), privacy: .public)")
                try await wait(delay)
            }
        }
    }

    private func wait(_ seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        let remaining = deadline.timeIntervalSince(clock.now())
        guard remaining > 0 else { throw TranscriberError.timedOut }
        try await clock.sleep(min(max(0.01, seconds), remaining))
        try Task.checkCancellation()
    }

    /// A status or error code only: response bodies stay out of the log.
    private static func reason(_ error: any Error) -> String {
        switch error {
        case TranscriberError.http(let status, _): "HTTP \(status)"
        case let error as URLError: "network \(error.code.rawValue)"
        default: "timed out"
        }
    }
}
