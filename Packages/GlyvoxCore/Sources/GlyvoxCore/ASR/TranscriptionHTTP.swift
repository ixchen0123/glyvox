import Foundation

/// Shared transport only. Each transcriber owns its provider's request/response contract.
struct TranscriptionHTTP: Sendable {
    let session: URLSession
    /// The selected model's retirement, which explains a reply that it is gone (AD-269).
    private let retirement: SpeechModelRetirement?
    private let now: @Sendable () -> Date

    init(session: URLSession? = nil, kind: ASRProviderKind? = nil, model: String = "", now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session ?? ProviderTransport.shared
        retirement = kind.flatMap { SpeechModelRetirement.of($0, model: model) }
        self.now = now
    }

    func send(_ request: URLRequest) async throws -> Data {
        let (data, http) = try await exchange(request)
        try check(http, data)
        return data
    }

    /// The first step of an upload, before any audio. The answer is in the headers.
    func start(_ request: URLRequest) async throws -> HTTPURLResponse {
        SpeechUploads.current?.asksToWait(nil)
        let (data, http) = try await exchange(request)
        SpeechUploads.current?.asksToWait(retryAfter(http))
        try check(http, data)
        return http
    }

    /// The reply whatever its status, for callers that need the headers of a refusal.
    func exchange(_ request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, HTTPURLResponse) {
        try await HTTPDeadline.data(for: request, session: session, delegate: delegate, timeoutError: TranscriberError.timedOut,
                                    invalidResponse: TranscriberError.invalidResponse)
    }

    func check(_ http: HTTPURLResponse, _ data: Data) throws {
        guard !Self.isSuccess(http) else { return }
        let body = String(decoding: data, as: UTF8.self)
        if let retirement, retirement.explains(status: http.statusCode, body: body, at: now()) {
            throw TranscriberError.modelRetired(retirement.title)
        }
        throw TranscriberError.http(status: http.statusCode, body: body)
    }

    func decode<T: Decodable>(_ type: T.Type, from request: URLRequest) async throws -> T {
        try Self.reply(type, from: await send(request))
    }

    /// What an upload costs that the provider only stores, and transcribes when `order` asks for it.
    enum Storage {
        /// Nothing, whatever becomes of the answer: the provider's documentation says that it charges
        /// for the transcription alone.
        case free
        /// Nothing once the provider has answered. Its documentation leaves the rest open, so an upload
        /// whose answer is lost counts as charged.
        case freeOnceAnswered
    }

    /// `decode` for a request that carries the recording. A timeout after all of it was sent says
    /// that the provider may charge for it (AD-415), unless it only stores the recording for free.
    func upload<T: Decodable>(_ type: T.Type, _ request: URLRequest, storage: Storage? = nil) async throws -> T {
        try await upload(type, storage: storage) { try await exchange(request, delegate: $0) }
    }

    /// The same for a recording that is too long to hold in memory, which the provider only stores.
    /// The request's own timeout applies, since such an upload may take very long.
    func store<T: Decodable>(_ type: T.Type, _ request: URLRequest, file: URL, storage: Storage) async throws -> T {
        try await upload(type, storage: storage) { watch in
            let (data, response) = try await session.upload(for: request, fromFile: file, delegate: watch)
            guard let http = response as? HTTPURLResponse else { throw TranscriberError.invalidResponse }
            return (data, http)
        }
    }

    private func upload<T: Decodable>(_ type: T.Type, storage: Storage?,
                                      _ send: (UploadWatch) async throws -> (Data, HTTPURLResponse)) async throws -> T {
        let uploads = SpeechUploads.current, id = try uploads?.begin()
        defer {
            if let id {
                uploads?.ended(id)
                if storage == .free { uploads?.isFree(id) }
            }
        }
        let watch = UploadWatch { if let id { uploads?.sent(id) } }
        do {
            let (data, http) = try await send(watch)
            // The reply can overtake the note that everything was sent.
            if let id { uploads?.sent(id) }
            if let id, Self.isRefusal(http, data) || (storage != nil && Self.isSuccess(http)) { uploads?.isFree(id) }
            uploads?.asksToWait(retryAfter(http))
            try check(http, data)
            return try Self.reply(type, from: data)
        } catch {
            throw watch.isComplete && storage != .free ? TranscriberError.afterUpload(error) : error
        }
    }

    /// `decode` for the request that has a provider transcribe a recording it stores, which it may
    /// charge for even when its answer is lost (AD-431).
    func order<T: Decodable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        let uploads = SpeechUploads.current, id = uploads?.order(), watch = UploadWatch()
        let data: Data, http: HTTPURLResponse
        do { (data, http) = try await exchange(request, delegate: watch) } catch {
            if let id, !watch.isComplete { uploads?.isFree(id) }
            throw error
        }
        if let id, Self.isRefusal(http, data) { uploads?.isFree(id) }
        uploads?.asksToWait(retryAfter(http))
        try check(http, data)
        return try Self.reply(type, from: data)
    }

    /// The key, the balance or the rate limit: refused before any work, so nothing was charged. Every
    /// other failure may come after the work began.
    private static func isRefusal(_ http: HTTPURLResponse, _ data: Data) -> Bool {
        [401, 402, 403, 429].contains(http.statusCode)
            || (!isSuccess(http) && TranscriberError.isEmptyAccount(status: http.statusCode, body: String(decoding: data, as: UTF8.self)))
    }
    private static func isSuccess(_ http: HTTPURLResponse) -> Bool { (200..<300).contains(http.statusCode) }

    private func retryAfter(_ http: HTTPURLResponse) -> TimeInterval? {
        CloudSpeechReader.retryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: now())
    }

    private static func reply<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard let reply = try? JSONDecoder().decode(type, from: data) else { throw TranscriberError.invalidResponse }
        return reply
    }

    static func requireKey(_ key: String?, provider: String) throws -> String {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw TranscriberError.missingAPIKey(provider)
        }
        return key
    }
}

extension TranscriptionHints {
    var languageCode: String? {
        guard let code = language?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else { return nil }
        return code
    }

    var isoLanguage: String? { languageCode?.split(separator: "-").first.map { $0.lowercased() } }

    /// Keep dictionary input deterministic and within a modest request budget.
    var vocabularyTerms: [String] {
        var seen = Set<String>()
        return vocabulary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
