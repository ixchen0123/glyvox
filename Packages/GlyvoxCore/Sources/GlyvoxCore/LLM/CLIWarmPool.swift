#if os(macOS)
// Subscription CLIs run as subprocesses; macOS only.

import Foundation
import os

/// A Claude Code process started while the user is still speaking, waiting on
/// stdin for the transcript. Session setup and auth (~1.3 s) then overlap with
/// recording and transcription instead of being paid after them.
final class CLISession: Sendable {
    let key: String
    /// The tool, model and speed for the log. The key holds the path of the tool.
    let label: String
    private let process = Process()
    private let stdin = Pipe(), stdout = Pipe()
    private let control = RunCancellation()
    private let tools: CLIToolProcesses
    private let log = Logger(subsystem: AppIdentity.logSubsystem, category: "cli")

    init(key: String, label: String = "", executable: String, arguments: [String], environment: [String: String], workDir: URL,
         tools: CLIToolProcesses = .shared) throws {
        self.key = key
        self.label = label
        self.tools = tools
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = workDir
        process.standardInput = stdin
        process.standardOutput = stdout
        // Never read, so a pipe here could fill and stall the session.
        process.standardError = FileHandle.nullDevice
        try control.start(process, in: tools)
    }

    var isAlive: Bool { process.isRunning }

    /// Sends one user message and reads stream-json lines until the result arrives.
    func send(_ text: String, timeout: TimeInterval) throws -> String {
        defer { stop() }
        try control.checkCancellation()
        let message: [String: Any] = [
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": text]]],
        ]
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(0x0A)
        var result: String?
        try CLIProcess.exchange(process, stdin: stdin.fileHandleForWriting,
                                stdout: stdout.fileHandleForReading, input: line,
                                timeout: timeout, control: control) { lineData in
            if let failure = CLIRefiner.limitFailure(in: lineData, fromStderr: false, tool: .claudeCode) {
                throw failure
            }
            guard let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  object["type"] as? String == "result" else { return false }
            result = try CLIRefiner.claudeResult(from: object, line: lineData)
            return true
        }
        guard let result else { throw RefinerError.invalidResponse }
        return result
    }

    func stop() {
        control.cancel()
        tools.stop(process)
    }

    deinit { stop() }
}

/// Holds at most one warm session, for the engine the next dictation will use.
public actor CLIWarmPool {
    public static let shared = CLIWarmPool()
    private var session: CLISession?
    private var owner: UUID?
    private var startedAt = Date.distantPast
    /// An unowned session waiting this long is stale (nobody is recording for it).
    private let maxIdle: TimeInterval
    /// A session owned by a recording lives as long as that recording can:
    /// the 600-second cap plus final ASR. Its owner discards it explicitly on
    /// completion, cancellation, skipped refinement or failure.
    private let maxOwnedAge: TimeInterval
    private let now: @Sendable () -> Date
    public static let ownedSessionProcessingSeconds: TimeInterval = 300

    init(maxIdle: TimeInterval = 180,
         maxOwnedAge: TimeInterval = TimeInterval(SpeechInputLimits.recordingSecondsRange.upperBound) + CLIWarmPool.ownedSessionProcessingSeconds,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.maxIdle = maxIdle
        self.maxOwnedAge = maxOwnedAge
        self.now = now
    }

    private let log = Logger(subsystem: AppIdentity.logSubsystem, category: "cli")

    func prewarm(key: String, owner requestedOwner: UUID? = nil, make: () throws -> CLISession) {
        guard !Task.isCancelled else { return }
        discardIfStale()
        guard session?.key != key || owner != requestedOwner else { return }
        session?.stop()
        session = nil
        owner = nil
        do {
            let pending = try make()
            guard !Task.isCancelled else { pending.stop(); return }
            session = pending
            owner = requestedOwner
            startedAt = now()
            log.notice("warm: session started \(pending.label, privacy: .public)")
        } catch {
            log.error("warm: could not start session: \(LogText.code(error), privacy: .public)")
        }
    }

    func take(key: String, label: String = "", owner requestedOwner: UUID? = nil) -> CLISession? {
        discardIfStale()
        guard let current = session, current.key == key, owner == requestedOwner, current.isAlive else {
            let sameKey = session?.key == key
            log.notice("warm: miss (have=\(self.session?.label ?? "none", privacy: .public) alive=\(self.session?.isAlive ?? false, privacy: .public) want=\(label, privacy: .public) sameKey=\(sameKey, privacy: .public))")
            return nil
        }
        log.notice("warm: hit")
        session = nil
        owner = nil
        return current
    }

    func discard(owner requestedOwner: UUID) {
        guard owner == requestedOwner else { return }
        session?.stop()
        session = nil
        owner = nil
    }

    public func shutdown() {
        session?.stop()
        session = nil
        owner = nil
    }

    private func discardIfStale() {
        guard let current = session else { return }
        let limit = owner == nil ? maxIdle : maxOwnedAge
        if !current.isAlive || now().timeIntervalSince(startedAt) > limit {
            current.stop()
            session = nil
            owner = nil
        }
    }
}

#endif
