import Foundation

/// A setup with the address of a server of one's own and the Keychain account of its key.
///
/// A server is a scheme, host and port; another path is still the same one. Each has an account of its
/// own, named after it, so a key never goes along to another server and is found again on the way back
/// (AD-469). A server saved by an earlier version keeps the account it had.
public protocol OwnServerSetup {
    var baseURL: String { get set }
    /// Keychain account of the key for `baseURL`.
    var apiKeyRef: String { get set }
    /// The accounts of servers used before, where they are not named after the server.
    var keyRefByServer: [String: String] { get set }
    /// False while `apiKeyRef` is the key of a provider somewhere else.
    var ownsServerKey: Bool { get }
    /// What the accounts named after a server begin with.
    static var serverKeyRef: String { get }
    /// Servers that Glyvox offers by name, each with an account from before.
    static var namedServers: [EndpointPreset] { get }
}

/// What a server is called in the settings and in its account. It holds no name, password or path of the address.
enum OwnServerID {
    private static let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-_:")

    /// Nil for an address that no request could go to.
    static func of(_ address: String) -> String? {
        guard RecordingPrerequisites.isValidEndpoint(address), let url = URL(string: address),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased().addingPercentEncoding(withAllowedCharacters: plain) else { return nil }
        return "\(scheme):\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }
}

extension OwnServerSetup {
    /// The account of the server at `address`: the one it has already, here or in `known`, or one named after it.
    public func keyRef(ofServer address: String, known: [String: String] = [:]) -> String {
        // Nothing is sent without an address, and a key saved there would belong to no server.
        guard let server = OwnServerID.of(address) else { return Self.serverKeyRef + ":" }
        if ownsServerKey, server == OwnServerID.of(baseURL) { return apiKeyRef }
        if let kept = keyRefByServer[server] ?? known[server] { return kept }
        func isTaken(_ account: String) -> Bool {
            account == apiKeyRef || [known, keyRefByServer].contains { $0.contains { $0.key != server && $0.value == account } }
        }
        if let named = Self.namedServers.first(where: { OwnServerID.of($0.baseURL) == server }), !isTaken(named.keyRef) { return named.keyRef }
        // An earlier version used after this one leaves the account in place when the address changes.
        let name = "\(Self.serverKeyRef):\(server)"
        var account = name, count = 1
        while isTaken(account) { count += 1; account = "\(name):\(count)" }
        return account
    }

    /// Another path is still the same server.
    public func isSameServer(as address: String) -> Bool { OwnServerID.of(address) == OwnServerID.of(baseURL) }

    /// Changes the address, on every page and by command alike. Another server gets its own key, or none
    /// until one is saved for it.
    public mutating func changeServer(to address: String, known: [String: String] = [:]) {
        if !isSameServer(as: address) {
            let account = keyRef(ofServer: address, known: known)
            keepServerKey()
            apiKeyRef = account
        }
        baseURL = address
    }

    /// Remembers the account of the server being left, unless its name says it.
    mutating func keepServerKey() {
        guard ownsServerKey, let server = OwnServerID.of(baseURL) else { return }
        keyRefByServer[server] = apiKeyRef == "\(Self.serverKeyRef):\(server)" ? nil : apiKeyRef
    }
}
