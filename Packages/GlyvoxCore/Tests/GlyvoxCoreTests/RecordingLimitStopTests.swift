import XCTest
@testable import GlyvoxCore

final class RecordingLimitStopTests: XCTestCase {
    /// Each reason names its own limit and says that later speech is missing.
    func testNoticesNameTheLimitAndTheMissingSpeech() {
        XCTAssertEqual(RecordingLimitStop.setting(seconds: 600).notice,
                       "Recording stopped after 10:00, the maximum in Settings. Anything you said after that wasn’t recorded.")
        XCTAssertEqual(RecordingLimitStop.setting(seconds: 94.6).notice,
                       "Recording stopped after 1:35, the maximum in Settings. Anything you said after that wasn’t recorded.")
        XCTAssertEqual(RecordingLimitStop.phoneSetting(seconds: 300).notice,
                       "Recording stopped after 5:00, the recording limit in Glyvox Settings. Anything you said after that wasn’t recorded.")
        XCTAssertEqual(RecordingLimitStop.service(name: "Groq", seconds: 480).notice,
                       "Recording stopped after 8:00, the longest Groq can transcribe at once. Anything you said after that wasn’t recorded.")
    }

    func testTheShortNoticeNamesTheSameLimit() {
        for stop in [RecordingLimitStop.setting(seconds: 480), .phoneSetting(seconds: 480), .service(name: "Groq", seconds: 480)] {
            XCTAssertEqual(stop.shortNotice, "Recording stopped at the 8:00 limit.")
        }
    }

    /// Settings ended the recording unless the service takes less than Settings asks for.
    func testReasonIsTheServiceOnlyWhenItTakesLessThanSettings() {
        let asr = ASRConfig(kind: .groq)
        for onPhone in [false, true] {
            XCTAssertEqual(RecordingLimitStop(seconds: 480, requested: 600, asr: asr, onPhone: onPhone), .service(name: "Groq", seconds: 480))
        }
        XCTAssertEqual(RecordingLimitStop(seconds: 60, requested: 60, asr: asr), .setting(seconds: 60))
        XCTAssertEqual(RecordingLimitStop(seconds: 60, requested: 60, asr: asr, onPhone: true), .phoneSetting(seconds: 60))
        // An older saved value above the ten-minute maximum is not a service limit.
        XCTAssertEqual(RecordingLimitStop(seconds: 600, requested: 900, asr: asr), .setting(seconds: 600))
    }
}
