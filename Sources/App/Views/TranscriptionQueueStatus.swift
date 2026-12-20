import GlyvoxCore
import SwiftUI

/// The file the command-line queue is working on, as Transcribe shows it (AD-211).
struct TranscriptionQueueSummary: Equatable {
    enum Phase: Equatable {
        case running(activity: String)
        /// Dictation, a recording or cleanup took over partway; the queue resumes by itself.
        case paused
        /// Not started yet, while something else is using the engine.
        case waiting
    }
    let title: String
    let phase: Phase
    var startedAt: Date?
    /// Nil while the total is unknown.
    var progress: Double?
    /// Files after this one.
    var filesAfter: Int

    var status: String {
        switch phase {
        case .running(let activity): activity
        case .paused: String(localized: "Paused; resumes by itself")
        case .waiting: String(localized: "Waiting for other work to finish")
        }
    }
    var isRunning: Bool {
        if case .running = phase { true } else { false }
    }
}

extension TranscriptionQueueSummary {
    /// Nil with nothing left to transcribe, so Transcribe looks as it does without a queue.
    @MainActor init?(_ queue: TranscriptionQueue) {
        let items = queue.jobs.flatMap(\.items).filter { !$0.state.isFinished }
        guard !items.isEmpty else { return nil }
        if let activity = queue.activity {
            let others = items.count { $0.id != activity.itemID }
            self.init(title: activity.name, phase: .running(activity: activity.label),
                      startedAt: items.first { $0.id == activity.itemID }?.startedAt,
                      progress: activity.progress, filesAfter: others)
        } else {
            // The file the queue continues with: a started one before new ones.
            let next = items.first { $0.state == .paused } ?? items[0]
            self.init(title: next.name, phase: next.state == .paused ? .paused : .waiting, filesAfter: items.count - 1)
        }
    }
}

extension TranscriptionQueue {
    /// The card stands for the whole queue, so its button ends every job.
    /// Finished files keep their transcripts.
    func cancelAll() {
        for job in jobs where !job.isFinished { try? cancel(jobID: job.id) }
    }
}

/// One card for the whole queue, in the place and shape of a single transcription.
struct TranscriptionQueueStatus: View {
    let summary: TranscriptionQueueSummary
    let cancel: () -> Void

    var body: some View {
        Card(spacing: Theme.controlSpacing) {
            HStack(spacing: Theme.controlSpacing) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: summary.title).appFont(.body, weight: .semibold)
                        .lineLimit(1).truncationMode(.middle).help(summary.title)
                    HStack(spacing: 6) {
                        Text(verbatim: summary.status).lineLimit(1)
                        if case .running = summary.phase, let startedAt = summary.startedAt {
                            Text(startedAt, style: .timer).monospacedDigit().fixedSize()
                        }
                    }.supportingText()
                }
                Spacer(minLength: 0)
                if summary.filesAfter > 0 {
                    Text("\(summary.filesAfter) more in queue", comment: "Files waiting after the one being transcribed").supportingText().monospacedDigit().fixedSize()
                }
                Button(summary.filesAfter > 0 ? String(localized: "Cancel All") : String(localized: "Cancel"), action: cancel)
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityIdentifier("meetings.queue.cancel")
            }
            progress
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meetings.queue")
    }

    /// A held file shows no bar unless its progress is known: an indeterminate
    /// one would suggest work and an empty one lost progress.
    @ViewBuilder private var progress: some View {
        if summary.isRunning || summary.progress != nil {
            ProgressView(value: summary.progress).controlSize(.small)
                .accessibilityLabel(Text(verbatim: summary.title))
        }
    }
}

#if DEBUG
extension TranscriptionQueueSummary {
    /// `GLYVOX_RENDER_QUEUE=running|paused|waiting|last` shows the card without a queue.
    static func render(_ state: String?) -> TranscriptionQueueSummary? {
        let title = "Interview with the product team 2026-12-18 (edited final).m4a"
        switch state {
        case "running":
            return .init(title: title, phase: .running(activity: String(localized: "Transcribing…")), startedAt: Date(), progress: 0.42, filesAfter: 11)
        case "paused": return .init(title: title, phase: .paused, filesAfter: 11)
        case "waiting": return .init(title: title, phase: .waiting, filesAfter: 1)
        case "last":
            return .init(title: "Weekly.m4a", phase: .running(activity: String(localized: "Transcribing…")), startedAt: Date(), progress: 0.8, filesAfter: 0)
        default: return nil
        }
    }
}
#endif
