import Foundation

/// The dates of a cloud model its provider is retiring, for speech (`SpeechModelRetirement`)
/// and refinement (`RefinementModelRetirement`) alike. Glyvox announces them and never blocks,
/// hides or replaces a model: providers postpone retirements, and the choice belongs to the user.
public protocol ModelRetirement: Sendable {
    /// Midnight UTC of the day the model is due to stop working.
    var date: Date { get }
    /// The official page that states the date.
    var source: URL { get }
    /// The day `source` was last read.
    var checkedOn: Date { get }
}

extension ModelRetirement {
    /// From the retirement day on.
    public func hasPassed(at now: Date) -> Bool { now >= date }

    /// The provider's calendar day, the same in every time zone.
    public func dateText(_ style: Date.FormatStyle.DateStyle, locale: Locale = .current) -> String { Self.text(date, style, locale) }
    public func checkedText(_ style: Date.FormatStyle.DateStyle, locale: Locale = .current) -> String { Self.text(checkedOn, style, locale) }

    static func text(_ date: Date, _ style: Date.FormatStyle.DateStyle, _ locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: style, time: .omitted, locale: locale, timeZone: .gmt))
    }

    static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
