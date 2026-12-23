#if os(macOS)
// Part of the macOS dictation pipeline; iOS uses MobileDictation.

import Foundation

/// Why refinement gave no usable text, as far as a notice needs to tell (AD-261).
enum RefinementFailure: Equatable, CaseIterable {
    /// The system reports no network (AD-264).
    case offline
    /// No connection to the service, including a local server that is not running.
    case unreachable
    case timeout
    /// Too many requests, or a plan or balance that is used up.
    case limit
    /// The provider does not serve the chosen model, or none is chosen.
    case model
    /// Codex did not report its default model, so nothing was sent.
    case codexDefault
    /// It answered, but not with text that can stand for the speech.
    case unusable
    /// A refused key, a server error, a command that failed: only its own message explains it.
    case other

    init(_ error: any Error) {
        switch error {
        case RefinerError.timeout: self = .timeout
        case RefinerError.offline: self = .offline
        case RefinerError.http(let status, _) where status == 429 || status == 402: self = .limit
        case RefinerError.modelUnavailable, RefinerError.modelNotChosen: self = .model
        case RefinerError.codexDefaultUnknown: self = .codexDefault
        case RefinerError.invalidResponse, RefinerError.incompleteOutput, RefinerError.emptyOutput: self = .unusable
        case let error as URLError:
            switch error.code {
            case .timedOut: self = .timeout
            case .notConnectedToInternet: self = .offline
            case .dataNotAllowed, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
                 .networkConnectionLost, .secureConnectionFailed: self = .unreachable
            default: self = .other
            }
        default: self = .other
        }
    }
}

#endif
