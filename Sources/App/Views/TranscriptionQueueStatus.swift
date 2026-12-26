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
        /// A service or the setup refused every file that is left; `hold` says why.
        case held
    }
    /// Why files wait, and what happens next (AD-431).
    struct Hold: Equatable {
        let text: String
        /// Nothing happens until someone presses Continue.
        let needsPerson: Bool
        /// False without a network: trying now would only fail again.
        let canContinue: Bool
    }
    let title: String
    let phase: Phase
    /// For the running file. Nil until its speed is measured.
    var secondsRemaining: Double?
    /// Nil while the total is unknown.
    var progress: Double?
    /// Files after this one.
    var filesAfter: Int
    /// Also while a file runs that it does not concern.
    var hold: Hold?

    /// Nil when the reason for the wait says it all.
    var status: String? {
        switch phase {
        case .running(let activity): TranscriptionProgressText.line(activity, secondsRemaining: secondsRemaining)
        case .paused: String(localized: "Paused; resumes by itself")
        case .waiting: String(localized: "Waiting for other work to finish")
        case .held: nil
        }
    }
    var isRunning: Bool {
        if case .running = phase { true } else { false }
    }
}

extension TranscriptionQueueSummary {
    /// Nil with nothing left to transcribe, so Transcribe looks as it does without a queue.
    @MainActor init?(_ queue: TranscriptionQueue, asset: (String) -> RecordingAsset? = { _ in nil }) {
        let items = queue.jobs.flatMap(\.items).filter { !$0.state.isFinished }
        guard !items.isEmpty else { return nil }
        let held = queue.jobs.compactMap { job in queue.hold(jobID: job.id).map { (job: job, hold: $0) } }
        // The one that a person has to deal with comes first.
        let shown = held.first { $0.hold.needsPerson } ?? held.first
        if let activity = queue.activity {
            let others = items.count { $0.id != activity.itemID }
            let current = items.first { $0.id == activity.itemID }
            self.init(title: current?.shownName(asset) ?? activity.name, phase: .running(activity: activity.label),
                      secondsRemaining: activity.secondsRemaining,
                      progress: activity.progress, filesAfter: others, hold: shown.map { Hold($0.hold, besideOthers: true) })
        } else {
            let heldIDs = Set(held.flatMap(\.job.items).map(\.id))
            let free = items.filter { !heldIDs.contains($0.id) }
            // The file the queue continues with: a started one before new ones.
            if let next = free.first(where: { $0.state == .paused }) ?? free.first {
                self.init(title: next.shownName(asset), phase: next.state == .paused ? .paused : .waiting, filesAfter: items.count - 1,
                          hold: shown.map { Hold($0.hold, besideOthers: true) })
            } else {
                let waiting = shown?.job.items.filter { !$0.state.isFinished } ?? items
                let next = waiting.first { $0.state == .paused } ?? waiting.first ?? items[0]
                self.init(title: next.shownName(asset), phase: .held, filesAfter: items.count - 1, hold: shown.map { Hold($0.hold, besideOthers: false) })
            }
        }
    }
}

extension TranscriptionQueueSummary.Hold {
    /// `besideOthers` is for a card whose own file goes on.
    init(_ hold: TranscriptionHold, besideOthers: Bool, locale: Locale = .current) {
        needsPerson = hold.needsPerson
        canContinue = hold.reason != .offline
        var parts = besideOthers ? [String(localized: "Other files are waiting.")] : []
        if hold.reason == .offline {
            parts.append(String(localized: "You’re offline. The files continue by themselves when the connection is back."))
        } else {
            parts.append(hold.error.message)
            parts.append(hold.nextTry.map { String(localized: "Next try at \(ClockTime.time($0, locale: locale)).") }
                // A new key does not start the files: Glyvox never looks at saved keys by itself.
                ?? (hold.reason == .apiKey ? String(localized: "Once the key is ready in Models, press Continue.")
                    : String(localized: "The files wait until you press Continue.")))
        }
        text = FailureText.sentences(parts)
    }
}

/// One job's finished files that still ask for something: the failed and cancelled
/// ones with their next step, or the transcribed ones until they are a day old.
struct TranscriptionQueueResult: Identifiable, Equatable {
    enum Outcome: Equatable { case failed, cancelled, done }
    let id: String
    let outcome: Outcome
    let title: String
    let status: String
    /// Each file with its reason, when one status line cannot name them all.
    var details: [String] = []
    var canRetry = false
    var canResume = false
    /// False while other files of the job are still waiting or running.
    var canRemove = true
    /// The job kept nothing in Transcribe and its command has not collected the text.
    var holdsOnlyCopy = false
    /// What Remove leaves. Transcribe has nothing of a job that holds the only copy.
    var removalHelp: String {
        holdsOnlyCopy ? String(localized: "The command that asked for it has not collected it yet, and it was not kept in Transcribe.")
            : String(localized: "Transcripts and recordings in Transcribe are kept")
    }
}

@MainActor extension TranscriptionQueueResult {
    static func all(_ jobs: [TranscriptionJob], now: Date = Date(), asset: (String) -> RecordingAsset? = { _ in nil }) -> [TranscriptionQueueResult] {
        let rows = jobs.reversed().compactMap { TranscriptionQueueResult($0, now: now, asset: asset) }
        // Files that need a decision first, newest job first.
        return rows.filter { $0.outcome != .done } + rows.filter { $0.outcome == .done }
    }

    private init?(_ job: TranscriptionJob, now: Date, asset: (String) -> RecordingAsset?) {
        let failed = job.items.filter { $0.state == .failed }, cancelled = job.items.filter { $0.state == .cancelled }
        // A failure waits for an answer; the rest is news for as long as the queue keeps its files.
        let recent = job.finishedAt.map { now.timeIntervalSince($0) < TranscriptionQueue.retention } ?? true
        guard !failed.isEmpty || recent else { return nil }
        let problems = failed + cancelled
        if problems.isEmpty, !job.isFinished { return nil }
        let files = problems.isEmpty ? job.items : problems
        guard let first = files.first else { return nil }

        id = job.id
        outcome = !failed.isEmpty ? .failed : !cancelled.isEmpty ? .cancelled : .done
        let name = first.shownName(asset)
        title = files.count == 1 ? name : String(localized: "\(name) and \(files.count - 1) more")
        let reasons = Set(failed.compactMap(\.error?.message))
        if outcome == .done {
            status = String(localized: "Transcribed")
        } else if problems.count == 1 {
            status = failed.first?.error?.message ?? (failed.isEmpty ? String(localized: "Cancelled") : String(localized: "Failed"))
        } else {
            var parts: [String] = []
            if !failed.isEmpty { parts.append(String(localized: "\(failed.count) failed")) }
            if !cancelled.isEmpty { parts.append(String(localized: "\(cancelled.count) cancelled")) }
            if reasons.count == 1, cancelled.isEmpty, let reason = reasons.first { parts.append(reason) }
            status = parts.joined(separator: " · ")
        }
        if reasons.count > 1 || (reasons.count == 1 && !cancelled.isEmpty) {
            details = failed.compactMap { item in item.error.map { "\(item.shownName(asset)): \($0.message)" } }
        }
        canRetry = failed.contains(where: \.canContinue)
        canResume = cancelled.contains(where: \.canContinue)
        canRemove = job.isFinished
        holdsOnlyCopy = job.items.contains(where: \.holdsResult)
    }
}

private extension TranscriptionItem {
    /// The queue still has audio or a checkpoint to go on with.
    var canContinue: Bool { input != nil || recordingID != nil || documentID != nil }
}

extension TranscriptionItem {
    /// A file keeps its name. A saved recording nobody named reads as it does in the library (AD-380).
    func shownName(titles: RecordingTitle = .localized, _ asset: (String) -> RecordingAsset?) -> String {
        guard let recordingID else { return name }
        return titles.text(name, asset: asset(recordingID))
    }
}

extension TranscriptionQueue {
    /// The card's top part stands for every unfinished file, so its button ends
    /// every job. Finished files keep their transcripts.
    func cancelAll() {
        for job in jobs where !job.isFinished { try? cancel(jobID: job.id) }
    }
}

extension AppContainer {
    /// The queue is working on this transcript or goes on with it later, so it
    /// is not resumed, edited or deleted from a window meanwhile.
    func queueOwns(_ document: TranscriptDocument) -> Bool { mediaQueue?.owns(documentID: document.id) == true }
    func queueOwns(_ entry: MeetingLibraryEntry) -> Bool {
        guard let mediaQueue else { return false }
        if (entry.documents.map(\.id) + entry.unreadableDocumentIDs).contains(where: mediaQueue.owns(documentID:)) { return true }
        guard let id = entry.asset?.id else { return false }
        return mediaQueue.jobs.contains { $0.items.contains { $0.recordingID == id && !$0.state.isFinished } }
    }
    /// The provider's copy goes first, because only this transcript names it.
    func deleteTranscript(_ document: TranscriptDocument) async throws {
        guard !pipeline.isBusy, !queueOwns(document) else { throw MediaError.busy }
        guard let media, let history else { throw CleanupError.storageUnavailable }
        try await media.cleanRemote(documentID: document.id)
        try history.deleteDocument(id: document.id)
        navigation.drafts.discardTranscript(document.id)
        NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
    }
    /// Whether an unfinished file will be transcribed with a speech model `matches`
    /// selects, resolved the way the queue does when that file starts.
    func queueUses(_ matches: (ASRConfig) -> Bool) -> Bool {
        (mediaQueue?.jobs ?? []).contains { job in
            guard !job.isFinished, let profile = profiles.profiles.first(where: { $0.id == job.options.profileID }) else { return false }
            let speech = settings.speechConfig(for: profile)
            return matches(job.options.speechModel?.applying(to: speech) ?? speech)
        }
    }
    /// What the queue is doing with a transcript it owns.
    func queueActivity(_ document: TranscriptDocument) -> TranscriptionQueue.Activity? {
        guard let activity = mediaQueue?.activity, activity.documentID == document.id else { return nil }
        return activity
    }
}

/// One card for the whole queue, in the place and shape of a single transcription:
/// the file in progress first, then what finished files still need.
struct TranscriptionQueueStatus: View {
    let summary: TranscriptionQueueSummary?
    let results: [TranscriptionQueueResult]
    /// Cleanup is removing data: the card stays and its buttons wait.
    var locked = false
    let cancel: () -> Void
    let proceed: () -> Void
    let retry: (TranscriptionQueueResult) -> Void
    let resume: (TranscriptionQueueResult) -> Void
    let remove: (TranscriptionQueueResult) -> Void
    @State private var showsAll = false
    @State private var confirming: TranscriptionQueueResult?
    private static let limit = 3

    var body: some View {
        Card(spacing: Theme.controlSpacing) {
            if let summary { current(summary) }
            ForEach(showsAll ? results : Array(results.prefix(Self.limit))) { result in
                if summary != nil || result.id != results.first?.id { RowDivider() }
                row(result)
            }
            if results.count > Self.limit {
                Button(showsAll ? String(localized: "Show Less") : String(localized: "Show All (\(results.count))")) { showsAll.toggle() }
                    .buttonStyle(SoftButtonStyle()).frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("meetings.queue.showAll")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meetings.queue")
        .confirmationDialog("Remove this transcript?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { result in
            Button("Remove", role: .destructive) { remove(result) }
        } message: { result in
            Text(verbatim: result.removalHelp)
        }
    }

    @ViewBuilder private func current(_ summary: TranscriptionQueueSummary) -> some View {
        HStack(spacing: Theme.controlSpacing) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: summary.title).appFont(.body, weight: .semibold)
                    .lineLimit(1).truncationMode(.middle).help(summary.title)
                if let status = summary.status {
                    Text(verbatim: status).monospacedDigit().supportingText().lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if summary.filesAfter > 0 {
                Text("\(summary.filesAfter) more in queue", comment: "Files waiting after the one being transcribed").supportingText().monospacedDigit().fixedSize()
            }
            Button(summary.filesAfter > 0 ? String(localized: "Cancel All") : String(localized: "Cancel"), action: cancel)
                .buttonStyle(SoftButtonStyle()).disabled(locked)
                .accessibilityIdentifier("meetings.queue.cancel")
        }
        // A held file shows no bar unless its progress is known: an indeterminate
        // one would suggest work and an empty one lost progress.
        if summary.isRunning || summary.progress != nil {
            ProgressView(value: summary.progress).controlSize(.small)
                .accessibilityLabel(Text(verbatim: summary.title))
        }
        if let hold = summary.hold {
            HStack(spacing: Theme.controlSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    StatusDot(hold.needsPerson ? .attention : .inactive).accessibilityHidden(true)
                    Text(verbatim: hold.text).monospacedDigit().supportingText().textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if hold.canContinue {
                    Button("Continue", action: proceed).buttonStyle(SoftButtonStyle()).disabled(locked)
                        .accessibilityIdentifier("meetings.queue.continue")
                }
            }
        }
    }

    private func row(_ result: TranscriptionQueueResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.controlSpacing) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: result.title).appFont(.body, weight: .semibold)
                        .lineLimit(1).truncationMode(.middle).help(result.title)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        StatusDot(result.outcome == .failed ? .attention : result.outcome == .done ? .ok : .inactive)
                            .accessibilityHidden(true)
                        Text(verbatim: result.status).supportingText().textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                // Apart, so trying a failed file again never restarts one the user cancelled.
                if result.canRetry {
                    Button("Retry") { retry(result) }.accessibilityIdentifier("meetings.queue.retry.\(result.id)")
                }
                if result.canResume {
                    Button("Resume") { resume(result) }.accessibilityIdentifier("meetings.queue.resume.\(result.id)")
                }
                if result.canRemove {
                    Button("Remove") { if result.holdsOnlyCopy { confirming = result } else { remove(result) } }
                        .help(result.removalHelp)
                        .accessibilityIdentifier("meetings.queue.remove.\(result.id)")
                }
            }
            .buttonStyle(SoftButtonStyle()).disabled(locked)
            if !result.details.isEmpty {
                DisclosureGroup("Details") {
                    Text(verbatim: result.details.joined(separator: "\n")).supportingText().textSelection(.enabled)
                }.settingsDisclosure()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: result.title))
    }
}

#if DEBUG
/// `GLYVOX_RENDER_QUEUE=running|paused|waiting|held|retrying|offline|beside|last|failed|mixed|done|cleanup` shows the card without a queue.
enum TranscriptionQueuePreview {
    private static let long = "Interview with the product team 2026-12-18 (edited final).m4a"
    private static let failure = MediaError.invalidAudio.localizedDescription

    static func summary(_ state: String?) -> TranscriptionQueueSummary? {
        let activity = String(localized: "Transcribing…")
        return switch state {
        case "running", "mixed": .init(title: long, phase: .running(activity: activity), secondsRemaining: 170, progress: 0.42, filesAfter: 11)
        case "paused", "cleanup": .init(title: long, phase: .paused, filesAfter: 11)
        case "waiting": .init(title: long, phase: .waiting, filesAfter: 1)
        case "held": .init(title: long, phase: .held, filesAfter: 11, hold: hold(.apiKey))
        case "retrying": .init(title: long, phase: .held, filesAfter: 11, hold: hold(.rateLimit))
        case "offline": .init(title: long, phase: .held, filesAfter: 11, hold: hold(.offline))
        case "beside": .init(title: long, phase: .running(activity: activity), secondsRemaining: 170, progress: 0.42, filesAfter: 11,
                             hold: hold(.apiKey, besideOthers: true))
        case "last": .init(title: "Weekly.m4a", phase: .running(activity: activity), secondsRemaining: 40, progress: 0.8, filesAfter: 0)
        default: nil
        }
    }
    private static func hold(_ reason: TranscriptionHold.Reason, besideOthers: Bool = false) -> TranscriptionQueueSummary.Hold {
        .init(TranscriptionHold.preview(reason), besideOthers: besideOthers)
    }
    static func results(_ state: String?) -> [TranscriptionQueueResult] {
        let all: [TranscriptionQueueResult] = [
            .init(id: "a", outcome: .failed, title: String(localized: "\(long) and \(3) more"),
                  status: [String(localized: "\(3) failed"), String(localized: "\(1) cancelled")].joined(separator: " · "),
                  details: [long + ": " + failure], canRetry: true, canResume: true),
            .init(id: "b", outcome: .failed, title: "Weekly.mov", status: failure, canRetry: true),
            .init(id: "c", outcome: .cancelled, title: "Standup.m4a", status: String(localized: "Cancelled"), canResume: true),
            .init(id: "d", outcome: .done, title: String(localized: "\("Lecture 1.mp3") and \(11) more"), status: String(localized: "Transcribed")),
        ]
        return switch state {
        case "failed", "mixed": all
        case "done": Array(all.suffix(1))
        case "cleanup": Array(all.suffix(2))
        default: []
        }
    }
}
#endif
