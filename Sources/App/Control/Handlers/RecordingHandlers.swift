import Foundation
import GlyvoxControl
import GlyvoxCore

/// `dictate` and `record`. The router has already checked the second switch for the
/// commands that open the microphone. Nothing here may raise a system permission
/// prompt: a missing permission is an error that says where to grant it.
@MainActor
enum RecordingHandlers {
    static let handlers: [String: ControlOperation] = [
        "dictate start": startDictation, "dictate stop": stopDictation, "dictate cancel": cancelDictation, "dictate last": lastDictation,
        "dictate recordings list": keptRecordings, "dictate recordings retry": retryKept, "dictate recordings discard": discardKept,
        "record start": startRecording, "record stop": stopRecording, "record status": status, "record sources": sources,
        "record drafts": drafts, "record recover": recover,
    ]

    // MARK: - dictate

    private static func startDictation(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let pipeline = container.pipeline
        let chosen = try context.arguments.string("profile").map { try ProfileHandlers.find($0, in: container) }
        guard container.permissions.microphone == .authorized else { throw microphoneDenied }
        guard !pipeline.isBusy, container.meeting?.isBusy != true else { throw CommandFailure.busyDictating }
        do {
            try await pipeline.startFromAutomation(RecordingRequest(profileID: chosen?.id, showsWindow: true))
        } catch { throw TranscriptionHandlers.failure(error) }
        // An app rule may have chosen it, for the app in front when the recording began.
        let profile = pipeline.recordingProfile ?? chosen ?? container.effectiveProfile
        return ControlResult(["state": "recording", "profile": ["id": .string(profile.id.uuidString), "name": .string(profile.displayName)]])
    }

    private static func stopDictation(_ context: ControlContext) async throws -> ControlResult {
        let pipeline = context.container.pipeline
        guard pipeline.isRecording || pipeline.isStartingDictation || pipeline.isProcessingDictation else {
            // Never `dictate start`: that opens the microphone when the text may already be there.
            guard kept(context).isEmpty else {
                throw ControlError(.notFound, "No dictation is in progress. One that could not be transcribed is kept.",
                                   next: "glyvox dictate recordings list")
            }
            throw TranscriptionHandlers.failure(DictationCommandError.notRecording)
        }
        if context.arguments.flag("detach") {
            // Cancelled before any speech: no text is on its way, as without --detach.
            if !pipeline.isProcessingDictation, try pipeline.stopFromAutomation() == .cancelledBeforeRecording { throw CancellationError() }
            return ControlResult(["state": "processing", "text": .null, "delivered": .null, "deliveryStatus": .null])
        }
        do { return finished(try await pipeline.finishFromAutomation(), context) } catch { throw TranscriptionHandlers.failure(error) }
    }

    private static func cancelDictation(_ context: ControlContext) async throws -> ControlResult {
        let pipeline = context.container.pipeline
        guard pipeline.isBusy else { throw TranscriptionHandlers.failure(DictationCommandError.notRecording) }
        do {
            let cancelled = try pipeline.cancelFromCommand()
            // Something else keeps the app busy, such as a file or a recording in Transcribe.
            guard cancelled.result != .nothingToCancel else { throw DictationCommandError.notRecording }
            return ControlResult(["state": cancelled.result == .sendCancelled ? "sendCancelled" : "cancelled",
                                  "keptInHistory": .bool(cancelled.keepsText)])
        } catch { throw TranscriptionHandlers.failure(error) }
    }

    private static func lastDictation(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        guard let record = try await context.offMain({ try history.dictations(DictationFilter(), limit: 1).records.first }) else {
            throw ControlError(.notFound, "History has no dictation yet.", next: "glyvox dictate recordings list")
        }
        let data: [String: JSONValue] = ["text": .string(record.finalText), "createdAt": .date(record.createdAt)]
        return ControlResult(data.merging(HistoryHandlers.delivery(record)) { $1 }.merging(HistoryHandlers.issue(record, context)) { $1 },
                             text: record.finalText)
    }

    /// Dictations kept after a failure. A failed review belongs to its sheet in History.
    private static func kept(_ context: ControlContext) -> [PendingRecording] {
        context.container.pipeline.pendingRecordings.filter { !$0.isReview }.reversed()
    }

    private static func describe(_ recording: PendingRecording) -> [String: JSONValue] {
        ["id": .string(recording.id.uuidString), "createdAt": .date(recording.createdAt), "durationSeconds": .number(recording.seconds),
         "reason": .string(recording.issue)]
    }

    private static func kept(_ query: String, _ context: ControlContext) throws -> PendingRecording {
        try ControlMatch.one(query, in: kept(context), kind: "recording", next: "glyvox dictate recordings list",
                             id: { $0.id.uuidString }, names: { _ in [] }, describe: { .object(describe($0)) })
    }

    private static func keptRecordings(_ context: ControlContext) async throws -> ControlResult {
        ControlResult(["recordings": .array(kept(context).map { .object(describe($0)) })])
    }

    private static func retryKept(_ context: ControlContext) async throws -> ControlResult {
        let chosen = try context.arguments.string("recording").map { try kept($0, context) } ?? kept(context).first
        guard let chosen else { throw ControlError(.notFound, "No dictation is waiting to be retried.", next: "glyvox dictate last") }
        guard !context.container.pipeline.isBusy, context.container.meeting?.isBusy != true else { throw CommandFailure.busyDictating }
        do { return finished(try await context.container.pipeline.retryFromAutomation(chosen.id), context) } catch { throw TranscriptionHandlers.failure(error) }
    }

    private static func discardKept(_ context: ControlContext) async throws -> ControlResult {
        let pipeline = context.container.pipeline
        var chosen: [PendingRecording] = []
        for query in context.arguments.strings("recording") {
            let recording = try kept(query, context)
            if !chosen.contains(where: { $0.id == recording.id }) { chosen.append(recording) }
        }
        if !context.isDryRun {
            guard !pipeline.isBusy else { throw CommandFailure.busyDictating }
            for recording in chosen { pipeline.discardRecording(recording.id) }
        }
        return ControlResult(["removed": .array(chosen.map { .object(describe($0)) })])
    }

    private static func finished(_ finished: FinishedDictation, _ context: ControlContext) -> ControlResult {
        let text = finished.record?.finalText ?? finished.outcome.final
        let data: [String: JSONValue] = [
            "state": "done", "text": .string(text), "scriptMayHaveRun": .bool(finished.outcome.scriptMayHaveRun),
            "fileMayHaveText": .bool(finished.outcome.fileMayHaveText),
        ]
        return ControlResult(data.merging(HistoryHandlers.delivery(finished.record)) { $1 }
            .merging(HistoryHandlers.issue(finished.record, or: finished.outcome.deliveryIssue, context)) { $1 }, text: text)
    }

    // MARK: - record

    private static func startRecording(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let meeting = try meeting(context)
        // One that runs goes on behind the lock, but nobody who is away starts one (AD-339).
        guard !container.pipeline.hasPersonLeft() else {
            throw ControlError(.userAway, "A recording cannot start while the Mac is locked, asleep or showing another user. Start it again when someone is back.")
        }
        let usesMicrophone = context.arguments.bool("microphone") ?? true
        if usesMicrophone, container.permissions.microphone != .authorized { throw microphoneDenied }
        // Core Graphics answers this without asking; starting without it would ask.
        guard meeting.mayCaptureApps() else { throw appAudioDenied }
        guard !meeting.isBusy, !container.pipeline.isBusy, container.media?.isBusy != true else { throw CommandFailure.busyDictating }
        var app: MeetingAudioSource?
        if let query = context.arguments.string("app") { app = try await source(query, meeting) }
        let microphone = container.settings.microphone
        meeting.start(applicationID: app?.id, bundleID: app?.bundleID, microphoneID: microphone.uid, microphone: usesMicrophone,
                      microphoneChannel: microphone.channelIndex ?? 0, sourceName: app?.name ?? String(localized: "All Apps"),
                      title: context.arguments.string("title") ?? "")
        container.navigation.page = .meetings
        do { try await meeting.started() } catch { throw TranscriptionHandlers.failure(error) }
        var data: [String: JSONValue] = ["state": .string(state(of: meeting)), "startedAt": .date(meeting.startedAt)]
        if meeting.mayMissCaller {
            let notice = CallRecordingNotice.command()
            context.notice(notice)
            data["notice"] = .string(notice)
        }
        return ControlResult(data)
    }

    private static func stopRecording(_ context: ControlContext) async throws -> ControlResult {
        let meeting = try meeting(context)
        if meeting.state == .starting { do { try await meeting.started() } catch { throw TranscriptionHandlers.failure(error) } }
        switch meeting.state {
        case .recording: await meeting.stop()
        // It ended by itself, or someone else stopped it: its save is this command's answer too.
        case .finishing: while meeting.state == .finishing { try await Task.sleep(for: .milliseconds(50)) }
        case .idle, .starting:
            guard let last = await lastRecording(meeting, context) else {
                throw ControlError(.notFound, "No recording is in progress.",
                                   next: meeting.drafts.isEmpty ? "glyvox record status" : "glyvox record drafts")
            }
            throw ControlError(.notFound, "No recording is in progress. The last one is saved in Transcribe.",
                               next: "glyvox transcripts show \(last.id)", details: ["lastRecording": last.value])
        }
        guard let asset = meeting.saved else {
            throw ControlError(.internal, meeting.issue ?? "The recording could not be saved. Any captured audio remains available for recovery in Transcribe.",
                               next: "glyvox open transcribe")
        }
        let title = try await title(of: asset, context)
        var data = ["transcript": saved(asset, title: title)]
        if let issue = meeting.issue ?? asset.captureIssue {
            context.notice(issue)
            data["issue"] = .string(issue)
        }
        if context.arguments.flag("transcribe") {
            do {
                let options = try context.jobOptions()
                let job = try await TranscriptHandlers.queue(asset, title: title, options: options, context)
                data["job"] = TranscriptionHandlers.describe(job, in: context)
                if let notice = context.refinementNotice(for: options) {
                    context.notice(notice)
                    data["notice"] = .string(notice)
                }
            } catch {
                // The audio is safe, so the recording is reported along with what stopped the transcription.
                let problem = ControlRouter.controlError(error)
                context.notice("The recording is saved, but it was not queued for transcription: \(problem.message)")
                data["transcribeError"] = ["code": .string(problem.code.rawValue), "message": .string(problem.message),
                                           "next": .optional(problem.next)]
                return ControlResult(data, partial: true)
            }
        }
        return ControlResult(data)
    }

    private static func status(_ context: ControlContext) async throws -> ControlResult {
        let meeting = try meeting(context)
        let running = meeting.isBusy
        var sources: [JSONValue] = []
        if running {
            if meeting.microphoneEnabled { sources.append("microphone") }
            sources.append(.string(meeting.sourceName))
        }
        return ControlResult(["state": .string(state(of: meeting)), "title": running && !meeting.title.isEmpty ? .string(meeting.title) : .null,
                              "startedAt": running ? .date(meeting.startedAt) : .null, "elapsedSeconds": running ? .number(meeting.elapsed) : .null,
                              "sources": .array(sources), "lastRecording": await lastRecording(meeting, context)?.value ?? .null])
    }

    private static func sources(_ context: ControlContext) async throws -> ControlResult {
        let meeting = try meeting(context)
        guard meeting.mayCaptureApps() else {
            context.notice("App audio needs Screen & System Audio Recording for Glyvox in System Settings > Privacy & Security.")
            return ControlResult(["available": false, "sources": []])
        }
        let sources = try await meeting.sourceProvider()
        return ControlResult(["available": true, "sources": .array(sources.map { ["id": .string(String($0.id)), "name": .string($0.name)] })])
    }

    private static func drafts(_ context: ControlContext) async throws -> ControlResult {
        let meeting = try meeting(context)
        if !meeting.isBusy { meeting.refreshDrafts() }
        if let issue = meeting.recoveryIssue { context.notice(issue) }
        return ControlResult(["drafts": .array(meeting.drafts.map { .object(describe($0)) })])
    }

    private static func recover(_ context: ControlContext) async throws -> ControlResult {
        let meeting = try meeting(context)
        guard !meeting.isBusy, meeting.canStart() else { throw CommandFailure.busyDictating }
        meeting.refreshDrafts()
        let next = "glyvox record drafts"
        guard let first = meeting.drafts.first else { throw ControlError(.notFound, "No interrupted recording is waiting.", next: next) }
        var draft = first
        if let query = context.arguments.string("draft") {
            draft = try ControlMatch.one(query, in: meeting.drafts, kind: "draft", next: next, id: \.id, names: { _ in [] }, describe: { .object(describe($0)) })
        } else if meeting.drafts.count > 1 {
            throw ControlError(.ambiguous, "More than one interrupted recording is waiting. Give the ID of one.", next: next,
                               details: ["candidates": .array(meeting.drafts.map { .object(describe($0)) })])
        }
        meeting.recover(draft)
        await meeting.recovered()
        guard let asset = meeting.saved else {
            // An empty draft is removed, so nothing is left to retry.
            let isKept = meeting.drafts.contains { $0.id == draft.id }
            throw ControlError(isKept ? .internal : .notFound, meeting.issue ?? "The recording could not be recovered. Its audio is still there.", next: next)
        }
        var data = ["transcript": saved(asset, title: try await title(of: asset, context))]
        if let issue = meeting.issue {
            context.notice(issue)
            data["issue"] = .string(issue)
        }
        return ControlResult(data)
    }

    // MARK: - Helpers

    private static func describe(_ draft: MeetingDraft) -> [String: JSONValue] {
        ["id": .string(draft.id), "createdAt": .date(draft.createdAt), "microphone": .bool(draft.microphone),
         "interruptions": .strings(draft.interruptions)]
    }

    private static func title(of asset: RecordingAsset, _ context: ControlContext) async throws -> String {
        let history = try context.history
        return try await context.offMain { try history.transcript(id: asset.id) }?.title ?? asset.title ?? ""
    }

    private static func saved(_ asset: RecordingAsset, title: String) -> JSONValue {
        ["id": .string(asset.id), "title": .string(title), "durationSeconds": .number(asset.duration)]
    }

    /// The last recording saved since Glyvox opened, while it is still in Transcribe. One that
    /// ended by itself is found here, with the reason.
    private static func lastRecording(_ meeting: MeetingController, _ context: ControlContext) async -> (id: String, value: JSONValue)? {
        guard let asset = meeting.saved, let history = try? context.history,
              let entry = try? await context.offMain({ try history.transcript(id: asset.id) }) else { return nil }
        return (asset.id, ["id": .string(asset.id), "title": .string(entry.title), "durationSeconds": .number(asset.duration),
                           "reason": .optional(meeting.issue ?? asset.captureIssue)])
    }

    private static func meeting(_ context: ControlContext) throws -> MeetingController {
        guard let meeting = context.container.meeting else { throw CommandFailure.noHistory }
        return meeting
    }

    private static func source(_ query: String, _ meeting: MeetingController) async throws -> MeetingAudioSource {
        try ControlMatch.one(query, in: try await meeting.sourceProvider(), kind: "app", next: "glyvox record sources",
                             id: { String($0.id) }, names: { [$0.name] },
                             describe: { ["id": .string(String($0.id)), "name": .string($0.name)] })
    }

    private static func state(of meeting: MeetingController) -> String {
        switch meeting.state {
        case .idle: "idle"
        case .starting: "starting"
        case .recording: "recording"
        case .finishing: "saving"
        }
    }

    private static let microphoneDenied = ControlError(
        .setupRequired, "Glyvox may not use the microphone. Allow it in System Settings > Privacy & Security > Microphone.",
        next: "glyvox doctor")
    private static let appAudioDenied = ControlError(
        .setupRequired, "Glyvox may not record app audio. Allow it in System Settings > Privacy & Security > Screen & System Audio Recording.",
        next: "glyvox doctor")
}
