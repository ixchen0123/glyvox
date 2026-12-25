import Foundation

/// The time iOS grants an app to finish its work after it leaves the screen (AD-262),
/// about half a minute. Every piece of work holds its own grant and always gives it back:
/// when it ends, when the user cancels it, or when iOS says the time is up. The app
/// connects this to UIKit; tests connect a fake.
@MainActor
public final class BackgroundTime {
    /// Asks for time; nil when iOS grants none. iOS calls the handler when time runs out
    /// and suspends the app once the grant is given back.
    private let request: @MainActor (_ expired: @escaping @MainActor @Sendable () -> Void) -> Int?
    private let giveBack: @MainActor (Int) -> Void
    private var grants: [UUID: Int] = [:]

    public init(request: @escaping @MainActor (_ expired: @escaping @MainActor @Sendable () -> Void) -> Int?,
                giveBack: @escaping @MainActor (Int) -> Void) {
        self.request = request
        self.giveBack = giveBack
    }

    /// Runs `body` with a grant. `expired` has to leave the work in a safe state before it
    /// returns: the app may be suspended, and closed, right after it.
    public func hold(_ work: UUID, expired: @escaping @MainActor @Sendable () -> Void,
                     while body: @MainActor () async -> Void) async {
        begin(work, expired: expired)
        defer { end(work) }
        await body()
    }

    /// Asks again for work that already gave its grant back; one that still has it keeps it.
    public func begin(_ work: UUID, expired: @escaping @MainActor @Sendable () -> Void) {
        guard grants[work] == nil else { return }
        grants[work] = request { [weak self] in
            expired()
            self?.end(work)
        }
    }

    public func end(_ work: UUID) {
        if let grant = grants.removeValue(forKey: work) { giveBack(grant) }
    }
}
