import Foundation
import LocalAuthentication
import Security

/// Login-keychain credentials. Passive access never opens an authorization dialog.
public enum Keychain {
    public static let service = AppIdentity.bundleID
    public static let didChange = Notification.Name("glyvox.credentialsChanged")
    public enum Presence: Sendable { case saved, missing, unavailable }

    public enum AccessError: Error, LocalizedError, Equatable, Sendable {
        case authorizationRequired
        case failure(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .authorizationRequired:
                return String(localized: "Your saved API key needs access approval. Open Models and choose Allow Access for this provider.", bundle: .module)
            case .failure(let status):
                return FailureText.adding("Keychain \(status)", to: String(localized: "Could not access Keychain. Your saved key has not been removed. Try again.", bundle: .module))
            }
        }
    }

    /// A fresh production seam per call: its closures only call Security.framework,
    /// and a value (not a shared static) needs no Sendable stored state.
    private static var store: CredentialStore { CredentialStore() }

    /// Compatibility convenience for callers that only need an optional value.
    public static func get(_ account: String) -> String? { try? read(account) }

    /// Only a deliberate Allow access action may pass true. No migration writes
    /// happen during passive reads. Legacy keys stay usable until explicit import.
    public static func read(_ account: String, allowInteraction: Bool = false) throws -> String? {
        let value = try store.read(account, allowInteraction: allowInteraction)
        if allowInteraction { changed(account) }
        return value
    }

    /// Metadata only, never decrypts a password or attempts migration.
    public static func presence(_ account: String) -> Presence { store.presence(account) }

    @discardableResult
    public static func set(_ value: String, for account: String, allowInteraction: Bool = true) -> Bool {
        let ok = value.isEmpty ? store.delete(account, allowInteraction: allowInteraction)
            : store.set(value, for: account, allowInteraction: allowInteraction)
        if ok { changed(account) }
        return ok
    }

    @discardableResult
    public static func delete(_ account: String) -> Bool {
        let ok = store.delete(account)
        if ok { changed(account) }
        return ok
    }

    /// Gives keys saved before AD-367 the access new ones get, in place: no value is read, and a key
    /// that cannot be changed now stays as it was. False when one is left for another try.
    /// The Mac's file-based items have no such access, so nothing happens there.
    public static func keepReadableWhileLocked() -> Bool { store.adoptAccessibility() }

    private static func changed(_ account: String) {
        NotificationCenter.default.post(name: didChange, object: account)
    }
}

/// Test seam around Security.framework; contains the migration and failure rules.
struct CredentialStore {
    var copy: ([String: Any]) -> (OSStatus, Any?) = { query in
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item)
    }
    var add: ([String: Any]) -> OSStatus = { SecItemAdd($0 as CFDictionary, nil) }
    var update: ([String: Any], [String: Any]) -> OSStatus = { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) }
    var remove: ([String: Any]) -> OSStatus = { SecItemDelete($0 as CFDictionary) }
    /// When a saved key can be read. A dictation goes on after the iPhone is locked, so there a key
    /// is readable once the iPhone was unlocked after starting, and never leaves it in a backup
    /// (AD-367). Nil on the Mac, whose items carry no such attribute.
    var accessibility: String? = CredentialStore.platformAccessibility
    #if os(iOS)
    static let platformAccessibility: String? = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
    #else
    static let platformAccessibility: String? = nil
    #endif

    // Two layers keep passive access silent. Every non-interactive query carries
    // an LAContext with `interactionNotAllowed`, the supported SecItem control,
    // which data-protection items and authentication-UI prompts honor. The
    // file-based login keychain, where these items live, ignores it for ACL
    // dialogs (FB16959400), so its process-wide switch is still scoped here and
    // every operation using it is serialized. That switch has no non-deprecated
    // replacement for file-based items; the warning is silenced only on this
    // function. See docs/keychain-access.md.
    private static let lock = NSRecursiveLock()

    @diagnose(DeprecatedDeclaration, as: ignored)
    static func withInteraction<T>(_ allowed: Bool, operation: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        #if os(macOS)
        var previous: DarwinBoolean = false
        try check(SecKeychainGetUserInteractionAllowed(&previous))
        try check(SecKeychainSetUserInteractionAllowed(allowed))
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        #endif
        // iOS has only the data protection keychain, which never shows a dialog.
        return try operation()
    }

    func presence(_ account: String) -> Keychain.Presence {
        guard !account.isEmpty else { return .missing }
        do {
            return try Self.withInteraction(false) {
                for service in [Keychain.service, AppIdentity.legacyBundleID] {
                    var query = match(account, service: service, allowInteraction: false)
                    query[kSecReturnAttributes as String] = true
                    query[kSecMatchLimit as String] = kSecMatchLimitOne
                    let (status, _) = copy(query)
                    if status == errSecSuccess { return .saved }
                    if status != errSecItemNotFound { return .unavailable }
                }
                return .missing
            }
        } catch { return .unavailable }
    }

    func read(_ account: String, allowInteraction: Bool = false) throws -> String? {
        guard !account.isEmpty else { return nil }
        return try Self.withInteraction(allowInteraction) {
            if let current = try read(account, service: Keychain.service, allowInteraction: allowInteraction) { return current }
            // Only errSecItemNotFound reaches here. Denied/locked/current errors
            // must never fall through to a stale credential or overwrite it.
            guard let legacy = try read(account, service: AppIdentity.legacyBundleID, allowInteraction: allowInteraction) else { return nil }
            if allowInteraction {
                var attrs = match(account, service: Keychain.service)
                attrs[kSecValueData as String] = Data(legacy.utf8)
                attrs.merge(access) { _, new in new }
                let status = add(attrs)
                if status == errSecDuplicateItem {
                    return try read(account, service: Keychain.service, allowInteraction: allowInteraction)
                }
                try Self.check(status)
            }
            return legacy
        }
    }

    private func read(_ account: String, service: String, allowInteraction: Bool) throws -> String? {
        var query = match(account, service: service, allowInteraction: allowInteraction)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, item) = copy(query)
        if status == errSecItemNotFound { return nil }
        try Self.check(status)
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw Keychain.AccessError.failure(errSecDecode)
        }
        return value
    }

    func set(_ value: String, for account: String, allowInteraction: Bool = true) -> Bool {
        guard !account.isEmpty else { return false }
        return (try? Self.withInteraction(allowInteraction) {
            let values = access.merging([kSecValueData as String: Data(value.utf8)]) { _, new in new }
            let status = update(match(account, service: Keychain.service, allowInteraction: allowInteraction), values)
            if status == errSecSuccess { return true }
            guard status == errSecItemNotFound else { return false }
            // Add takes item attributes, not a search context.
            return add(match(account, service: Keychain.service).merging(values) { _, new in new }) == errSecSuccess
        }) ?? false
    }

    private var access: [String: Any] { accessibility.map { [kSecAttrAccessible as String: $0] } ?? [:] }

    /// An update changes the attribute of the item that is there. Deleting and adding again could
    /// lose the key between the two.
    func adoptAccessibility() -> Bool {
        guard let accessibility else { return true }
        return (try? Self.withInteraction(false) {
            let (status, found) = copy([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Keychain.service,
                                        kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll])
            if status == errSecItemNotFound { return true }
            guard status == errSecSuccess, let items = found as? [[String: Any]] else { return false }
            return items.filter { $0[kSecAttrAccessible as String] as? String != accessibility }.reduce(true) { done, item in
                guard let account = item[kSecAttrAccount as String] as? String else { return false }
                let status = update(match(account, service: Keychain.service, allowInteraction: false), access)
                // Removed by the person meanwhile.
                return (status == errSecSuccess || status == errSecItemNotFound) && done
            }
        }) ?? false
    }

    func delete(_ account: String, allowInteraction: Bool = true) -> Bool {
        guard !account.isEmpty else { return false }
        return (try? Self.withInteraction(allowInteraction) {
            // Remove legacy first. If approval is denied, keep the current key;
            // otherwise a later read could resurrect the old legacy credential.
            for service in [AppIdentity.legacyBundleID, Keychain.service] {
                let status = remove(match(account, service: service, allowInteraction: allowInteraction))
                guard status == errSecSuccess || status == errSecItemNotFound else { return false }
            }
            return true
        }) ?? false
    }

    /// Items stay in the file-based login keychain: `kSecUseDataProtectionKeychain`
    /// is deliberately unset, because existing items and their ACLs live there.
    /// Searches made without interaction carry a context that forbids UI.
    private func match(_ account: String, service: String, allowInteraction: Bool = true) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account]
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        return query
    }

    private static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw Keychain.AccessError.authorizationRequired
        default: throw Keychain.AccessError.failure(status)
        }
    }
}
