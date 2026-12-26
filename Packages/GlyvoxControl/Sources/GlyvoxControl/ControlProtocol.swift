import Foundation

/// Version 1 of the line protocol: one JSON object per line, UTF-8, ended by a newline.
public enum ControlProtocol {
    public static let version = 1
    /// One request line, including its text arguments.
    public static let maximumRequestBytes = 1 << 20
    /// Replies carry whole transcripts and exports, so they get more room.
    public static let maximumReplyBytes = 64 << 20
    public static let maximumTextCharacters = 200_000
    public static let maximumConnections = 16
    /// A client must send its first request this soon after connecting.
    public static let requestTimeoutSeconds = 10.0
    public static let launchTimeoutSeconds = 20.0
    /// How long an interrupted command waits for the app to stop the work.
    public static let cancelTimeoutSeconds = 5.0
    /// `schema` in `--json` output.
    public static let outputSchema = 1
}

public struct ControlRequest: Codable, Equatable, Sendable {
    public struct Client: Codable, Equatable, Sendable {
        public var version: String
        public init(version: String) { self.version = version }
    }

    public var v: Int
    public var id: String
    /// The catalog path joined with spaces, such as `profiles list`. Empty when cancelling.
    public var command: String
    public var args: [String: JSONValue]
    public var client: Client?
    /// Stops the running request with the same ID (Control-C). Closing the connection
    /// only stops waiting for it.
    public var cancel: Bool

    public init(v: Int = ControlProtocol.version, id: String = UUID().uuidString, command: String,
                args: [String: JSONValue] = [:], client: Client? = nil, cancel: Bool = false) {
        self.v = v
        self.id = id
        self.command = command
        self.args = args
        self.client = client
        self.cancel = cancel
    }

    private enum CodingKeys: String, CodingKey { case v, id, command, args, client, cancel }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        v = try container.decode(Int.self, forKey: .v)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        command = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
        args = try container.decodeIfPresent([String: JSONValue].self, forKey: .args) ?? [:]
        client = try container.decodeIfPresent(Client.self, forKey: .client)
        cancel = try container.decodeIfPresent(Bool.self, forKey: .cancel) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(v, forKey: .v)
        try container.encode(id, forKey: .id)
        if cancel {
            try container.encode(true, forKey: .cancel)
        } else {
            try container.encode(command, forKey: .command)
            try container.encode(args, forKey: .args)
            try container.encodeIfPresent(client, forKey: .client)
        }
    }
}

/// A file a command hands back. The tool writes it where the caller asked, with the
/// caller's own file access.
public struct ControlArtifact: Codable, Equatable, Sendable {
    /// A relative name, such as `interviews/monday.srt`.
    public var name: String
    public var text: String?
    /// A file the app left in staging, for audio. The tool removes it after copying.
    public var staged: String?

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }

    public init(name: String, staged: String) {
        self.name = name
        self.staged = staged
    }
}

public struct ControlResult: Codable, Equatable, Sendable {
    /// Always a JSON object: `data` in `--json` output.
    public var data: [String: JSONValue]
    /// What a person reads without `--json`. Nil prints `data` as a table or key list.
    public var text: String?
    public var artifacts: [ControlArtifact]
    /// Some items failed; the tool exits with 7.
    public var partial: Bool
    /// The command ended while its job still waits. The tool delivers what is here and then reports
    /// this error, with its exit code (AD-431).
    public var stopped: ControlError?

    public init(_ data: [String: JSONValue] = [:], text: String? = nil, artifacts: [ControlArtifact] = [],
                partial: Bool = false, stopped: ControlError? = nil) {
        self.data = data
        self.text = text
        self.artifacts = artifacts
        self.partial = partial
        self.stopped = stopped
    }

    private enum CodingKeys: String, CodingKey { case data, text, artifacts, partial, stopped }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        data = try container.decodeIfPresent([String: JSONValue].self, forKey: .data) ?? [:]
        text = try container.decodeIfPresent(String.self, forKey: .text)
        artifacts = try container.decodeIfPresent([ControlArtifact].self, forKey: .artifacts) ?? []
        partial = try container.decodeIfPresent(Bool.self, forKey: .partial) ?? false
        stopped = try container.decodeIfPresent(ControlError.self, forKey: .stopped)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(data, forKey: .data)
        try container.encodeIfPresent(text, forKey: .text)
        if !artifacts.isEmpty { try container.encode(artifacts, forKey: .artifacts) }
        if partial { try container.encode(true, forKey: .partial) }
        try container.encodeIfPresent(stopped, forKey: .stopped)
    }
}

public struct ControlEvent: Codable, Equatable, Sendable {
    /// `progress` or `notice`. A notice prints even when progress is quiet.
    public var event: String
    public var message: String?
    /// 0...1 when the amount of work is known.
    public var fraction: Double?
    public var data: [String: JSONValue]?

    public init(event: String = "progress", message: String? = nil, fraction: Double? = nil,
                data: [String: JSONValue]? = nil) {
        self.event = event
        self.message = message
        self.fraction = fraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        self.data = data
    }

    public static func progress(_ message: String? = nil, fraction: Double? = nil, data: [String: JSONValue]? = nil) -> ControlEvent {
        ControlEvent(event: "progress", message: message, fraction: fraction, data: data)
    }

    public static func notice(_ message: String, data: [String: JSONValue]? = nil) -> ControlEvent {
        ControlEvent(event: "notice", message: message, data: data)
    }
}

/// One line from the app: any number of events, then exactly one result or error.
public enum ControlReply: Equatable, Sendable {
    case event(ControlEvent)
    case result(ControlResult)
    case failure(ControlError)
}

public struct ControlReplyLine: Codable, Equatable, Sendable {
    public var id: String
    public var reply: ControlReply

    public init(id: String, reply: ControlReply) {
        self.id = id
        self.reply = reply
    }

    private enum CodingKeys: String, CodingKey { case v, id, event, message, fraction, data, result, error }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        if container.contains(.error) {
            reply = .failure(try container.decode(ControlError.self, forKey: .error))
        } else if container.contains(.result) {
            reply = .result(try container.decode(ControlResult.self, forKey: .result))
        } else {
            reply = .event(try ControlEvent(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ControlProtocol.version, forKey: .v)
        try container.encode(id, forKey: .id)
        switch reply {
        case .event(let event): try event.encode(to: encoder)
        case .result(let result): try container.encode(result, forKey: .result)
        case .failure(let error): try container.encode(error, forKey: .error)
        }
    }
}

public enum ControlLine {
    public static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        try JSONDecoder().decode(type, from: line)
    }
}
