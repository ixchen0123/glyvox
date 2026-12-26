import Foundation
import Synchronization

/// What one section of a transcript still has to send to its online service (AD-423). Stopping a
/// section that was sent completely only makes Resume pay for the same audio again, so a dictation
/// lets it finish. `TranscriptionHTTP.upload` reports here.
final class SpeechUploads: Sendable {
    @TaskLocal static var current: SpeechUploads?

    private struct State {
        /// Requests whose audio is still on its way.
        var sending = Set<UUID>()
        var hasSent = false
        var isHeld = false
        var hasRefused = false
        var whenHeld: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())

    /// Lets the service finish and sends nothing more. False, and nothing changes, unless everything
    /// begun so far was sent.
    func hold() -> Bool {
        let (isHeld, action) = state.withLock { state -> (Bool, (@Sendable () -> Void)?) in
            guard state.hasSent, state.sending.isEmpty else { return (false, nil) }
            state.isHeld = true
            defer { state.whenHeld = nil }
            return (true, state.whenHeld)
        }
        action?()
        return isHeld
    }

    /// Runs `action` once, as soon as the section is held.
    func whenHeld(_ action: @escaping @Sendable () -> Void) {
        let isHeld = state.withLock { state in
            if !state.isHeld { state.whenHeld = action }
            return state.isHeld
        }
        if isHeld { action() }
    }

    /// The service wanted more audio than it had when the section was held, so the section starts over.
    var hasRefused: Bool { state.withLock { $0.hasRefused } }

    /// The service has all of at least one request, and may charge for it.
    var hasSent: Bool { state.withLock { $0.hasSent } }

    /// Before a request that carries audio. Throws `CancellationError` once the section is held.
    func begin() throws -> UUID {
        try state.withLock { state in
            guard !state.isHeld else { state.hasRefused = true; throw CancellationError() }
            let id = UUID()
            state.sending.insert(id)
            return id
        }
    }

    /// The whole request has left this Mac.
    func sent(_ id: UUID) {
        state.withLock { if $0.sending.remove(id) != nil { $0.hasSent = true } }
    }

    /// The request is over. One that never sent everything is no longer waited for.
    func ended(_ id: UUID) { _ = state.withLock { $0.sending.remove(id) } }
}
