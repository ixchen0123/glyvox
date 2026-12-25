import Foundation

/// Why an iPhone could not reach a server of one's own (AD-367). Without Local Network access iOS
/// answers as if the device were offline, and it allows plain `http` only on the local network.
/// Neither error says so.
public enum OwnServerConnection {
    /// Nil when the error has nothing to do with either, and for every provider with its own address.
    public static func explanation(_ error: any Error, for config: LLMConfig) -> String? {
        guard config.kind == .openAICompatible, let host = URL(string: config.baseURL)?.host,
              let code = (error as? URLError)?.code else { return nil }
        switch code {
        case .notConnectedToInternet where isOnLocalNetwork(host):
            return String(localized: "Can’t reach your server. In iPhone Settings → Privacy & Security → Local Network, turn on Glyvox. Then check that the iPhone is on the server’s network.", bundle: .module)
        case .appTransportSecurityRequiresSecureConnection:
            return String(localized: "iPhone allows http addresses only on your local network. For this server, use an https address.", bundle: .module)
        default: return nil
        }
    }

    /// Names and addresses that only exist on the network the device is on.
    static func isOnLocalNetwork(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: ["[", "]", "."])
        if host.contains(":") { return ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains { host.hasPrefix($0) } }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt8($0) }
        guard parts.count == 4, numbers.count == 4 else { return host.hasSuffix(".local") || (parts.count == 1 && !host.isEmpty && host != "localhost") }
        switch (numbers[0], numbers[1]) {
        case (10, _), (192, 168), (169, 254), (172, 16...31): return true
        default: return false
        }
    }
}
