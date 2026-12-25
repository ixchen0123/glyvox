import Foundation
import GlyvoxControl
import GlyvoxCore
import Synchronization

/// Transcribe's library: recordings, their transcript versions, speakers and summaries.
@MainActor
enum TranscriptHandlers {
    static let handlers: [String: ControlOperation] = [
        "transcripts list": list, "transcripts show": show, "transcripts export": export,
        "transcripts transcribe": transcribe, "transcripts summarize": summarize, "transcripts speakers": speakers,
        "transcripts speaker-names list": speakerNames, "transcripts speaker-names forget": forgetSpeakerNames,
        "transcripts rename": rename, "transcripts edit": edit, "transcripts delete": delete, "transcripts audio": audio,
    ]

    // MARK: - Reading

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let title = context.arguments.string("search")
        let limit = context.arguments.int("limit") ?? 50
        let offset = context.arguments.int("offset") ?? 0
        let page = try await context.offMain { try history.transcripts(titled: title, limit: limit, offset: offset) }
        return ControlResult(["total": .int(page.total), "transcripts": .array(page.entries.map { .object(summary($0)) })])
    }

    private static func show(_ context: ControlContext) async throws -> ControlResult {
        let found = try await find(context)
        let options = TranscriptOutput.Options(context.arguments)
        guard let document = found.document else {
            return ControlResult(["transcript": .object(detail(found.entry, nil, original: false))])
        }
        let text = if options.timestamps {
            try TranscriptOutput.artifacts(document, name: "", options: options).first?.text ?? ""
        } else {
            TranscriptOutput.plainText(document, original: options.original)
        }
        var value = detail(found.entry, document, original: options.original)
        value["text"] = .string(text)
        return ControlResult(["transcript": .object(value)], text: options.timestamps ? text : "\(found.entry.title)\n\n\(text)")
    }

    private static func export(_ context: ControlContext) async throws -> ControlResult {
        let found = try await find(context)
        let document = try transcribed(found)
        let options = TranscriptOutput.Options(context.arguments)
        let artifacts = try TranscriptOutput.artifacts(document, name: TranscriptOutput.fileName(found.entry.title), options: options)
        guard let notice = TranscriptOutput.unmarkedGaps(document, options: options) else { return ControlResult(artifacts: artifacts) }
        context.notice(notice)
        return ControlResult(["notice": .string(notice)], artifacts: artifacts)
    }

    private static func audio(_ context: ControlContext) async throws -> ControlResult {
        let entry = try await find(context).entry
        guard let asset = entry.asset, entry.audioAvailable else { throw noAudio }
        return ControlResult(artifacts: [try await HistoryHandlers.stagedAudio(asset.id, name: TranscriptOutput.fileName(entry.title), context)])
    }

    // MARK: - Transcribing and summarizing

    private static func transcribe(_ context: ControlContext) async throws -> ControlResult {
        let entry = try await find(context).entry
        guard let asset = entry.asset, entry.audioAvailable else { throw noAudio }
        let speakers = context.arguments.flag("speakers")
        let options = try context.jobOptions(timestamps: speakers, speakers: speakers)
        let job = try await queue(asset, title: entry.title, options: options, context)
        return try await TranscriptionHandlers.noticing(options, context) {
            if context.arguments.flag("detach") { return ControlResult(["job": TranscriptionHandlers.describe(job, in: context)]) }
            var result = try await TranscriptionHandlers.collect(job.id, output: TranscriptOutput.Options(context.arguments), context: context,
                                                                 cancelsOnInterrupt: true, timeout: nil)
            // The job already carries the text in JSON; a person reads just the words.
            result.text = result.artifacts.first?.text
            result.artifacts = []
            return result
        }
    }

    /// Queues a saved recording as a new transcript version and says which job it is.
    static func queue(_ asset: RecordingAsset, title: String, options: TranscriptionJobOptions,
                      _ context: ControlContext) async throws -> TranscriptionJob {
        try await TranscriptionHandlers.checkSetup(options, context)
        do {
            let job = try context.queue.submit([.recording(id: asset.id, name: title)], options: options)
            TranscriptionHandlers.announce(job, context)
            return job
        } catch { throw TranscriptionHandlers.failure(error) }
    }

    private static let templates: [String: MeetingSummaryTemplate] = [
        "brief": .brief, "action-items": .actionItems, "decisions": .decisions, "minutes": .minutes,
    ]

    private static func summarize(_ context: ControlContext) async throws -> ControlResult {
        let document = try transcribed(try await find(context))
        let template = templates[context.arguments.string("template") ?? "brief"] ?? .brief
        guard document.stage == .completed else {
            throw ControlError(.unsupported, "The transcription is not finished, so it cannot be summarized.")
        }
        guard document.summary == nil || context.arguments.flag("replace") else {
            throw ControlError.invalid("The transcript already has a summary. Repeat the command with --replace to replace it.")
        }
        let llm = context.container.settings.llm
        guard llm.kind != .none else {
            throw ControlError(.setupRequired, "No refinement provider is chosen.", next: "glyvox refinement providers")
        }
        guard !llm.needsModel else { throw RefinementRun.missingModel(llm) }
        guard let media = context.container.media else { throw CommandFailure.busyDictating }
        try checkIdle(document, context)
        let drafts = context.container.navigation.drafts
        let isEdited = Mutex(false)
        // A batch makes room for the summary and continues afterwards.
        let began = await (try context.queue).runFirst {
            // That can take a while, and typing may have begun since.
            guard !drafts.isEdited(transcript: document.id) else { return isEdited.withLock { $0 = true } }
            context.progress("Summarizing with \(llm.displayName)")
            media.summarize(id: document.id, configuration: llm, template: template)
        }
        guard began else { throw CommandFailure.busyDictating }
        guard !isEdited.withLock({ $0 }) else { throw CommandFailure.editedTranscript }
        // Closing the connection stops a summary too: nobody would see it finish.
        await withTaskCancellationHandler { await media.finished() } onCancel: { Task { @MainActor in media.cancel() } }
        switch media.outcome {
        case .completed:
            let summary = media.document?.summary ?? ""
            return ControlResult(["summary": ["template": .string(name(of: template)), "text": .string(summary)]], text: summary)
        case .failed(let error): throw TranscriptionHandlers.failure(error)
        default: throw CancellationError()
        }
    }

    // MARK: - Editing

    private static func speakers(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        var document = try transcribed(try await find(context))
        let arguments = context.arguments
        let renames = try pairs("rename", arguments, example: "Speaker 1=Ana")
        let merges = try pairs("merge", arguments, example: "Speaker 3=Ana")
        let assignments = try pairs("assign", arguments, example: "12=Ana")
        let additions = arguments.strings("add")
        guard !(renames.isEmpty && merges.isEmpty && assignments.isEmpty && additions.isEmpty) else {
            return ControlResult(["speakers": speakers(in: document)])
        }
        guard document.stage == .completed, document.transcriptionComplete, document.configuration.dictation == nil else {
            throw ControlError(.unsupported, "Only a finished transcript with times has speakers.",
                               next: "glyvox transcripts transcribe \(document.recordingID ?? document.id) --speakers")
        }
        for (who, name) in renames { document.setSpeakerName(try speakerName(name), for: try speaker(who, in: document)) }
        for name in additions {
            guard let id = SpeakerRoster(document).nextID else { throw ControlError(.unsupported, "The transcript has no room for another speaker.") }
            document.setSpeakerName(try speakerName(name), for: id)
        }
        for (from, to) in merges {
            let (source, target) = (try speaker(from, in: document), try speaker(to, in: document))
            for index in document.turns.indices where document.turns[index].speaker == source { document.turns[index].speaker = target }
        }
        for (passage, who) in assignments {
            guard let index = document.turns.firstIndex(where: { String($0.id) == passage }) else {
                throw ControlError.notFound("passage", passage, next: "glyvox transcripts show \(document.id) --json")
            }
            document.turns[index].speaker = ControlMatch.key(who) == "unknown" ? nil : try speaker(who, in: document)
        }
        document = try await save(document, context)
        if !renames.isEmpty || !additions.isEmpty {
            let names = document.rememberableSpeakerNames
            do { try await context.offMain { try history.rememberSpeakerNames(names) } } catch {
                context.notice("The names are saved in the transcript, but not among the recent names.")
            }
        }
        return ControlResult(["speakers": speakers(in: document)])
    }

    private static func pairs(_ option: String, _ arguments: ControlArguments, example: String) throws -> [(String, String)] {
        try arguments.strings(option).map { text in
            let parts = text.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count == 2, !parts[0].isEmpty else {
                throw ControlError.invalid("Write --\(option) as “\(example)”, not “\(text)”.")
            }
            return (parts[0], parts[1])
        }
    }

    private static func speakerName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.contains(where: \.isNewline) else { throw ControlError.invalid("A speaker's name is one line.") }
        return name
    }

    private static func speakerNames(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let names = try await context.offMain { try history.recentSpeakerNames(limit: SpeakerNameLibrary.capacity) }
        return ControlResult(["names": .strings(names)])
    }

    private static func forgetSpeakerNames(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let dryRun = context.isDryRun
        let count = try await context.offMain {
            let count = try history.speakerNameCount()
            if !dryRun { try history.forgetSpeakerNames() }
            return count
        }
        return ControlResult(["count": .int(count)])
    }

    private static func rename(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let entry = try await find(context).entry
        let title = try context.arguments.required("title").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.contains(where: \.isNewline) else { throw ControlError.invalid("A title is one line of text.") }
        // Every version carries the title, and the recording keeps it for the next one.
        for document in entry.documents { try checkIdle(document, context) }
        do {
            try await context.offMain { try history.renameTranscript(entry.documents, recordingID: entry.asset?.id, title: title) }
        } catch { throw TranscriptionHandlers.failure(error) }
        NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
        let renamed = try await context.offMain { try history.transcript(id: entry.recordID) } ?? entry
        return ControlResult(["transcript": .object(summary(renamed))])
    }

    private static func edit(_ context: ControlContext) async throws -> ControlResult {
        let found = try await find(context)
        var document = try transcribed(found)
        // Continuing a timed transcription writes every passage again.
        guard document.stage == .completed || !TranscriptOutput.isTimed(document) || !found.entry.audioAvailable else {
            throw ControlError(.unsupported, "The transcription is not finished, and continuing it would undo the change. Finish it first.",
                               next: "glyvox transcripts show \(document.id)")
        }
        let passage = try context.arguments.required("passage")
        guard let index = document.turns.firstIndex(where: { String($0.id) == passage }) else {
            throw ControlError.notFound("passage", passage, next: "glyvox transcripts show \(document.id) --json")
        }
        let text = try context.arguments.required("text").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ControlError.invalid("A passage needs text.") }
        document.turns[index].editedText = text == document.turns[index].originalText ? nil : text
        // Resume would refine the recognized words and replace this change (AD-413).
        if document.unrefinedTurn == document.turns[index].id { document.unrefinedTurn = nil }
        document = try await save(document, context)
        return ControlResult(["passage": .object(self.passage(document.turns[index], in: document, original: false))])
    }

    private static func delete(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let container = context.container
        guard let media = container.media else { throw CommandFailure.noHistory }
        let audioOnly = context.arguments.flag("audio-only")
        let queries = context.arguments.strings("transcript")
        let version = context.arguments.string("version")
        if version != nil, audioOnly || queries.count != 1 {
            throw ControlError.invalid("Use --version with one transcript and without --audio-only.")
        }
        // Everything is found and checked before anything goes.
        var entries: [MeetingLibraryEntry] = []
        var missing: [String] = []
        for query in queries {
            let entry: MeetingLibraryEntry
            do { entry = try await find(query, version: version, context, keepsUnreadable: false).entry } catch
                let error as ControlError where error.code == .notFound && version == nil {
                missing.append(query)
                continue
            }
            if !entries.contains(where: { $0.id == entry.id }) { entries.append(entry) }
        }
        guard missing.isEmpty else { throw DeletionProgress.missing("transcript", missing, next: "glyvox transcripts list") }
        for entry in entries { try checkIdle(entry, context) }
        guard context.isDryRun || (!container.pipeline.isBusy && !container.pipeline.isSavingHistory) else { throw CommandFailure.busyDictating }
        var deletion = DeletionProgress(context, options: audioOnly ? "--audio-only" : version.map { "--version \($0)" } ?? "")
        for (index, entry) in entries.enumerated() {
            let asset = version == nil ? entry.asset : nil
            if audioOnly, asset == nil {
                deletion.hasNoAudio(entry.recordID)
                continue
            }
            let documents = audioOnly ? [] : entry.documents.filter { version == nil || $0.id == version }
            // One this app cannot read goes only when it is named or nothing else is left.
            let isLast = entry.asset == nil && entry.documents.isEmpty
            let unreadable = audioOnly ? [] : entry.unreadableDocumentIDs.filter { $0 == version || (version == nil && isLast) }
            var remoteCopyMayRemain = false
            if !context.isDryRun {
                var versionsRemoved = 0
                try await deletion.step(["id": .string(version ?? entry.recordID), "title": .string(entry.title)],
                                        remaining: entries[index...].map(\.recordID),
                                        partly: { ["versionsRemoved": .int(versionsRemoved)] }) {
                    for document in documents {
                        // The one before may have taken a while.
                        try checkIdle(document, context)
                        // A provider still holding the audio is told first; a failure keeps the transcript.
                        try await media.cleanRemote(documentID: document.id)
                        // That can take a while too, and typing may have begun since.
                        guard !container.navigation.drafts.isEdited(transcript: document.id) else { throw CommandFailure.editedTranscript }
                        try await context.offMain { try history.deleteDocument(id: document.id) }
                        versionsRemoved += 1
                    }
                    for id in unreadable {
                        if try await !media.deleteUnreadable(documentID: id) { remoteCopyMayRemain = true }
                        versionsRemoved += 1
                    }
                    if let asset { try await context.offMain { try history.deleteRecording(id: asset.id) } }
                }
            }
            let deleted = documents.count + unreadable.count
            var item: [String: JSONValue] = [
                "id": .string(version ?? entry.recordID), "title": .string(entry.title), "audio": .bool(asset != nil), "versions": .int(deleted),
                "kept": ["versions": .int(entry.documents.count + entry.unreadableDocumentIDs.count - deleted),
                         "audio": .bool(entry.audioAvailable && asset == nil)],
            ]
            if remoteCopyMayRemain { item["providerCopyMayRemain"] = true }
            deletion.add(.object(item))
        }
        return deletion.finish()
    }

    private static func save(_ document: TranscriptDocument, _ context: ControlContext) async throws -> TranscriptDocument {
        let history = try context.history
        try checkIdle(document, context)
        do {
            let saved = try await context.offMain { try history.updateDocument(document) }
            NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
            return saved
        } catch { throw TranscriptionHandlers.failure(error) }
    }

    // MARK: - Finding

    private struct Found {
        let entry: MeetingLibraryEntry
        /// Nil for a recording nobody transcribed yet.
        let document: TranscriptDocument?
    }

    private static func find(_ context: ControlContext) async throws -> Found {
        try await find(try context.arguments.required("transcript"), version: context.arguments.string("version"), context)
    }

    /// A recording ID, a version ID or a title. A version ID chooses that version;
    /// otherwise the newest finished one is used.
    private static func find(_ query: String, version: String?, _ context: ControlContext, keepsUnreadable: Bool = true) async throws -> Found {
        let history = try context.history
        var entry = try await context.offMain { try history.transcript(id: query) }
        if entry == nil {
            let references = try await context.offMain { try history.transcriptReferences() }
            let reference = try ControlMatch.one(query, in: references, kind: "transcript", next: "glyvox transcripts list",
                                                 id: \.id, names: { [$0.title] },
                                                 describe: { ["id": .string($0.id), "title": .string($0.title), "createdAt": .date($0.createdAt)] })
            entry = try await context.offMain { try history.transcript(id: reference.id) }
        }
        guard let entry else { throw ControlError.notFound("transcript", query, next: "glyvox transcripts list") }
        // Deleting needs no text: a version named as such, or an entry with nothing else left.
        let isLast = entry.asset == nil && entry.documents.isEmpty
        if !keepsUnreadable, version.map(entry.unreadableDocumentIDs.contains) ?? isLast { return Found(entry: entry, document: nil) }
        // Never another version in its place, nor an entry with nothing left to show.
        if entry.unreadableDocumentIDs.contains(version ?? query) || isLast { throw unreadable }
        if let version {
            guard let document = entry.documents.first(where: { $0.id == version }) else {
                throw ControlError.notFound("version", version, next: "glyvox transcripts show \(entry.recordID) --json")
            }
            return Found(entry: entry, document: document)
        }
        let named = entry.documents.count > 1 ? entry.documents.first { $0.id == query } : nil
        return Found(entry: entry, document: named ?? entry.documents.first { $0.stage == .completed } ?? entry.documents.first)
    }

    private static let unreadable = ControlError(
        .unsupported, "This version of Glyvox cannot read that transcript. It is still saved, and a newer version may open it.",
        next: "glyvox updates check")

    private static func transcribed(_ found: Found) throws -> TranscriptDocument {
        guard let document = found.document else {
            guard found.entry.unreadableDocumentIDs.isEmpty else { throw unreadable }
            throw ControlError(.notFound, "“\(found.entry.title)” has not been transcribed yet.",
                               next: "glyvox transcripts transcribe \(found.entry.recordID)")
        }
        return document
    }

    /// JSON never follows the interface language, so a speaker without a name is "Speaker 1" everywhere.
    private static func jsonName(_ speaker: String?, in document: TranscriptDocument) -> String {
        document.speakerName(speaker, labels: .english)
    }

    private static func speaker(_ query: String, in document: TranscriptDocument) throws -> String {
        let ids = document.editableSpeakerIDs
        return try ControlMatch.one(query, in: ids, kind: "speaker", next: "glyvox transcripts speakers \(document.id)", id: \.self,
                                    names: { [jsonName($0, in: document), "Speaker \($0)", TranscriptDocument.defaultSpeakerName($0)] },
                                    describe: { ["id": .string($0), "name": .string(jsonName($0, in: document))] })
    }

    private static func checkIdle(_ entry: MeetingLibraryEntry, _ context: ControlContext) throws {
        for document in entry.documents { try checkIdle(document, context) }
        guard let asset = entry.asset else { return }
        let queued = context.container.mediaQueue?.jobs.contains { $0.items.contains { $0.recordingID == asset.id && !$0.state.isFinished } }
        if queued == true { throw transcribing }
    }

    private static func checkIdle(_ document: TranscriptDocument, _ context: ControlContext) throws {
        let media = context.container.media
        if (media?.isBusy == true && media?.document?.id == document.id) || context.container.mediaQueue?.owns(documentID: document.id) == true {
            throw transcribing
        }
        guard !context.container.navigation.drafts.isEdited(transcript: document.id) else { throw CommandFailure.editedTranscript }
    }

    private static let transcribing = ControlError(.busy, "Glyvox is still transcribing this. Wait for it, or cancel its job.", next: "glyvox jobs list")
    private static let noAudio = ControlError(.notFound, "Its audio was deleted or is missing.", next: "glyvox transcripts list")

    // MARK: - Shape

    private static func summary(_ entry: MeetingLibraryEntry) -> [String: JSONValue] {
        var value: [String: JSONValue] = [
            "id": .string(entry.recordID), "title": .string(entry.title), "createdAt": .date(entry.createdAt),
            "durationSeconds": .optional(entry.asset?.duration ?? entry.documents.first.map(duration)),
            "state": .string(entry.documents.first.map(state) ?? (entry.unreadableDocumentIDs.isEmpty ? "recorded" : "unreadable")),
            "versions": .int(entry.documents.count), "hasAudio": .bool(entry.audioAvailable),
        ]
        if !entry.unreadableDocumentIDs.isEmpty { value["unreadableVersions"] = .int(entry.unreadableDocumentIDs.count) }
        return value
    }

    private static func detail(_ entry: MeetingLibraryEntry, _ document: TranscriptDocument?, original: Bool) -> [String: JSONValue] {
        var value = summary(entry)
        value["versions"] = .array(entry.documents.map { version in
            ["id": .string(version.id), "createdAt": .date(version.createdAt), "state": .string(state(version)),
             "speechModel": .string(version.configuration.dictation?.model ?? version.configuration.selectedModelTitle),
             "timed": .bool(TranscriptOutput.isTimed(version)),
             "refinementModel": .optional(version.configuration.dictation?.refinement)]
        })
        guard let document else {
            value["text"] = .null
            return value
        }
        value["version"] = .string(document.id)
        value["state"] = .string(state(document))
        value["speakers"] = speakers(in: document)
        value["passages"] = .array(document.turns.map { .object(passage($0, in: document, original: original)) })
        value["gaps"] = TranscriptOutput.gaps(document)
        value["summary"] = if !original, let summary = document.summary {
            ["template": .optional(document.summaryTemplate.map(name)), "text": .string(summary)]
        } else { .null }
        return value
    }

    private static func passage(_ turn: TranscriptTurn, in document: TranscriptDocument, original: Bool) -> [String: JSONValue] {
        var value: [String: JSONValue] = ["id": .string(String(turn.id)), "text": .string(original ? turn.originalText : turn.text)]
        guard TranscriptOutput.isTimed(document) else { return value }
        value["start"] = .number(turn.start)
        value["end"] = .number(turn.end)
        if document.configuration.identifySpeakers {
            value["speaker"] = .string(jsonName(original ? turn.originalSpeaker : turn.speaker, in: document))
        }
        return value
    }

    private static func speakers(in document: TranscriptDocument) -> JSONValue {
        guard document.configuration.dictation == nil else { return [] }
        let seconds = Dictionary(grouping: document.turns, by: { $0.speaker ?? "" })
            .mapValues { $0.reduce(0) { $0 + max(0, $1.end - $1.start) } }
        return .array(document.editableSpeakerIDs.map { id in
            ["id": .string(id), "name": .string(jsonName(id, in: document)), "seconds": .number(seconds[id] ?? 0),
             "passages": .int(document.turns.count { $0.speaker == id })]
        })
    }

    private static func state(_ document: TranscriptDocument) -> String {
        switch document.stage {
        case .ready: "queued"
        case .transcribing, .identifyingSpeakers: "running"
        case .completed: "done"
        case .paused: "paused"
        case .failed: "failed"
        }
    }

    private static func duration(_ document: TranscriptDocument) -> Double { document.completedSeconds }
    private static func name(of template: MeetingSummaryTemplate) -> String { templates.first { $0.value == template }?.key ?? "brief" }
}
