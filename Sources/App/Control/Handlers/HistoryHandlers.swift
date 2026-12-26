import Foundation
import GlyvoxControl
import GlyvoxCore

/// Past dictations. Nothing here inserts text, runs a delivery script or touches
/// the clipboard; a retranscription only returns its text.
@MainActor
enum HistoryHandlers {
    static let handlers: [String: ControlOperation] = [
        "history list": list, "history search": list, "history show": show, "history export": export,
        "history retranscribe": retranscribe, "history delete": delete, "history audio": audio,
    ]

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let filter = try filter(context.arguments)
        let limit = context.arguments.int("limit") ?? 50
        let offset = context.arguments.int("offset") ?? 0
        // Recordings without text have no words, app or profile to match.
        if filter.withAudio, filter.query.isEmpty, filter.app == nil {
            let items = try await context.offMain {
                let records = try history.dictations(filter, limit: .max).records.map { ($0.createdAt, describe($0, in: history)) }
                let bare = try recordingsWithoutText(filter, in: history).map { ($0.createdAt, describe($0)) }
                return (records + bare).sorted { $0.0 > $1.0 }.map(\.1)
            }
            return ControlResult(["total": .int(items.count), "dictations": .array(items.dropFirst(offset).prefix(limit).map(JSONValue.object))])
        }
        let (total, items) = try await context.offMain {
            let page = try history.dictations(filter, limit: limit, offset: offset)
            return (page.total, page.records.map { describe($0, in: history) })
        }
        return ControlResult(["total": .int(total), "dictations": .array(items.map(JSONValue.object))])
    }

    private static func show(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        switch try await entry(try context.arguments.required("id"), in: history, context) {
        case .dictation(let record): return ControlResult(["dictation": .object(detail(record, in: history))])
        case .recording(let asset): return ControlResult(["dictation": .object(describe(asset))])
        }
    }

    private static func export(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let ids = context.arguments.strings("id")
        var filter = try filter(context.arguments)
        var records: [DictationRecord] = []
        if ids.isEmpty {
            let all = filter
            records = try await context.offMain { try history.dictations(all, limit: .max).records }
        } else {
            filter.query = ""
            guard filter == DictationFilter() else { throw ControlError.invalid("Give dictation IDs or filters, not both.") }
            for id in ids { records.append(try await record(id, in: history, context)) }
        }
        let format = context.arguments.string("format") ?? "json"
        let exported = records
        let text = try await context.offMain { try file(exported, format: format, in: history) }
        return ControlResult(["count": .int(records.count)], artifacts: [ControlArtifact(name: "history.\(format)", text: text)])
    }

    private static let unrefined = "A dictation, a recording or other work came first, so the text is as recognized. "
        + "To refine it, pass it to glyvox refine; its audio does not have to be transcribed again."

    private static func retranscribe(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let entry = try await entry(try context.arguments.required("id"), in: history, context)
        if case .dictation(let record) = entry, history.audioURL(for: record) == nil { throw noAudio }
        let options = try context.jobOptions()
        return try await TranscriptionHandlers.noticing(options, context) {
            context.progress("Transcribing")
            let result: SavedTranscription
            do {
                result = try await context.container.pipeline.transcribeSaved(options: options, onWaiting: {
                    context.progress("Waiting for a dictation or recording to finish")
                }) {
                    switch entry {
                    case .dictation(let record): try history.audioSamples(for: record)
                    case .recording(let asset): try history.audioSamples(for: asset)
                    }
                }
            } catch { throw TranscriptionHandlers.failure(error) }
            var data: [String: JSONValue] = ["text": .string(result.text), "rawText": .string(result.rawText),
                                             "speechModel": .string(result.speechModel), "refinementModel": .optional(result.refinement)]
            if let notice = result.isUnrefined ? unrefined : result.notice {
                context.notice(notice)
                data["notice"] = .string(notice)
            }
            return ControlResult(data, text: result.text)
        }
    }

    private static func delete(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        let pipeline = context.container.pipeline
        let audioOnly = context.arguments.flag("audio-only")
        // Every ID is checked before anything goes.
        var records: [DictationRecord] = []
        var bare: [RecordingAsset] = []
        var missing: [String] = []
        for id in context.arguments.strings("id") {
            do {
                switch try await entry(id, in: history, context) {
                case .dictation(let record): if !records.contains(where: { $0.id == record.id }) { records.append(record) }
                case .recording(let asset): if !bare.contains(where: { $0.id == asset.id }) { bare.append(asset) }
                }
            } catch let error as ControlError where error.code == .notFound { missing.append(id) }
        }
        guard missing.isEmpty else { throw DeletionProgress.missing("dictation", missing, next: "glyvox history list") }
        guard context.isDryRun || (!pipeline.isBusy && !pipeline.isSavingHistory) else { throw CommandFailure.busyDictating }
        var deletion = DeletionProgress(context, options: audioOnly ? "--audio-only" : "")
        let bareIDs = bare.map(\.id)
        for (index, record) in records.enumerated() {
            guard let id = record.id else { continue }
            let recording = record.recordingID
            let hasAudio = recording != nil || record.audioFilename != nil
            if audioOnly, recording == nil {
                deletion.hasNoAudio(String(id))
                continue
            }
            if !context.isDryRun {
                try await deletion.step(["id": .string(String(id))],
                                        remaining: records[index...].compactMap { $0.id.map { String($0) } } + bareIDs) {
                    try await context.offMain {
                        // Deleting the entry takes its audio along.
                        if audioOnly, let recording { try history.deleteRecording(id: recording) } else { try history.delete(id: id) }
                    }
                }
                if !audioOnly { pipeline.didDeleteDictation(id) }
            }
            deletion.add(["id": .string(String(id)), "createdAt": .date(record.createdAt), "audio": .bool(hasAudio),
                            "kept": ["text": .bool(audioOnly)]])
        }
        for (index, asset) in bare.enumerated() {
            if !context.isDryRun {
                try await deletion.step(["id": .string(asset.id)], remaining: Array(bareIDs[index...])) {
                    try await context.offMain { try history.deleteRecording(id: asset.id) }
                }
            }
            deletion.add(["id": .string(asset.id), "createdAt": .date(asset.createdAt), "audio": true, "kept": ["text": false]])
        }
        return deletion.finish()
    }

    private static func audio(_ context: ControlContext) async throws -> ControlResult {
        let history = try context.history
        switch try await entry(try context.arguments.required("id"), in: history, context) {
        case .dictation(let record):
            guard let recording = record.recordingID, history.audioURL(for: record) != nil else { throw noAudio }
            return ControlResult(artifacts: [try await stagedAudio(recording, name: "dictation-\(record.id ?? 0)", context)])
        case .recording(let asset):
            return ControlResult(artifacts: [try await stagedAudio(asset.id, name: "recording-\(asset.id.prefix(8))", context)])
        }
    }

    /// A copy of a saved recording in staging. The tool moves it to where the caller
    /// asked, with the caller's own file access.
    static func stagedAudio(_ recording: String, name: String, _ context: ControlContext) async throws -> ControlArtifact {
        let history = try context.history
        let staging = context.staging
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("audio.wav")
        // Quitting names and stops it like a copy from a page.
        try await context.container.audioExports.save(recording, to: file, name: "\(name).wav", from: history)
        let staged = try await context.offMain { try staging.add(file) }
        return ControlArtifact(name: "\(name).wav", staged: staged)
    }

    static let noAudio = ControlError(.notFound, "Its audio was not saved, or is gone.", next: "glyvox history list --recordings")

    // MARK: - Finding

    private static func filter(_ arguments: ControlArguments) throws -> DictationFilter {
        DictationFilter(query: arguments.string("query") ?? "", app: arguments.string("app"),
                        since: arguments.string("since").flatMap { ControlDate.parse($0) },
                        until: arguments.string("until").flatMap { ControlDate.parse($0) },
                        withAudio: arguments.flag("recordings"))
    }

    private enum Entry: Sendable {
        case dictation(DictationRecord)
        /// Its text was deleted and its audio kept.
        case recording(RecordingAsset)
    }

    /// A dictation ID, or the ID of a dictation's recording.
    private static func entry(_ query: String, in history: HistoryStore, _ context: ControlContext) async throws -> Entry {
        guard Int64(query) == nil else { return .dictation(try await record(query, in: history, context)) }
        let found = try await context.offMain { () -> Entry? in
            guard let page = try history.recordings(limit: 2, query: query, source: .dictation).entries.first(where: { $0.id == query }) else { return nil }
            return page.dictation.map(Entry.dictation) ?? .recording(page.asset)
        }
        guard let found else { throw ControlError.notFound("dictation", query, next: "glyvox history list") }
        return found
    }

    nonisolated private static func recordingsWithoutText(_ filter: DictationFilter, in history: HistoryStore) throws -> [RecordingAsset] {
        var found: [RecordingAsset] = []
        var offset: Int? = 0
        while let start = offset {
            let page = try history.recordings(limit: 500, offset: start, source: .dictation)
            found += page.entries.filter { entry in
                entry.dictation == nil && filter.since.map { entry.asset.createdAt >= $0 } != false
                    && filter.until.map { entry.asset.createdAt < $0 } != false
            }.map(\.asset)
            offset = page.nextOffset
        }
        return found
    }

    private static func record(_ query: String, in history: HistoryStore, _ context: ControlContext) async throws -> DictationRecord {
        let record = try await context.offMain { try Int64(query).flatMap { try history.dictation(id: $0) } }
        guard let record else { throw ControlError.notFound("dictation", query, next: "glyvox history list") }
        return record
    }

    // MARK: - Shape

    /// Whether a dictation's text arrived. `delivered` is also true for a paste the app in front
    /// could not confirm, which only `deliveryStatus` tells apart. Both are null for no entry.
    nonisolated static func delivery(_ record: DictationRecord?) -> [String: JSONValue] {
        ["delivered": .optional(record.map { $0.deliveryStatus != .notDelivered }),
         "deliveryStatus": .optional(record?.deliveryStatus.rawValue)]
    }

    /// What went wrong with one dictation, in the words History shows; absent when nothing did (AD-359).
    /// `outcome` stands in when History has no entry.
    static func issue(_ record: DictationRecord?, or outcome: String? = nil, _ context: ControlContext) -> [String: JSONValue] {
        guard let issue = record.map(\.error) ?? outcome else { return [:] }
        context.notice(issue)
        return ["issue": .string(issue)]
    }

    nonisolated private static func describe(_ record: DictationRecord, in history: HistoryStore) -> [String: JSONValue] {
        var value: [String: JSONValue] = [
            "id": .string(record.id.map(String.init) ?? ""), "createdAt": .date(record.createdAt), "text": .string(record.finalText),
            "app": .optional(record.appName ?? record.appBundleId), "profile": .string(RefinementProfile.displayName(forSavedName: record.mode)),
            "durationSeconds": .number(record.audioSeconds), "hasAudio": .bool(history.audioURL(for: record) != nil),
        ]
        value.merge(delivery(record)) { $1 }
        return value
    }

    nonisolated private static func describe(_ asset: RecordingAsset) -> [String: JSONValue] {
        var value: [String: JSONValue] = [
            "id": .string(asset.id), "createdAt": .date(asset.createdAt), "text": .null, "app": .null, "profile": .null,
            "durationSeconds": .number(asset.duration), "hasAudio": true,
        ]
        value.merge(delivery(nil)) { $1 }
        return value
    }

    nonisolated private static func detail(_ record: DictationRecord, in history: HistoryStore) -> [String: JSONValue] {
        var value = describe(record, in: history)
        value["rawText"] = .string(record.rawTranscript)
        value["speechModel"] = .optional(record.speechModel ?? record.asrEngine)
        value["refinementModel"] = .optional(record.refinementModel ?? record.llmEngine)
        if let issue = record.error { value["issue"] = .string(issue) }
        return value
    }

    nonisolated private static func file(_ records: [DictationRecord], format: String, in history: HistoryStore) throws -> String {
        switch format {
        case "csv":
            let columns = ["id", "createdAt", "app", "profile", "durationSeconds", "delivered", "hasAudio", "speechModel",
                           "refinementModel", "text", "rawText", "deliveryStatus"]
            let rows = records.map { record in
                let value = detail(record, in: history)
                return columns.map { csvField(value[$0] ?? .null) }.joined(separator: ",")
            }
            return ([columns.joined(separator: ",")] + rows).joined(separator: "\r\n") + "\r\n"
        case "txt":
            return records.map(\.finalText).joined(separator: "\n\n") + (records.isEmpty ? "" : "\n")
        default:
            return JSONValue.object(["kind": "glyvox-history", "version": 1,
                                     "dictations": .array(records.map { .object(detail($0, in: history)) })]).text(pretty: true) + "\n"
        }
    }

    nonisolated private static func csvField(_ value: JSONValue) -> String {
        let text = switch value {
        case .null: ""
        case .string(let text): text
        default: value.text()
        }
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
