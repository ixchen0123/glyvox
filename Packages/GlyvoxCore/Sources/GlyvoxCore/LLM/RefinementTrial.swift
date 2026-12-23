#if os(macOS)
import Foundation

/// One sample request to a refinement provider. Settings' Test and guided setup
/// (AD-244) judge the answer the same way; setup also needs a plain reason when it
/// fails, because it saves the choice only after a good answer.
public struct RefinementTrial: Sendable {
    public struct Answer: Sendable {
        /// The checked text, as dictation would deliver it before the dictionary.
        public let text: String
        public let result: RefineResult
    }

    public enum Failure: String, Error, Sendable, CaseIterable {
        case offline, limitReached, signedOut, timedOut
        /// Every other reason, including the ones nobody can tell apart.
        case unavailable
    }

    /// The provider answered, but dictation would discard the answer.
    public struct Rejected: Error, LocalizedError {
        public let violation: RefinementFidelity.Violation
        public var errorDescription: String? { violation.message }
    }

    /// Together with the one-second network checks before and after, the minute setup promises.
    static let requestSeconds: TimeInterval = 53
    static let loginSeconds: TimeInterval = 5

    var requestSeconds = RefinementTrial.requestSeconds
    private let makeRefiner: @Sendable (LLMConfig) async -> (any Refiner)?
    private let isOffline: @Sendable () async -> Bool
    private let isSignedOut: @Sendable (LLMConfig) async -> Bool

    public init(makeRefiner: @escaping @Sendable (LLMConfig) async -> (any Refiner)?,
                isOffline: @escaping @Sendable () async -> Bool,
                isSignedOut: @escaping @Sendable (LLMConfig) async -> Bool) {
        self.makeRefiner = makeRefiner
        self.isOffline = isOffline
        self.isSignedOut = isSignedOut
    }

    public init(factory: EngineFactory) {
        self.init(makeRefiner: { await factory.refiner(for: $0) },
                  isOffline: { await NetworkPath.system.isOffline() },
                  isSignedOut: { await Self.toolIsSignedOut($0) })
    }

    /// Sends `request` and applies the check dictation applies, so a provider that
    /// writes its reasoning into the answer fails here instead of looking healthy.
    public static func answer(from refiner: any Refiner, to request: RefineRequest) async throws -> Answer {
        let result = try await refiner.refine(request)
        let mayTranslate = !request.profile.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let checked = RefinementFidelity.check(output: result.text, transcript: request.transcript, recentDictations: [],
                                               allowsLanguageChange: mayTranslate)
        if let violation = checked.violation { throw Rejected(violation: violation) }
        return Answer(text: checked.text, result: result)
    }

    /// Tries `config` once, never again by itself. Throws a `Failure`, or
    /// `CancellationError` when the user cancelled. Finding the model and checking the
    /// tool's version count toward the time limit.
    public func run(_ config: LLMConfig, request: RefineRequest) async throws -> Answer {
        // A provider on this Mac works without a network.
        if !config.runsOnThisMac, await isOffline() { throw Failure.offline }
        try Task.checkCancellation()
        let make = makeRefiner
        do {
            return try await OperationDeadline.run(seconds: requestSeconds) {
                guard let refiner = await make(config) else { throw RefinerError.invalidResponse }
                return try await Self.answer(from: refiner, to: request)
            }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            let reason = await self.reason(for: error, config)
            try Task.checkCancellation()
            throw reason
        }
    }

    /// Most certain reason first: a Mac without a network cannot say anything about
    /// the account, and a signed-out tool may only have run into the time limit.
    private func reason(for error: any Error, _ config: LLMConfig) async -> Failure {
        if case RefinerError.offline = error { return .offline }
        if !config.runsOnThisMac, await isOffline() { return .offline }
        if case RefinerError.http(status: 429, body: _) = error { return .limitReached }
        // It answered, so it is signed in.
        if error is Rejected { return .unavailable }
        if await isSignedOut(config) { return .signedOut }
        if case RefinerError.timeout = error { return .timedOut }
        return .unavailable
    }

    private static func toolIsSignedOut(_ config: LLMConfig) async -> Bool {
        guard let tool = config.kind.cliTool, let executable = config.cliExecutable else { return false }
        let answer = try? await OperationDeadline.run(seconds: loginSeconds) {
            await CLIRefiner.isSignedOut(tool: tool, executable: executable)
        }
        return answer ?? false
    }
}

#endif
