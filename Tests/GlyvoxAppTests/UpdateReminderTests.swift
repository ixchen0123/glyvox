import GlyvoxCore
import XCTest

/// What the app adds around `AppUpdater`; Sparkle itself is covered by `scripts/verify-updater.py`.
@MainActor
final class UpdateReminderTests: XCTestCase {
    private func withContainer(_ body: (AppContainer) throws -> Void) rethrows {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        try body(isolated.container)
    }

    /// The part of the string catalogs a menu title needs; the test bundle itself holds only English.
    private func translations(of key: String) throws -> [String: String] {
        struct Catalog: Decodable {
            struct Entry: Decodable { var localizations: [String: Localization]? }
            struct Localization: Decodable { var stringUnit: Unit? }
            struct Unit: Decodable { var value: String }
            var strings: [String: Entry]
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/App/Localizable.xcstrings"))
        let entry = try XCTUnwrap(try JSONDecoder().decode(Catalog.self, from: data).strings[key], key)
        return (entry.localizations ?? [:]).compactMapValues(\.stringUnit?.value).merging(["en": key]) { value, _ in value }
    }

    func testMenuTitlesFitInEveryLanguage() throws {
        for key in ["Update to %@…", "%@ Installs on Quit…", "Updates When This Finishes"] {
            let titles = try translations(of: key)
            XCTAssertEqual(titles.count, 5, key)
            for (language, title) in titles {
                XCTAssertTrue(MenuTitle.fits(title.replacingOccurrences(of: "%@", with: "0.38.10")), "\(language): \(title)")
            }
        }
        XCTAssertEqual(MenuTitle.update(.init(version: "0.38.10")), "Update to 0.38.10…")
        XCTAssertEqual(MenuTitle.update(.init(version: "0.38.10", isDownloaded: true)), "0.38.10 Installs on Quit…")
    }

    func testTheIconShowsAProblemBeforeAnUpdate() {
        withContainer { container in
            XCTAssertEqual(container.menuBarImage.accessibilityDescription, "Glyvox")
            container.updates.preview(.init(version: "0.38.3"))
            let icon = container.menuBarImage
            XCTAssertEqual(icon.accessibilityDescription, "Glyvox, update available")
            XCTAssertTrue(icon.isTemplate)
            XCTAssertEqual(icon.size, MenuBarIcon.attention(label: "").size, "The icon keeps its width when the reason changes")
        }
        withContainer { container in
            container.updates.preview(.init(version: "0.38.3", isDownloaded: true))
            XCTAssertEqual(container.menuBarImage.accessibilityDescription, "Glyvox", "A downloaded update needs nobody")
        }
        let problem = AppContainer.menuBarImage(symbol: "mic", attention: .microphonePermission, offersUpdate: true)
        XCTAssertEqual(problem.accessibilityDescription, "Glyvox, needs attention. \(DictationAttention.microphonePermission.title)")
    }

    func testAnUpdateNamesTheWorkItWaitsFor() {
        withContainer { container in
            let pipeline = container.pipeline
            XCTAssertNil(container.workDelayingUpdates)
            XCTAssertNil(container.updates.busyNote)

            var work = TranscribeWork.transcription
            pipeline.describeTranscribeWork = { work }
            pipeline.isProcessingMedia = true
            defer { pipeline.isProcessingMedia = false }
            var reasons: Set<String> = []
            for current in [TranscribeWork.transcription, .summary, .modelDownload, .recording, .savingRecording] {
                work = current
                reasons.insert(container.workDelayingUpdates ?? "")
            }
            XCTAssertEqual(reasons.count, 5)
            XCTAssertFalse(reasons.contains(""))

            container.updates.preview()
            work = .summary
            XCTAssertFalse(container.updates.canCheckForUpdates)
            XCTAssertEqual(container.updates.busyNote, "Glyvox is writing a summary. You can check for updates when that ends.")
        }
    }
}
