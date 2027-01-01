import Foundation
import GRDB

/// How fast the system model writes on this device, taken from the dictations it refined before (AD-470).
/// It writes about as much as was said, so ten minutes of speech can take longer than anyone set it to
/// wait for. Then the words arrive at once, as they were recognized. Never a number measured elsewhere.
public struct RefinementPace: Equatable, Sendable {
    /// What the model wrote for one dictation, in thirds of a token, and how long that took.
    struct Sample: Equatable, Sendable {
        let written: Int
        let seconds: TimeInterval
    }
    /// The latest first.
    let samples: [Sample]

    /// Only this much past the limit is clearly too long. When in doubt the words are sent: waiting in
    /// vain costs less than words that could have been refined.
    static let clearlyPastLimit = 1.25

    /// About how long a text of this length takes; nil when fewer than three dictations can tell.
    /// Each request needs a moment before it writes, at most as long as the shortest one took. Only a
    /// dictation at least a tenth as long tells enough about the rest. Of the latest nine the third fastest
    /// counts: some waited for a busy Mac, and older ones may come from a slower system model.
    func seconds(for length: Int) -> TimeInterval? {
        guard let start = samples.map(\.seconds).min() else { return nil }
        let times = samples.filter { $0.written * 10 >= length && $0.seconds > start }.prefix(9)
            .map { start + Double(length) * ($0.seconds - start) / Double($0.written) }.sorted()
        return times.count < 3 ? nil : times[(times.count - 1) / 3]
    }

    /// Only for plain cleanup: a summary or the person's own instructions may ask for much less text.
    func isTooSlow(for request: RefineRequest, limit: TimeInterval) -> Bool {
        guard request.keepsLength, let seconds = seconds(for: MeetingSummaryPrompt.tokenThirds(request.transcript)) else { return false }
        return seconds > limit * Self.clearlyPastLimit
    }

    /// Nil for every other provider: a service's speed changes from one moment to the next.
    static func read(from history: HistoryStore?, for llm: LLMConfig) async -> RefinementPace? {
        guard llm.kind == .appleIntelligence, let history else { return nil }
        return await Task.detached(priority: .userInitiated) { try? history.refinementPace(engine: AppleIntelligenceRefiner.engineID) }.value
    }
}

extension HistoryStore {
    /// From the latest dictations. One with an error may hold words that the model did not write. A summary is
    /// much shorter than what was said and an edit much longer than its instruction: both write new words,
    /// which takes longer than repeating what was said.
    func refinementPace(engine: String) throws -> RefinementPace {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT rawTranscript, refinedText, llmMs FROM (SELECT * FROM dictation ORDER BY createdAt DESC LIMIT 200)
                WHERE llmEngine = ? AND llmMs > 0 AND error IS NULL ORDER BY createdAt DESC
                """, arguments: [engine])
            return RefinementPace(samples: rows.compactMap {
                let said = MeetingSummaryPrompt.tokenThirds($0["rawTranscript"] as String), written = MeetingSummaryPrompt.tokenThirds($0["refinedText"] as String)
                guard written > 0, said <= written * 2, written <= said * 2 else { return nil }
                return .init(written: written, seconds: Double($0["llmMs"] as Int) / 1000)
            })
        }
    }
}
