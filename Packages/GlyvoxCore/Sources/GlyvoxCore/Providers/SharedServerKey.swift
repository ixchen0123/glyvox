import Foundation

/// A provider's key that goes to the person's own speech server (AD-455). Before AD-451 a server
/// kept the key of the provider used before it, and the key field in Models saved into that same
/// place. So the key there may be the provider's or the server's own. Only the person can tell:
/// Glyvox says what happens and changes nothing by itself.
public struct SharedServerKey: Identifiable, Equatable, Sendable {
    public let baseURL: String
    public let provider: EndpointPreset.Speech

    public var id: String { "\(provider.keyRef) \(baseURL)" }
    /// The server as people read it.
    public var server: String { URL(string: baseURL)?.host ?? baseURL }

    init?(_ config: ASRConfig) {
        guard let provider = config.providerOfSharedKey else { return nil }
        (baseURL, self.provider) = (config.baseURL, provider)
    }

    /// The app default and every profile's own server, chosen or not: app rules and shortcuts can
    /// pick any profile. Each server is listed once.
    @MainActor
    public static func all(profiles: ProfileStore, settings: AppSettings) -> [Self] {
        let configs = [settings.asr] + SpeechModelRetirementNotice.bound(profiles: profiles, settings: settings).map(\.config)
        return configs.compactMap(Self.init).reduce(into: []) { found, key in
            if !found.contains(key) { found.append(key) }
        }
    }

    /// Gives the server a key of its own wherever it is used. The provider's key stays saved for the
    /// provider. The server gets no key until one is saved for it.
    @MainActor
    public func separate(profiles: ProfileStore, settings: AppSettings) {
        // Before the app default, whose address and key a binding without its own follows.
        for var profile in profiles.profiles {
            guard var config = profile.speechModel?.applying(to: settings.asr), Self(config) == self else { continue }
            config.leaveProviderKey()
            profile.speechModel = ProfileSpeechModel(config: config)
            profiles.update(profile)
        }
        if Self(settings.asr) == self { settings.asr.leaveProviderKey() }
    }
}
