#if os(macOS)
// Subprocesses exist only on macOS.

import Darwin
import Foundation
import os
import Synchronization

/// Process plumbing shared by CLI refinement, warm sessions and model discovery.
/// Output is drained while the child runs (a full pipe cannot stall it), deadlines
/// are wall-clock, and a stopped child that lingers is killed.
enum CLIProcess {
    struct Output: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String
        let stdoutTruncated: Bool
        let stderrTruncated: Bool
    }

    enum Failure: Error, LocalizedError {
        case launchFailed(String)
        case pipeFailure
        case incompleteInput

        var errorDescription: String? {
            switch self {
            case .launchFailed(let reason): return String(localized: "Could not run the executable: \(reason.prefix(300))", bundle: .module)
            case .pipeFailure: return String(localized: "Could not communicate with the executable.", bundle: .module)
            case .incompleteInput: return String(localized: "The executable closed its input before all text was delivered.", bundle: .module)
            }
        }
    }

    /// Retain a prefix of each stream while still draining every byte from the child.
    static let outputLimit = 1_048_576

    /// SIGTERM now, SIGKILL one second later if the process is still running.
    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Runs `process` to completion with `input` on stdin. Cancelling the calling
    /// task, or reaching `timeout`, stops the process and throws. `watchLine` sees
    /// every complete stdout and stderr line as it arrives (with whether it came from
    /// stderr); an error it throws stops the process at once, since a CLI retrying a
    /// refused request would otherwise hold the dictation until the deadline.
    /// `tools` keeps track of a subscription tool, so quitting can stop it, and ends whatever
    /// the tool started along with it. Without it only the process itself is stopped.
    /// Something the process started can hold its output open after it has ended. With `outputGrace`
    /// the result waits only that long for it, stdout goes nowhere, and stderr stays readable until
    /// its last writer is done: a closed pipe would end that program (AD-360). nil reads both to their end.
    static func run(_ process: Process, input: String, timeout: TimeInterval, tools: CLIToolProcesses? = nil,
                    outputGrace: TimeInterval? = nil,
                    watchLine: (@Sendable (_ line: Data, _ fromStderr: Bool) throws -> Void)? = nil) async throws -> Output {
        try Task.checkCancellation()
        guard timeout.isFinite, timeout > 0 else { throw RefinerError.timeout }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let control = RunCancellation()
        return try await withTaskCancellationHandler {
            try await blocking {
                let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
                let handles = [stdin.fileHandleForReading, stdin.fileHandleForWriting,
                               stdout.fileHandleForReading, stdout.fileHandleForWriting,
                               stderr.fileHandleForReading, stderr.fileHandleForWriting]
                var openHandles = handles
                defer { openHandles.forEach { try? $0.close() } }
                process.standardInput = stdin
                process.standardOutput = outputGrace == nil ? stdout : FileHandle.nullDevice
                process.standardError = stderr
                // Keep the child's ends blocking. Only our three endpoints are nonblocking.
                let inputFD = stdin.fileHandleForWriting.fileDescriptor
                let outputFD = stdout.fileHandleForReading.fileDescriptor
                let errorFD = stderr.fileHandleForReading.fileDescriptor
                for descriptor in [inputFD, outputFD, errorFD] {
                    let flags = fcntl(descriptor, F_GETFL)
                    guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1 else {
                        throw Failure.pipeFailure
                    }
                }
                // Per-descriptor suppression avoids a process-wide SIGPIPE handler change.
                guard fcntl(inputFD, F_SETNOSIGPIPE, 1) != -1 else { throw Failure.pipeFailure }
                try checkDeadline(deadline, control: control)
                do {
                    try control.start(process, in: tools)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw Failure.launchFailed(error.localizedDescription)
                }
                defer { if let tools { tools.stop(process) } else { stop(process) } }
                let output = try pump(process, stdin: stdin.fileHandleForWriting,
                                      stdout: outputGrace == nil ? outputFD : -1, stderr: errorFD, input: Data(input.utf8),
                                      deadline: deadline, control: control, outputGrace: outputGrace, watchLine: watchLine)
                if outputGrace != nil {
                    openHandles.removeAll { $0 === stderr.fileHandleForReading }
                    discardRest(of: stderr.fileHandleForReading)
                }
                return output
            }
        } onCancel: {
            control.cancel()
        }
    }

    /// Reads and drops what is still written to `handle`, which is nonblocking, until every writer has
    /// closed it. Waits on no thread: the source holds itself and the handle until it is cancelled.
    private static func discardRest(of handle: FileHandle) {
        let descriptor = handle.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global(qos: .utility))
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 16_384)
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 || count < 0 && errno != EAGAIN && errno != EINTR { source.cancel() }
        }
        source.setCancelHandler { try? handle.close() }
        source.resume()
    }

    /// A prewarmed process shares the same bounded, simultaneous input/output pump.
    /// Finish as soon as its terminal JSON line arrives, even if it waits for more input.
    static func exchange(_ process: Process, stdin: FileHandle, stdout: FileHandle,
                         input: Data, timeout: TimeInterval, control: RunCancellation,
                         consumeLine: @escaping (Data) throws -> Bool) throws {
        guard timeout.isFinite, timeout > 0 else { throw RefinerError.timeout }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        for descriptor in [stdin.fileDescriptor, stdout.fileDescriptor] {
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1 else {
                throw Failure.pipeFailure
            }
        }
        guard fcntl(stdin.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw Failure.pipeFailure }
        _ = try pump(process, stdin: stdin, stdout: stdout.fileDescriptor, stderr: -1,
                     input: input, deadline: deadline, control: control, consumeLine: consumeLine)
    }

    private static func checkDeadline(_ deadline: TimeInterval, control: RunCancellation) throws {
        try control.checkCancellation()
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw RefinerError.timeout }
    }

    /// One owner for all file descriptors. A bounded poll loop avoids parked reader
    /// threads when an exited child leaves its pipes open in a descendant.
    private static func pump(_ process: Process, stdin: FileHandle, stdout: Int32, stderr: Int32,
                             input: Data, deadline: TimeInterval, control: RunCancellation,
                             outputGrace: TimeInterval? = nil,
                             consumeLine: ((Data) throws -> Bool)? = nil,
                             watchLine: ((Data, Bool) throws -> Void)? = nil) throws -> Output {
        var inputOpen = true, outputOpen = stdout >= 0, errorOpen = stderr >= 0
        var sent = 0
        var lineStart = 0
        var lineScan = 0
        var out = BoundedOutput(), err = BoundedOutput()
        var outWatch = LineScanner(), errWatch = LineScanner()
        var readsOutputUntil = TimeInterval.infinity
        while true {
            try checkDeadline(deadline, control: control)
            let running = process.isRunning
            if inputOpen && (sent == input.count || !running) {
                try? stdin.close()
                inputOpen = false
            }
            let now = ProcessInfo.processInfo.systemUptime
            if !running, let outputGrace { readsOutputUntil = min(readsOutputUntil, now + outputGrace) }
            if !running && (!outputOpen && !errorOpen || now >= readsOutputUntil) {
                if sent != input.count && process.terminationStatus == 0 { throw Failure.incompleteInput }
                return Output(status: process.terminationStatus,
                              stdout: String(decoding: out.data, as: UTF8.self),
                              stderr: String(decoding: err.data, as: UTF8.self),
                              stdoutTruncated: out.truncated, stderrTruncated: err.truncated)
            }

            var descriptors = [
                pollfd(fd: outputOpen ? stdout : -1, events: Int16(POLLIN), revents: 0),
                pollfd(fd: errorOpen ? stderr : -1, events: Int16(POLLIN), revents: 0),
                pollfd(fd: inputOpen ? stdin.fileDescriptor : -1, events: Int16(POLLOUT), revents: 0),
            ]
            let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            let milliseconds = Int32(min(50, ceil(remaining * 1_000)))
            let ready = poll(&descriptors, nfds_t(descriptors.count), milliseconds)
            if ready < 0 {
                if errno == EINTR { continue }
                throw Failure.pipeFailure
            }
            try checkDeadline(deadline, control: control)
            if descriptors[0].revents != 0 { outputOpen = try drain(stdout, into: &out) }
            if descriptors[1].revents != 0 { errorOpen = try drain(stderr, into: &err) }
            if let watchLine {
                while let line = outWatch.next(in: out.data) { try watchLine(line, false) }
                while let line = errWatch.next(in: err.data) { try watchLine(line, true) }
            }
            if inputOpen && descriptors[2].revents != 0 {
                let count = input.withUnsafeBytes { bytes in
                    Darwin.write(stdin.fileDescriptor, bytes.baseAddress!.advanced(by: sent), min(16_384, input.count - sent))
                }
                if count > 0 { sent += count }
                else if count < 0 && errno == EPIPE {
                    try? stdin.close()
                    inputOpen = false
                } else if count < 0 && errno != EAGAIN && errno != EINTR {
                    throw Failure.pipeFailure
                }
            }
            if let consumeLine {
                guard !out.truncated else { throw RefinerError.invalidResponse }
                while lineScan < out.data.count {
                    let index = lineScan
                    lineScan += 1
                    guard out.data[index] == 0x0A else { continue }
                    let line = out.data.subdata(in: lineStart..<index)
                    lineStart = lineScan
                    if try consumeLine(line) {
                        guard sent == input.count else { throw Failure.incompleteInput }
                        try checkDeadline(deadline, control: control)
                        return Output(status: 0, stdout: "", stderr: "", stdoutTruncated: false, stderrTruncated: false)
                    }
                }
            }
        }
    }

    /// Limit work per iteration too: endless output must not starve cancellation or stdin.
    private static func drain(_ descriptor: Int32, into output: inout BoundedOutput) throws -> Bool {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        for _ in 0..<16 {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return false }
            if count > 0 { output.append(buffer.prefix(count)); continue }
            if errno == EAGAIN { return true }
            if errno == EINTR { continue }
            throw Failure.pipeFailure
        }
        return true
    }

    /// Runs blocking pipe reads on a GCD thread instead of Swift's cooperative pool.
    static func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
        }
    }
}

/// The Claude Code and Codex processes Glyvox started, cold and warm, until each has really
/// ended together with everything it started: a cancelled request returns before a tool that
/// ignores the first signal is gone. Never holds a tool the user started (AD-279).
///
/// `Process` puts each child in a process group of its own, numbered after it, and what the
/// child starts joins that group. Signalling the group therefore reaches the tool's children,
/// even after the tool itself has gone, and nothing else. A child that leaves the group on
/// purpose (`setsid`) is out of reach.
final class CLIToolProcesses: Sendable {
    static let shared = CLIToolProcesses()
    private struct State {
        var isClosed = false
        var processes: [Process] = []
        var stopping: Set<pid_t> = []
    }
    private let state = Mutex(State())
    /// Seconds between asking a tool to end and ending it by force.
    private let grace: TimeInterval
    /// Whether `stop` also ends what a process started. Off for a person's script: what it leaves
    /// running on purpose goes on after it. `stopAll` always ends both, since a child that keeps
    /// the script's output open would hold back the text it was given.
    private let endsGroup: Bool

    init(grace: TimeInterval = 1, endsGroup: Bool = true) {
        self.grace = grace
        self.endsGroup = endsGroup
    }

    /// Launching and closing share one lock, so nothing starts behind `stopAll`. Whoever
    /// starts a tool also calls `stop` when done with it, even when it ended by itself.
    func start(_ process: Process) throws {
        try state.withLock { state in
            if state.isClosed { throw CancellationError() }
            try process.run()
            state.processes.append(process)
        }
    }

    /// Asks the tool and what it started to end, and ends what is left after `grace`.
    /// Does nothing for a process that is not in the list, so a number macOS has since
    /// given to someone else's process is never signalled.
    func stop(_ process: Process) { stop(process, withGroup: endsGroup) }

    private func stop(_ process: Process, withGroup: Bool) {
        let group = process.processIdentifier
        let begins = state.withLock { state in
            guard state.processes.contains(where: { $0 === process }) else { return false }
            guard Self.isAlive(process, withGroup: withGroup) else {
                state.processes.removeAll { $0 === process }
                return false
            }
            return state.stopping.insert(group).inserted
        }
        guard begins else { return }
        @Sendable func signal(_ number: Int32) { _ = withGroup ? killpg(group, number) : kill(group, number) }
        signal(SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
            if Self.isAlive(process, withGroup: withGroup) { signal(SIGKILL) }
            state.withLock { state in
                state.processes.removeAll { $0 === process }
                state.stopping.remove(group)
            }
        }
    }

    /// Returns once every process has ended or been killed, shortly after `grace` for one that ignores the first
    /// signal, or when the caller's own time limit cancels it. `closing` refuses later launches.
    func stopAll(closing: Bool) async {
        let processes = state.withLock { state in
            if closing { state.isClosed = true }
            return state.processes
        }
        for process in processes { stop(process, withGroup: true) }
        // Children of a script that `stop` was already ending are not waited for past its grace.
        while processes.contains(where: { process in
            Self.isAlive(process, withGroup: endsGroup || state.withLock { $0.processes.contains { $0 === process } })
        }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Whether the tool, or anything left in its group, is still running.
    private static func isAlive(_ process: Process, withGroup: Bool) -> Bool {
        if process.isRunning { return true }
        guard withGroup else { return false }
        let group = process.processIdentifier
        // 0 before a launch, which would mean Glyvox's own group. A live process with the number
        // of one that has ended is somebody else's: macOS keeps it free while the group has members.
        guard group > 1, kill(group, 0) != 0, errno == ESRCH else { return false }
        return killpg(group, 0) == 0
    }
}

/// Cancellation and launch share one lock, so an already cancelled run cannot start a child.
final class RunCancellation: Sendable {
    private let cancelled = Mutex(false)

    func cancel() { cancelled.withLock { $0 = true } }

    func checkCancellation() throws {
        try cancelled.withLock { (cancelled: inout Bool) throws -> Void in
            if cancelled { throw CancellationError() }
        }
    }

    func start(_ process: Process, in tools: CLIToolProcesses? = nil) throws {
        try cancelled.withLock { (cancelled: inout Bool) throws -> Void in
            if cancelled { throw CancellationError() }
            if let tools { try tools.start(process) } else { try process.run() }
        }
    }
}

/// Complete lines of a growing buffer, each returned once.
private struct LineScanner {
    private var start = 0, scan = 0

    mutating func next(in data: Data) -> Data? {
        while scan < data.count {
            let index = scan
            scan += 1
            if data[data.startIndex + index] == 0x0A {
                defer { start = scan }
                return data.subdata(in: (data.startIndex + start)..<(data.startIndex + index))
            }
        }
        return nil
    }
}

private struct BoundedOutput {
    var data = Data()
    var truncated = false

    mutating func append(_ bytes: ArraySlice<UInt8>) {
        let available = max(0, CLIProcess.outputLimit - data.count)
        data.append(contentsOf: bytes.prefix(available))
        if bytes.count > available { truncated = true }
    }
}

/// Newline-delimited reads that never block past a deadline.
struct PipeLineReader {
    let handle: FileHandle
    private var buffer = Data()
    private let limit = 4_194_304

    init(handle: FileHandle) { self.handle = handle }

    /// The next line without its newline, or nil at end of file.
    mutating func nextLine(until deadline: Date, cancelled: () -> Bool = { false }) throws -> Data? {
        while true {
            if cancelled() { throw CancellationError() }
            if Date() >= deadline { throw RefinerError.timeout }
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                return line
            }
            var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 50)
            if ready < 0 {
                if errno == EINTR { continue }
                throw RefinerError.invalidResponse
            }
            guard ready > 0 else { continue }
            let chunk = handle.availableData
            if chunk.isEmpty { return nil }
            buffer.append(chunk)
            guard buffer.count <= limit else { throw RefinerError.invalidResponse }
        }
    }
}

#endif
