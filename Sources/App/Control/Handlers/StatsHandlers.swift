import Foundation
import GlyvoxControl
import GlyvoxCore

/// Home's totals and timing, and the measurements Settings shows. Counts and names only.
@MainActor
enum StatsHandlers {
    static let handlers: [String: ControlOperation] = ["stats": stats]

    private static func stats(_ context: ControlContext) async throws -> ControlResult {
        guard let history = context.container.history else {
            throw ControlError(.internal, "History is not available.", next: "glyvox doctor")
        }
        let period = context.arguments.string("period") ?? "all"
        let days = ["today": 1, "week": 7][period]
        let (overview, stages, speed) = try await Task.detached {
            (try history.overview(days: days, calendarDay: period == "today", pulseLimit: 0, appLimit: 50),
             try history.stageStatistics(days: days, calendarDay: period == "today"), try history.speedStatistics())
        }.value
        var measurements: [String: JSONValue] = [
            "checked": .int(speed.checked), "flagged": .int(speed.flagged), "sendRequested": .int(speed.sendRequested), "sent": .int(speed.sent),
        ]
        if let snapshot = await context.container.pipeline.metrics?.snapshot() {
            let ai = snapshot.deliveries(matching: SpeedMetricsSnapshot.aiDestinationPrefixes)
            measurements.merge([
                "since": .date(snapshot.since), "acceptedPresses": .int(snapshot.acceptedPresses), "ignoredPresses": .int(snapshot.ignoredPresses),
                "medianCaptureSeconds": .optional(snapshot.medianCaptureMs().map { Double($0) / 1000 }),
                "aiDeliveries": ["delivered": .int(ai.delivered), "sentUnconfirmed": .int(ai.sentUnverified), "notDelivered": .int(ai.notDelivered)],
            ]) { $1 }
        }
        return ControlResult([
            "period": .string(period),
            "dictations": .int(overview.stats.dictations), "words": .int(overview.stats.words),
            "speakingSeconds": .number(overview.stats.audioSeconds), "wordsPerMinute": .number(Double(overview.stats.wordsPerMinute)),
            "minutesSaved": .optional(overview.stats.minutesSaved.map(Double.init)), "longestWords": .int(overview.longestWords),
            "activeDays": .int(overview.activeDays), "streakDays": .int(overview.streakDays),
            "apps": .array(overview.topApps.map { ["id": .optional($0.bundleId), "name": .string($0.name), "words": .int($0.words)] }),
            "stages": ["speaking": stage(stages.speaking), "transcription": stage(stages.transcription), "refinement": stage(stages.refinement)],
            "speechModels": .array(stages.speechModels.map(model)), "refinementModels": .array(stages.refinementModels.map(model)),
            "measurements": .object(measurements),
        ])
    }

    private static func values(_ stage: StageStatistics.Stage) -> [String: JSONValue] {
        ["dictations": .int(stage.dictations), "averageSeconds": .number(stage.averageSeconds),
         "secondsPer100Words": .optional(stage.secondsPer100Words)]
    }

    private static func stage(_ stage: StageStatistics.Stage) -> JSONValue { .object(values(stage)) }

    private static func model(_ model: StageStatistics.Model) -> JSONValue {
        .object(values(model.stage).merging([
            "name": .string(model.name), "location": .optional(model.onDevice.map { $0 ? "local" : "cloud" }),
        ]) { $1 })
    }
}
