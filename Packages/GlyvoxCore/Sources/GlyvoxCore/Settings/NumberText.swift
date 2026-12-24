import Foundation

/// Decimals, percentages and prices as the person's region writes them (AD-305):
/// "0.2" in the United States, "0,2" in Spain. Only for text people read. JSON,
/// subtitles, logs, requests and saved values keep their fixed format.
public enum NumberText {
    public static func decimal(_ value: Double, places: Int = 1, locale: Locale = .autoupdatingCurrent) -> String {
        value.formatted(.number.precision(.fractionLength(places)).locale(locale))
    }

    /// 0.103 reads "10.3%". `roundedDown` never lets an unfinished share read as complete.
    public static func percent(_ fraction: Double, places: ClosedRange<Int> = 0...1, roundedDown: Bool = false,
                               locale: Locale = .autoupdatingCurrent) -> String {
        fraction.formatted(.percent.precision(.fractionLength(places))
            .rounded(rule: roundedDown ? .down : .toNearestOrEven).locale(locale))
    }

    /// A running time to the tenth of a second: "1:07.4", "1:07,4" in Spain.
    public static func timer(_ seconds: Double, locale: Locale = .autoupdatingCurrent) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .minuteSecond(
            padMinuteToLength: 1, fractionalSecondsLength: 1, roundFractionalSeconds: .towardZero)).locale(locale))
    }

    /// US dollars, with the extra decimals that small per-minute prices need.
    public static func dollars(_ amount: Double, locale: Locale = .autoupdatingCurrent) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(2...4)).locale(locale))
    }

    static func dollarsPerHour(_ amount: Double, estimated: Bool = false, locale: Locale = .autoupdatingCurrent) -> String {
        let price = String(localized: "\(dollars(amount, locale: locale))/hr", bundle: .module, comment: "Price for an hour of audio. Keep it short: it is a table column.")
        return estimated ? "≈" + price : price
    }

    /// A price with and without a paid option Glyvox may use.
    static func dollarsPerHour(_ amounts: ClosedRange<Double>, locale: Locale = .autoupdatingCurrent) -> String {
        let low = dollars(amounts.lowerBound, locale: locale), high = dollars(amounts.upperBound, locale: locale)
        return String(localized: "\(low)–\(high)/hr", bundle: .module, comment: "The lowest and highest price for an hour of audio. Keep it short: it is a table column.")
    }
}
