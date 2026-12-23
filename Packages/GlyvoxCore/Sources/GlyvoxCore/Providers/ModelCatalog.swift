import Foundation

/// GET {baseURL}/models. Works for LM Studio, Ollama, OpenAI, Groq,
/// OpenRouter, Gemini's OpenAI-compatible endpoint, and vLLM.
public enum ModelCatalog {
    /// Only verified file-transcription models belong in the built-in picker.
    /// Generic /models lists also include realtime, translation and legacy models.
    public static func transcriptionModels(for provider: ASRProviderKind) -> [String] {
        SpeechModelInfo.models(for: provider).map(\.id)
    }

    /// Models the configured refinement provider serves, in its own API shape.
    public static func refinementModels(for config: LLMConfig, timeout: TimeInterval = 10, session: URLSession? = nil) async throws -> [String] {
        if config.kind == .appleIntelligence { return [] }
        if let tool = config.kind.cliTool {
            guard let executable = config.cliExecutable else { throw RefinerError.invalidResponse }
            #if os(macOS)
            return try await CLIModelCatalog.shared.models(tool: tool, executable: executable, refresh: true, timeout: timeout).map(\.id)
            #else
            _ = (tool, executable)
            return []
            #endif
        }
        guard let base = config.endpoint else { return [] }
        let key = try Keychain.read(config.keyRef)
        switch config.kind.wire {
        case .openAIChat:
            let ids = try await fetch(baseURL: base, apiKey: key, timeout: timeout, session: session)
            return refinementModels(in: ids, for: config.kind)
        case .anthropicMessages:
            // Whole lists: a chosen model missing from one is reported as no longer offered.
            var req = URLRequest(url: base.appendingPathComponent("models").appending(queryItems: [.init(name: "limit", value: "1000")]))
            req.timeoutInterval = timeout
            req.setValue(AnthropicRefiner.version, forHTTPHeaderField: "anthropic-version")
            if let key, !key.isEmpty { req.setValue(key, forHTTPHeaderField: "x-api-key") }
            struct Reply: Decodable {
                struct Model: Decodable { let id: String }
                let data: [Model]
            }
            return try await decode(req, as: Reply.self, session: session).data.map(\.id)
        case .appleIntelligence, .cli:
            return config.kind.cliTool?.modelSuggestions ?? []
        case .geminiGenerateContent:
            var req = URLRequest(url: base.appendingPathComponent("models").appending(queryItems: [.init(name: "pageSize", value: "1000")]))
            req.timeoutInterval = timeout
            if let key, !key.isEmpty { req.setValue(key, forHTTPHeaderField: "x-goog-api-key") }
            struct Reply: Decodable {
                struct Model: Decodable { let name: String; let supportedGenerationMethods: [String]? }
                let models: [Model]
            }
            return try await decode(req, as: Reply.self, session: session).models
                .filter { $0.supportedGenerationMethods?.contains("generateContent") ?? true }
                .map { $0.name.replacingOccurrences(of: "models/", with: "") }
                .sorted()
        }
    }

    /// Groq's shared /models also lists speech, moderation and tool-using systems.
    /// They are not text refiners. Keep unknown chat model names selectable.
    static func refinementModels(in ids: [String], for kind: LLMProviderKind) -> [String] {
        guard kind == .groq else { return ids }
        return ids.filter { id in
            let name = id.lowercased()
            return !["whisper", "orpheus", "playai-tts", "prompt-guard", "safeguard", "compound"]
                .contains(where: name.contains)
        }
    }

    public static func fetch(baseURL: URL, apiKey: String?, timeout: TimeInterval = 8, session: URLSession? = nil) async throws -> [String] {
        var req = URLRequest(url: baseURL.appendingPathComponent("models"))
        req.timeoutInterval = timeout
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        struct Reply: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        return try await decode(req, as: Reply.self, session: session).data.map(\.id).sorted()
    }

    private static func decode<T: Decodable>(_ req: URLRequest, as type: T.Type, session: URLSession?) async throws -> T {
        let (data, response) = try await (session ?? ProviderTransport.shared).data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw RefinerError.http(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: String(decoding: data, as: UTF8.self))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Model ids that look like speech models, for the ASR picker.
    public static func speechModels(in ids: [String]) -> [String] {
        let hits = ids.filter { id in
            let l = id.lowercased()
            return l.contains("transcribe") || l.contains("whisper") || l.contains("voxtral") || l.contains("asr") || l.contains("speech")
        }
        return hits.isEmpty ? ids : hits
    }
}
