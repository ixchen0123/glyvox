#if os(macOS)
import Foundation
import Network

/// The system's own view of this Mac's network (AD-264). Reads state only; sends nothing.
/// Only a certain "no network" counts: an unstable network, or no answer, is online.
struct NetworkPath: Sendable {
    /// Whether the system reports no network at all: its state now, then every change.
    let offline: @Sendable () -> AsyncStream<Bool>
    /// How long the first answer may take.
    var answerSeconds: TimeInterval = 1
    /// How long a loss has to last. Changing Wi-Fi networks drops the path for a moment.
    var lossSeconds: TimeInterval = 1

    static let system = NetworkPath {
        AsyncStream { continuation in
            let watch = Task {
                for await path in NWPathMonitor() { continuation.yield(path.status == .unsatisfied) }
                continuation.finish()
            }
            continuation.onTermination = { _ in watch.cancel() }
        }
    }

    func isOffline() async -> Bool {
        let offline = self.offline
        let state = try? await OperationDeadline.run(seconds: answerSeconds) {
            for await state in offline() { return state }
            return false
        }
        return state ?? false
    }

    /// Runs `work` unless there is no network, and cancels it once the network has been
    /// gone for `lossSeconds` without a break. Both throw `RefinerError.offline`.
    func run<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        if await isOffline() { throw RefinerError.offline }
        return try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await work() }
            group.addTask {
                await waitForLoss()
                try Task.checkCancellation()
                throw RefinerError.offline
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }

    /// Returns after a lasting loss, or when cancelled.
    private func waitForLoss() async {
        let (losses, lost) = AsyncStream<Void>.makeStream()
        let watch = Task {
            var countdown: Task<Void, Never>?
            for await isOffline in offline() {
                if !isOffline {
                    countdown?.cancel()
                    countdown = nil
                } else if countdown == nil {
                    countdown = Task {
                        do { try await Task.sleep(for: .seconds(lossSeconds)) } catch { return }
                        lost.yield()
                    }
                }
            }
            countdown?.cancel()
        }
        defer { watch.cancel() }
        for await _ in losses { return }
    }
}

#endif
