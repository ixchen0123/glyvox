import AppKit
import GlyvoxCore
import SwiftUI
import XCTest

/// A cleanup asked for outside Settings only opens the existing confirmation.
@MainActor
final class CleanupRequestTests: XCTestCase {
    func testARequestOpensSettingsAndWaitsForAPerson() async throws {
        let fixture = IsolatedContainer()
        defer { fixture.tearDown() }
        let container = fixture.container
        let history = try XCTUnwrap(container.history)
        _ = try history.save(DictationRecord(mode: "fixture", family: "document", rawTranscript: "Stored text",
            refinedText: "Stored text", finalText: "Stored text", asrEngine: "fixture",
            audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: false), samples: nil)

        XCTAssertTrue(container.requestCleanup(.history))
        XCTAssertEqual(container.navigation.page, .configuration)
        XCTAssertFalse(container.showsSetupWindow)
        XCTAssertFalse(container.requestCleanup(.reset), "A waiting request must not be replaced")
        XCTAssertEqual(container.navigation.requestedCleanup, .history)

        // The real Settings page, in a window nobody sees and that never takes focus.
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.animationBehavior = .none
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ConfigurationPage().environment(container))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderBack(nil)
        defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }

        try await wait("the confirmation") { panel.attachedSheet != nil }
        let sheet = try XCTUnwrap(panel.attachedSheet)
        sheet.alphaValue = 0
        XCTAssertNil(container.navigation.requestedCleanup)
        XCTAssertTrue(container.navigation.isConfirmingCleanup)
        XCTAssertFalse(container.requestCleanup(.reset), "An open confirmation must keep its scope")
        XCTAssertEqual(try history.count(), 1, "A request must not delete anything")
        XCTAssertGreaterThan(try XCTUnwrap(scrollView(in: host)).contentView.bounds.minY, 1000, "The section must be in view")

        // Return pressed while typing elsewhere must not confirm a deletion.
        let buttons = views(in: sheet.contentView).compactMap { $0 as? NSButton }
        let titles = buttons.map { "\($0.title)|\($0.keyEquivalent.debugDescription)" }
        let cancel = try XCTUnwrap(buttons.first { $0.title == "Cancel" }, "\(titles)")
        let remove = try XCTUnwrap(buttons.first { $0.title == "Remove History" }, "\(titles)")
        XCTAssertNotEqual(remove.keyEquivalent, "\r", "\(titles)")
        cancel.performClick(nil)

        try await wait("the dismissal") { panel.attachedSheet == nil && !container.navigation.isConfirmingCleanup }
        XCTAssertEqual(try history.count(), 1)
        XCTAssertTrue(container.canStartCleanup)
    }

    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        views(in: view).compactMap { $0 as? NSScrollView }.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }
}
