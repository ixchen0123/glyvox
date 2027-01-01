import Foundation

/// The words Glyvox itself puts into the name of a speech or refinement engine. People read them in
/// the interface language; History and commands keep these English ones (AD-463).
public enum EngineNameWord: String, Sendable {
    /// macOS writes it "Apple 智能" in Simplified Chinese.
    case appleIntelligence = "Apple Intelligence"
    /// Claude Code or Codex with the model the tool chooses.
    case defaultModel = "Default model"
    /// A speech server without a model or a usable address.
    case customServer = "Custom server"
    /// A refinement server without an address.
    case selfHosted = "Local / self-hosted"

    /// Another language than the interface's: English for `fixedName`, any in tests.
    @TaskLocal static var language: String?

    /// As people read it.
    var text: String {
        if Self.language == "en" { return rawValue }
        let bundle = Self.language.flatMap { Bundle.module.path(forResource: $0, ofType: "lproj") }.flatMap { Bundle(path: $0) } ?? .module
        return switch self {
        case .appleIntelligence:
            String(localized: "Apple Intelligence", bundle: bundle, comment: "Apple’s name for it, as macOS writes it in this language")
        case .defaultModel: String(localized: "Default model", bundle: bundle)
        case .customServer: String(localized: "Custom server", bundle: bundle)
        case .selfHosted: String(localized: "Local / self-hosted", bundle: bundle)
        }
    }
}

public extension ASRConfig {
    /// `displayName` as commands print it. A recording never starts without a model and a usable
    /// address, so History needs no other name than `displayName`.
    var fixedName: String { EngineNameWord.$language.withValue("en") { displayName } }
}

public extension LLMConfig {
    /// `displayName` as History saves it and commands print it.
    var fixedName: String { EngineNameWord.$language.withValue("en") { displayName } }
}

public extension StageStatistics.Model {
    /// `name` as people read it. A name saved in another language before AD-463 stays as it is.
    var shownName: String {
        name.components(separatedBy: " · ").map { EngineNameWord(rawValue: $0)?.text ?? $0 }.joined(separator: " · ")
    }
}
