import Foundation

/// Who receives a recording, or its text, when it is not processed on this device (AD-367).
/// The iPhone app asks before each one receives anything; the Mac app does not.
public struct OnlineService: Hashable, Identifiable, Sendable {
    public enum Use: String, Sendable { case speech, refinement }

    public let use: Use
    /// The raw value of an `ASRProviderKind` or `LLMProviderKind`.
    private let provider: String
    /// A server of one's own, without the path: another path is still the same server.
    private let server: String?

    /// Nil when speech stays on this device.
    public init?(_ asr: ASRConfig) {
        guard !asr.kind.isLocal else { return nil }
        self.init(use: .speech, provider: asr.kind.rawValue, server: asr.kind == .openAICompatible ? Self.origin(asr.baseURL) : nil)
    }

    /// Nil when nothing is refined, or when the text stays on this device or goes to a tool on it.
    public init?(_ llm: LLMConfig) {
        guard llm.kind.isCloud || llm.kind == .openAICompatible else { return nil }
        self.init(use: .refinement, provider: llm.kind.rawValue, server: llm.kind == .openAICompatible ? Self.origin(llm.baseURL) : nil)
    }

    /// A saved `id`; nil for one this version does not know.
    public init?(id: String) {
        let parts = id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let use = Use(rawValue: parts[0]) else { return nil }
        let server = parts.count == 3 ? parts[2] : nil
        let isOnline: Bool, isOwn: Bool
        switch use {
        case .speech:
            let kind = ASRProviderKind(rawValue: parts[1])
            isOnline = kind?.isLocal == false
            isOwn = kind == .openAICompatible
        case .refinement:
            let kind = LLMProviderKind(rawValue: parts[1])
            isOwn = kind == .openAICompatible
            isOnline = kind?.isCloud == true || isOwn
        }
        guard isOnline, isOwn == (server != nil) else { return nil }
        self.init(use: use, provider: parts[1], server: server)
    }

    private init(use: Use, provider: String, server: String?) {
        self.use = use
        self.provider = provider
        self.server = server
    }

    /// Saved on the iPhone, so it never changes for the same service.
    public var id: String { [use.rawValue, provider, server].compactMap(\.self).joined(separator: ":") }

    /// The provider's name, or the server's address.
    public var name: String {
        if let server { return server }
        return switch use {
        case .speech: ASRProviderKind(rawValue: provider)?.preset?.name ?? provider
        case .refinement: LLMProviderKind(rawValue: provider)?.title ?? provider
        }
    }

    /// False for a server of one's own that has no address yet, so nothing can be sent.
    public var hasAddress: Bool { server.map(RecordingPrerequisites.isValidEndpoint) ?? true }

    /// Why an iPhone never connects to this address: it is the iPhone itself, or would carry speech or
    /// text across the internet unencrypted. Nil for every provider with its own address.
    public var addressProblem: String? {
        guard let server else { return nil }
        if OwnServerConnection.isThisDevice(server) { return OwnServerConnection.isThisDeviceMessage }
        return OwnServerConnection.needsHTTPS(server) ? OwnServerConnection.httpsNeeded : nil
    }

    private static func origin(_ address: String) -> String { BrowserContextURL.origin(from: address) ?? address }
}
