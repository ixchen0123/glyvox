import Foundation

/// The last seconds before a recording stops by itself (AD-265): whether to count
/// down, from which second, and what to show at a given moment. No view, clock or
/// pipeline, so every rule can be tested with fixed times.
struct RecordingLimitCountdown: Equatable {
    /// What the recording window shows at one moment.
    struct Reading: Equatable {
        /// Whole seconds left, never below 1 while the recording still runs.
        let remaining: Int
        /// The number the countdown started from. Its width is reserved throughout.
        let lead: Int

        var isUrgent: Bool { remaining <= RecordingLimitCountdown.urgentSeconds }
    }

    static let longestLead = 30
    static let shortestLead = 5
    static let urgentSeconds = 10
    /// Absorbs the rounding of dates and capture time, so 30.0000001 reads 30.
    private static let tolerance = 0.001

    /// The limit in effect, whether it comes from Settings, the service or kept recordings.
    let limit: TimeInterval
    /// Seconds before the limit at which the countdown starts.
    let lead: Int

    /// Nil when there is no limit, or it is too short for a countdown to help: under
    /// 20 seconds, a quarter of the limit leaves less than five seconds.
    init?(limit: TimeInterval?) {
        guard let limit, limit.isFinite, limit > 0 else { return nil }
        let lead = Int(min(Double(Self.longestLead), limit / 4))
        guard lead >= Self.shortestLead else { return nil }
        self.limit = limit
        self.lead = lead
    }

    /// Nil until the countdown starts.
    func reading(after elapsed: TimeInterval) -> Reading? {
        let left = limit - elapsed - Self.tolerance
        guard left <= Double(lead) else { return nil }
        return Reading(remaining: min(lead, max(1, Int(left.rounded(.up)))), lead: lead)
    }

    /// The only moments the display changes: the start, then once a second from
    /// `lead` to 1. A window that follows these stays idle for the rest of the recording.
    /// The limit itself closes the list because `TimelineView` never delivers the last date.
    func changes(from start: Date) -> [Date] {
        [start] + (0...lead).reversed().map { start.addingTimeInterval(limit - Double($0)) }
    }
}
