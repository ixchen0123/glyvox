import Foundation

/// What a failure means to the person who reads it (AD-306). Glyvox's own errors already say
/// what happened and what to do. Errors of the system, a network or a framework describe
/// code, so they get a plain sentence and keep their technical text at the end.
public enum FailureText {
    /// `sentence`, with the technical text last. A detail that is missing adds nothing.
    static func adding(_ detail: String?, to sentence: String) -> String {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else { return sentence }
        return String(localized: "\(sentence) (\(detail))", bundle: .module,
                      comment: "A sentence, then technical text such as HTTP 503 or a provider's own message")
    }

    /// Sentences in reading order. Chinese and Japanese full stops already carry their space.
    public static func sentences(_ parts: String...) -> String { sentences(parts) }
    public static func sentences(_ parts: [String]) -> String {
        parts.reduce("") { text, next in
            guard let last = text.last, !next.isEmpty else { return text + next }
            return text + ("。！？：）」".contains(last) ? "" : " ") + next
        }
    }

    /// What went wrong, then why. A reason of Glyvox's own is another sentence; the words of
    /// the system or a framework close in parentheses.
    public static func because(_ what: String, _ error: any Error) -> String {
        if isOwn(error) || error is URLError || error is DecodingError { return sentences(what, reason(error)) }
        return adding(detail(error), to: what)
    }

    /// The status, with the provider's own message when it sent one.
    static func http(_ status: Int, body: String) -> String {
        "HTTP \(status)" + (ProviderErrorBody.summary(body).map { ": \($0)" } ?? "")
    }

    public static func reason(_ error: any Error) -> String {
        switch error {
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .networkConnectionLost:
                return SpeechConnectionError.network.localizedDescription
            case .timedOut:
                return SpeechConnectionError.timedOut.localizedDescription
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed:
                return String(localized: "Can’t reach the server. Check your connection, or the server address in Models.", bundle: .module)
            default:
                return error.localizedDescription
            }
        case is DecodingError:
            return SpeechConnectionError.invalidResponse.localizedDescription
        case _ where isUnexplained(error):
            return adding(detail(error), to: String(localized: "Something went wrong. Try again.", bundle: .module))
        default:
            return error.localizedDescription
        }
    }

    /// A speech model that failed to load or run. Engines on this Mac pass on whatever their
    /// frameworks report, which never says what to do.
    static func speech(_ error: any Error, isLocal: Bool) -> String {
        guard isLocal else { return reason(error) }
        return system(error, as: String(localized: "The model couldn’t run. Try again or choose another model in Models.", bundle: .module))
    }

    /// `sentence` for an error of the system or a framework, whose own text goes last. Glyvox's own errors stay as they are.
    static func system(_ error: any Error, as sentence: String) -> String {
        guard !isOwn(error) else { return error.localizedDescription }
        return adding(detail(error), to: sentence)
    }

    /// The words of the system or a framework, or its code when it has none.
    static func detail(_ error: any Error) -> String {
        let code = error as NSError
        return isUnexplained(error) ? "\(code.domain) \(code.code)" : error.localizedDescription
    }

    /// Whether Glyvox wrote the error's words, which then already say what to do.
    public static func isOwn(_ error: any Error) -> Bool {
        error is any LocalizedError && String(reflecting: type(of: error)).hasPrefix("GlyvoxCore.")
    }

    /// Foundation can only say that the operation couldn’t be completed.
    private static func isUnexplained(_ error: any Error) -> Bool {
        let code = error as NSError
        return !(error is any LocalizedError) && code.userInfo[NSLocalizedDescriptionKey] == nil
            && code.localizedFailureReason == nil && ![NSCocoaErrorDomain, NSPOSIXErrorDomain].contains(code.domain)
    }
}
