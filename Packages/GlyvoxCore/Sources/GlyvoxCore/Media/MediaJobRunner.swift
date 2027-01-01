import Foundation
import Observation
import os

/// Keeps an untouched Mac from going to sleep, until what it returns is called.
public typealias AwakeHold = @MainActor () -> @MainActor () -> Void

@MainActor @Observable
public final class MediaJobRunner {
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "media")
    public private(set) var document: TranscriptDocument?
    public private(set) var isBusy = false
    public private(set) var isRefining = false
    private var activityLabel = String(localized: "Preparing Media", bundle: .module)
    public var activity: String {
        if isBusy, !isSummarizing, let document, document.stage == .transcribing,
           document.configuration.engine == .local {
            let configuration = document.configuration, engineID = configuration.dictation?.engineID ?? configuration.asr.engineID
            if factory.status.state(for: engineID) == .loading {
                let label = installsLanguage(configuration, engineID) ? String(localized: "Installing language…", bundle: .module) : EngineLoadState.loading.label
                return "\(configuration.selectedModelTitle) · \(label)"
            }
        }
        return activityLabel
    }
    /// Apple Speech loads only once the system said that its language is missing, and then installs it.
    /// While an earlier installation that was stopped still ends, nothing is installed yet (AD-419).
    private func installsLanguage(_ configuration: MediaConfiguration, _ engineID: String) -> Bool {
        AppleSpeechTranscriber.installsWhenNeeded && configuration.dictation == nil && configuration.asr.kind == .apple
            && !factory.status.isRetiring(engineID)
    }
    /// Activity labels are localized; compare the job kind instead.
    public private(set) var isSummarizing = false
    /// The file is still being read: neither its audio nor a transcript is kept yet (AD-358).
    public private(set) var isImporting = false
    /// Whether `cancel()` leaves something that Resume continues. A file that is still being read is
    /// not kept yet. A summary is asked for again: its finished sections stay in memory only (AD-409, AD-414).
    public var canPause: Bool { isBusy && !isImporting && !isSummarizing && !isPreparingCleanup }
    /// A cleanup deletes the providers' copies first. It is no job of Transcribe: `cancel()` does nothing.
    public private(set) var isPreparingCleanup = false
    public private(set) var progress: Double?
    /// Nil until this run has measured its speed, and while a later stage of
    /// unknown length (refinement, speaker detection) still follows.
    public private(set) var secondsRemaining: Double?
    public private(set) var issue: String?
    /// References for explicit access repair after cleanup fails; never key values.
    public private(set) var cleanupKeyReferences: [String] = []
    /// The last cleanup met a transcript whose provider or IDs it could not read, so the
    /// provider may keep its audio. Stays set while that cleanup is retried (AD-319).
    public private(set) var remoteCopyMayRemain = false
    public var onChange: (() -> Void)?
    public var onBusyChanged: ((Bool) -> Void)?
    /// Held from the start of an import, a transcription or a summary to its end, however it ends
    /// (AD-410). Nil holds nothing, as on iPhone and in the queue, which holds one for all its files.
    @ObservationIgnored public var keepAwake: AwakeHold?
    @ObservationIgnored private var letSleep: (@MainActor () -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// How the last job ended, for callers that wait on `finished()`.
    public enum Outcome: Sendable { case completed, cancelled, failed(any Error) }
    @ObservationIgnored public private(set) var outcome: Outcome?
    public typealias WindowDecoder = @Sendable ([Float], Double, ASRConfig) async throws -> MediaWindow
    public typealias SpeakerDecoder = @Sendable (URL, Double) async throws -> [SpeakerInterval]
    public typealias RemoteCleanup = @Sendable (TranscriptDocument) async throws -> Void
    /// Saves the provider's file and job IDs before it goes on to the next request.
    typealias RemoteCheckpoint = @Sendable (String?, String?) async throws -> Void
    typealias CloudTranscriber = @Sendable (URL, TranscriptDocument, @escaping RemoteCheckpoint) async throws -> [TranscriptWord]
    /// Tests replace the provider; the app always uses Soniox.
    @ObservationIgnored var cloudTranscriber: CloudTranscriber?
    /// Whether the list that deletes copies later (AD-325) now names these on disk.
    typealias CopyHandover = @Sendable ([CloudCopy]) async -> Bool
    /// Tests replace the list; the app always uses the factory's.
    @ObservationIgnored var handsOver: CopyHandover
    /// Only without that list does a finished job wait for the provider, and never for long.
    @ObservationIgnored var copyDeletionTimeout: TimeInterval = 10
    @ObservationIgnored private let windowDecoder: WindowDecoder
    @ObservationIgnored private let windowTimeout: TimeInterval
    /// Tests decide when a section of a text-only transcript runs out of time.
    @ObservationIgnored var sectionSleep: @Sendable (TimeInterval) async throws -> Void = OperationDeadline.sleep
    /// Loads the refinement model before a summary asks it anything, as a dictation does while it
    /// records (AD-405). Unset, a server is simply asked.
    @ObservationIgnored public var prepareRefinement: (@MainActor @Sendable (LLMConfig) async throws -> RefinementPreparationBackend)?
    /// Tests decide when a summary's model or one of its requests runs out of time.
    @ObservationIgnored var summarySleep: @Sendable (TimeInterval) async throws -> Void = OperationDeadline.sleep
    /// How many tokens the summary's model holds, where Glyvox knows it.
    @ObservationIgnored var summaryContextSize: @Sendable (LLMConfig) -> Int? = {
        $0.kind == .appleIntelligence ? AppleIntelligenceRefiner.contextSize : nil
    }
    /// Tests answer for the system model.
    @ObservationIgnored var systemModel: @Sendable (_ instructions: String, _ prompt: String) async throws -> String = AppleIntelligenceSummarizer.generate
    @ObservationIgnored private let speakerDecoder: SpeakerDecoder?
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let factory: EngineFactory
    @ObservationIgnored private let credentialReader: @Sendable (String) async throws -> String?
    @ObservationIgnored private let remoteCleanup: RemoteCleanup
    public typealias RefinerProvider = @Sendable (LLMConfig) async -> (any Refiner)?
    /// Tests inject a refiner; the app resolves the selected provider through the factory.
    @ObservationIgnored private let refinerProvider: RefinerProvider?
    /// The script for a new timed transcription whose configuration names none, and for the summary
    /// of a transcript saved without one.
    @ObservationIgnored private let chineseScript: @MainActor () -> ChineseScript?
    /// Vocabulary for timed transcriptions. It is not saved with them, and a finished transcript
    /// never changes with it (AD-394).
    @ObservationIgnored private let dictionary: @MainActor () -> [DictionaryEntry]
    /// What this job uses for its whole transcript, also for what was decoded before a pause. Read
    /// as the job is asked for: importing a long file takes a while, and what changes meanwhile
    /// belongs to the next one.
    @ObservationIgnored private var vocabulary = TranscriptVocabulary()
    @ObservationIgnored private let now: @Sendable () -> Double
    @ObservationIgnored private var pace = TranscriptionPace()
    /// Decoder reports arrive on their own task; one from an earlier run is ignored.
    @ObservationIgnored private var runID = UUID()
    /// What the current section still has to send, until its words are saved (AD-423).
    @ObservationIgnored private var uploads: SpeechUploads?
    /// What the audio being recognized may have cost, until its words are saved. Kept when the job fails.
    @ObservationIgnored private var charges: SpeechUploads?
    /// After a failure: false only when the online service certainly charged nothing for the audio whose
    /// words are missing, so that sending it again costs no second time (AD-431). Nor does a job that the
    /// transcript names: the next try only asks for its result.
    var mayHaveCharged: Bool { document?.remoteJobID == nil && charges?.mayHaveCharged ?? false }
    @ObservationIgnored private var mayOrderAgain = true
    /// Whether the speech engine or service recognized anything since this job began.
    @ObservationIgnored private(set) var hasHeard = false
    /// After a failure: how many seconds the service asked to wait.
    var retryAfter: TimeInterval? { charges?.retryAfter }
    /// After a failure: whether the service no longer had this file's job, which says nothing about others.
    var hasLostJob: Bool { charges?.hasLostJob ?? false }
    @ObservationIgnored private var isPausing = false
    public init(history: HistoryStore, directory: URL, factory: EngineFactory,
                credentialReader: @escaping @Sendable (String) async throws -> String? = { try Keychain.read($0) },
                windowDecoder: WindowDecoder? = nil, speakerDecoder: SpeakerDecoder? = nil,
                remoteCleanup: RemoteCleanup? = nil, refinerProvider: RefinerProvider? = nil,
                windowTimeout: TimeInterval = 180, chineseScript: @escaping @MainActor () -> ChineseScript? = { nil },
                dictionary: @escaping @MainActor () -> [DictionaryEntry] = { [] },
                now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.chineseScript = chineseScript
        self.dictionary = dictionary
        self.now = now
        self.refinerProvider = refinerProvider
        self.windowTimeout = windowTimeout
        self.windowDecoder = windowDecoder ?? { samples, offset, config in
            try await factory.transcribeMediaWindow(samples, offset: offset, config: config)
        }
        self.speakerDecoder = speakerDecoder
        self.history = history; self.directory = directory; self.factory = factory; self.credentialReader = credentialReader
        handsOver = { [copies = factory.cloudCopies] in await copies?.takeOver($0) ?? false }
        self.remoteCleanup = remoteCleanup ?? { saved in
            let key = try TranscriptionHTTP.requireKey(await credentialReader(saved.configuration.asr.keyRef), provider: "Soniox")
            try await SonioxMediaTranscriber(key: key).cleanup(fileID: saved.remoteFileID, jobID: saved.remoteJobID)
        }
    }
    public func cancel() { task?.cancel() }
    /// Makes way for a dictation. True when an online service already has all of the current section:
    /// its answer is still awaited and saved, then the job pauses before it refines or sends anything
    /// (AD-423). Otherwise this is `cancel()`, which also ends that wait at any time.
    func pauseAfterAnswer() -> Bool {
        if isPausing { return true }
        guard uploads?.hold() == true else { cancel(); return false }
        isPausing = true
        return true
    }
    private func checkPause() throws {
        try Task.checkCancellation()
        if isPausing { throw CancellationError() }
    }
    /// The person withdrew a service (AD-367): its running job pauses, and the copies it holds of
    /// unfinished transcripts are deleted, so continuing one uploads it again after a new answer.
    public func stopSending(to service: OnlineService) async {
        if isBusy, let document, document.stage != .completed, OnlineService(document.configuration.asr) == service {
            cancel()
            await finished()
        }
        let history = history
        let ids = (try? await Task.detached(operation: { try history.remoteDocumentIDs() }).value) ?? []
        for id in ids {
            // Agreed to again meanwhile: a new job may be using the copy.
            guard factory.refusal(to: service) != nil else { return }
            guard let saved = try? history.document(id: id), OnlineService(saved.configuration.asr) == service else { continue }
            await releaseRemote(documentID: id, unfinished: true)
        }
        onChange?()
    }
    /// Returns once the running job has saved its last checkpoint and ended.
    public func finished() async { await task?.value }
    public func clearIssue() { issue = nil }
    public func importFile(_ url: URL, configuration: MediaConfiguration, dictation: MediaDictationRequest? = nil, title: String? = nil) {
        guard !isBusy else { return }
        begin(); isImporting = true
        vocabulary = TranscriptVocabulary(dictionary())
        let script = chineseScript()
        task = Task {
            defer { end() }
            let scratch = directory.appendingPathComponent("MediaStaging", isDirectory: true)
            let normalized = scratch.appendingPathComponent(UUID().uuidString + ".wav")
            do {
                try Task.checkCancellation()
                let configuration = try Self.configured(configuration, dictation: dictation, chineseScript: script)
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: normalized) }
                let decoding = Task.detached { try await MediaAudioDecoder.normalize(url, to: normalized) }
                let decoded = try await withTaskCancellationHandler { try await decoding.value } onCancel: { decoding.cancel() }
                try Task.checkCancellation()
                let history = history
                let asset = try await Task.detached { try history.importRecording(from: normalized) }.value
                do {
                    document = try history.createDocument(asset: asset, title: title ?? url.deletingPathExtension().lastPathComponent, configuration: configuration,
                                                          missing: decoded.missing)
                    isImporting = false
                } catch {
                    // The original is unchanged. A copy without its document would only take up space.
                    try? history.deleteRecording(id: asset.id)
                    throw error
                }
                onChange?()
                try await run(dictation: dictation)
            } catch { await failed(error) }
        }
    }
    /// Another transcript of an incomplete file lacks the same parts. `missing` hands them over when
    /// the transcript that knew is gone.
    public func transcribeRecording(_ asset: RecordingAsset, configuration: MediaConfiguration, dictation: MediaDictationRequest? = nil, title: String? = nil, missing: [TranscriptGap]? = nil) {
        guard !isBusy else { return }
        begin()
        vocabulary = TranscriptVocabulary(dictionary())
        let script = chineseScript()
        task = Task {
            defer { end() }
            do {
                let configuration = try Self.configured(configuration, dictation: dictation, chineseScript: script)
                let missing = try missing ?? history.document(recordingID: asset.id)?.missingFromFile
                document = try history.createDocument(asset: asset,
                    title: title ?? asset.title ?? MeetingLibraryEntry.defaultTitle(for: asset.source), configuration: configuration, missing: missing)
                onChange?()
                try await run(dictation: dictation)
            } catch { await failed(error) }
        }
    }
    /// Lists a saved recording as ready to transcribe, dated when it was made. `resume(id:)` starts it.
    /// The configuration is checked only then, so one that cannot run never hides the recording (AD-317).
    @discardableResult
    public func add(_ asset: RecordingAsset, configuration: MediaConfiguration) throws -> TranscriptDocument {
        var configuration = configuration
        configuration.chineseScript = configuration.chineseScript ?? chineseScript()
        let document = try history.createDocument(asset: asset, title: asset.title ?? MeetingLibraryEntry.defaultTitle(for: asset.source),
                                                  configuration: configuration, createdAt: asset.createdAt)
        onChange?()
        return document
    }
    /// Removes working copies a closed app left behind. Call before any job starts.
    public nonisolated static func removeLeftovers(in directory: URL) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("MediaStaging"))
    }
    public func keepTranscript(id: String) throws {
        guard !isBusy, var saved = try history.document(id: id), saved.transcriptionComplete else { throw MediaError.busy }
        saved.configuration.identifySpeakers = false; saved.stage = .completed; saved.issue = nil
        document = try history.updateDocument(saved); onChange?()
    }
    /// `mayOrderAgain` is false for a try that no person asked for: a provider's job that ended without
    /// text then fails the transcript instead of being replaced, which may cost again.
    public func resume(id: String, withoutSpeakers: Bool = false, dictation: MediaDictationRequest? = nil, mayOrderAgain: Bool = true) {
        guard !isBusy else { return }
        begin()
        self.mayOrderAgain = mayOrderAgain
        vocabulary = TranscriptVocabulary(dictionary())
        task = Task {
            defer { end() }
            do {
                guard var saved = try history.document(id: id) else { throw MediaError.unavailable }
                guard saved.configuration.dictation == dictation?.selection else {
                    issue = MediaProcessingCopy.changed
                    outcome = .failed(MediaError.conflict)
                    return
                }
                // Commit the choice with the next normal checkpoint, never before loading audio.
                if withoutSpeakers { saved.configuration.identifySpeakers = false }
                try await run(dictation: dictation, resuming: saved)
            } catch { await failed(error) }
        }
    }
    /// Best effort: cancellation, a failed request, an empty result or one that
    /// carries the model's reasoning leaves the transcript and any earlier summary unchanged.
    public func summarize(id: String, configuration: LLMConfig, template: MeetingSummaryTemplate = .default) {
        guard !isBusy else { return }
        begin(); activityLabel = String(localized: "Summarizing", bundle: .module); isSummarizing = true
        // Read as the summary is asked for: writing it takes a while.
        let currentScript = chineseScript(), terms = DictionaryPostProcessor.vocabulary(dictionary())
        task = Task {
            defer { end() }
            do {
                guard let saved = try history.document(id: id), saved.stage == .completed else { throw MediaError.unavailable }
                document = saved
                let requests = MeetingSummaryPrompt.requests(for: saved, template: template, contextSize: summaryContextSize(configuration))
                guard !requests.isEmpty else { throw TranscriberError.emptyAudio }
                let key = UnfinishedSummary.Key(documentID: id, template: template, configuration: configuration, requests: requests)
                var work = history.unfinishedSummary(for: key) ?? UnfinishedSummary(key: key, pending: requests)
                do {
                    try await writeSections(&work, of: saved, configuration: configuration)
                    try Task.checkCancellation()
                    let script = saved.summaryScript(current: currentScript)
                    let kept = terms + saved.givenSpeakerNames.values
                    let parts = work.parts.map { part in script.map { ChineseScriptConverter.written(part, in: $0, keeping: kept) } ?? part }
                    try await persist { $0.summary = MeetingSummaryPrompt.combine(parts, for: saved, leavesOutPassages: work.leavesOutPassages); $0.summaryTemplate = template; $0.issue = nil }
                } catch {
                    // Asking again goes on with the sections that are missing (AD-414).
                    try? history.keep(work)
                    throw error
                }
                history.forgetUnfinishedSummary(of: id)
            } catch {
                let failure = Self.summaryFailure(error)
                outcome = failure is CancellationError || Task.isCancelled ? .cancelled : .failed(failure)
                issue = failure is CancellationError ? String(localized: "Summary cancelled. The transcript is unchanged.", bundle: .module) : FailureText.sentences(String(localized: "Summary failed. The transcript is unchanged.", bundle: .module), FailureText.reason(failure))
            }
        }
    }

    /// Asks for the sections still missing, in order. `work` holds only answers that passed every check.
    private func writeSections(_ work: inout UnfinishedSummary, of document: TranscriptDocument, configuration: LLMConfig) async throws {
        // Only saving was left.
        guard !work.pending.isEmpty else { return }
        if !work.parts.isEmpty { progress = work.progress }
        let limit = Self.summaryRequestTimeout(for: configuration)
        let prepared = try await preparedRefiner(for: configuration, limit: limit)
        let refiner: any Refiner = prepared is AppleIntelligenceRefiner
            ? AppleIntelligenceSummarizer(template: work.key.template, document: document, generate: systemModel) : prepared
        while let request = work.pending.first {
            try Task.checkCancellation()
            let reply: String
            do {
                reply = try await OperationDeadline.run(seconds: limit, sleep: summarySleep) { try await refiner.refine(request).text }
            } catch where AppleIntelligenceRefiner.isContextSizeExceeded(error) || error is AppleIntelligenceSummarizer.AnswerRanOn {
                // The length in tokens is an estimate, and so is the room the answer needs.
                guard let halves = MeetingSummaryPrompt.halves(of: request) else { throw MediaError.summaryTooLong }
                work.pending.replaceSubrange(0..<1, with: halves)
                continue
            } catch where AppleIntelligenceRefiner.isDeclined(error) {
                // The same request is declined every time, so one passage would cost the whole summary
                // (AD-438). Dividing finds it, and only that much is left out.
                work.leavesOutPassages = work.leavesOutPassages || MeetingSummaryPrompt.halves(of: request) == nil
                work.pending.replaceSubrange(0..<1, with: MeetingSummaryPrompt.halves(of: request) ?? [])
                continue
            }
            // The same reasoning check as dictation (AD-225); a rejected section
            // keeps the transcript and any earlier summary.
            let checked = RefinementFidelity.check(output: reply, transcript: request.transcript, recentDictations: [],
                                                   allowsLanguageChange: true, purpose: .summary)
            guard checked.violation == nil else { throw MediaError.summaryIncludesReasoning }
            let text = MeetingSummaryPrompt.tidied(checked.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw MediaError.emptySummary }
            work.pending.removeFirst()
            work.parts.append(text)
            // Dividing a section adds one, and the bar never goes back for it.
            progress = max(progress ?? 0, work.progress)
        }
        guard !work.parts.isEmpty else { throw MediaError.summaryDeclined }
    }

    /// Loading a model on this Mac has the time a dictation gives it, and never counts as writing.
    nonisolated static let summaryPreparationTimeout: TimeInterval = 300
    /// How long one section of a summary may take, its repeats included. A dictation's limit is far
    /// too short: a summary reads thousands of characters, and nobody waits to paste it. A longer
    /// limit of the person's own stays, up to the most any request gets.
    nonisolated static func summaryRequestTimeout(for configuration: LLMConfig) -> TimeInterval {
        let ownModel = configuration.kind == .openAICompatible || configuration.runsOnThisMac
        return min(max(configuration.timeoutSeconds, ownModel ? 240 : 120), 300)
    }

    private func preparedRefiner(for configuration: LLMConfig, limit: TimeInterval) async throws -> any Refiner {
        var configuration = configuration
        configuration.timeoutSeconds = limit
        do {
            return try await OperationDeadline.run(seconds: Self.summaryPreparationTimeout, sleep: summarySleep) {
                [configuration, refinerProvider, factory, prepareRefinement] in
                let refiner: (any Refiner)?
                if let refinerProvider { refiner = await refinerProvider(configuration) }
                else { refiner = await factory.refiner(for: configuration) }
                guard let refiner else { throw MediaError.unavailable }
                _ = try await prepareRefinement?(configuration)
                return refiner
            }
        } catch RefinerError.timeout { throw MediaError.summaryModelTimedOut }
    }

    /// Refinement's own words speak of a dictation, whose text is delivered anyway.
    nonisolated static func summaryFailure(_ error: any Error) -> any Error {
        switch error {
        case RefinerError.timeout: MediaError.summaryTimedOut
        case let error as URLError where error.code == .timedOut: MediaError.summaryTimedOut
        case RefinerError.incompleteOutput: MediaError.summaryIncomplete
        case RefinerError.offline: MediaError.summaryOffline
        default: error
        }
    }

    private func begin(keepsAwake: Bool = true) {
        runID = UUID(); pace = TranscriptionPace(); secondsRemaining = nil
        activityLabel = String(localized: "Preparing Media", bundle: .module)
        isSummarizing = false; isRefining = false; isImporting = false; isPausing = false; uploads = nil; charges = nil; hasHeard = false; mayOrderAgain = true
        document = nil; issue = nil; progress = nil; outcome = nil
        if keepsAwake { letSleep = keepAwake?() }
        isBusy = true; onBusyChanged?(true)
    }
    private func end() { letSleep?(); letSleep = nil; if outcome == nil { outcome = .completed }; isRefining = false; isImporting = false; isBusy = false; progress = nil; secondsRemaining = nil; task = nil; vocabulary = TranscriptVocabulary(); onBusyChanged?(false); onChange?() }
    private func persist(_ edit: (inout TranscriptDocument) -> Void) async throws {
        guard var current = document else { throw MediaError.unavailable }
        edit(&current)
        let pending = current; let history = history
        document = try await Task.detached { try history.updateDocument(pending) }.value
    }
    /// Shows a checkpoint's finished part before any of the rest is decoded.
    private func continueProgress(from decoded: Double, of duration: Double) {
        progress = decoded > 0 ? min(1, decoded / duration) : nil
        secondsRemaining = nil
        pace = TranscriptionPace()
    }
    /// Audio decoded so far. Progress never goes back, even when a window is decoded twice.
    private func advance(to decoded: Double, of duration: Double, at time: Double) {
        progress = max(progress ?? 0, min(1, decoded / duration))
        pace.add(decoded, at: time)
        secondsRemaining = hasUnmeasuredStage ? nil : pace.secondsRemaining(of: duration)
    }
    private var hasUnmeasuredStage: Bool {
        guard let document else { return true }
        let configuration = document.configuration
        if let dictation = configuration.dictation { return dictation.refinement != nil }
        return configuration.identifySpeakers && !document.diarizationComplete
    }
    /// Follows the decoder through `seconds` of audio that start at `offset`.
    private func decodeReport(offset: Double, seconds: Double, of duration: Double) -> @Sendable (Double) -> Void {
        let runID = runID, now = now
        return { [weak self] share in
            let time = now()
            Task { @MainActor in
                guard let self, self.isBusy, self.runID == runID else { return }
                // Zero comes once the model is loaded, so loading never counts as decoding.
                if share <= 0 { self.pace.begin(at: offset, now: time) }
                else { self.advance(to: offset + share * seconds, of: duration, at: time) }
            }
        }
    }
    /// A transcript of nothing but gaps is a failure. It starts over on Resume. What the file
    /// itself lacks is no such gap: the rest may be silent, and Resume cannot bring it back.
    private func refuseOnlyGaps() async throws {
        guard let document, document.hasGaps, document.originalText.allSatisfy(\.isWhitespace) else { return }
        guard document.gaps != document.missingFromFile else { return }
        try await persist { $0.gaps = $0.missingFromFile; $0.words = []; $0.turns = []; $0.completedSeconds = 0 }
        throw LocalASRRecovery.incomplete
    }
    // Includes queueing and the existing 120-second model load budget. A late
    // decoder can only return words, never update a paused or resumed document.
    private func decodeWindow(_ samples: [Float], offset: Double, config: ASRConfig, of duration: Double) async throws -> MediaWindow {
        let report = decodeReport(offset: offset, seconds: Double(samples.count) / 16_000, of: duration)
        do {
            return try await OperationDeadline.run(seconds: windowTimeout) { [windowDecoder] in
                try await DecodeProgress.$report.withValue(report) { try await windowDecoder(samples, offset, config) }
            }
        } catch RefinerError.timeout {
            throw TranscriberError.timedOut
        }
    }

    private static func configured(_ configuration: MediaConfiguration,
                                   dictation: MediaDictationRequest?, chineseScript: ChineseScript?) throws -> MediaConfiguration {
        if let dictation {
            var plain = MediaConfiguration(identifySpeakers: false)
            plain.dictation = dictation.selection
            return plain
        }
        guard configuration.dictation == nil else { throw MediaError.unavailable }
        try configuration.validate()
        var timed = configuration
        timed.chineseScript = configuration.chineseScript ?? chineseScript
        return timed
    }

    /// How long the speech of one section of a text-only transcript may take, with queueing and model
    /// loading. Refinement has its own limit and never costs the words (AD-413). It follows the audio,
    /// since a section that ran out of time starts over on Resume: a fixed five minutes never let a
    /// slower Mac past ten minutes of speech (AD-396).
    nonisolated static func sectionTimeout(seconds: Double) -> TimeInterval { max(300, 120 + 1.5 * seconds) }

    /// One dictation per recording up to the shortcut's maximum duration. Longer
    /// files checkpoint whole dictations, without presenting them as timed words.
    /// The words of each are saved before they are refined, so stopping in between
    /// never sends the same audio twice (AD-413).
    private func runDictation(_ request: MediaDictationRequest, url: URL, duration: Double) async throws {
        activityLabel = String(localized: "Transcribing…", bundle: .module)
        try await persist { $0.stage = .transcribing; $0.issue = nil }
        continueProgress(from: document?.completedSeconds ?? 0, of: duration)
        if let id = document?.unrefinedTurn {
            try await refineTurn(id, request)
        }
        let limit = Double(SpeechInputLimits.recordingSecondsRange.upperBound)
        while let current = document, current.completedSeconds < duration {
            try checkPause()
            let offset = current.completedSeconds
            let samples = try await Task.detached {
                let window = try MediaAudioWindow.read(url, from: offset,
                    maximumSeconds: limit + AudioChunker.minimumTailSeconds)
                return AudioChunker.split(window, maxSeconds: limit)[0].samples
            }.value
            guard !samples.isEmpty else { throw MediaError.invalidAudio }
            let end = Double(Int((offset * 16_000).rounded()) + samples.count) / 16_000
            let report = decodeReport(offset: offset, seconds: end - offset, of: duration)
            let speech: MediaDictationRequest.Speech
            let uploads = SpeechUploads()
            do {
                self.uploads = uploads
                charges = uploads
                speech = try await OperationDeadline.run(seconds: Self.sectionTimeout(seconds: end - offset), sleep: sectionSleep) {
                    try await SpeechUploads.$current.withValue(uploads) {
                        try await DecodeProgress.$report.withValue(report) { try await request.recognize(samples) }
                    }
                }
            } catch RefinerError.timeout { throw TranscriberError.timedOut }
            defer { speech.refinement?.discard() }
            // Silence is never sent, so it says nothing about the service.
            if uploads.hasSent || !speech.raw.isEmpty { hasHeard = true }
            let id = current.turns.count
            // Also after a cancellation: these words are here, and a provider was paid for them.
            try await persist {
                if !speech.raw.isEmpty {
                    $0.turns.append(TranscriptTurn(id: id, start: offset, end: end,
                        originalText: speech.raw, editedText: speech.text == speech.raw ? nil : speech.text,
                        overlapping: false))
                    if speech.refinement != nil { $0.unrefinedTurn = id }
                }
                $0.completedSeconds = end
                $0.addGaps(speech.gaps.map { $0.shifted(by: offset) })
            }
            // Without a decoder report this section was silent, or a provider handled all of it.
            pace.skip(to: end, now: now())
            advance(to: end, of: duration, at: now())
            self.uploads = nil
            charges = nil
            guard document?.unrefinedTurn == id, let refinement = speech.refinement else { continue }
            try checkPause()
            try await refineTurn(id, request, whole: refinement.run)
        }
        // Everything is saved, so a cancellation that arrives now has nothing left to stop (AD-353).
        try await refuseOnlyGaps()
        // Also for what failed before a pause: those words are still as recognized.
        try await persist { $0.transcriptionComplete = true; $0.stage = .completed; $0.issue = $0.refinementOutcome?.notice }
    }

    /// Refines a turn whose words are saved. Only a cancellation leaves it for Resume: a failure
    /// keeps the words as recognized and says why, as a dictation does.
    private func refineTurn(_ id: Int, _ request: MediaDictationRequest,
                            whole: (@MainActor @Sendable () async throws -> MediaDictationRequest.Refined)? = nil) async throws {
        guard let raw = document?.turns.first(where: { $0.id == id })?.originalText else {
            return try await persist { $0.unrefinedTurn = nil }
        }
        isRefining = true
        defer { isRefining = false }
        let done = document?.refinedPart
        let refined = try await request.refined(raw, turn: id, after: done?.turn == id ? done : nil, whole: whole) { part in
            try await persist { $0.refinedPart = part }
        }
        try await persist {
            $0.unrefinedTurn = nil
            guard let index = $0.turns.firstIndex(where: { $0.id == id }) else { return }
            $0.turns[index].editedText = refined.text == $0.turns[index].originalText ? nil : refined.text
            var outcome = $0.refinementOutcome ?? .init()
            outcome.add(refined.outcome)
            $0.refinementOutcome = outcome
        }
    }

    private func run(dictation: MediaDictationRequest?, resuming saved: TranscriptDocument? = nil) async throws {
        if let saved, saved.hasWholeProviderText {
            document = saved
            document = try await finish(saved)
            return
        }
        // A resume only owns the checkpoint after reloading its managed audio.
        // Until then even failed() must leave the saved revision untouched.
        guard let initial = saved ?? document, let id = initial.recordingID,
              let asset = try history.recording(id: id), let url = history.audioURL(for: asset) else { throw MediaError.unavailable }
        if let saved {
            try Task.checkCancellation()
            document = saved
        }
        if let dictation {
            try await runDictation(dictation, url: url, duration: asset.duration)
            return
        }
        try initial.configuration.validate()
        let segmentTiming = initial.configuration.usesSegmentTiming
        let speechOnly = segmentTiming && initial.configuration.identifySpeakers
        var speechTurns: [MediaSegmentPlan.Segment] = []
        let savedIntervals = LocalSpeakerDiarizer.validIntervals(initial.speakerIntervals ?? [], duration: asset.duration)
        let reusable = initial.diarizationComplete && savedIntervals.contains { $0.speaker != SpeakerInterval.unassigned }
        if initial.configuration.identifySpeakers, initial.configuration.engine == .local,
           initial.diarizationComplete, !reusable {
            // Older checkpoints could mark empty activity complete. Keep the
            // existing transcript while retrying only the missing speaker stage.
            try await persist { $0.speakerIntervals = nil; $0.diarizationComplete = false }
        }
        if speechOnly {
            if reusable {
                speechTurns = MediaSegmentPlan.speechTurns(duration: asset.duration, speakers: savedIntervals)
            }
            if speechTurns.isEmpty {
                let speakers = try await identifySpeakers(url: url, asset: asset, documentID: initial.id)
                speechTurns = MediaSegmentPlan.speechTurns(duration: asset.duration, speakers: speakers)
                guard !speechTurns.isEmpty else { throw MediaError.noSpeakerActivity }
                try await persist { $0.speakerIntervals = speakers; $0.diarizationComplete = true }
            }
        }
        activityLabel = String(localized: "Transcribing…", bundle: .module)
        try await persist { $0.issue = nil; $0.stage = .transcribing }
        if !initial.transcriptionComplete {
            if initial.configuration.engine == .soniox {
                // This upload does not go through the factory.
                if let refusal = factory.refusal(to: OnlineService(initial.configuration.asr)) { throw refusal }
                let checkpoint: RemoteCheckpoint = { [weak self] file, job in try await self?.saveRemoteIDs(file, job) }
                // Only for what it costs: a dictation still stops this job, and Resume asks for its result.
                let charges = SpeechUploads(mayOrderAgain: mayOrderAgain)
                self.charges = charges
                let words = try await SpeechUploads.$current.withValue(charges) {
                    if let cloudTranscriber { return try await cloudTranscriber(url, initial, checkpoint) }
                    let key = try TranscriptionHTTP.requireKey(await credentialReader(initial.configuration.asr.keyRef), provider: "Soniox")
                    return try await SonioxMediaTranscriber(key: key, copies: factory.cloudCopies).transcribe(url: url,
                        stagingDirectory: directory.appendingPathComponent("MediaStaging"), document: initial, checkpoint: checkpoint)
                }
                hasHeard = true
                try Task.checkCancellation()
                // One save, and nothing that follows it can fail the transcript (AD-353).
                try await persist {
                    $0.words = words; $0.completedSeconds = asset.duration; $0.transcriptionComplete = true; $0.rebuildTurns(vocabulary: &vocabulary)
                    $0.stage = .completed
                }
                await releaseRemote(documentID: initial.id)
                return
            } else {
                let segments = speechOnly ? speechTurns : segmentTiming ? MediaSegmentPlan.make(duration: asset.duration, speakers: []) : []
                continueProgress(from: document?.completedSeconds ?? 0, of: asset.duration)
                var languageLock = MediaLanguageLock(words: document?.words ?? [])
                while let current = document, Int((current.completedSeconds * 16_000).rounded()) < Int((asset.duration * 16_000).rounded()) {
                    try Task.checkCancellation()
                    let completedFrame = Int((current.completedSeconds * 16_000).rounded())
                    let segment = segments.first { $0.endFrame > completedFrame }
                    if speechOnly && segment == nil {
                        try await persist { $0.completedSeconds = asset.duration }
                        break
                    }
                    let frame = max(completedFrame, segment?.startFrame ?? completedFrame)
                    let offset = Double(frame) / 16_000
                    let maximum = min(31, segment.map { Double($0.endFrame - frame) / 16_000 } ?? 31)
                    let samples = try await Task.detached { try MediaAudioWindow.read(url, from: offset, maximumSeconds: maximum) }.value
                    guard !samples.isEmpty else { throw MediaError.invalidAudio }
                    // Select a quiet boundary within a bounded window, without retaining the whole file.
                    // Engines without word times get at least a second of context at the end of a segment.
                    let chunk = AudioChunker.split(samples, maxSeconds: 25, minTailSeconds: segmentTiming ? 1 : 0)[0].samples
                    let seconds = Double(chunk.count) / 16_000
                    let config = languageLock.config(for: initial.configuration.asr, seconds: seconds)
                    let window = try await decodeWindow(chunk, offset: offset, config: config, of: asset.duration)
                    hasHeard = true
                    var words = TranscriptJoin.separated(TranscriptWord.inOrder(window.words, from: offset, to: offset + seconds))
                    let wasLocked = languageLock.language != nil
                    languageLock.observe(words.map(\.text).joined(), seconds: seconds)
                    if !wasLocked, languageLock.language != nil, let saved = document?.words {
                        // Short segments decoded before the language was known get it now.
                        var revised = saved
                        for index in revised.indices where revised[index].timing == .segment &&
                            revised[index].end - revised[index].start < MediaLanguageLock.shortSegmentSeconds {
                            let word = revised[index]
                            let audio = try await Task.detached {
                                try MediaAudioWindow.read(url, from: word.start, maximumSeconds: word.end - word.start)
                            }.value
                            let redone = languageLock.config(for: initial.configuration.asr, seconds: Double(audio.count) / 16_000)
                            let text = try await decodeWindow(audio, offset: word.start, config: redone, of: asset.duration)
                            // Part of the passage is no better than the text it has.
                            if text.gaps.isEmpty, let first = text.words.first { revised[index].text = first.text }
                        }
                        try Task.checkCancellation()
                        try await persist { $0.words = TranscriptJoin.separated(revised); $0.rebuildTurns(vocabulary: &vocabulary) }
                    }
                    if let segment {
                        let overlapping = segment.overlaps(in: frame..<frame + chunk.count)
                        let pauses = await Task.detached { TranscriptPause.find(in: chunk, offset: offset) }.value
                        words = words.map { word in
                            var value = word
                            value.speaker = segment.speaker == SpeakerInterval.unassigned ? nil : segment.speaker
                            value.overlapping = overlapping; value.timing = .segment
                            value.pauses = window.gaps.isEmpty ? pauses : pauses.filter { $0.end > word.start && $0.start < word.end }
                            return value
                        }
                    }
                    try Task.checkCancellation()
                    try await persist {
                        $0.words = TranscriptJoin.separated($0.words + words, from: $0.words.count)
                        $0.addGaps(window.gaps)
                        $0.completedSeconds = Double(frame + chunk.count) / 16_000
                        $0.rebuildTurns(vocabulary: &vocabulary)
                    }
                    advance(to: document?.completedSeconds ?? 0, of: asset.duration, at: now())
                }
                try await refuseOnlyGaps()
                try await persist { $0.transcriptionComplete = true; $0.rebuildTurns(vocabulary: &vocabulary) }
            }
        }
        if !segmentTiming && !reusable && initial.configuration.identifySpeakers && initial.configuration.engine == .local {
            let speakers = try await identifySpeakers(url: url, asset: asset, documentID: initial.id)
            try await persist {
                $0.speakerIntervals = speakers
                $0.words = SpeakerReconciliation.align($0.words, speakers: speakers)
                $0.diarizationComplete = true
                $0.rebuildTurns(vocabulary: &vocabulary)
            }
        }
        try await persist { $0.stage = .completed }
    }
    /// Marks a transcript whose words are all here as finished and lets go of the provider's copy.
    func finish(_ saved: TranscriptDocument, asksProvider: Bool = true) async throws -> TranscriptDocument {
        var finished = saved
        if finished.stage != .completed {
            finished.stage = .completed; finished.issue = nil
            finished = try history.updateDocument(finished)
        }
        await releaseRemote(documentID: finished.id, asksProvider: asksProvider)
        return try history.document(id: finished.id) ?? finished
    }
    /// The provider's copy of a finished transcript. Whatever happens here, the transcript stays
    /// finished (AD-353). Its IDs go only once the list on disk names them or the provider deleted
    /// the copy, so a crash in between deletes it twice at worst. Otherwise they stay for `cleanRemote`
    /// and the next launch. `asksProvider` tries the deletion here when there is no such list.
    private func releaseRemote(documentID: String, asksProvider: Bool = true, unfinished: Bool = false) async {
        guard let saved = try? history.document(id: documentID), unfinished || saved.stage == .completed else { return }
        let copies = [saved.remoteJobID.map { CloudCopy(.sonioxJob, $0) }, saved.remoteFileID.map { CloudCopy(.sonioxFile, $0) }].compactMap(\.self)
        guard !copies.isEmpty else { return }
        do {
            if await !handsOver(copies) {
                guard asksProvider else { return }
                try await OperationDeadline.run(seconds: copyDeletionTimeout) { [remoteCleanup] in try await remoteCleanup(saved) }
            }
            // It may have been renamed or deleted meanwhile.
            guard var current = try history.document(id: documentID) else { return }
            current.remoteFileID = nil; current.remoteJobID = nil
            current = try history.updateDocument(current)
            if document?.id == current.id { document = current }
        } catch {
            Self.log.notice("a transcript still names its provider copy: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
    /// Finishes what an earlier launch left of transcripts whose words are all here: versions before
    /// AD-353 called one failed when its provider's copy could not be deleted. Call once per launch.
    /// False when `mayGoOn` or a cleanup ended it before all were looked at.
    @discardableResult
    public func settleFinished(while mayGoOn: @MainActor () -> Bool = { true }) async -> Bool {
        let history = history
        guard mayGoOn() else { return false }
        let ids = (try? await Task.detached(operation: { try history.remoteDocumentIDs() }).value) ?? []
        var changed = false
        defer { if changed { onChange?() } }
        for id in ids {
            // A job reads and saves its own transcript, so this goes on after it.
            while mayGoOn(), isBusy {
                guard let task else { return false } // `prepareCleanup`
                await task.value
            }
            guard mayGoOn() else { return false }
            guard let saved = try? history.document(id: id), saved.stage == .completed || saved.hasWholeProviderText,
                  (try? await finish(saved, asksProvider: false)) != nil else { continue }
            changed = true
        }
        return mayGoOn()
    }
    private func identifySpeakers(url: URL, asset: RecordingAsset, documentID: String) async throws -> [SpeakerInterval] {
        activityLabel = String(localized: "Identifying Speakers", bundle: .module)
        try await persist { $0.stage = .identifyingSpeakers; $0.issue = nil }
        progress = nil; secondsRemaining = nil
        await factory.unloadAll()
        let result: [SpeakerInterval]
        if let speakerDecoder { result = try await speakerDecoder(url, asset.duration) }
        else {
            result = try await LocalSpeakerDiarizer.identify(url: url, duration: asset.duration, expectedCount: document?.configuration.localSpeakerCount) { [weak self] value in
                Task { @MainActor in
                    guard self?.isBusy == true, self?.document?.id == documentID else { return }
                    self?.progress = value
                }
            }
        }
        try Task.checkCancellation()
        let intervals = LocalSpeakerDiarizer.validIntervals(result, duration: asset.duration)
        guard intervals.contains(where: { $0.speaker != SpeakerInterval.unassigned }) else {
            throw MediaError.noSpeakerActivity
        }
        return intervals
    }
    private func saveRemoteIDs(_ file: String?, _ job: String?) async throws {
        try await persist { $0.remoteFileID = file; $0.remoteJobID = job }
    }
    private func failed(_ error: Error) async {
        let cancelled = error is CancellationError || Task.isCancelled
        outcome = cancelled ? .cancelled : .failed(error)
        // Cancelling preparation has no saved job to pause or resume.
        guard document != nil else {
            issue = cancelled ? nil : FailureText.reason(error)
            return
        }
        let message = cancelled ? TranscriptDocument.pausedNotice : FailureText.reason(error)
        issue = message
        do { try await persist { $0.stage = cancelled ? .paused : .failed; $0.issue = message } }
        catch { issue = FailureText.sentences(message, String(localized: "Changes could not be saved:", bundle: .module), FailureText.reason(error)) }
    }
    /// Called before removing any document with provider-owned resources. Failures remain retryable.
    public func cleanRemote(documentID: String) async throws {
        guard var saved = try history.document(id: documentID), saved.remoteFileID != nil || saved.remoteJobID != nil else { return }
        try await remoteCleanup(saved)
        saved.remoteFileID = nil; saved.remoteJobID = nil
        let result = try history.updateDocument(saved)
        if document?.id == result.id { document = result }
    }
    /// Deletes a transcript this version cannot read, and first its provider's copy.
    /// False when that copy may remain, because its provider or IDs could not be read.
    public func deleteUnreadable(documentID: String) async throws -> Bool {
        guard let remote = try history.unreadableRemote(documentID: documentID) else { throw MediaError.conflict }
        try await cleanRemote(remote, unreadableID: documentID)
        try history.deleteDocument(id: documentID)
        return !remote.mayRemain
    }
    private func cleanRemote(_ remote: HistoryStore.UnreadableRemote, unreadableID: String) async throws {
        guard let held = remote.held else { return }
        try await remoteCleanup(held)
        try history.clearRemoteIDs(held, unreadableID: unreadableID)
    }
    /// A provider that refuses stops the cleanup, which can be retried. IDs nobody can read
    /// never could be, so they only set `remoteCopyMayRemain`. `resuming` continues a cleanup
    /// that may have removed such a transcript already. `removesDatabase` is Reset, which also has to
    /// end when the database is damaged: it deletes the file itself (AD-331).
    public func prepareCleanup(resuming: Bool = false, removesDatabase: Bool = false) async throws {
        guard !isBusy else { throw MediaError.busy }
        history.forgetUnfinishedSummary()
        cleanupKeyReferences = []
        if !resuming { remoteCopyMayRemain = false }
        begin(keepsAwake: false); isPreparingCleanup = true
        defer { isPreparingCleanup = false; end() }
        func skips(_ error: any Error) -> Bool {
            guard removesDatabase, HistoryStore.isDamage(error) else { return false }
            remoteCopyMayRemain = remoteCopyMayRemain || HistoryStore.mayNameRemoteCopies(in: directory)
            return true
        }
        var ids: [String] = []
        do { ids = try history.remoteDocumentIDs() } catch { guard skips(error) else { throw error } }
        for id in ids {
            var holder: TranscriptDocument?
            do {
                let unreadable = try history.unreadableRemote(documentID: id)
                holder = try unreadable == nil ? history.document(id: id) : unreadable?.held
                if let unreadable {
                    if unreadable.mayRemain { remoteCopyMayRemain = true }
                    try await cleanRemote(unreadable, unreadableID: id)
                } else { try await cleanRemote(documentID: id) }
            } catch {
                if skips(error) { continue }
                if let holder, holder.remoteFileID != nil || holder.remoteJobID != nil {
                    // Soniox is the only remote media provider. Its saved
                    // configuration supplies the reference needed for repair.
                    cleanupKeyReferences = [holder.configuration.asr.keyRef]
                }
                throw error
            }
        }
        document = nil
        let scratch = directory.appendingPathComponent("MediaStaging")
        if !UnreadableFile.isMissing(scratch) { try FileManager.default.removeItem(at: scratch) }
    }
}
