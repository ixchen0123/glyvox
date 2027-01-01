import Foundation
import GlyvoxControl
import GlyvoxCore

/// `transcribe` and `jobs`: the batch queue from the command line. A job belongs
/// to the app, so it outlives the command that started it.
@MainActor
enum TranscriptionHandlers {
    static let handlers: [String: ControlOperation] = [
        "transcribe": transcribe, "jobs list": list, "jobs show": show, "jobs wait": wait, "jobs cancel": cancel,
        "jobs resume": resume, "jobs retry": retry, "jobs export": export, "jobs remove": remove,
    ]

    // MARK: - transcribe

    private static func transcribe(_ context: ControlContext) async throws -> ControlResult {
        let queue = try context.queue
        let files = try context.arguments.files("path")
        guard !files.isEmpty else { throw ControlError.invalid("There is no audio or video file to transcribe.") }
        let output = TranscriptOutput.Options(context.arguments)
        let speakers = context.arguments.flag("speakers")
        let keep = context.arguments.string("keep").flatMap(TranscriptionJobOptions.Keep.init(rawValue:)) ?? .all
        let options = try context.jobOptions(timestamps: output.needsTiming || speakers, speakers: speakers, keep: keep)
        try await checkSetup(options, context)
        let inputs = try adopt(files, context, into: queue)
        let job: TranscriptionJob
        do { job = try queue.submit(inputs.map(\.input), options: options) } catch {
            for input in inputs { try? FileManager.default.removeItem(at: input.file) }
            throw failure(error)
        }
        announce(job, context)
        return try await noticing(options, context) {
            if context.arguments.flag("detach") { return ControlResult(["job": describe(job, in: context)]) }
            return try await collect(job.id, output: output, context: context, cancelsOnInterrupt: true, timeout: nil)
        }
    }

    /// Says before the wait, and again in the result, that the text will not be refined.
    static func noticing(_ options: TranscriptionJobOptions, _ context: ControlContext,
                         _ work: () async throws -> ControlResult) async throws -> ControlResult {
        let notice = context.refinementNotice(for: options)
        if let notice { context.notice(notice) }
        var result = try await work()
        if let notice, result.data["notice"] == nil { result.data["notice"] = .string(notice) }
        return result
    }

    /// Missing models, keys and unsupported languages stop the command before it
    /// queues anything, instead of failing every file.
    static func checkSetup(_ options: TranscriptionJobOptions, _ context: ControlContext) async throws {
        do { _ = try await context.container.pipeline.mediaRequest(for: options) } catch { throw failure(error) }
        try context.checkDataIsOpen()
    }

    private static func adopt(_ files: [StagedInput], _ context: ControlContext,
                              into queue: TranscriptionQueue) throws -> [(input: TranscriptionQueue.Input, file: URL)] {
        var adopted: [(input: TranscriptionQueue.Input, file: URL)] = []
        do {
            try queue.prepareInputsDirectory()
            for file in files {
                let destination = queue.inputsDirectory.appendingPathComponent(file.staged)
                try context.staging.adopt(file.staged, to: destination)
                adopted.append((.staged(file.staged, name: file.name, output: file.output), destination))
            }
        } catch {
            for input in adopted { try? FileManager.default.removeItem(at: input.file) }
            throw error
        }
        return adopted
    }

    static func announce(_ job: TranscriptionJob, _ context: ControlContext) {
        context.report(ControlEvent(event: "notice", message: "Job \(job.id)", data: ["job": .string(job.id)]))
    }

    /// How long a command waits for the network. The job itself waits as long as it takes.
    static let longestOfflineWait: Duration = .seconds(2 * 60 * 60)

    /// Waits for a job and returns it with its results. Only `transcribe` stops the
    /// job on Control-C; a lost connection never does. A job that waits for a person ends the
    /// command, with the results it has; one that tries again by itself does not (AD-431).
    static func collect(_ id: String, output: TranscriptOutput.Options, context: ControlContext, cancelsOnInterrupt: Bool,
                        timeout: Double?, offlineWait: Duration = longestOfflineWait) async throws -> ControlResult {
        let queue = try context.queue
        let deadline = timeout.map { ContinuousClock.now + .seconds($0) }
        var reported: TranscriptionQueue.Activity?
        var said: TranscriptionHold?
        /// How long the network was missing since a file last finished. Counts time asleep.
        var offline = Duration.zero, finished = 0, last = ContinuousClock.now
        do {
            while let job = queue.job(id), !job.isFinished {
                if let deadline, ContinuousClock.now >= deadline {
                    throw ControlError(.busy, "The job is still running and goes on.", next: "glyvox jobs wait \(id)",
                                       details: ["job": describe(job, in: context)])
                }
                let now = ContinuousClock.now
                let hold = queue.hold(jobID: id)
                let count = job.items.count { $0.state.isFinished }
                if count != finished { (finished, offline) = (count, .zero) }
                if hold?.reason == .offline { offline += now - last }
                last = now
                if let hold {
                    if hold.needsPerson || hold.reason == .offline && offline >= offlineWait {
                        return try await waiting(job, for: hold, output: output, context: context)
                    }
                    if hold.reason != said?.reason || hold.nextTry != said?.nextTry { announce(hold, of: job, context) }
                    said = hold
                }
                if let activity = queue.activity, activity.jobID == id, activity != reported {
                    report(activity, of: job, context)
                    reported = activity
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        } catch is CancellationError {
            if cancelsOnInterrupt, context.cancellation.reason == .interrupted { try? queue.cancel(jobID: id) }
            throw CancellationError()
        }
        guard let job = queue.job(id) else { throw ControlError.notFound("job", id, next: "glyvox jobs list") }
        return try await results(of: job, output: output, context: context)
    }

    /// Once for each wait, so a caller that only sees notices knows why nothing moves.
    private static func announce(_ hold: TranscriptionHold, of job: TranscriptionJob, _ context: ControlContext) {
        let next = hold.nextTry.map { "It tries again at \($0.formatted(.iso8601))." } ?? "It goes on by itself when the network is back."
        context.report(ControlEvent(event: "notice", message: "The job waits. \(reason(hold)) \(next)",
                                    data: ["job": .string(job.id), "waiting": describe(hold)]))
    }

    /// The results so far, with the reason the rest waits and what continues it.
    private static func waiting(_ job: TranscriptionJob, for hold: TranscriptionHold, output: TranscriptOutput.Options,
                                context: ControlContext) async throws -> ControlResult {
        var result = try await results(of: job, output: output, context: context)
        let failed = job.count(.failed), cancelled = job.count(.cancelled)
        let counts = ["\(job.count(.done)) of \(job.items.count) files done", "\(job.items.count { !$0.state.isFinished }) waiting"]
            + (failed > 0 ? ["\(failed) failed"] : []) + (cancelled > 0 ? ["\(cancelled) cancelled"] : [])
        let state = "Job \(job.id): \(counts.joined(separator: ", "))."
        let resume = "glyvox jobs resume \(job.id)"
        result.stopped = if hold.reason == .offline {
            ControlError(.busy, "\(state) This Mac is still offline. The job goes on by itself when the network is back.")
        } else if hold.gaveUp {
            ControlError(.busy, "\(state) \(reason(hold)) Glyvox tried several times and does not try again by itself. Continue the job later.", next: resume)
        } else {
            ControlError(.setupRequired, "\(state) \(reason(hold)) Continue the job once this is solved.", next: resume)
        }
        return result
    }

    /// Why the files wait, as whole sentences.
    private static func reason(_ hold: TranscriptionHold) -> String {
        let kind = switch hold.reason {
        case .apiKey: "The speech service refused the API key, or the key cannot be read."
        case .balance: "The account of the speech service has no credit or quota left."
        case .rateLimit: "The speech service allows no more requests now."
        case .offline: "This Mac is offline."
        case .unavailable: "The speech service cannot be reached or has a problem."
        case .model: "The speech model cannot be used."
        case .refinement: "The refinement provider cannot be used."
        case .diskSpace: "The disk is full."
        }
        // What the last file reported, which may be in the app's language.
        let detail = problem(hold.error).message
        return detail.isEmpty || hold.reason == .offline ? kind : "\(kind) (\(detail))"
    }

    private static func describe(_ hold: TranscriptionHold) -> JSONValue {
        var value: [String: JSONValue] = ["reason": .string(hold.reason.rawValue), "message": .string(reason(hold)),
                                          "needsPerson": .bool(hold.needsPerson)]
        if let next = hold.nextTry { value["nextTry"] = .date(next) }
        return .object(value)
    }

    private static func report(_ activity: TranscriptionQueue.Activity, of job: TranscriptionJob, _ context: ControlContext) {
        let finished = job.items.count { $0.state.isFinished }
        let total = job.items.count
        let current = activity.progress ?? 0
        context.progress("\(min(finished + 1, total))/\(total) \(activity.name): \(activity.label)",
                         fraction: (Double(finished) + current) / Double(max(total, 1)),
                         data: ["job": .string(job.id), "item": .string(activity.itemID), "name": .string(activity.name),
                                "finished": .int(finished), "total": .int(total)])
    }

    /// Files for everything that finished. A result that cannot be written in one
    /// of the formats is an error, and one that is gone is named: nothing is quietly left out.
    private static func results(of job: TranscriptionJob, output: TranscriptOutput.Options,
                                context: ControlContext) async throws -> ControlResult {
        let queue = try context.queue
        var artifacts: [ControlArtifact] = []
        var used: Set<String> = []
        var isMissing = false
        for item in job.items where item.state == .done {
            let document: TranscriptDocument
            do { document = try queue.document(jobID: job.id, itemID: item.id) } catch {
                let problem = missing(error)
                context.report(ControlEvent(event: "notice", message: "\(item.name): \(problem.message)",
                                            data: ["job": .string(job.id), "item": .string(item.id), "code": .string(problem.code.rawValue),
                                                   "reason": .string(problem.reason)]))
                isMissing = true
                continue
            }
            // Recognized without a word, or left unrefined because refinement failed.
            if let notice = isEmpty(document) ? noWords : item.notice {
                context.report(ControlEvent(event: "notice", message: "\(item.name): \(notice)", data: ["job": .string(job.id), "item": .string(item.id)]))
            }
            if let notice = TranscriptOutput.unmarkedGaps(document, options: output) {
                context.report(ControlEvent(event: "notice", message: "\(item.name): \(notice)", data: ["job": .string(job.id), "item": .string(item.id)]))
            }
            artifacts += try TranscriptOutput.artifacts(document, name: outputName(item, used: &used), options: output)
        }
        for item in job.items where item.state == .failed {
            guard let error = item.error.map(problem) else { continue }
            context.report(ControlEvent(event: "notice", message: "\(item.name): \(error.message)",
                                        data: ["job": .string(job.id), "item": .string(item.id), "code": .string(error.code)]))
        }
        let incomplete = isMissing || job.items.contains { $0.state != .done }
        return ControlResult(["job": describe(job, in: context, withText: true)], artifacts: artifacts, partial: incomplete)
    }

    private static func outputName(_ item: TranscriptionItem, used: inout Set<String>) -> String {
        let base = item.output ?? TranscriptOutput.fileName((item.name as NSString).deletingPathExtension)
        var name = base
        var number = 2
        while !used.insert(name.lowercased()).inserted { name = "\(base)-\(number)"; number += 1 }
        return name
    }

    // MARK: - jobs

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let states = Set(context.arguments.strings("state"))
        let queue = try context.queue
        let jobs = queue.jobs.reversed().filter { states.isEmpty || states.contains(state(of: $0)) }
            .prefix(context.arguments.int("limit") ?? 50)
        return ControlResult(["jobs": .array(jobs.map { job in
            var value: [String: JSONValue] = [
                "id": .string(job.id), "state": .string(state(of: job)), "createdAt": .date(job.createdAt),
                "itemCount": .int(job.items.count), "doneCount": .int(job.count(.done)), "failedCount": .int(job.count(.failed)),
            ]
            if let hold = queue.hold(jobID: job.id) { value["waiting"] = describe(hold) }
            return .object(value)
        })])
    }

    private static func show(_ context: ControlContext) async throws -> ControlResult {
        ControlResult(["job": describe(try job(context), in: context)])
    }

    private static func wait(_ context: ControlContext) async throws -> ControlResult {
        let job = try job(context)
        let output = TranscriptOutput.Options(context.arguments)
        guard !output.needsTiming || job.options.timestamps else { throw TranscriptOutput.untimed }
        return try await collect(job.id, output: output, context: context, cancelsOnInterrupt: false,
                                 timeout: context.arguments.double("timeout") ?? context.arguments.int("timeout").map(Double.init))
    }

    private static func cancel(_ context: ControlContext) async throws -> ControlResult {
        let queue = try context.queue
        let id = try job(context).id
        _ = try change(context) { try $0.cancel(jobID: $1) }
        // The file in progress stops at its next checkpoint, normally at once.
        let deadline = ContinuousClock.now + .seconds(5)
        while queue.job(id)?.isFinished == false, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        guard let job = queue.job(id) else { throw ControlError.notFound("job", id, next: "glyvox jobs list") }
        var data = ["job": describe(job, in: context)]
        if !job.isFinished {
            let notice = "The job is still stopping. See whether it has with: glyvox jobs show \(id)"
            context.notice(notice)
            data["notice"] = .string(notice)
        }
        return ControlResult(data)
    }

    private static func resume(_ context: ControlContext) async throws -> ControlResult {
        try requeue(context, from: [.cancelled]) { queue, id in
            let continued = try queue.continueHeld(jobID: id)
            return try continued + queue.resume(jobID: id)
        }
    }

    private static func retry(_ context: ControlContext) async throws -> ControlResult {
        let withoutSpeakers = context.arguments.flag("without-speakers")
        if withoutSpeakers, try !job(context).options.identifySpeakers {
            throw ControlError.invalid("This job does not tell speakers apart. Retry it without --without-speakers.")
        }
        return try retry(context, withoutSpeakers: withoutSpeakers)
    }

    private static func retry(_ context: ControlContext, withoutSpeakers: Bool) throws -> ControlResult {
        try requeue(context, from: [.failed, .cancelled]) { queue, id in
            let continued = try queue.continueHeld(jobID: id)
            let retried = try queue.retry(jobID: id, withoutSpeakers: withoutSpeakers)
            return try continued + retried + queue.resume(jobID: id)
        }
    }

    /// Says how many files run again. None, although some should have, is an error.
    private static func requeue(_ context: ControlContext, from states: Set<TranscriptionItem.State>,
                                _ work: (TranscriptionQueue, String) throws -> Int) throws -> ControlResult {
        let wanted = try job(context).items.count { states.contains($0.state) }
        var requeued = 0
        var result = try change(context) { requeued = try work($0, $1) }
        guard requeued > 0 || wanted == 0 else {
            throw ControlError(.notFound, "The audio of these files is no longer in Glyvox, so they cannot run again. Transcribe the original files as a new job.",
                               next: "glyvox jobs list", details: result.data)
        }
        result.data["requeued"] = .int(requeued)
        return result
    }

    private static func change(_ context: ControlContext,
                               _ work: (TranscriptionQueue, String) throws -> Void) throws -> ControlResult {
        let queue = try context.queue
        let job = try job(context)
        do { try work(queue, job.id) } catch { throw failure(error) }
        return ControlResult(["job": describe(queue.job(job.id) ?? job, in: context)])
    }

    private static func export(_ context: ControlContext) async throws -> ControlResult {
        let job = try job(context)
        guard job.isFinished else {
            throw ControlError(.busy, "The job is still running.", next: "glyvox jobs wait \(job.id)")
        }
        let output = TranscriptOutput.Options(context.arguments)
        guard !output.needsTiming || job.options.timestamps else { throw TranscriptOutput.untimed }
        return try await results(of: job, output: output, context: context)
    }

    private static func remove(_ context: ControlContext) async throws -> ControlResult {
        let queue = try context.queue
        let job = try job(context)
        do { try queue.checkRemovable(jobID: job.id) } catch { throw failure(error) }
        // Counted first: what only the job holds goes with it.
        let transcripts = job.items.count { $0.state == .done && !$0.holdsResult && (try? queue.document(jobID: job.id, itemID: $0.id)) != nil }
        let removed: JSONValue = [
            "id": .string(job.id), "itemCount": .int(job.items.count), "results": .int(job.items.count(where: \.holdsResult)),
            "retryFiles": .int(job.items.count { $0.input != nil }), "kept": ["transcripts": .int(transcripts)],
        ]
        if !context.isDryRun { do { try queue.remove(jobID: job.id) } catch { throw failure(error) } }
        return ControlResult(["removed": [removed]])
    }

    /// The job with this ID, or the only one whose ID starts with it.
    private static func job(_ context: ControlContext) throws -> TranscriptionJob {
        let query = try context.arguments.required("job").lowercased()
        let jobs = try context.queue.jobs
        if let exact = jobs.first(where: { $0.id.lowercased() == query }) { return exact }
        let found = query.isEmpty ? [] : jobs.filter { $0.id.lowercased().hasPrefix(query) }
        guard let first = found.first else { throw ControlError.notFound("job", query, next: "glyvox jobs list") }
        guard found.count == 1 else {
            throw ControlError.ambiguous("job", query, candidates: found.map { ["id": .string($0.id), "createdAt": .date($0.createdAt)] })
        }
        return first
    }

    // MARK: - Shape

    /// One word for the whole job: what it is doing, or the worst that happened.
    static func state(of job: TranscriptionJob) -> String {
        let order: [TranscriptionItem.State] = job.isFinished ? [.failed, .cancelled, .done] : [.running, .paused, .queued]
        return (order.first { job.count($0) > 0 } ?? .done).rawValue
    }

    /// `withText` adds each finished file's text, for a caller that asked for results.
    static func describe(_ job: TranscriptionJob, in context: ControlContext, withText: Bool = false) -> JSONValue {
        let container = context.container
        let profile = container.profiles.profiles.first { $0.id == job.options.profileID }
        var value: [String: JSONValue] = [
            "id": .string(job.id), "state": .string(state(of: job)), "createdAt": .date(job.createdAt),
            "profile": ["id": .string(job.options.profileID.uuidString), "name": .optional(profile?.displayName)],
            "items": .array(job.items.map { describe($0, of: job, in: container, withText: withText) }),
        ]
        if let hold = container.mediaQueue?.hold(jobID: job.id) { value["waiting"] = describe(hold) }
        return .object(value)
    }

    private static func describe(_ item: TranscriptionItem, of job: TranscriptionJob, in container: AppContainer, withText: Bool) -> JSONValue {
        var value: [String: JSONValue] = ["id": .string(item.id), "name": .string(item.name), "state": .string(item.state.rawValue)]
        if let error = item.error.map(problem) { value["error"] = ["code": .string(error.code), "message": .string(error.message)] }
        if item.state == .failed || item.state == .cancelled, !item.hasSource {
            var error = value["error"]?.objectValue ?? ["code": .string(ControlErrorCode.notFound.rawValue),
                                                        "message": "The audio is no longer in Glyvox. Transcribe the original file again."]
            error["reason"] = "inputExpired"
            value["error"] = .object(error)
        }
        if let notice = item.notice { value["notice"] = .string(notice) }
        guard item.state == .done, let queue = container.mediaQueue else { return .object(value) }
        let document: TranscriptDocument
        do { document = try queue.document(jobID: job.id, itemID: item.id) } catch {
            let problem = missing(error)
            value["error"] = ["code": .string(problem.code.rawValue), "message": .string(problem.message), "reason": .string(problem.reason)]
            return .object(value)
        }
        if !item.holdsResult { value["transcript"] = .string(document.recordingID ?? document.id) }
        value["durationSeconds"] = .number(document.completedSeconds)
        // A finished file without a word must not pass for a transcript.
        if isEmpty(document) { value["notice"] = .string(noWords) }
        value["gaps"] = TranscriptOutput.gaps(document)
        if withText { value["text"] = .string(TranscriptOutput.plainText(document, original: false)) }
        return .object(value)
    }

    private static let noWords = "No speech was recognized."
    private static func isEmpty(_ document: TranscriptDocument) -> Bool {
        document.turns.allSatisfy { ($0.editedText ?? $0.originalText).allSatisfy(\.isWhitespace) }
    }

    /// Why a finished file gives no text. The file stays `done`: transcribing it did not fail.
    private static func missing(_ error: any Error) -> (code: ControlErrorCode, message: String, reason: String) {
        switch error as? MissingTranscriptionResult {
        case .expired: (.notFound, "The result was not to be kept and is no longer in Glyvox.", "expired")
        case .deleted: (.notFound, "The transcript was deleted from Glyvox.", "deleted")
        case .unreadable, nil: (.internal, "The transcript is still saved, but it could not be read.", "unreadable")
        }
    }

    /// A failed file's reason in the command line's own words where it has them.
    private static func problem(_ error: TranscriptionItemError) -> (code: String, message: String) {
        guard let known = error.media.flatMap(CommandFailure.error(for:)) else { return (error.code.rawValue, error.message) }
        return (known.code.rawValue, known.message)
    }

    static func failure(_ error: any Error) -> any Error { CommandFailure.error(for: error) ?? error }
}
