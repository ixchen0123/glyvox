import Foundation

/// Glyvox's public pages, in the language the interface shows (AD-367). English is at the site's root.
enum GlyvoxLinks {
    static let sourceCode = URL(string: "https://github.com/ixchen0123/glyvox")!
    static func privacy(_ language: String? = Bundle.main.preferredLocalizations.first) -> URL { page("privacy", language) }
    static func support(_ language: String? = Bundle.main.preferredLocalizations.first) -> URL { page("support", language) }

    /// The website's path for each interface language besides English (`apps/marketing/src/i18n/locales.json`).
    static let paths = ["es": "es", "ja": "ja", "zh-Hans": "zh-cn", "zh-Hant": "zh-tw"]

    private static func page(_ name: String, _ language: String?) -> URL {
        let folder = language.flatMap { paths[$0] }.map { $0 + "/" } ?? ""
        return URL(string: "https://glyvox.com/\(folder)\(name)/")!
    }
}
