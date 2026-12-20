import AppKit
import XCTest

/// Times of day never carry a day period ("凌晨", "AM"), which overflowed
/// History's timeline on Macs set to a 12-hour region.
@MainActor
final class ClockTimeTests: XCTestCase {
    /// Every shipped language in its own regions and in a 12-hour one.
    private let locales = ["en_US", "en_GB", "en_TW", "es_ES", "es_MX", "es_US", "ja_JP", "ja_TW",
                           "zh-Hans_CN", "zh-Hans_TW", "zh-Hant_TW", "zh-Hant_HK",
                           // A saved 12-hour preference must not bring the day period back.
                           "zh_TW@hours=h12", "en_US@hours=h12"].map(Locale.init(identifier:))

    func testTimesAreDigitsOnlyAndFitTheTimelineAllDay() throws {
        let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_797_800_000))
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        for locale in locales {
            var seen = Set<String>()
            for minute in 0..<(24 * 60) {
                let time = ClockTime.time(start.addingTimeInterval(Double(minute) * 60), locale: locale)
                seen.insert(time)
                XCTAssertTrue(time.allSatisfy { $0.isNumber || $0 == ":" }, "\(locale.identifier): \(time)")
                XCTAssertLessThanOrEqual((time as NSString).size(withAttributes: [.font: font]).width,
                                         HistoryTimelineButton.timeWidth, "\(locale.identifier): \(time)")
            }
            // Without a day period, morning and evening must still read differently.
            XCTAssertEqual(seen.count, 24 * 60, locale.identifier)
        }
    }

    func testDatesWithTimesKeepTheirFormatWithoutADayPeriod() throws {
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 13, minute: 32, second: 5)))
        let taiwan = Locale(identifier: "zh-Hant_TW")
        XCTAssertEqual(ClockTime.dateTime(date, locale: taiwan), "2026年12月21日 13:32")
        XCTAssertEqual(ClockTime.dateTime(date, seconds: true, locale: taiwan), "2026年12月21日 13:32:05")
        XCTAssertEqual(ClockTime.dayTime(date, locale: taiwan), "12月21日 13:32")
        for locale in locales {
            for text in [ClockTime.dateTime(date, locale: locale), ClockTime.dateTime(date, seconds: true, locale: locale),
                         ClockTime.dayTime(date, locale: locale)] {
                XCTAssertTrue(text.contains("13:32"), "\(locale.identifier): \(text)")
                XCTAssertNil(text.range(of: "[AaPp]\\.?\\s?[Mm]\\b|上午|下午|凌晨|午後", options: .regularExpression), "\(locale.identifier): \(text)")
            }
        }
    }
}
