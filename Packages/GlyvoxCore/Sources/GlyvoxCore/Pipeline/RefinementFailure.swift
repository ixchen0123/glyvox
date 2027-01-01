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
    /// Not sent, because it would clearly take longer than that (AD-470).
    case tooLong
    /// Too many requests, or a plan or balance that is used up.
    case limit
    /// A key or sign-in that is missing or refused.
    case key
    /// The provider does not serve the chosen model, or none is chosen.
    case model
    /// The provider was due to retire the chosen model by now (AD-342).
    case retired
    /// Codex did not report its default model, so nothing was sent.
    case codexDefault
    /// It answered, but not with text that can stand for the speech.
    case unusable
    /// A server error or a command that failed: only its own message explains it.
    case other

    init(_ error: any Error) {
        switch error {
        case RefinerError.timeout: self = .timeout
        case RefinerError.tooLong: self = .tooLong
        case RefinerError.offline: self = .offline
        case RefinerError.http(let status, _) where status == 429 || status == 402: self = .limit
        case RefinerError.http(let status, _) where status == 401 || status == 403: self = .key
        case let error as RecordingPrerequisiteError where error.kind == .credential: self = .key
        case RefinerError.modelUnavailable, RefinerError.modelNotChosen: self = .model
        case RefinerError.modelRetired: self = .retired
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

    /// The first half of a notice whose second half says where the raw text is.
    var reason: String {
        switch self {
        case .offline: String(localized: "You’re offline", bundle: .module)
        case .unreachable: String(localized: "Can’t reach the refinement service", bundle: .module)
        case .timeout: String(localized: "Refinement took too long", bundle: .module)
        case .tooLong: String(localized: "This dictation is too long to refine in time", bundle: .module)
        case .limit: String(localized: "The refinement service reached its usage limit", bundle: .module)
        case .key: String(localized: "Check your refinement key or sign-in in Models", bundle: .module)
        case .model: String(localized: "Refinement model unavailable", bundle: .module)
        case .retired: String(localized: "The refinement model may have been retired. Choose another in Models", bundle: .module)
        case .codexDefault: String(localized: "Can’t read Codex’s default model. Choose a model in Models", bundle: .module)
        case .unusable, .other: String(localized: "Refinement unavailable", bundle: .module)
        }
    }

    /// What to do about it, after the words are said to be safe; nil where the reason already says it.
    var advice: String? { self == .tooLong ? RefinerError.tooLongAdvice : nil }
}

#endif
