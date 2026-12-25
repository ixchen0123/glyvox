import XCTest
@testable import Glyvox

/// AD-367: App Review wants the privacy policy inside the app, and each link opens its language's page.
final class GlyvoxLinksTests: XCTestCase {
    func testEveryInterfaceLanguageOpensItsOwnPages() {
        let expected = ["en": "", "es": "es/", "ja": "ja/", "zh-Hans": "zh-cn/", "zh-Hant": "zh-tw/"]
        XCTAssertEqual(Set(Bundle.main.localizations).subtracting(["Base"]), Set(expected.keys), "A new language needs its website path")
        for (language, folder) in expected {
            XCTAssertEqual(GlyvoxLinks.privacy(language).absoluteString, "https://glyvox.com/\(folder)privacy/")
            XCTAssertEqual(GlyvoxLinks.support(language).absoluteString, "https://glyvox.com/\(folder)support/")
        }
        XCTAssertEqual(GlyvoxLinks.privacy(nil).absoluteString, "https://glyvox.com/privacy/")
        XCTAssertEqual(GlyvoxLinks.sourceCode.absoluteString, "https://github.com/ixchen0123/glyvox")
    }
}
