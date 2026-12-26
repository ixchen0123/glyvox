import Foundation
import GRDB

/// What a queued file needs to run now: its speech setup, and its refinement when it uses one.
public struct TranscriptionSetup: Sendable {
    let speech: ASRConfig
    let refinement: LLMConfig?
    public init(speech: ASRConfig, refinement: LLMConfig? = nil) { self.speech = speech; self.refinement = refinement }
}

/// Why files stay in the queue instead of failing one after another (AD-431). It covers only the files
/// that would meet the same problem, and is saved with the queue. Which key it is about is saved by its
/// account name, never the key.
public struct TranscriptionHold: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable, CaseIterable {
        case apiKey = "api_key"
        /// The account has no credit or no quota left.
        case balance
        case rateLimit = "rate_limit"
        /// This Mac has no network. It ends when the network is back, however long that takes.
        case offline
        /// The service cannot be reached or has a problem of its own.
        case unavailable
        case model
        case refinement
        case diskSpace = "disk_space"
    }

    struct Scope: Codable, Sendable, Hashable {
        enum Extent: String, Codable { case everything, online, speech, refinement }
        let extent: Extent
        var service: String?
        /// Of a custom server.
        var address: String?
        var key: String?
        /// Nil covers every model of the service.
        var model: String?

        static let everything = Scope(extent: .everything)
        static let online = Scope(extent: .online)

        static func speech(_ asr: ASRConfig, everyModel: Bool) -> Scope {
            Scope(extent: .speech, service: asr.kind.rawValue, address: asr.kind == .openAICompatible ? address(asr.baseURL) : nil,
                  key: asr.keyRef, model: everyModel ? nil : asr.engineID)
        }
        static func refinement(_ llm: LLMConfig) -> Scope {
            Scope(extent: .refinement, service: llm.kind.rawValue, address: llm.kind == .openAICompatible ? address(llm.baseURL) : nil,
                  key: llm.keyRef, model: llm.model)
        }

        /// Without what may identify a person or open an account. Two paths on one host can be two servers.
        private static func address(_ text: String) -> String {
            guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return "" }
            parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
            return parts.string ?? ""
        }

        /// `setup` is nil for a file that needs no engine any more, or whose profile is gone.
        func stops(_ setup: TranscriptionSetup?) -> Bool {
            switch extent {
            case .everything: true
            case .online: setup.map { !$0.speech.runsOnThisMac } ?? false
            case .speech: setup.map { covers(.speech($0.speech, everyModel: false)) } ?? false
            case .refinement: setup?.refinement.map { covers(.refinement($0)) } ?? false
            }
        }
        private func covers(_ other: Scope) -> Bool {
            service == other.service && address == other.address && key == other.key && (model == nil || model == other.model)
        }
    }

    public internal(set) var reason: Reason
    let scope: Scope
    /// What the last file reported.
    public internal(set) var error: TranscriptionItemError
    /// When the queue tries again by itself. Nil while it waits for a person, or for the network. A time
    /// that has passed means that it is trying, and keeps the count until a file gets through.
    public internal(set) var nextTry: Date?
    /// The length of the current wait and of all waits, in seconds.
    var wait: TimeInterval = 0
    var waited: TimeInterval = 0
    var failures = 0
    /// Failures after which the service may charge for the audio, since a whole file last got through.
    var charged = 0

    /// Nothing happens until someone deals with the reason and continues.
    public var needsPerson: Bool { nextTry == nil && reason != .offline }
    /// It tried by itself as often as it may, so the service may simply need more time.
    public var gaveUp: Bool { needsPerson && failures > 0 }

    init(reason: Reason, scope: Scope, error: TranscriptionItemError) { self.reason = reason; self.scope = scope; self.error = error }

    // MARK: - How long

    /// The waits after a failure that cost nothing, in seconds.
    static let waits: [TimeInterval] = [60, 120, 300, 900, 1800]
    /// Those after one that may have been charged. Each try can cost another file, so they are longer and fewer.
    static let chargedWaits: [TimeInterval] = [300, 1800]
    static let longestWait: TimeInterval = 2 * 60 * 60

    /// Counts a failure that may end by itself, and says when to try again.
    mutating func postpone(from now: Date, charged isCharged: Bool, retryAfter: TimeInterval?) {
        failures += 1
        if isCharged { charged += 1 }
        nextTry = nil
        guard failures <= Self.waits.count, charged <= Self.chargedWaits.count else { return }
        var next = Self.waits[failures - 1]
        if isCharged { next = max(next, Self.chargedWaits[charged - 1]) }
        if let retryAfter, retryAfter.isFinite { next = max(next, retryAfter) }
        guard waited + next <= Self.longestWait else { return }
        wait = next; waited += next
        nextTry = now.addingTimeInterval(next)
    }

    /// Some audio got through, so waiting starts from the beginning again. What may have cost still counts.
    mutating func answered() { failures = 0; waited = 0 }

    /// Seconds until the next try, never more than the whole wait: the clock may have been set back.
    func remaining(at now: Date) -> TimeInterval? { nextTry.map { min(wait, max(0, $0.timeIntervalSince(now))) } }
    /// Whether it keeps files from starting now.
    func isActive(at now: Date) -> Bool { remaining(at: now).map { $0 > 0 } ?? true }
}

#if DEBUG
extension TranscriptionHold {
    /// For renders and tests of the app. Only a rate limit waits for a time.
    public static func preview(_ reason: Reason, nextTry: Date = Date(timeIntervalSinceReferenceDate: 0).addingTimeInterval(52_320)) -> TranscriptionHold {
        let error: any Error = switch reason {
        case .rateLimit: TranscriberError.http(status: 429, body: "")
        case .offline: URLError(.notConnectedToInternet)
        default: TranscriberError.http(status: 401, body: "")
        }
        var hold = TranscriptionHold(reason: reason, scope: reason == .offline ? .online : .everything, error: TranscriptionItemError(error))
        if reason == .rateLimit { hold.nextTry = nextTry }
        return hold
    }
}
#endif

extension TranscriptionHold {
    /// A failure that the other files with the same setup would meet as well.
    struct Cause {
        let reason: Reason
        let scope: Scope
        /// Whether waiting can end it.
        var recovers = false
        /// The connection failed, so this Mac may have no network at all.
        var mayBeOffline = false
    }

    /// Nil for a failure of the one file, and for any whose reason is not certain.
    static func cause(of error: any Error, setup: TranscriptionSetup?) -> Cause? {
        let error = (error as? MediaDictationFailure)?.cause ?? error
        if isDiskFull(error) { return Cause(reason: .diskSpace, scope: .everything) }
        guard let setup else { return nil }
        let account = Scope.speech(setup.speech, everyModel: true), model = Scope.speech(setup.speech, everyModel: false)

        switch error {
        case let error as RecordingPrerequisiteError:
            switch error.issue {
            case .speechKeyMissing, .speechKeyLocked: return Cause(reason: .apiKey, scope: account)
            case .speechEndpoint: return Cause(reason: .unavailable, scope: account)
            case .refinementKeyMissing, .refinementKeyLocked, .refinementCLI, .refinementEndpoint, .refinementModelUnchosen, .appleIntelligence:
                return setup.refinement.map { Cause(reason: .refinement, scope: .refinement($0)) }
            case .speechModelMissing, .speechModelUnchosen, .speechCatalogue: return Cause(reason: .model, scope: model)
            // Another job may use the same model with a language it knows.
            case .speechLanguage, .consentMissing, .serverAddress: return nil
            case nil: return error.kind == .modelMissing ? Cause(reason: .model, scope: model) : nil
            }
        case is Keychain.AccessError: return setup.speech.kind.isLocal ? nil : Cause(reason: .apiKey, scope: account)
        case let error as URLError:
            guard !setup.speech.kind.isLocal, error.code != .cancelled else { return nil }
            // A server on this Mac needs no network.
            return Cause(reason: .unavailable, scope: account, recovers: true, mayBeOffline: !setup.speech.runsOnThisMac)
        case let error as TranscriberError: return cause(of: error, setup: setup, account: account, model: model)
        default: return nil
        }
    }

    private static func cause(of error: TranscriberError, setup: TranscriptionSetup, account: Scope, model: Scope) -> Cause? {
        switch error {
        case .modelNotDownloaded, .modelNotChosen, .modelRetired, .appleUnavailable, .modelLoadTimedOut:
            return Cause(reason: .model, scope: model)
        case .modelLoadStillStopping: return Cause(reason: .model, scope: model, recovers: true)
        case .missingAPIKey: return Cause(reason: .apiKey, scope: account)
        case .timedOut, .timedOutAfterUpload:
            // An engine on this Mac, or a server on it, was too slow for this file.
            return setup.speech.runsOnThisMac ? nil : Cause(reason: .unavailable, scope: account, recovers: true, mayBeOffline: true)
        case .http(let status, let body):
            guard !setup.speech.kind.isLocal else { return nil }
            if SpeechModelRetirement.isMissing(setup.speech.speechModelID, status: status, body: body) {
                return Cause(reason: .model, scope: model)
            }
            switch status {
            case 401, 403: return Cause(reason: .apiKey, scope: account)
            case 402: return Cause(reason: .balance, scope: account)
            // Some services have a limit for each model. Only a clear statement counts as an empty
            // account: Gemini speaks of quota and billing for its limit per minute too.
            case 429: return body.contains("insufficient_quota") ? Cause(reason: .balance, scope: account)
                : Cause(reason: .rateLimit, scope: model, recovers: true)
            case 408, 500...: return Cause(reason: .unavailable, scope: account, recovers: true)
            default: return nil
            }
        case .emptyAudio, .invalidResponse, .appleSpeechTimedOut, .providerFailure: return nil
        }
    }

    private static func isDiskFull(_ error: any Error) -> Bool {
        if case MeetingError.diskSpace = error { return true }
        return (error as? DatabaseError)?.resultCode == .SQLITE_FULL || ModelDownloadTransfer.isOutOfSpace(error)
    }
}
