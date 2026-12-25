import Foundation

/// The tool's end of one request. `perform` blocks its thread until the reply.
public final class ControlClient: Sendable {
    private let connection: ControlConnection
    private let id = UUID().uuidString

    public init(connection: ControlConnection) { self.connection = connection }

    /// An error with `mayHaveRun` in its details came after the app had the whole request, so
    /// the work may be done or still going on. Without it, nothing ran.
    public func perform(command: String, args: [String: JSONValue], version: String,
                        onEvent: (ControlEvent) -> Void) throws(ControlError) -> ControlResult {
        var details: [String: JSONValue] = [:]
        do {
            let line = try ControlLine.encode(ControlRequest(id: id, command: command, args: args,
                                                             client: .init(version: version)))
            guard line.count <= ControlProtocol.maximumRequestBytes else {
                throw ControlError.invalid("The request is larger than 1 MB.")
            }
            do { try connection.send(line) } catch {
                // The app says why before it turns a connection away.
                guard let refusal = refusal() else { throw error }
                throw refusal
            }
            details[ControlError.mayHaveRun] = true
            while let line = try connection.readLine(maximumBytes: ControlProtocol.maximumReplyBytes) {
                let reply = try ControlLine.decode(ControlReplyLine.self, from: line)
                // An error without an ID answers a request the app could not read.
                guard reply.id == id || reply.id.isEmpty else { continue }
                switch reply.reply {
                case .event(let event): onEvent(event)
                case .result(let result): return result
                case .failure(let error): throw error
                }
            }
            throw ControlError(.appUnavailable, "Glyvox closed the connection before answering. The command may have run.",
                               next: "glyvox status", details: details)
        } catch let error as ControlError {
            throw error
        } catch is DecodingError {
            throw ControlError(.versionMismatch, "Glyvox sent a reply this tool cannot read. Use the tool inside the running app.",
                               details: details)
        } catch {
            throw ControlError(.appUnavailable, "The connection to Glyvox failed.", next: "glyvox status", details: details)
        }
    }

    private func refusal() -> ControlError? {
        connection.setReadTimeout(1)
        guard let line = try? connection.readLine(maximumBytes: ControlProtocol.maximumRequestBytes),
              case .failure(let error)? = try? ControlLine.decode(ControlReplyLine.self, from: line).reply else { return nil }
        return error
    }

    /// Asks the app to stop the work (Control-C). The reply still arrives through `perform`.
    public func cancel() {
        guard let line = try? ControlLine.encode(ControlRequest(id: id, command: "", cancel: true)) else { return }
        try? connection.send(line)
    }

    public func close() { connection.finish() }
}
