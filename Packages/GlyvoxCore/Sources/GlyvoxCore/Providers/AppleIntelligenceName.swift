import Foundation

/// What Apple Intelligence is called. People read the name macOS shows in their language, which is
/// "Apple 智能" in Simplified Chinese. History, logs and commands keep one fixed name (AD-463).
public enum AppleIntelligenceName {
    public static let fixed = "Apple Intelligence"

    /// Another interface language, for tests. Nil follows the interface.
    @TaskLocal static var language: String?

    static var shown: String {
        let chosen = language.flatMap { Bundle.module.path(forResource: $0, ofType: "lproj") }.flatMap { Bundle(path: $0) }
        return String(localized: "Apple Intelligence", bundle: chosen ?? .module,
                      comment: "Apple’s name for it, as macOS writes it in this language")
    }
}

public extension LLMConfig {
    /// `displayName` as History saves it and commands print it.
    var fixedName: String { kind == .appleIntelligence ? AppleIntelligenceName.fixed : displayName }
}

public extension StageStatistics.Model {
    /// `name` as people read it.
    var shownName: String { name == AppleIntelligenceName.fixed ? AppleIntelligenceName.shown : name }
}
