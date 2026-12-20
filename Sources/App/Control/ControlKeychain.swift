import Foundation
import GlyvoxCore
import Synchronization

/// The saved provider keys, for commands. Every call forbids Keychain prompts: an item
/// that would ask reads as locked. Isolated data gets its own keys in memory and never
/// looks at the user's Keychain.
struct ControlKeychain: Sendable {
    enum State: String, Sendable { case saved, missing, locked }

    let state: @Sendable (_ account: String) -> State
    let read: @Sendable (_ account: String) throws -> String?
    /// An empty value deletes the key. False when nothing was changed.
    let write: @Sendable (_ value: String, _ account: String) -> Bool

    static let system = ControlKeychain(
        state: { account in
            switch Keychain.presence(account) {
            case .saved: .saved
            case .missing: .missing
            case .unavailable: .locked
            }
        },
        read: { try Keychain.read($0, allowInteraction: false) },
        write: { Keychain.set($0, for: $1, allowInteraction: false) }
    )

    static func memory() -> ControlKeychain {
        let keys = MemoryKeys()
        return ControlKeychain(
            state: { account in keys.values.withLock { $0[account] } == nil ? .missing : .saved },
            read: { account in keys.values.withLock { $0[account] } },
            write: { value, account in
                keys.values.withLock { $0[account] = value.isEmpty ? nil : value }
                return true
            }
        )
    }

    private final class MemoryKeys: Sendable {
        let values = Mutex<[String: String]>([:])
    }
}
