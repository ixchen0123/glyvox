import Foundation
import XCTest
@testable import Glyvox

/// Times of day use the 24-hour clock in every language: no "凌晨", "下午" or
/// "AM", even where the region or the iOS setting asks for a 12-hour clock.
final class ClockTimeTests: XCTestCase {
    private let locales = ["en_US", "en_GB", "en_TW", "es_ES", "es_MX", "es_US", "ja_JP", "ja_TW",
                           "zh-Hans_CN", "zh-Hans_TW", "zh-Hant_TW", "zh-Hant_HK",
                           "en_US@hours=h12", "es_MX@hours=h12", "ja_JP@hours=h12",
                           "zh-Hans_CN@hours=h12", "zh-Hant_TW@hours=h12"].map(Locale.init(identifier:))

    func testTimesAreDigitsOnlyAllDay() {
        let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_797_800_000))
        for locale in locales {
            var seen = Set<String>()
            for minute in stride(from: 0, to: 24 * 60, by: 10) {
                let time = ClockTime.time(start.addingTimeInterval(Double(minute) * 60), locale: locale)
                XCTAssertTrue(time.allSatisfy { $0.isNumber || $0 == ":" }, "\(locale.identifier): \(time)")
                seen.insert(time)
            }
            XCTAssertEqual(seen.count, 24 * 6, locale.identifier)
        }
    }

    func testDatesWithTimesKeepTheirFormatWithoutADayPeriod() throws {
        let parts = DateComponents(year: 2026, month: 12, day: 21)
        for (hour, expected) in [(1, "1:32"), (13, "13:32")] {
            var parts = parts
            parts.hour = hour
            parts.minute = 32
            let date = try XCTUnwrap(Calendar.current.date(from: parts))
            for locale in locales {
                for text in [ClockTime.dateTime(date, locale: locale), ClockTime.dayTime(date, locale: locale)] {
                    XCTAssertTrue(text.contains(expected), "\(locale.identifier): \(text)")
                    XCTAssertNil(text.range(of: "[AaPp]\\.?\\s?[Mm]\\b|上午|下午|凌晨|午前|午後", options: .regularExpression),
                                 "\(locale.identifier): \(text)")
                }
            }
        }
    }

    /// No iOS source formats a time of day with the system's 12- or 24-hour choice.
    func testSourcesFormatTimesOnlyThroughClockTime() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let pattern = "style: *\\.time\\b|time: *\\.(shortened|standard|complete)|\\.hour\\(|timeStyle|setLocalizedDateFormatFromTemplate"
        var scanned = 0
        for folder in ["Glyvox", "Keyboard", "Widgets", "Shared"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                scanned += 1
                let source = try String(contentsOf: file, encoding: .utf8)
                XCTAssertNil(source.range(of: pattern, options: .regularExpression), file.lastPathComponent)
            }
        }
        XCTAssertGreaterThan(scanned, 20)
    }
}
