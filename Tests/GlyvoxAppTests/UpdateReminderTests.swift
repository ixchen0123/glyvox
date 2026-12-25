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
