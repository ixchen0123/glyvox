import GlyvoxCore
import Foundation

/// Moves keys saved by earlier versions to the access that lets a dictation finish after the iPhone
/// is locked (AD-367). Runs while Glyvox is in front, when every key can be changed, and again the
/// next time if one could not.
@MainActor
final class KeyProtection {
    private let move: @Sendable () -> Bool
    private var isDone: Bool
    private var pass: Task<Void, Never>?

    /// Tests pass a stand-in for the Keychain.
    init(move: @escaping @Sendable () -> Bool) {
        self.move = move
        isDone = false
    }

    convenience init() {
        self.init(move: { Keychain.keepReadableWhileLocked() })
        #if DEBUG
        isDone = DebugLaunch.leavesKeysAlone
        #endif
    }

    @discardableResult
    func run() -> Task<Void, Never>? {
        guard !isDone, pass == nil else { return pass }
        let move = move
        pass = Task {
            isDone = await Task.detached(priority: .utility) { move() }.value
            pass = nil
        }
        return pass
    }
}
