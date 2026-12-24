import GlyvoxCore
import Foundation

/// A server of one's own is never on the iPhone, where Core's first address, localhost, is the
/// iPhone itself. It starts empty here; an address that was saved stays as it is (AD-352).
extension LLMConfig {
    mutating func selectOnPhone(_ provider: LLMProviderKind) {
        let isFirstTime = kind != .openAICompatible && modelByProvider[LLMProviderKind.openAICompatible.rawValue] == nil
        let hasNoAddress = baseURL.isEmpty || (isFirstTime && baseURL == LLMProviderKind.openAICompatible.defaultBaseURL)
        select(provider)
        if provider == .openAICompatible, hasNoAddress { baseURL = "" }
    }

    /// The saved address means this iPhone, where no server runs.
    var pointsAtThisPhone: Bool {
        guard kind == .openAICompatible, let host = URL(string: baseURL)?.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(host.trimmingCharacters(in: ["[", "]"]))
    }
}
