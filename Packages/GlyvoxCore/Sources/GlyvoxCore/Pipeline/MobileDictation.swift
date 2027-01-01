import Foundation
import Observation
import os

/// One dictation's setup, captured when recording starts like the macOS
/// pipeline's snapshot: settings changed mid-recording apply to the next one.
public struct MobileDictationSnapshot: Sendable, Equatable {
    public var asr: ASRConfig
    public var profile: RefinementProfile
    public var llm: LLMConfig
    public var baseRules: String
    public var dictionary: [DictionaryEntry]
    public var vocabularyBiasesOnDeviceSpeech: Bool
    public var keepsAudio: Bool
    public var recordingSeconds: Int
    /// The user's edited language notes (AD-164).
    public var languageNotes: [String: String]

    public init(asr: ASRConfig, profile: RefinementProfile, llm: LLMConfig, baseRules: String,
                dictionary: [DictionaryEntry], vocabularyBiasesOnDeviceSpeech: Bool = true,
                keepsAudio: Bool = false, recordingSeconds: Int = SpeechInputLimits.defaultRecordingSeconds,
                languageNotes: [String: String] = [:]) {
        self.asr = asr
        self.profile = profile
        self.llm = llm
        self.baseRules = baseRules
        self.dictionary = dictionary
        self.vocabularyBiasesOnDeviceSpeech = vocabularyBiasesOnDeviceSpeech
        self.keepsAudio = keepsAudio
        self.recordingSeconds = recordingSeconds
        self.languageNotes = languageNotes
    }
}

/// What one dictation produced. `final` is what reaches the user; a failed or
/// rejected refinement leaves the raw transcript there and says why.
public struct MobileDictationResult: Sendable, Equatable, Identifiable {
    public let id: UUID
    public var transcript: Transcript
    public var refined: String
    public var final: String
    public var llmEngine: String?
    public var promptVersion: String?
    public var llmMs: Int
    public var refinementError: String?
    public var refinementRejected: Bool
    public var audioSeconds: Double
    public var profileName: String

    public init(id: UUID = UUID(), transcript: Transcript, refined: String, final: String,
                llmEngine: String? = nil, promptVersion: String? = nil, llmMs: Int = 0,
                refinementError: String? = nil, refinementRejected: Bool = false,
                audioSeconds: Double, profileName: String) {
        self.id = id
        self.transcript = transcript
        self.refined = refined
        self.final = final
        self.llmEngine = llmEngine
        self.promptVersion = promptVersion
        self.llmMs = llmMs
        self.refinementError = refinementError
        self.refinementRejected = refinementRejected
        self.audioSeconds = audioSeconds
        self.profileName = profileName
    }
}

/// What the user sees of a recording that gave no text and waits for a retry (AD-262).
/// Its audio stays inside `MobileDictation`, in memory only: never in storage or a log.
public struct KeptRecording: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let seconds: Double
    /// Why the last attempt gave no text.
    public internal(set) var reason: String
    /// Length of the kept recording this one replaced, until the next retry.
    public internal(set) var replacedSeconds: Double?
    /// Why the recording stopped by itself, when it reached its limit (AD-265).
    public var limitStopNotice: String?
}

/// Where an iOS dictation went. The app cannot paste into other apps; the text
/// reaches them through the Glyvox keyboard or the clipboard.
public enum MobileDelivery: Sendable, Equatable {
    /// The Glyvox keyboard inserted it; `confirmed` when the field shows it.
    case keyboard(confirmed: Bool)
    /// Copied to the clipboard for the user to paste.
    case copied
    /// Shown in Glyvox only.
    case shown
}

/// The iOS dictation flow: record, transcribe, refine, then hand the text to the
/// app for the keyboard or clipboard. It composes the same stages as the macOS
/// `DictationPipeline` and keeps its contracts: speech-language and input-limit
/// checks before inference, best-effort refinement that falls back to the raw
/// transcript on any error, timeout or fidelity rejection, the Chinese script
/// converter, and the dictionary last. Shared by every platform so the Core
/// tests cover it on the Mac.
@MainActor
@Observable
public final class MobileDictation {
    public enum Phase: Sendable, Equatable {
        case idle
        case recording
        case transcribing
        case refining
    }

    public enum StartError: LocalizedError {
        case busy
        public var errorDescription: String? {
            String(localized: "Glyvox is already starting or processing a recording.", bundle: .module)
        }
    }

    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "mobile-dictation")

    /// A finished dictation that is not in History, and why.
    public struct Unsaved: Sendable, Equatable {
        public let id: UUID
        public let reason: String
    }

    /// Set while the latest dictation passed to `record` is not in History: its text is then
    /// only where it was delivered and in `lastResult`.
    public private(set) var unsaved: Unsaved?
    public private(set) var phase: Phase = .idle
    /// Most recent input levels (0...1), oldest first, for the recording waveform.
    public private(set) var levels: [Float] = []
    public private(set) var recordingStartedAt: Date?
    /// The limit in effect for the recording in progress, counted from `recordingStartedAt`.
    public private(set) var recordingLimit: TimeInterval?
    /// Why the latest recording stopped by itself at its limit (AD-265); nil when the user
    /// stopped it. Cleared when a recording or retry starts, or on cancel.
    public private(set) var limitStop: RecordingLimitStop?
    public var limitStopNotice: String? { limitStop?.notice }
    public private(set) var lastResult: MobileDictationResult?
    /// A failure the user should see; cleared when the next recording starts. The
    /// failure of a kept recording is in `kept` instead.
    public private(set) var lastError: String?
    /// The one recording that waits for a retry. Only `retry()` with a result,
    /// `discardKept()` or a later recording that itself has to be kept ends it:
    /// starting, cancelling or finishing another recording never does.
    public private(set) var kept: KeptRecording?
    public private(set) var isRetrying = false
    /// Called when a recording reaches its limit and stops on its own.
    public var onAutomaticStop: (@MainActor () -> Void)?
    /// Called the moment a recording or a retry begins to be made into text, before anything else runs.
    public var onProcessing: (@MainActor () -> Void)?

    private let settings: AppSettings
    private let profiles: ProfileStore
    private let dictionary: DictionaryStore
    private let factory: EngineFactory
    private let history: HistoryStore?
    private let recorder: any AudioRecording
    private let environment: () -> RecordingPrerequisites.Environment
    private let waitForLimit: @Sendable (Duration) async throws -> Void
    private var snapshot: MobileDictationSnapshot?
    private var token = UUID()
    private var limitTask: Task<Void, Never>?
    /// The engine work of the current attempt, so a cancel frees the model for the next recording.
    @ObservationIgnored private var processing: Task<MobileDictationResult?, any Error>?
    /// The refinement inside `processing`, which can end without ending the dictation.
    @ObservationIgnored private var refining: Task<RefineResult, any Error>?
    /// The audio `processing` works on, in case the app runs out of time.
    @ObservationIgnored private var processedSamples: [Float]?
    private var pendingSamples: [Float]?
    @ObservationIgnored private var keptSamples: [Float] = []
    private static let levelHistoryLength = 48
    /// A shorter recording is quicker to say again. It never replaces a kept one: "test"
    /// said to see whether speech works again must not cost a long recording. Without
    /// words it ends quietly, like an accidental tap (AD-266 uses the same length).
    static let shortRecordingSeconds: Double = 3

    public init(settings: AppSettings, profiles: ProfileStore, dictionary: DictionaryStore,
                factory: EngineFactory, history: HistoryStore?, recorder: any AudioRecording,
                environment: @escaping () -> RecordingPrerequisites.Environment = { .live },
                waitForLimit: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.settings = settings
        self.profiles = profiles
        self.dictionary = dictionary
        self.factory = factory
        self.history = history
        self.recorder = recorder
        self.environment = environment
        self.waitForLimit = waitForLimit
    }

    public var isBusy: Bool { phase != .idle }

    /// The setup the next recording would use: the active profile, its speech
    /// binding or the app default, and the shared dictionary.
    public func currentSnapshot() -> MobileDictationSnapshot {
        let profile = settings.effectiveProfile(profiles.activeProfile)
        let asr = profile.speechConfig(default: settings.asr)
        return MobileDictationSnapshot(
            asr: asr, profile: profile, llm: settings.llm, baseRules: profiles.baseRules,
            dictionary: dictionary.entries,
            vocabularyBiasesOnDeviceSpeech: settings.vocabularyBiasesOnDeviceSpeech,
            keepsAudio: settings.audioRetention != .off,
            recordingSeconds: SpeechInputLimits.recordingSeconds(settings.maxRecordingSeconds, for: asr.kind),
            languageNotes: profiles.languageNotes)
    }

    /// Why the next recording could not start.
    public struct SetupProblem: Equatable, Sendable {
        /// The page that fixes it.
        public enum Page: Sendable { case speechModel, refinement, onlineServices }
        public let message: String
        /// Nil when it is fixed somewhere else, such as the microphone or the speech language.
        public let page: Page?
    }

    /// Checks the setup without opening the microphone; nil when ready.
    public func readinessIssue() -> String? { setupProblem()?.message }

    /// `readinessIssue` with the page that fixes it.
    public func setupProblem() -> SetupProblem? {
        let snapshot = currentSnapshot()
        do {
            try check(snapshot)
            return nil
        } catch {
            let page: SetupProblem.Page? = switch (error as? RecordingPrerequisiteError)?.issue {
            case .speechCatalogue, .speechModelMissing, .speechModelUnchosen, .speechEndpoint, .speechKeyMissing, .speechKeyLocked: .speechModel
            case .appleIntelligence, .refinementKeyMissing, .refinementKeyLocked, .refinementCLI, .refinementEndpoint,
                 .refinementModelUnchosen: .refinement
            case .consentMissing: .onlineServices
            case .serverAddress(let service): service.use == .speech ? .speechModel : .refinement
            case .speechLanguage, nil: nil
            }
            return SetupProblem(message: FailureText.reason(error), page: page)
        }
    }

    /// Checks prerequisites, captures the setup and starts recording.
    public func start() throws {
        guard phase == .idle else { throw StartError.busy }
        let snapshot = currentSnapshot()
        try check(snapshot)
        lastError = nil
        limitStop = nil
        levels.removeAll()
        recorder.levelHandler = { [weak self] level in
            Task { @MainActor in self?.append(level: level) }
        }
        try recorder.start(microphone: .systemDefault)
        self.snapshot = snapshot
        token = UUID()
        phase = .recording
        recordingStartedAt = Date()
        let limit = snapshot.recordingSeconds
        recordingLimit = TimeInterval(limit)
        let reason = RecordingLimitStop(seconds: Double(limit), requested: settings.maxRecordingSeconds,
                                        asr: snapshot.asr, onPhone: true)
        let started = token
        limitTask = Task { [weak self, waitForLimit] in
            try? await waitForLimit(.seconds(limit))
            guard !Task.isCancelled, let self, self.token == started, self.phase == .recording else { return }
            Self.log.notice("recording reached its limit seconds=\(limit)")
            self.limitStop = reason
            self.onAutomaticStop?()
        }
        Self.log.notice("recording started engine=\(LogText.engine(snapshot.asr.engineID), privacy: .public)")
    }

    /// Stops recording and processes the capture. Nil when there is nothing to
    /// deliver: `kept` or `lastError` says why, except for a cancelled recording
    /// or a short one without words.
    @discardableResult
    public func stop() async -> MobileDictationResult? {
        guard phase == .recording, let snapshot else { return nil }
        limitTask?.cancel()
        let samples = recorder.stop()
        recorder.levelHandler = nil
        guard let attempt = await run(samples, snapshot: snapshot) else { return nil }
        switch attempt {
        case .text(let result): return result
        case .noWords: keepWithoutWords(samples)
        case .failed(let reason): keep(samples, reason: reason)
        }
        return nil
    }

    /// Transcribes the kept recording again with the current setup. Without a
    /// result, or when cancelled, the recording stays kept.
    @discardableResult
    public func retry() async -> MobileDictationResult? {
        guard phase == .idle, let recording = kept else { return nil }
        let snapshot = currentSnapshot()
        self.snapshot = snapshot
        token = UUID()
        lastError = nil
        limitStop = nil
        kept?.replacedSeconds = nil
        // As before a recording: neither the speech nor the text may go to a service not agreed to.
        let services = [OnlineService(snapshot.asr), snapshot.profile.usesLLM ? OnlineService(snapshot.llm) : nil]
        if let refusal = services.compactMap({ factory.refusal(to: $0) }).first {
            kept?.reason = refusal.message
            return nil
        }
        isRetrying = true
        guard let attempt = await run(keptSamples, snapshot: snapshot), kept?.id == recording.id else { return nil }
        switch attempt {
        case .text(let result):
            discardKept()
            return result
        case .noWords: kept?.reason = Self.noWordsReason
        case .failed(let reason): kept?.reason = reason
        }
        return nil
    }

    /// Drops the kept recording at the user's request. A retry has to end first.
    public func discardKept() {
        guard !isRetrying else { return }
        kept = nil
        keptSamples = []
    }

    private enum Attempt {
        case text(MobileDictationResult)
        case noWords
        case failed(String)
    }

    /// iOS is about to suspend the app before the text is ready (AD-262): stops the work and
    /// keeps its recording for a retry, all before returning. False when nothing was processed.
    @discardableResult
    public func runOutOfTime() -> Bool {
        guard let samples = processedSamples else { return false }
        Self.log.error("dictation ran out of background time retry=\(self.isRetrying)")
        stopProcessing(samples, reason: String(localized: "iOS paused Glyvox before the text was ready.", bundle: .module))
        return true
    }

    /// The person withdrew a service while it was working (AD-367). Unfinished speech recognition stops
    /// and its recording waits for a retry; refinement stops and the words arrive as spoken.
    /// True when a recording was stopped.
    @discardableResult
    public func stopSending(to service: OnlineService) -> Bool {
        guard let samples = processedSamples, let snapshot else { return false }
        if phase == .refining {
            if OnlineService(snapshot.llm) == service { refining?.cancel() }
            return false
        }
        guard OnlineService(snapshot.asr) == service else { return false }
        stopProcessing(samples, reason: EngineSetupIssue.consentMissing(service).message)
        return true
    }

    private func stopProcessing(_ samples: [Float], reason: String) {
        let retrying = isRetrying, stopped = limitStop
        cancel()
        limitStop = stopped
        if retrying { kept?.reason = reason } else { keep(samples, reason: reason) }
    }

    /// One pass over a capture; nil when it was cancelled meanwhile, whatever it returned.
    private func run(_ samples: [Float], snapshot: MobileDictationSnapshot) async -> Attempt? {
        let current = token
        phase = .transcribing
        processedSamples = samples
        onProcessing?()
        defer {
            if token == current {
                phase = .idle
                recordingStartedAt = nil
                recordingLimit = nil
                isRetrying = false
                processing = nil
                refining = nil
                processedSamples = nil
            }
        }
        do {
            if let reason = snapshot.profile.speechModel?.unavailableReason { throw RecordingPrerequisiteError(reason, kind: .modelMissing) }
            let factory = factory, history = history
            let work = Task { [weak self] in
                let pace = snapshot.profile.usesLLM ? await RefinementPace.read(from: history, for: snapshot.llm) : nil
                return try await Self.process(samples: samples, snapshot: snapshot, factory: factory, owner: current, pace: pace, refining: { task in
                    guard let self, self.token == current else { return task.cancel() }
                    self.refining = task
                }) { stage in
                    guard let self, self.token == current else { return }
                    self.phase = stage
                }
            }
            processing = work
            let result = try await work.value
            guard token == current else { return nil }
            guard let result else { return .noWords }
            pendingSamples = snapshot.keepsAudio ? samples : nil
            lastResult = result
            return .text(result)
        } catch {
            guard token == current else { return nil }
            // An engine unloaded while it works also ends as cancelled, but the user
            // cancelled nothing: the recording must not disappear.
            let reason = error is CancellationError
                ? String(localized: "The speech model stopped before it finished.", bundle: .module)
                : error.localizedDescription
            Self.log.error("dictation failed: \(LogText.code(error), privacy: .public)")
            return .failed(reason)
        }
    }

    /// AD-266's rule on the phone: sound without words may be speech the model missed,
    /// so it is kept; silence has nothing to recognize and only says so.
    private func keepWithoutWords(_ samples: [Float]) {
        guard Self.seconds(samples) >= Self.shortRecordingSeconds else { return }
        if AudioActivity.isSilent(samples) {
            lastError = String(localized: "No sound was heard in this recording.", bundle: .module)
        } else {
            keep(samples, reason: Self.noWordsReason)
        }
    }

    /// Keeps a finished recording that gave no text, in place of the one kept before.
    private func keep(_ samples: [Float], reason: String) {
        let seconds = Self.seconds(samples)
        guard kept == nil || seconds >= Self.shortRecordingSeconds else {
            lastError = String(localized: "This short recording wasn’t transcribed or kept. The earlier one is still waiting.", bundle: .module)
            return
        }
        kept = KeptRecording(id: UUID(), seconds: seconds, reason: reason, replacedSeconds: kept?.seconds,
                             limitStopNotice: limitStopNotice)
        keptSamples = samples
        Self.log.notice("recording kept for retry seconds=\(Int(seconds))")
    }

    #if DEBUG
    /// A kept recording for the app's simulator screenshots; it holds no audio.
    public func showPreviewKept(seconds: Double, reason: String, replacedSeconds: Double? = nil, retrying: Bool = false,
                                stopped: RecordingLimitStop? = nil) {
        kept = KeptRecording(id: UUID(), seconds: seconds, reason: reason, replacedSeconds: replacedSeconds,
                             limitStopNotice: stopped?.notice)
        isRetrying = retrying
        phase = retrying ? .transcribing : .idle
    }

    /// A recording `remaining` seconds before its limit, or one that just stopped there,
    /// for the app's simulator screenshots; nothing is captured.
    public func showPreviewLimit(remaining: Double?) {
        let limit: Double = 600
        phase = remaining == nil ? .transcribing : .recording
        recordingLimit = remaining == nil ? nil : limit
        recordingStartedAt = remaining.map { Date().addingTimeInterval($0 - limit) }
        limitStop = remaining == nil ? .phoneSetting(seconds: limit) : nil
    }
    #endif

    private static func seconds(_ samples: [Float]) -> Double { Double(samples.count) / AudioRecorder.sampleRate }
    private static var noWordsReason: String { String(localized: "No speech was recognized.", bundle: .module) }

    /// Discards the recording in progress or ignores a result still processing.
    /// A kept recording stays, also when its retry is the work cancelled here.
    public func cancel() {
        limitTask?.cancel()
        processing?.cancel()
        processedSamples = nil
        token = UUID()
        if recorder.isRecording { recorder.cancel() }
        recorder.levelHandler = nil
        phase = .idle
        recordingStartedAt = nil
        recordingLimit = nil
        limitStop = nil
        isRetrying = false
        snapshot = nil
    }

    /// Saves a delivered result to History; delivered text always reaches it.
    @discardableResult
    public func record(_ result: MobileDictationResult, delivery: MobileDelivery) -> DictationRecord? {
        unsaved = nil
        guard let history else {
            unsaved = Unsaved(id: result.id, reason: Self.notSaved)
            return nil
        }
        let destination: String?
        let inserted: Bool
        let succeeded: Bool?
        switch delivery {
        case .keyboard(let confirmed):
            destination = TextOutputDestination.cursor.rawValue
            inserted = confirmed
            succeeded = true
        case .copied:
            destination = DictationRecord.copyDestination
            inserted = false
            succeeded = true
        case .shown:
            destination = nil
            inserted = false
            succeeded = nil
        }
        let record = DictationRecord(
            mode: result.profileName,
            family: AppFamily.classify(.empty).rawValue,
            rawTranscript: result.transcript.text,
            refinedText: result.refined,
            finalText: result.final,
            language: result.transcript.language,
            asrEngine: result.transcript.engine,
            llmEngine: result.llmEngine,
            promptVersion: result.promptVersion,
            audioSeconds: result.audioSeconds,
            asrMs: result.transcript.latencyMs,
            llmMs: result.llmMs,
            inserted: inserted,
            error: result.refinementError,
            outputDestination: destination,
            outputSucceeded: succeeded)
        let samples = lastResult?.id == result.id ? pendingSamples : nil
        pendingSamples = nil
        do {
            return try history.save(record, samples: samples)
        } catch {
            Self.log.error("history save failed: \(LogText.code(error), privacy: .public)")
            unsaved = Unsaved(id: result.id, reason: FailureText.because(Self.notSaved, error))
            return nil
        }
    }

    private static var notSaved: String {
        String(localized: "This dictation isn’t saved in History. Copy the text before you dictate again or close Glyvox.", bundle: .module)
    }

    #if DEBUG
    /// A dictation History refused, for the app's simulator screenshots.
    public func showPreviewUnsaved(_ result: MobileDictationResult, error: any Error) {
        unsaved = Unsaved(id: result.id, reason: FailureText.because(Self.notSaved, error))
    }
    #endif

    /// The words of a speech failure, ready to show. The system's own text comes last.
    private struct SpeechFailure: LocalizedError, LogExplained {
        let errorDescription: String?
        let cause: any Error
        /// The words are for the person; the log names what failed.
        var logCode: String { LogText.code(cause) }
    }

    private func append(level: Float) {
        guard phase == .recording else { return }
        levels.append(level)
        if levels.count > Self.levelHistoryLength { levels.removeFirst(levels.count - Self.levelHistoryLength) }
    }

    // MARK: - Stages

    private func check(_ snapshot: MobileDictationSnapshot) throws {
        var environment = self.environment()
        environment.agreed = factory.agreed
        environment.checksServerAddress = factory.checksServerAddress
        try Self.check(snapshot, environment: environment)
    }

    static func check(_ snapshot: MobileDictationSnapshot, environment: RecordingPrerequisites.Environment) throws {
        if let reason = snapshot.profile.speechModel?.unavailableReason {
            throw RecordingPrerequisiteError(reason, kind: .modelMissing)
        }
        try RecordingPrerequisites.check(asr: snapshot.asr, llm: snapshot.llm,
                                         refinementEnabled: snapshot.profile.usesLLM,
                                         microphone: .systemDefault, insertionEnabled: false,
                                         environment: environment)
    }

    /// Transcribes and refines one capture with its captured setup. Throws for
    /// a speech failure; refinement never throws. Silence returns nothing to deliver.
    public static func process(samples: [Float], snapshot: MobileDictationSnapshot, factory: EngineFactory,
                               owner: UUID = UUID(), pace: RefinementPace? = nil,
                               refining: @MainActor (Task<RefineResult, any Error>) -> Void = { _ in },
                               stage: @MainActor (Phase) -> Void = { _ in }) async throws -> MobileDictationResult? {
        // Silent recordings contain no speech; recognizers hallucinate on them
        // (AD-143), so nothing reaches delivery or history.
        guard !AudioActivity.isSilent(samples) else { return nil }
        let seconds = seconds(samples)
        let asr = snapshot.asr
        let language = try SpeechLanguagePolicy.resolve(asr)
        try SpeechInputLimits.validate(sampleCount: samples.count, for: asr.kind)
        let hints = TranscriptionHints(language: language.language,
                                       vocabulary: DictionaryPostProcessor.vocabulary(snapshot.dictionary),
                                       chineseScript: asr.effectiveChineseScript,
                                       biasOnDeviceSpeech: snapshot.vocabularyBiasesOnDeviceSpeech)
        let transcript: Transcript
        do {
            transcript = try await factory.transcribe(samples, hints: hints, config: asr)
        } catch let error where !(error is CancellationError) {
            throw SpeechFailure(errorDescription: FailureText.speech(error, isLocal: asr.kind.isLocal), cause: error)
        }
        try Task.checkCancellation()
        guard !transcript.isEmpty else { return nil }

        var result = MobileDictationResult(transcript: transcript, refined: transcript.text, final: transcript.text,
                                           audioSeconds: seconds, profileName: snapshot.profile.name)
        if let skipped = refinementSkipReason(transcript, snapshot: snapshot) {
            log.notice("refinement skipped: \(skipped, privacy: .public)")
        } else {
            stage(.refining)
            await refine(&result, snapshot: snapshot, factory: factory, owner: owner, pace: pace, started: refining)
        }
        // Script normalisation, then the dictionary always has the last word.
        let normalised = ChineseScriptConverter.written(result.refined, in: asr.effectiveChineseScript,
                                                        keeping: DictionaryPostProcessor.vocabulary(snapshot.dictionary))
        result.final = DictionaryPostProcessor.apply(normalised, entries: snapshot.dictionary)
        return result
    }

    static func refinementSkipReason(_ transcript: Transcript, snapshot: MobileDictationSnapshot) -> String? {
        guard snapshot.profile.usesLLM else { return "profile without refinement" }
        let words = ApproximateWordCount.of(transcript.text)
        guard words >= snapshot.llm.minWordsForLLM else { return "short utterance (\(words) words)" }
        guard snapshot.llm.kind != .none else { return "LLM off" }
        return nil
    }

    /// Best effort: errors, timeouts and fidelity rejections keep the raw transcript.
    static func refine(_ result: inout MobileDictationResult, snapshot: MobileDictationSnapshot,
                       factory: EngineFactory, owner: UUID, pace: RefinementPace? = nil,
                       started onStart: @MainActor (Task<RefineResult, any Error>) -> Void = { _ in }) async {
        let transcript = result.transcript
        let llm = snapshot.llm
        let request = RefineRequest(
            transcript: transcript.text,
            profile: snapshot.profile,
            baseRules: snapshot.baseRules,
            context: .empty,
            family: AppFamily.classify(.empty),
            dictionary: snapshot.dictionary,
            chineseScript: snapshot.asr.effectiveChineseScript,
            speechLanguages: snapshot.asr.refinementLanguages(),
            languageNoteOverrides: snapshot.languageNotes)
        // The words arrive at once instead of after the whole limit (AD-470).
        if let pace, pace.isTooSlow(for: request, limit: llm.timeoutSeconds) {
            log.notice("refinement skipped: too long for \(Int(llm.timeoutSeconds)) s")
            result.refinementError = FailureText.reason(RefinerError.tooLong)
            return
        }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let work = Task {
                try await OperationDeadline.run(seconds: llm.timeoutSeconds) {
                    guard let refiner = await factory.refiner(for: llm) else { throw RefinerError.invalidResponse }
                    let prepared = try await refiner.prepare(request, backend: .unmanaged, owner: owner)
                    return try await prepared.refine(request)
                }
            }
            onStart(work)
            let refined = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            let checked = await CheckedRefinement.of(refined.text, for: request)
            if checked.restored > 0 { log.notice("refinement changed numbers: \(checked.restored, privacy: .public) put back engine=\(LogText.engine(refined.engine), privacy: .public)") }
            if let violation = checked.violation {
                log.notice("refinement rejected: \(String(describing: violation), privacy: .public) engine=\(LogText.engine(refined.engine), privacy: .public)")
                result.refinementError = violation.message
                result.refinementRejected = true
            } else {
                result.refined = checked.text
                result.llmEngine = refined.engine
                result.promptVersion = refined.promptVersion
            }
        } catch {
            // Withdrawn while it worked: say that, not that it was cancelled.
            result.refinementError = factory.refusal(to: OnlineService(llm))?.message ?? OwnServerConnection.explanation(error, for: llm) ?? FailureText.reason(error)
        }
        result.llmMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
    }
}
