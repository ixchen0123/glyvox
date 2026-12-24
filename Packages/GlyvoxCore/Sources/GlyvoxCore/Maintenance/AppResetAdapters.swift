#if os(macOS)
// Resets TCC through tccutil; macOS only.

import Foundation
import Security

public enum AppResetAdapters {
    /// Only these app-owned domains are reset. Mark legacy import complete so
    /// an old preference domain cannot resurrect a deleted configuration, and refinement as
    /// starting off and speech models as kept, so what is left is not taken for an earlier
    /// version's setup (AD-284, AD-289, AD-344).
    public static let preferenceDomains = [AppIdentity.bundleID, AppIdentity.bundleID + ".debug", AppIdentity.legacyBundleID]

    /// All that is left in a cleared domain. `PreferenceReset` compares with this list.
    static let resetMarks = ["glyvox.legacyDefaultsImported": true, AppSettings.refinementStartsOffKey: true,
                             AppSettings.speechModelsKeptKey: true, AppSettings.soleSpeechModelsNamedKey: true]

    /// Says nothing about whether it worked: the app resets through `PreferenceReset`, which looks.
    static func resetPreferences(in defaults: UserDefaults, domains: [String]) {
        for domain in domains {
            defaults.removePersistentDomain(forName: domain)
            defaults.setPersistentDomain(resetMarks, forName: domain)
        }
    }

    /// Metadata-only enumeration, never a password read. Every account under
    /// the app's current and legacy services is removed.
    public static func removeProviderCredentials() throws {
        try ProviderCredentialRemoval().run()
    }

    public static func removeAppCaches() throws {
        let manager = FileManager.default
        guard let cacheRoot = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        for domain in preferenceDomains {
            let url = cacheRoot.appendingPathComponent(domain, isDirectory: true)
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
        }
        URLCache.shared.removeAllCachedResponses()
    }

    public static func resetPermissions(bundleID: String) async throws {
        guard preferenceDomains.contains(bundleID) else { throw CleanupError.unsafeRoot }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "All", bundleID]
        let output = try await CLIProcess.run(process, input: "", timeout: 10)
        guard output.status == 0 else {
            throw PermissionResetError(message: FailureText.sentences(String(localized: "macOS could not reset this app’s permissions.", bundle: .module), output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
    }
}

public struct PermissionResetError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Narrow Security seam: tests inject metadata and deletion results, with no
/// access to any real service. Current and legacy keys are removed together.
struct ProviderCredentialRemoval {
    var services = [AppIdentity.legacyBundleID, Keychain.service, AppIdentity.bundleID + ".provider-keys"]
    var list: ([String: Any]) -> (OSStatus, Any?) = { query in
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }
    var remove: ([String: Any]) -> OSStatus = { SecItemDelete($0 as CFDictionary) }
    /// Lists every service again after deleting: what is left, or came in meanwhile, goes in a second
    /// round, and Reset is not done while anything stays (AD-346).
    func run() throws {
        try CredentialStore.withInteraction(false) {
            for service in services {
                if try removeAll(of: service), try removeAll(of: service), try !accounts(of: service).isEmpty {
                    throw PermissionResetError(message: String(localized: "Some provider keys are still in the Keychain. Choose Retry to remove them again.", bundle: .module))
                }
            }
        }
    }

    /// False when there was nothing to remove.
    private func removeAll(of service: String) throws -> Bool {
        let accounts = try accounts(of: service)
        for account in accounts {
            var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
            // An item without an account is found by its service, which is Glyvox's own.
            if let account { query[kSecAttrAccount as String] = account }
            let status = remove(query)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw refused(status) }
        }
        return !accounts.isEmpty
    }

    private func accounts(of service: String) throws -> [String?] {
        let (status, result) = list([kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: service,
                                     kSecMatchLimit as String: kSecMatchLimitAll,
                                     kSecReturnAttributes as String: true])
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw refused(status) }
        let rows = result as? [[String: Any]] ?? (result as? [String: Any]).map { [$0] } ?? []
        return rows.map { $0[kSecAttrAccount as String] as? String }
    }

    private func refused(_ status: OSStatus) -> PermissionResetError {
        PermissionResetError(message: String(localized: "Some provider keys could not be removed (Keychain status \(status)). Completed removals stay removed; unlock Keychain and retry.", bundle: .module))
    }
}

#endif
