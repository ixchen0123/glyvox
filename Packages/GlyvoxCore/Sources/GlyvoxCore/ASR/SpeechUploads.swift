import Foundation
import Synchronization

/// What one section of a transcript still has to send to its online service (AD-423). Stopping a
/// section that was sent completely only makes Resume pay for the same audio again, so a dictation
/// lets it finish. It also keeps whether the service may charge for the section, which decides
/// whether the queue may send it again by itself (AD-431). `TranscriptionHTTP` reports here.
final class SpeechUploads: Sendable {
    @TaskLocal static var current: SpeechUploads?

    private struct State {
        /// Requests whose audio is still on its way.
        var sending = Set<UUID>()
        var hasSent = false
        /// Requests the service may charge for: it has the whole recording, or was told to transcribe
        /// one it stores, and did not refuse.
        var chargeable = Set<UUID>()
        var retryAfter: TimeInterval?
        var hasLostJob = false
        var canBeHeld = true
        var isHeld = false
        var hasRefused = false
        var whenHeld: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())

    /// Whether a job that ended without text may be replaced by another one, which may cost again. Only
    /// when a person asked for this try (AD-431).
    let mayOrderAgain: Bool
    init(mayOrderAgain: Bool = true) { self.mayOrderAgain = mayOrderAgain }

    /// Lets the service finish and sends nothing more. False, and nothing changes, unless everything
    /// begun so far was sent.
    func hold() -> Bool {
        let (isHeld, action) = state.withLock { state -> (Bool, (@Sendable () -> Void)?) in
            guard state.canBeHeld, state.hasSent, state.sending.isEmpty else { return (false, nil) }
            state.isHeld = true
            defer { state.whenHeld = nil }
            return (true, state.whenHeld)
        }
        action?()
        return isHeld
    }

    /// For a server that a dictation may need itself: `hold()` is refused, so the section is stopped.
    func neverHold() { state.withLock { $0.canBeHeld = false } }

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

    /// The service has all of at least one request.
    var hasSent: Bool { state.withLock { $0.hasSent } }

    /// False only when nothing sent so far can cost anything: no request had left this Mac completely,
    /// or the service refused it before it made a job. Anything less certain counts as charged.
    var mayHaveCharged: Bool { state.withLock { !$0.chargeable.isEmpty || !$0.sending.isEmpty } }

    /// How long the service asked to wait, in seconds, with its last answer.
    var retryAfter: TimeInterval? { state.withLock { $0.retryAfter } }
    func asksToWait(_ seconds: TimeInterval?) { state.withLock { $0.retryAfter = seconds } }

    /// The service no longer has the job or file it was asked about. The same status, 404, for a request
    /// that starts something means that the model or the address is wrong.
    var hasLostJob: Bool { state.withLock { $0.hasLostJob } }
    func lostJob() { state.withLock { $0.hasLostJob = true } }

    /// Before a request that carries audio. Throws `CancellationError` once the section is held.
    func begin() throws -> UUID {
        try state.withLock { state in
            guard !state.isHeld else { state.hasRefused = true; throw CancellationError() }
            let id = UUID()
            state.sending.insert(id)
            state.retryAfter = nil; state.hasLostJob = false
            return id
        }
    }

    /// Before a request that has the service transcribe a recording it already stores, and for a job
    /// made earlier. It carries no audio, so it does not count for `hold()`.
    @discardableResult
    func order() -> UUID {
        state.withLock { state in
            let id = UUID()
            state.chargeable.insert(id)
            state.retryAfter = nil; state.hasLostJob = false
            return id
        }
    }

    /// The whole request has left this Mac.
    func sent(_ id: UUID) {
        state.withLock { state in
            guard state.sending.remove(id) != nil else { return }
            state.hasSent = true
            state.chargeable.insert(id)
        }
    }

    /// Nothing is charged for this request: it was refused, only stored the recording or never arrived.
    func isFree(_ id: UUID) { _ = state.withLock { $0.chargeable.remove(id) } }

    /// The request is over. One that never sent everything is no longer waited for.
    func ended(_ id: UUID) { _ = state.withLock { $0.sending.remove(id) } }
}
