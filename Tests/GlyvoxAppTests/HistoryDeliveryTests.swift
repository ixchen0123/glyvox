import GlyvoxCore
import XCTest

final class HistoryDeliveryTests: XCTestCase {
    func testHistoryShowsWhereTextActuallyWent() {
        var record = DictationRecord(mode: "Note", family: "general", rawTranscript: "a", refinedText: "a",
                                     finalText: "a", asrEngine: "test", audioSeconds: 1, asrMs: 0, llmMs: 0, inserted: false)
        for (destination, title) in [(DictationRecord.copyDestination, String(localized: "Copy Only")),
                                     (DictationRecord.fileDestination, String(localized: "Add to File")),
                                     (TextOutputDestination.script.rawValue, String(localized: "Script delivery"))] {
            record.outputDestination = destination
            record.outputSucceeded = true
            XCTAssertEqual(record.deliveryDetail.label, title)
            XCTAssertEqual(record.deliveryDetail.value, String(localized: "completed"))
            record.outputSucceeded = false
            XCTAssertEqual(record.deliveryDetail.value, String(localized: "failed or interrupted"))
        }
        record.outputDestination = TextOutputDestination.cursor.rawValue
        record.outputSucceeded = true
        XCTAssertEqual(record.deliveryDetail.value, String(localized: "Pasted; this app doesn't expose text to confirm it"))
        record.inserted = true
        XCTAssertEqual(record.deliveryDetail.value, String(localized: "yes"))
    }
}
