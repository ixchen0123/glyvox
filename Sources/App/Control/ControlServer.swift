import Foundation
import GlyvoxControl
import GlyvoxCore
import os
import Synchronization

/// Listens for the `glyvox` command while command-line control is on. Only the copy that
/// holds the data lease listens, so one app answers for one data folder.
@MainActor
final class ControlServer {
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "control")

    private unowned let container: AppContainer
    private let paths: ControlPaths
    private let sessions = ControlSessions()
    private var listener: ControlListener?
    private var started = false

    var isListening: Bool { listener != nil }

    init(container: AppContainer) {
        self.container = container
        paths = ControlPaths(dataDirectory: container.dataDirectory)
    }

    /// Once the app can answer. Follows the switch from then on.
    func start() {
        guard !started, container.dataLease?.holdsLease == true else { return }
        started = true
        // Nobody can be connected yet, so whatever is staged belongs to a copy that is gone.
        try? ControlStaging(directory: paths.staging).removeAll()
        update()
        observeChanges({ [weak self] in _ = self?.container.settings.commandLineEnabled }) { [weak self] in self?.update() }
    }

    /// Quitting: refuse new commands and end the ones still waiting.
    func stop() {
        started = false
        close(ControlError(.appUnavailable, "Glyvox is quitting."))
    }

    private func update() {
        guard started else { return }
        guard container.settings.commandLineEnabled else { return close(ControlRouter.disabled) }
        guard listener == nil else { return }
        let router = ControlRouter(container: container, staging: ControlStaging(directory: paths.staging))
        let sessions = sessions
        do {
            try paths.prepare()
            sessions.open()
            listener = try ControlListener(path: paths.socket.path) { connection in
                sessions.serve(connection) { request, cancellation, report in
                    await router.perform(request, cancellation: cancellation, report: report)
                }
            }
            Self.log.notice("command-line control: listening")
        } catch {
            Self.log.error("command-line control could not start: \(LogText.code(error), privacy: .public)")
        }
    }

    private func close(_ error: ControlError) {
        if listener != nil { Self.log.notice("command-line control: stopped") }
        listener?.stop()
        listener = nil
        sessions.close(error)
    }
}

/// The open connections, bounded in number.
final class ControlSessions: Sendable {
    private struct State {
        var open = true
        var sessions: [ObjectIdentifier: ControlSession] = [:]
    }

    private let state = Mutex(State())
    private let maximumReplyBytes: Int

    init(maximumReplyBytes: Int = ControlProtocol.maximumReplyBytes) { self.maximumReplyBytes = maximumReplyBytes }

    var count: Int { state.withLock { $0.sessions.count } }

    private static let closed = ControlError(.appUnavailable, "Glyvox is not taking commands now.", next: "glyvox status")
    private static let full = ControlError(
        .busy, "Glyvox is already running \(ControlProtocol.maximumConnections) commands. Wait for one to finish, then try again.")

    func open() { state.withLock { $0.open = true } }

    func serve(_ connection: ControlConnection, perform: @escaping ControlSession.Perform) {
        let session = ControlSession(connection: connection, maximumReplyBytes: maximumReplyBytes, perform: perform)
        let refusal = state.withLock { state -> ControlError? in
            guard state.open else { return Self.closed }
            guard state.sessions.count < ControlProtocol.maximumConnections else { return Self.full }
            state.sessions[ObjectIdentifier(session)] = session
            return nil
        }
        if let refusal {
            // No request was read, so the answer has no ID, and the tool knows that nothing ran.
            try? connection.send(ControlLine.encode(ControlReplyLine(id: "", reply: .failure(refusal))))
            return connection.finish()
        }
        // Reading blocks, so each connection has a thread of its own rather than one
        // of the shared pool that async work runs on.
        let thread = Thread { [self] in
            session.run()
            state.withLock { _ = $0.sessions.removeValue(forKey: ObjectIdentifier(session)) }
        }
        thread.name = "glyvox.control.connection"
        thread.start()
    }

    func close(_ error: ControlError) {
        let open = state.withLock { state in
            state.open = false
            return Array(state.sessions.values)
        }
        for session in open { session.close(error) }
    }
}

/// Lines on their way to one tool, written in order on a thread of their own. A tool that stops reading,
/// because it was suspended or nobody takes its output, fills its connection, and the next write waits
/// for it. Commands report from the main thread, which must never wait for a tool.
final class ControlWriter: Sendable {
    enum Kind { case progress, notice, reply }

    private struct Line {
        let data: Data
        let kind: Kind
    }

    private struct State {
        var waiting: [Line] = []
        var isWriting = false
        var isFinished = false
    }

    /// Far more than a tool that reads ever leaves waiting.
    static let maximumEvents = 200

    private let connection: ControlConnection
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "glyvox.control.write")

    init(connection: ControlConnection) { self.connection = connection }

    var isFinished: Bool { state.withLock { $0.isFinished } }

    func send(_ data: Data, as kind: Kind) {
        let starts = state.withLock { state -> Bool in
            guard !state.isFinished else { return false }
            if kind != .reply, state.waiting.count >= Self.maximumEvents {
                // A tool that is behind this far needs to know how things stand now, not each step.
                guard state.waiting.last?.kind == .progress else { return false }
                state.waiting.removeLast()
            }
            state.waiting.append(Line(data: data, kind: kind))
            defer { state.isWriting = true }
            return !state.isWriting
        }
        if starts { queue.async { [self] in write() } }
    }

    /// Ends the connection after what is waiting. From now on a tool that does not read is no longer waited for.
    func finish() {
        let isIdle = state.withLock { state in
            state.isFinished = true
            return !state.isWriting
        }
        if isIdle { connection.finish() }
    }

    private func write() {
        while let line = next() {
            do { try connection.send(line.data, keepsWaiting: { !isFinished }) } catch {
                // Part of the line may be out, so no other can follow.
                state.withLock { $0 = State(isFinished: true) }
                return connection.finish()
            }
        }
    }

    private func next() -> Line? {
        let (line, ends) = state.withLock { state -> (Line?, Bool) in
            guard !state.waiting.isEmpty else {
                state.isWriting = false
                return (nil, state.isFinished)
            }
            return (state.waiting.removeFirst(), false)
        }
        if ends { connection.finish() }
        return line
    }
}

/// One connection: one command at a time, each answered exactly once.
final class ControlSession: Sendable {
    typealias Perform = @Sendable (ControlRequest, ControlCancellation, @escaping @Sendable (ControlEvent) -> Void) async -> ControlReply

    private struct Running {
        let id: String
        let cancellation: ControlCancellation
        var task: Task<Void, Never>?
    }

    private let connection: ControlConnection
    private let writer: ControlWriter
    private let maximumReplyBytes: Int
    private let perform: Perform
    private let running = Mutex<Running?>(nil)

    init(connection: ControlConnection, maximumReplyBytes: Int, perform: @escaping Perform) {
        self.connection = connection
        writer = ControlWriter(connection: connection)
        self.maximumReplyBytes = maximumReplyBytes
        self.perform = perform
    }

    /// Reads until the tool leaves. A malformed line ends only this connection.
    func run() {
        defer {
            stop(.disconnected)
            writer.finish()
        }
        do {
            connection.setReadTimeout(ControlProtocol.requestTimeoutSeconds)
            while let line = try connection.readLine(maximumBytes: ControlProtocol.maximumRequestBytes) {
                // After the first request only the end of the connection or a cancel matters.
                connection.setReadTimeout(nil)
                let request = try ControlLine.decode(ControlRequest.self, from: line)
                if request.cancel {
                    if running.withLock({ $0?.id == request.id }) { stop(.interrupted) }
                } else if !begin(request) {
                    try writer.send(ControlLine.encode(ControlReplyLine(id: request.id, reply: .failure(
                        ControlError(.busy, "This connection is already running a command.")))), as: .reply)
                }
            }
        } catch {}
    }

    func close(_ error: ControlError) {
        stop(.disconnected)
        if let id = take() {
            var error = error
            error.details[ControlError.mayHaveRun] = true
            if let line = try? ControlLine.encode(ControlReplyLine(id: id, reply: .failure(error))) { writer.send(line, as: .reply) }
        }
        writer.finish()
    }

    private func begin(_ request: ControlRequest) -> Bool {
        guard !writer.isFinished else { return false }
        let cancellation = ControlCancellation()
        let free = running.withLock { current -> Bool in
            guard current == nil else { return false }
            current = Running(id: request.id, cancellation: cancellation)
            return true
        }
        guard free else { return false }
        let task = Task { [self] in
            let reply = await perform(request, cancellation) { [self] event in
                // Nothing follows the final reply.
                guard running.withLock({ $0?.cancellation === cancellation }) else { return }
                guard let line = try? ControlLine.encode(ControlReplyLine(id: request.id, reply: .event(event))) else { return }
                writer.send(line, as: event.event == "progress" ? .progress : .notice)
            }
            // Free the connection first: the tool may send its next command at once.
            guard take(cancellation) != nil else { return }
            if let line = try? line(reply, for: request.id) { writer.send(line, as: .reply) }
        }
        running.withLock { current in
            if current?.cancellation === cancellation { current?.task = task }
        }
        // A stop that arrived before the task was stored.
        if cancellation.reason != nil { task.cancel() }
        return true
    }

    private func stop(_ reason: ControlCancellation.Reason) {
        let task = running.withLock { current -> Task<Void, Never>? in
            current?.cancellation.set(reason)
            return current?.task
        }
        task?.cancel()
    }

    /// Claims the right to answer the running command.
    private func take(_ expected: ControlCancellation? = nil) -> String? {
        running.withLock { current in
            guard let value = current, expected == nil || value.cancellation === expected else { return nil }
            current = nil
            return value.id
        }
    }

    /// The tool refuses a longer line and could only say that the connection was lost.
    private func line(_ reply: ControlReply, for id: String) throws -> Data {
        let line = try ControlLine.encode(ControlReplyLine(id: id, reply: reply))
        guard line.count > maximumReplyBytes else { return line }
        return try ControlLine.encode(ControlReplyLine(id: id, reply: .failure(ControlError(
            .unsupported, "The result is larger than \(maximumReplyBytes >> 20) MB, the most one command can return. "
                + "Ask for less at a time, such as fewer items, a shorter period or only txt."))))
    }
}
