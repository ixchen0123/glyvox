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
            return httpsNeeded
        default: return nil
        }
    }

    public static var httpsNeeded: String {
        String(localized: "iPhone allows http addresses only on your local network. For this server, use an https address.", bundle: .module)
    }

    static var isThisDeviceMessage: String {
        String(localized: "Your server’s address is the iPhone itself. In Glyvox Settings, enter the address it has on the network.", bundle: .module)
    }

    /// The device itself, where no server of the person's runs when it is an iPhone.
    public static func isThisDevice(_ address: String) -> Bool {
        guard let host = URL(string: address)?.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(host.trimmingCharacters(in: ["[", "]"]))
    }

    /// Whether plain `http` would carry the text and the key across the internet. iOS refuses that for
    /// names, but its local network exception lets every numeric address through, public ones too.
    static func needsHTTPS(_ address: String) -> Bool {
        guard let url = URL(string: address), url.scheme?.lowercased() == "http", let host = url.host?.lowercased() else { return false }
        return !isThisDevice(address) && !isOnLocalNetwork(host)
    }

    /// Names and addresses that only exist on the network the device is on. A shared address such as
    /// 100.64.0.1 is not one: outside a VPN it belongs to the carrier.
    static func isOnLocalNetwork(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: ["[", "]", "."])
        if host.contains(":") { return ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains { host.hasPrefix($0) } }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        // 134744072, 0x08080808 and 010.8.8.8 are other spellings of public addresses, not names.
        if parts.count == 1, host.hasPrefix("0x") || host.allSatisfy(\.isNumber) { return false }
        let numbers = parts.compactMap { $0.count > 1 && $0.hasPrefix("0") ? nil : UInt8($0) }
        guard parts.count == 4, numbers.count == 4 else { return host.hasSuffix(".local") || (parts.count == 1 && !host.isEmpty && host != "localhost") }
        switch (numbers[0], numbers[1]) {
        case (10, _), (192, 168), (169, 254), (172, 16...31): return true
        default: return false
        }
    }
}
