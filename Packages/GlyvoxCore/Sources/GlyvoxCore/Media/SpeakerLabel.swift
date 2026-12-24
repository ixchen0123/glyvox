import Foundation

/// What a speaker without a name is called. People read it in the interface language; a request to a
/// model and a command's JSON keep one fixed English form, whatever the interface speaks (AD-321).
public struct SpeakerLabel: Sendable {
    public static let localized = SpeakerLabel(bundle: .module)
    public static let english = SpeakerLabel(bundle: nil)
    /// Every form a label may have been saved in.
    private static let all = [english] + Bundle.module.localizations.compactMap(SpeakerLabel.init(language:))

    /// Nil for the fixed English form.
    private let bundle: Bundle?

    private init(bundle: Bundle?) { self.bundle = bundle }
    /// Nil when the interface does not come in this language.
    init?(language: String) {
        guard let path = Bundle.module.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else { return nil }
        self.bundle = bundle
    }

    var unknown: String { bundle.map { String(localized: "Unknown speaker", bundle: $0) } ?? "Unknown speaker" }

    func speaker(_ id: String) -> String {
        guard let bundle else { return "Speaker \(id)" }
        // A numeric ID formats as a number, in the interface's digits ("المتحدث ٢"). Any other ID
        // stays as it is, including the leading zeros of an external engine.
        if let number = Int(id), String(number) == id { return String(localized: "Speaker \(number)", bundle: bundle) }
        return String(localized: "Speaker \(id)", bundle: bundle)
    }

    /// Whether the text is this speaker's own label in any interface language.
    static func isLabel(_ text: String, for id: String) -> Bool {
        text.contains(id) && all.contains { $0.speaker(id) == text }
    }
    static func isUnknown(_ text: String) -> Bool { all.contains { $0.unknown == text } }
}
