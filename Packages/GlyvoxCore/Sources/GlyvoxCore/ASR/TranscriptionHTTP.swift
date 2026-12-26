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
        try await response(request).0
    }

    func response(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, http) = try await exchange(request)
        try check(http, data)
        return (data, http)
    }

    /// The reply whatever its status, for callers that need the headers of a refusal.
    func exchange(_ request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, HTTPURLResponse) {
        try await HTTPDeadline.data(for: request, session: session, delegate: delegate, timeoutError: TranscriberError.timedOut,
                                    invalidResponse: TranscriberError.invalidResponse)
    }

    func check(_ http: HTTPURLResponse, _ data: Data) throws {
        guard !(200..<300).contains(http.statusCode) else { return }
        let body = String(decoding: data, as: UTF8.self)
        if let retirement, retirement.explains(status: http.statusCode, body: body, at: now()) {
            throw TranscriberError.modelRetired(retirement.title)
        }
        throw TranscriberError.http(status: http.statusCode, body: body)
    }

    func decode<T: Decodable>(_ type: T.Type, from request: URLRequest) async throws -> T {
        try Self.reply(type, from: await send(request))
    }

    /// `decode` for a request that carries the recording. A timeout after all of it was sent says
    /// that the provider may charge for it (AD-415).
    func upload<T: Decodable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        let uploads = SpeechUploads.current, id = try uploads?.begin()
        defer { if let id { uploads?.ended(id) } }
        let watch = UploadWatch { if let id { uploads?.sent(id) } }
        do {
            let (data, http) = try await exchange(request, delegate: watch)
            // The reply can overtake the note that everything was sent.
            if let id { uploads?.sent(id) }
            try check(http, data)
            return try Self.reply(type, from: data)
        } catch {
            throw watch.isComplete ? TranscriberError.afterUpload(error) : error
        }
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
