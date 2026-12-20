import Foundation

/// Times of day on the 24-hour clock in every language and region: 01:32 or
/// 1:32, whichever the region writes, never "凌晨1:32" or "1:32 AM". The day
/// period widened History's timeline past its column, and dates keep the
/// region's own format.
enum ClockTime {
    static func time(_ date: Date, locale: Locale = .current) -> String {
        date.formatted(style(.init(date: .omitted, time: .shortened), locale))
    }

    /// Full date and time; `seconds` for tooltips and details.
    static func dateTime(_ date: Date, seconds: Bool = false, locale: Locale = .current) -> String {
        date.formatted(style(.init(date: .abbreviated, time: seconds ? .standard : .shortened), locale))
    }

    /// Month, day and time, without the year.
    static func dayTime(_ date: Date, locale: Locale = .current) -> String {
        date.formatted(style(.dateTime.month(.abbreviated).day().hour().minute(), locale))
    }

    private static func style(_ style: Date.FormatStyle, _ locale: Locale) -> Date.FormatStyle {
        var components = Locale.Components(locale: locale)
        components.hourCycle = .zeroToTwentyThree
        return style.locale(Locale(components: components))
    }
}
