import Foundation
import Synchronization

/// Bounds a whole operation, including dependencies that ignore cancellation.
/// Late results are discarded; the losing task is cancelled, never awaited.
public enum OperationDeadline {
    /// Time asleep does not count: work on this Mac stands still meanwhile and goes on afterwards, so
    /// a limit that ran on would end it the moment the Mac wakes (AD-410). A request to a provider ends
    /// through `HTTPDeadline`, which does count it, since its connection is gone by then.
    public static let sleep = sleeping { try await Task.sleep(for: .seconds($0), clock: .suspending) }

    /// The most that one interruption takes from a limit.
    static let longestStep: TimeInterval = 5

    /// Waits in short steps, each of which starts only once the one before it is over. iOS stops an
    /// app soon after it leaves the screen, while the clock runs on as long as the iPhone is awake.
    /// One long wait would then be over as soon as the app continues, before its work is (AD-419).
    static func sleeping(_ step: @escaping @Sendable (TimeInterval) async throws -> Void) -> @Sendable (TimeInterval) async throws -> Void {
        { seconds in
            var remaining = seconds
            repeat {
                let next = min(remaining, longestStep)
                try await step(next)
                remaining -= next
            } while remaining > 0
        }
    }

    public static func run<Value: Sendable>(seconds: TimeInterval,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = OperationDeadline.sleep,
        operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let race = DeadlineRace<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.attach(continuation)
                let work = Task {
                    do {
                        try Task.checkCancellation()
                        race.finish(.success(try await operation()))
                    } catch { race.finish(.failure(error)) }
                }
                let timer = Task {
                    do {
                        try await sleep(max(0, seconds))
                        race.finish(.failure(RefinerError.timeout))
                    } catch {}
                }
                race.own([work, timer])
            }
        } onCancel: { race.finish(.failure(CancellationError())) }
    }
}

private final class DeadlineRace<Value: Sendable>: Sendable {
    private struct State {
        var result: Result<Value, Error>?
        var continuation: CheckedContinuation<Value, Error>?
        var tasks: [Task<Void, Never>] = []
    }
    private let state = Mutex(State())

    func attach(_ value: CheckedContinuation<Value, Error>) {
        let finished = state.withLock { state -> Result<Value, Error>? in
            if let result = state.result { return result }
            state.continuation = value
            return nil
        }
        if let finished { value.resume(with: finished) }
    }

    func own(_ work: [Task<Void, Never>]) {
        let finished = state.withLock { state in
            if state.result != nil { return true }
            state.tasks = work
            return false
        }
        if finished { work.forEach { $0.cancel() } }
    }

    func finish(_ value: Result<Value, Error>) {
        let pending = state.withLock { state -> (CheckedContinuation<Value, Error>?, [Task<Void, Never>]) in
            guard state.result == nil else { return (nil, []) }
            state.result = value
            defer { state.continuation = nil; state.tasks = [] }
            return (state.continuation, state.tasks)
        }
        pending.1.forEach { $0.cancel() }
        pending.0?.resume(with: value)
    }
}
