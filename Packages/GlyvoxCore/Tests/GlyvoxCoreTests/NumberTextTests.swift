import XCTest
@testable import GlyvoxCore

/// Numbers people read follow their region (AD-305), whatever region this Mac uses.
final class NumberTextTests: XCTestCase {
    private struct Expected {
        let region, decimal, wordError, uptime, price, smallPrice, download, tinyDownload: String
    }

    func testNumbersFollowTheRegion() {
        let cases = [
            Expected(region: "en_US", decimal: "0.2", wordError: "10.3%", uptime: "99.90%", price: "$0.10", smallPrice: "$0.0045",
                     download: "42.0%", tinyDownload: "<0.1%"),
            Expected(region: "es_ES", decimal: "0,2", wordError: "10,3 %", uptime: "99,90 %", price: "0,10 US$", smallPrice: "0,0045 US$",
                     download: "42,0 %", tinyDownload: "<0,1 %"),
            Expected(region: "ja_JP", decimal: "0.2", wordError: "10.3%", uptime: "99.90%", price: "$0.10", smallPrice: "$0.0045",
                     download: "42.0%", tinyDownload: "<0.1%"),
            Expected(region: "zh_CN", decimal: "0.2", wordError: "10.3%", uptime: "99.90%", price: "US$0.10", smallPrice: "US$0.0045",
                     download: "42.0%", tinyDownload: "<0.1%"),
            Expected(region: "zh_TW", decimal: "0.2", wordError: "10.3%", uptime: "99.90%", price: "US$0.10", smallPrice: "US$0.0045",
                     download: "42.0%", tinyDownload: "<0.1%"),
        ]
        for expected in cases {
            let locale = Locale(identifier: expected.region)
            func check(_ text: String, _ value: String, line: UInt = #line) {
                XCTAssertEqual(Self.plainSpaces(text), value, expected.region, line: line)
            }
            check(NumberText.decimal(0.2, locale: locale), expected.decimal)
            check(NumberText.percent(0.103, locale: locale), expected.wordError)
            check(NumberText.percent(0.999, places: 2...2, locale: locale), expected.uptime)
            check(NumberText.dollars(0.10, locale: locale), expected.price)
            check(NumberText.dollars(0.0045, locale: locale), expected.smallPrice)
            check(NumberText.dollarsPerHour(0.10, locale: locale), expected.price + "/hr")
            check(NumberText.dollarsPerHour(0.10, estimated: true, locale: locale), "≈" + expected.price + "/hr")
            check(ModelDownloader.Progress.percentage(0.42, locale: locale), expected.download)
            check(ModelDownloader.Progress.percentage(0.0004, locale: locale), expected.tinyDownload)
        }
    }

    /// The recording window's time shows tenths and never rounds up to a second that has not passed.
    func testTimerFollowsTheRegion() {
        for (region, separator) in [("en_US", "."), ("es_ES", ","), ("ja_JP", "."), ("zh_CN", "."), ("zh_TW", ".")] {
            let locale = Locale(identifier: region)
            for (seconds, value) in [(-1, "0:00.0"), (0, "0:00.0"), (7.49, "0:07.4"), (59.99, "0:59.9"), (67.25, "1:07.2"), (600, "10:00.0"), (3_665.5, "61:05.5")] {
                XCTAssertEqual(NumberText.timer(seconds, locale: locale), value.replacingOccurrences(of: ".", with: separator), region)
            }
        }
    }

    /// A whole share needs no decimals, and an unfinished download never reads as complete.
    func testRoundingKeepsItsMeaning() {
        for region in ["en_US", "es_ES", "ja_JP", "zh_CN", "zh_TW"] {
            let locale = Locale(identifier: region)
            XCTAssertTrue(NumberText.percent(0.12, locale: locale).hasPrefix("12"), region)
            XCTAssertFalse(NumberText.percent(0.12, locale: locale).contains("0"), region)
            XCTAssertTrue(ModelDownloader.Progress.percentage(0.99999, locale: locale).hasPrefix("99"), region)
        }
        for tenth in 1...1000 {
            let expected = "\(tenth / 10).\(tenth % 10)%"
            XCTAssertEqual(ModelDownloader.Progress.percentage(Double(tenth) / 1000, locale: Locale(identifier: "en_US")), expected)
        }
    }

    /// Regions separate a number from its sign or unit with a no-break space.
    private static func plainSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
