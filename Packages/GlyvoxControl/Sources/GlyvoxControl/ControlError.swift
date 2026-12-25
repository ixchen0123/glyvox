import Foundation

/// What the tool returns to the shell. The numbers are a public contract (docs/cli.md).
public enum ControlExitCode: Int32, Sendable, CaseIterable {
    case success = 0
    case failure = 1
    case usage = 2
    case controlDisabled = 3
    case notFound = 4
    case setupRequired = 5
    case busy = 6
    case partialFailure = 7
    case confirmationRequired = 8
    case appUnavailable = 9
    case interrupted = 130
}

public enum ControlErrorCode: String, Codable, Sendable, CaseIterable {
    case cliDisabled = "cli_disabled"
    case recordingDisabled = "recording_disabled"
    case notFound = "not_found"
    case ambiguous
    case invalidArgument = "invalid_argument"
    case setupRequired = "setup_required"
    case busy
    case confirmationRequired = "confirmation_required"
    case confirmInApp = "confirm_in_app"
    case unsupported
    case versionMismatch = "version_mismatch"
    case appUnavailable = "app_unavailable"
    case cancelled
    /// The Mac is locked, asleep or shows another user.
    case userAway = "user_away"
    case `internal`

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ControlErrorCode(rawValue: raw) ?? .internal
    }

    public var exitCode: ControlExitCode {
        switch self {
        case .cliDisabled, .recordingDisabled: .controlDisabled
        case .notFound: .notFound
        case .ambiguous, .invalidArgument: .usage
        case .setupRequired: .setupRequired
        case .busy: .busy
        case .confirmationRequired, .confirmInApp: .confirmationRequired
        case .versionMismatch, .appUnavailable: .appUnavailable
        case .cancelled: .interrupted
        case .unsupported, .userAway, .internal: .failure
        }
    }
}

/// An English message for people and agents, a stable code, and details that never carry
/// a key, a transcript or a path the caller did not send.
public struct ControlError: Error, Codable, Equatable, Sendable {
    public var code: ControlErrorCode
    public var message: String
    public var details: [String: JSONValue]
    /// The same command fails again until somebody changes something, so `next` never names it.
    /// Stays in this tool: it is not part of the JSON.
    var isLasting = false

    public init(_ code: ControlErrorCode, _ message: String, next: String? = nil,
                details: [String: JSONValue] = [:]) {
        self.code = code
        self.message = message
        self.details = details
        if let next { self.details["next"] = .string(next) }
    }

    /// The key in `details` that says the app had the request before the connection ended.
    /// Sending it again could do the work twice.
    public static let mayHaveRun = "mayHaveRun"

    /// The command or Settings page that resolves the error.
    public var next: String? { details["next"]?.stringValue }

    private enum CodingKeys: String, CodingKey { case code, message, details }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(ControlErrorCode.self, forKey: .code)
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        details = try container.decodeIfPresent([String: JSONValue].self, forKey: .details) ?? [:]
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encode(message, forKey: .message)
        if !details.isEmpty { try container.encode(details, forKey: .details) }
    }

    public static func notFound(_ kind: String, _ name: String, next: String? = nil) -> ControlError {
        ControlError(.notFound, "No \(kind) matches “\(name)”.", next: next)
    }

    public static func ambiguous(_ kind: String, _ name: String, candidates: [JSONValue]) -> ControlError {
        ControlError(.ambiguous, "More than one \(kind) matches “\(name)”. Use its ID.",
                     details: ["candidates": .array(candidates)])
    }

    public static func invalid(_ message: String, next: String? = nil) -> ControlError {
        ControlError(.invalidArgument, message, next: next)
    }
}

extension ControlError: LocalizedError {
    public var errorDescription: String? { message }
}
