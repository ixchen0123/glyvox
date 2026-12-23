import XCTest
@testable import GlyvoxCore

final class RecordingLimitStopTests: XCTestCase {
    /// Each reason names its own limit and says that later speech is missing.
    func testNoticesNameTheLimitAndTheMissingSpeech() {
        XCTAssertEqual(RecordingLimitStop.setting(seconds: 600).notice,
                       "Recording stopped after 10:00, the maximum in Settings. Anything you said after that wasn’t recorded.")
        XCTAssertEqual(RecordingLimitStop.setting(seconds: 94.6).notice,
                       "Recording stopped after 1:35, the maximum in Settings. Anything you said after that wasn’t recorded.")
        XCTAssertEqual(RecordingLimitStop.service(name: "Groq", seconds: 480).notice,
                       "Recording stopped after 8:00, the longest Groq can transcribe at once. Anything you said after that wasn’t recorded.")
    }
}
