import Foundation
import os

/// Resolves the configured engines at call time, so switching providers in
/// Settings takes effect on the next dictation. Local transcribers are cached
/// by engine id because loading them is expensive; at most one stays loaded.
public actor EngineFactory {
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "transcription-timing")
    /// Observable load states, for the UI.
    public let status: EngineStatus
    /// Unload engines that have not been used for this long. 0 disables.
    private(set) var idleUnloadMinutes = 30
    private var local: [String: any Transcriber] = [:]
    private var operationTail: Task<Void, Never>?
    /// Lease operations queued or running. Memory pressure never waits behind one.
    private var leaseOperations = 0
    /// Requests to online services, which run beside the lease until they have really ended (AD-423).
    private var onlineRequests: [UUID: Task<Transcript, any Error>] = [:]
    /// Cancels the display-only preview decode holding the lease, if any (AD-084).
    private var previewPreemption: (id: UUID, cancel: @Sendable () -> Void)?
    private var idleTask: Task<Void, Never>?
    private let modelLoadTimeout: TimeInterval
    private var retiringLoads: [String: Task<Void, Never>] = [:]
    /// Requests for a model whose stopped load has not returned yet.
    private var retirementWaiters: [String: Int] = [:]
    /// Ends each request that loads a model ahead of the speech, and each that waits for a stopped load (AD-480).
    private var loadCancellations: [UUID: @Sendable () -> Void] = [:]
    /// Glyvox was reset or quits: nothing loads any more.
    private var isStopped = false
    private let transcriberBuilder: (@Sendable (ASRConfig) -> any Transcriber)?
    private let refinerBuilder: (@Sendable (LLMConfig) -> (any Refiner)?)?
    private let credentialReader: @Sendable (String) throws -> String?
    /// Finishes deleting what cloud speech providers were sent (AD-324).
    let cloudCopies: CloudCopies?
    /// Whether the person agreed that a service receives speech or text (AD-367).
    let agreed: @Sendable (OnlineService) -> Bool
    /// Whether a server's `OnlineService.addressProblem` stops it (AD-367).
    let checksServerAddress: Bool
    private let streamingConnector: StreamingConnector
    private let now: @Sendable () -> Date
    /// Ends the wait for a model load. Tests move their own clock.
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    /// Active dictation sessions keep their speech engine resident. Each pin
    /// has a hard deadline so a leaked session cannot hold a model forever.
    private var sessionPins: [UUID: (engineID: String, expiresAt: Date)] = [:]
    /// Processing after the recording cap: final ASR, refinement and delivery.
    public static let sessionPinProcessingSeconds: TimeInterval = 300

    public init(status: EngineStatus,
                modelLoadTimeout: TimeInterval = 120,
                credentialReader: @escaping @Sendable (String) throws -> String? = { try Keychain.read($0) },
                cloudCopies: CloudCopies? = nil,
                agreed: @escaping @Sendable (OnlineService) -> Bool = { _ in true }, checksServerAddress: Bool = false,
                transcriberBuilder: (@Sendable (ASRConfig) -> any Transcriber)? = nil,
                refinerBuilder: (@Sendable (LLMConfig) -> (any Refiner)?)? = nil,
                streamingConnector: @escaping StreamingConnector = CloudLiveTranscript.urlSessionConnector,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = OperationDeadline.sleep) {
        self.sleep = sleep
        self.streamingConnector = streamingConnector
        self.transcriberBuilder = transcriberBuilder
        self.refinerBuilder = refinerBuilder
        self.status = status
        self.modelLoadTimeout = modelLoadTimeout
        self.credentialReader = credentialReader
        self.cloudCopies = cloudCopies
        self.agreed = agreed
        self.checksServerAddress = checksServerAddress
        self.now = now
        Task { await self.startIdleWatch() }
    }

    /// Keeps `engineID` out of idle unloading while a dictation records and
    /// processes. The pin lasts at most the model-load bound, the recording
    /// limit and the processing allowance; explicit unloads (model switch,
    /// reset, quit) still apply. Readiness is checked again at transcription.
    public func pinForSession(_ engineID: String, recordingSeconds: TimeInterval) -> UUID {
        let token = UUID()
        let lifetime = modelLoadTimeout + max(0, recordingSeconds) + Self.sessionPinProcessingSeconds
        sessionPins[token] = (engineID, now().addingTimeInterval(lifetime))
        return token
    }

    /// Ends a session pin. The idle countdown restarts from the session's end.
    public func releaseSessionPin(_ token: UUID) async {
        guard let pin = sessionPins.removeValue(forKey: token) else { return }
        if let engine = local[pin.engineID] { await markUsed(engine.id) }
    }

    private func activePinnedEngineIDs() -> Set<String> {
        let date = now()
        sessionPins = sessionPins.filter { $0.value.expiresAt > date }
        return Set(sessionPins.values.map(\.engineID))
    }

    /// The last check before anything leaves this device, whichever way the request came.
    nonisolated func refusal(to service: OnlineService?) -> RecordingPrerequisiteError? {
        guard let service else { return nil }
        if checksServerAddress, service.addressProblem != nil { return EngineSetupIssue.serverAddress(service).error }
        if agreed(service) { return nil }
        return EngineSetupIssue.consentMissing(service).error
    }

    public func transcriber(for config: ASRConfig) -> any Transcriber {
        let id = config.engineID
        if let refusal = refusal(to: OnlineService(config)) { return CredentialFailureEngine(id: id, error: refusal) }
        if let cached = local[id] { return cached }
        if let transcriberBuilder {
            let engine = transcriberBuilder(config)
            if config.kind.isLocal { local[id] = engine }
            return engine
        }
        if config.needsModel { return CredentialFailureEngine(id: id, error: TranscriberError.modelNotChosen) }
        let key: String?
        do { key = config.kind.isLocal ? nil : try credentialReader(config.keyRef) }
        catch { return CredentialFailureEngine(id: id, error: error) }
        let engine: any Transcriber
        switch config.kind {
        case .fluidAudio: engine = FluidAudioTranscriber(modelID: config.model)
        case .transcribeCpp: engine = GGUFTranscriber(modelID: config.model)
        case .whisperKit: engine = WhisperKitTranscriber(variant: config.whisperModel)
        case .qwen3: engine = Qwen3ASRTranscriber(modelId: config.qwen3Model)
        case .cohere: engine = CohereTranscriber(modelId: config.cohereModel)
        #if os(macOS)
        case .orukeet: engine = SherpaTranscriber(model: .orukeet)
        case .haasJa: engine = SherpaTranscriber(model: .haasJa)
        case .fireRed: engine = SherpaTranscriber(model: .fireRed)
        case .senseVoice: engine = SherpaTranscriber(model: .senseVoice)
        case .senseVoiceMultilingual: engine = SherpaTranscriber(model: .senseVoiceMultilingual)
        case .parakeet: engine = SherpaTranscriber(model: .parakeet)
        #else
        case .orukeet, .haasJa, .fireRed, .senseVoice, .senseVoiceMultilingual, .parakeet:
            // sherpa-onnx has no iOS slice in Vendor/; GGUF and Core ML serve iPhone.
            return CredentialFailureEngine(id: id, error: PlatformUnavailableError())
        #endif
        case .apple: engine = AppleSpeechTranscriber(locale: config.effectiveAppleLocale)
        case .openAI:
            return OpenAITranscriber(model: config.speechModelID, apiKey: key)
        case .openRouter:
            return OpenRouterTranscriber(model: config.model, apiKey: key)
        case .groq:
            let url = URL(string: config.kind.preset?.baseURL ?? LLMProviderKind.groq.defaultBaseURL)!
            return OpenAICompatibleTranscriber(baseURL: url, model: config.speechModelID,
                                               apiKey: key, id: config.engineID, requiresKey: true)
        case .elevenLabs:
            return ElevenLabsTranscriber(modelId: config.speechModelID, apiKey: key, id: config.engineID)
        case .deepgram:
            return DeepgramTranscriber(model: config.speechModelID, apiKey: key)
        case .soniox:
            return SonioxTranscriber(model: config.speechModelID, apiKey: key, copies: cloudCopies)
        case .assemblyAI:
            return AssemblyAITranscriber(model: config.speechModelID, apiKey: key, copies: cloudCopies)
        case .cartesia:
            return CartesiaTranscriber(model: config.speechModelID, apiKey: key)
        case .speechmatics:
            return SpeechmaticsTranscriber(model: config.speechModelID, apiKey: key, copies: cloudCopies)
        case .xAI:
            return XAITranscriber(model: config.speechModelID, apiKey: key)
        case .mistral:
            return MistralTranscriber(model: config.speechModelID, apiKey: key)
        case .gemini:
            return GeminiTranscriber(model: config.speechModelID, apiKey: key, copies: cloudCopies)
        case .openAICompatible:
            let url = URL(string: config.baseURL) ?? URL(string: "https://api.openai.com/v1")!
            return OpenAICompatibleTranscriber(baseURL: url, model: config.model, apiKey: key)
        }
        local[id] = engine
        return engine
    }

    public func mediaCredential(for reference: String) throws -> String? { try credentialReader(reference) }

    public func transcribeMediaWindow(_ samples: [Float], offset: Double, config: ASRConfig) async throws -> MediaWindow {
        let language = try SpeechLanguagePolicy.resolve(config).language
        guard config.kind.isLocal else { throw MediaError.unsupportedModel }
        // Exact digital silence contains no speech; do not let generative models invent a segment.
        // Quiet nonzero audio still reaches the recognizer.
        guard samples.contains(where: { $0 != 0 }) else { return [] }
        try await waitForRetirement(of: config.engineID)
        return try await serialize {
            let engine = try await self.prepareExclusive(config, for: .media)
            try Task.checkCancellation()
            await self.markUsed(engine.id)
            let window: MediaWindow
            if let whisper = engine as? WhisperKitTranscriber {
                window = try await whisper.transcribeWords(samples: samples, language: language, offset: offset)
            } else {
                var hints = TranscriptionHints(language: language, chineseScript: config.effectiveChineseScript)
                hints.marksGaps = true
                let result = try await engine.transcribe(samples: samples, hints: hints)
                // Measured audio-segment bounds, never invented times for individual words.
                // The engine already cut invented repeats (AD-271) and marked what it could not
                // finish (AD-263).
                let whole = Transcript.Cue(text: result.text, start: 0, end: Double(samples.count) / 16_000)
                let runs = result.gaps.isEmpty ? [whole] : result.runs
                window = MediaWindow(words: runs.compactMap { run in
                    guard !run.text.allSatisfy(\.isWhitespace) else { return nil }
                    return .init(start: offset + run.start, end: offset + run.end,
                                 text: run.text.trimmingCharacters(in: .whitespacesAndNewlines), timing: .segment)
                }, gaps: result.gaps.map { $0.shifted(by: offset) })
            }
            try Task.checkCancellation()
            await self.markUsed(engine.id)
            return window
        }
    }

    /// Refiners are cheap value types built per call, so a key or model change
    /// in Settings takes effect on the next dictation.
    public func refiner(for config: LLMConfig) async -> (any Refiner)? {
        guard config.kind != .none else { return nil }
        if let refusal = refusal(to: OnlineService(config)) { return CredentialFailureEngine(id: "not-agreed", error: refusal) }
        if let refinerBuilder { return refinerBuilder(config) }
        if config.kind == .appleIntelligence { return AppleIntelligenceRefiner(timeout: config.timeoutSeconds) }
        if config.needsModel { return CredentialFailureEngine(id: "no-model", error: RefinerError.modelNotChosen) }
        if let tool = config.kind.cliTool {
            #if os(macOS)
            guard let executable = config.cliExecutable else { return nil }
            let chosen = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
            // Codex always gets its default by name: the catalogue that keeps its own tools and
            // instructions out describes one named model (AD-227). Dictation asks when recording
            // starts. The lookup ends just inside refinement's own deadline, so its reason is the one shown.
            let needsName = tool == .codex && chosen.isEmpty
            var models: [CLIModelInfo] = []
            do {
                models = try await CLIModelCatalog.shared.models(tool: tool, executable: executable, needsDefault: needsName,
                                                                 timeout: needsName ? max(config.timeoutSeconds, 60) - 5 : 3)
            } catch RefinerError.offline {
                return CredentialFailureEngine(id: "offline", error: RefinerError.offline)
            } catch {}
            let info = CLIModelInfo.selected(chosen, in: models)
            guard let model = needsName ? info?.id : chosen else {
                return CredentialFailureEngine(id: "codex-default-unknown", error: RefinerError.codexDefaultUnknown)
            }
            let capabilities = await CLIFlagSupport.shared.capabilities(tool: tool, executable: executable)
            return CLIRefiner(tool: tool, executable: executable, model: model, effort: config.thinkingEffort,
                              timeout: max(config.timeoutSeconds, 60), supportedEfforts: info?.dictationEfforts,
                              fastMode: config.fastMode && info?.supportsFastMode == true, capabilities: capabilities)
            #else
            _ = tool
            return nil
            #endif
        }
        guard let url = config.endpoint else { return nil }
        let key: String?
        do { key = try credentialReader(config.keyRef) }
        catch { return CredentialFailureEngine(id: "credential-unavailable", error: error) }
        switch config.kind.wire {
        case .openAIChat:
            return OpenAICompatibleRefiner(
                baseURL: url,
                model: config.model,
                apiKey: key,
                temperature: config.temperature,
                timeout: config.timeoutSeconds,
                effort: config.thinkingEffort,
                provider: config.kind,
                openRouterRouting: config.openRouterRouting,
                fastMode: config.fastMode
            )
        case .anthropicMessages:
            return AnthropicRefiner(
                baseURL: url,
                model: config.model,
                apiKey: key,
                effort: config.thinkingEffort,
                timeout: config.timeoutSeconds,
                fastMode: config.fastMode
            )
        case .appleIntelligence, .cli:
            return nil  // handled above, where the executable is resolved
        case .geminiGenerateContent:
            return GeminiRefiner(
                baseURL: url,
                model: config.model,
                apiKey: key,
                temperature: config.temperature,
                timeout: config.timeoutSeconds,
                effort: config.thinkingEffort,
                fastMode: config.fastMode
            )
        }
    }

    /// Loads the engine for `config`, reports progress on `status`, and
    /// unloads every other cached engine so only one model sits in memory.
    /// Only with `installsLanguage` may Apple Speech download its language on a Mac: when a person
    /// chose or loads the model, and before a dictation opens the microphone.
    public func prepare(_ config: ASRConfig, installsLanguage: Bool = false) async throws {
        if try await waitForRetirement(of: config.engineID) {
            // A dictation with another model began meanwhile. Loading this one would take that
            // model out of memory; this one loads when it is needed.
            let pinned = activePinnedEngineIDs()
            guard pinned.isEmpty || pinned.contains(config.engineID) else { throw CancellationError() }
        }
        _ = try await serialize(isLoad: true) { try await self.prepareExclusive(config, for: installsLanguage ? .installing : .loading) }
    }

    /// A load that was cancelled or took too long can still run in native code. The same model
    /// waits for it here, outside the lease, so other models stay selectable, and then loads
    /// afresh: choosing A, B and A again must not end in a failure (AD-323).
    @discardableResult
    private func waitForRetirement(of id: String) async throws -> Bool {
        guard !isStopped else { throw CancellationError() }
        guard retiringLoads[id] != nil else { return false }
        retirementWaiters[id, default: 0] += 1
        let wait = Task {
            try await OperationDeadline.run(seconds: modelLoadTimeout, sleep: sleep) {
                while let retiring = await self.retiringLoads[id] { await retiring.value }
            }
        }
        let token = UUID()
        loadCancellations[token] = { wait.cancel() }
        // Only while it still stops: `finishRetiringLoad` ends both in one step, so a request that
        // wakes late never covers the state of the next load.
        await MainActor.run { if status.isRetiring(id) { status.set(id, .loading) } }
        var failure: (any Error)?
        do {
            try await withTaskCancellationHandler { try await wait.value } onCancel: { wait.cancel() }
        } catch {
            failure = Task.isCancelled || error is CancellationError ? CancellationError() : TranscriberError.modelLoadStillStopping
        }
        loadCancellations[token] = nil
        let left = (retirementWaiters[id] ?? 1) - 1
        retirementWaiters[id] = left > 0 ? left : nil
        guard let failure else { return true }
        if left <= 0 {
            let state: EngineLoadState = failure is CancellationError ? .notLoaded : .failed(failure.localizedDescription)
            await MainActor.run { if status.isRetiring(id) { status.set(id, state) } }
        }
        throw failure
    }

    /// Loading, inference and unloading share a lease. Actor isolation alone is
    /// insufficient because each await allows another actor call to enter.
    /// A request to an online service stays outside it (AD-423, `usesLease`).
    /// `installsLanguage` is for a retry: speech that was just recorded never waits for a download.
    /// `checksOutput` is off for one window of a recording: the guards judge the whole text (AD-421).
    public func transcribe(_ samples: [Float], hints: TranscriptionHints, config: ASRConfig, installsLanguage: Bool = false,
                           checksOutput: Bool = true,
                           onPreparing: (@Sendable () async -> Void)? = nil) async throws -> Transcript {
        let started = ProcessInfo.processInfo.systemUptime
        let language = try SpeechLanguagePolicy.resolve(config)
        var resolvedHints = hints
        resolvedHints.language = language.language
        let effectiveHints = resolvedHints
        try await waitForRetirement(of: config.engineID)
        let request: @Sendable () async throws -> Transcript = {
            let engine = try await self.prepareExclusive(config, for: installsLanguage ? .installing : .transcribing, onPreparing: onPreparing)
            let prepared = ProcessInfo.processInfo.systemUptime
            try Task.checkCancellation()
            await self.markUsed(engine.id)
            // AD-082: empty, wrong-language and looping local output is checked inside the same lease.
            var result = checksOutput
                ? try await LocalASROutputGuard.transcribe(engine: engine, samples: samples, hints: effectiveHints, config: config)
                : try await engine.transcribe(samples: samples, hints: effectiveHints)
            try Task.checkCancellation()
            await self.markUsed(engine.id)
            let finished = ProcessInfo.processInfo.systemUptime
            result.latencyMs = Int((finished - started) * 1000)
            Self.log.notice("engine=\(LogText.engine(engine.id), privacy: .public) totalMs=\(result.latencyMs) preparationMs=\(Int((prepared - started) * 1000)) decodeMs=\(Int((finished - prepared) * 1000)) audioSeconds=\(Double(samples.count) / 16_000)")
            return result
        }
        guard !Self.usesLease(config) else { return try await serialize(request) }
        let id = UUID(), task = Task { try await request() }
        onlineRequests[id] = task
        defer { onlineRequests[id] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Stops the requests to online services and waits until they have let go of the copies they made
    /// there: whoever cancelled one has not waited for that. The caller limits the wait.
    public func endOnlineRequests() async {
        let requests = Array(onlineRequests.values)
        for request in requests { request.cancel() }
        for request in requests { _ = await request.result }
    }

    /// An online service takes no memory or computing here. On a Mac its request therefore neither waits
    /// for the models nor takes them out of memory, and they do not wait for its answer (AD-423). A model
    /// left behind goes when it is idle, under memory pressure or when the chosen model changes. iPhone
    /// does not do the last two, so there an online request still frees the memory. A custom server on
    /// this Mac needs the same memory as the models, so it keeps taking turns with them. The lease never
    /// tells whether an online request is running: `DictationPipeline.isBusy` and its task do.
    private static func usesLease(_ config: ASRConfig) -> Bool {
        #if os(macOS)
        config.runsOnThisMac
        #else
        true
        #endif
    }

    /// Display-only live text from the recording's loaded local model (AD-084).
    /// Never loads, downloads or queues: nil when the engine is not loaded or any
    /// lease operation (load, final inference, media, unload) is queued or running.
    /// Every other lease operation cancels it, so final inference waits at most for
    /// one bounded native window decode that ignores cancellation.
    public func transcribePreview(_ samples: [Float], hints: TranscriptionHints, config: ASRConfig) async throws -> String? {
        guard ModelSpeechPreview.supports(config), !samples.isEmpty else { return nil }
        // No await separates these checks from entering the lease.
        guard leaseOperations == 0, retiringLoads[config.engineID] == nil,
              let engine = local[config.engineID] else { return nil }
        return try await serialize(preview: true) { () async throws -> String? in
            guard await engine.isReady() else { return nil }
            #if os(macOS)
            if let sherpa = engine as? SherpaTranscriber, !(await sherpa.isWarm(for: hints)) { return nil }
            #endif
            try Task.checkCancellation()
            let result = try await engine.transcribe(samples: samples, hints: hints)
            try Task.checkCancellation()
            await self.markUsed(engine.id)
            return ModelSpeechPreview.display(result.text, hints: hints)
        }
    }

    /// AD-123: cloud live text for a recording, streamed to the provider's
    /// real-time API. The key is read once here, never interactively; without
    /// one, or when the read fails, live text reports why and stays off.
    public nonisolated func cloudLiveTranscript(_ request: ModelPreviewRequest,
                                                onText: @escaping @Sendable (String) -> Void,
                                                onIssue: @escaping @Sendable (String) -> Void) -> any SpeechPreviewSession {
        guard let provider = CloudStreaming.provider(for: request.asr, hints: request.hints) else {
            return UnavailableLiveSession(issue: ModelSpeechPreview.unavailableReason(for: request.asr, installed: false) ?? "", onIssue: onIssue)
        }
        if let refusal = refusal(to: OnlineService(request.asr)) { return UnavailableLiveSession(issue: refusal.message, onIssue: onIssue) }
        let key = (try? credentialReader(request.asr.keyRef)) ?? nil
        guard let key, !key.isEmpty else {
            return UnavailableLiveSession(issue: String(localized: "Live text needs the \(request.asr.kind.preset?.name ?? request.asr.kind.rawValue) API key. Add it in Models.", bundle: .module), onIssue: onIssue)
        }
        return CloudLiveTranscriptSession(provider: provider, apiKey: key, connector: streamingConnector,
                                          onText: onText, onIssue: onIssue)
    }

    /// AD-123: one committed live-text window decoded the way final transcription
    /// decodes it (resolved language), but with preview's priority and without the
    /// output guards, which judge the whole text (AD-421). Nil when the engine is
    /// not loaded or any lease operation is queued or running, and cancelled by
    /// every other lease operation.
    public func transcribeLiveSegment(_ samples: [Float], hints: TranscriptionHints, config: ASRConfig) async throws -> Transcript? {
        guard ModelSpeechPreview.supports(config), !samples.isEmpty else { return nil }
        var resolvedHints = hints
        resolvedHints.language = try SpeechLanguagePolicy.resolve(config).language
        let effectiveHints = resolvedHints
        guard leaseOperations == 0, retiringLoads[config.engineID] == nil,
              let engine = local[config.engineID] else { return nil }
        return try await serialize(preview: true) { () async throws -> Transcript? in
            guard await engine.isReady() else { return nil }
            #if os(macOS)
            if let sherpa = engine as? SherpaTranscriber, !(await sherpa.isWarm(for: effectiveHints)) { return nil }
            #endif
            try Task.checkCancellation()
            let result = try await engine.transcribe(samples: samples, hints: effectiveHints)
            try Task.checkCancellation()
            await self.markUsed(engine.id)
            return result
        }
    }

    private func serialize<Value: Sendable>(preview: Bool = false, isLoad: Bool = false,
                                            _ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        // Final inference, loading and unloading always take precedence over preview.
        if !preview, let preemption = previewPreemption {
            previewPreemption = nil
            preemption.cancel()
        }
        let previous = operationTail
        leaseOperations += 1
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await operation()
        }
        let id = UUID()
        if preview { previewPreemption = (id, { task.cancel() }) }
        if isLoad { loadCancellations[id] = { task.cancel() } }
        defer {
            if preview, previewPreemption?.id == id { previewPreemption = nil }
            loadCancellations[id] = nil
        }
        operationTail = Task {
            _ = try? await task.value
            self.leaveLease()
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func leaveLease() { leaseOperations -= 1 }

    /// Requests in the lease, and those that wait for a stopped load. Until a load reaches its
    /// model, nothing else shows that it is on its way (AD-348). Internal for tests.
    var pendingRequests: (inLease: Int, waiting: Int) { (leaseOperations, retirementWaiters.values.reduce(0, +)) }

    /// What an engine is needed for. `loading` is ahead of the speech, so nobody should wait long.
    /// `installing` may download the language of Apple Speech. On a Mac `media` never does, since its
    /// setup asks first. iPhone has no such setup and installs it for `media` too (AD-419).
    private enum Need { case installing, loading, transcribing, media }

    private func prepareExclusive(_ config: ASRConfig, for need: Need, onPreparing: (@Sendable () async -> Void)? = nil) async throws -> any Transcriber {
        try Task.checkCancellation()
        // Queued before `stop`, or done waiting for a stopped load at the same moment.
        guard !isStopped else { throw CancellationError() }
        // An online service loads nothing. Several requests to one may run at once, so none of them may
        // leave a stopped load behind that another would have to wait for or fail on (AD-423).
        guard Self.usesLease(config) else {
            let service = transcriber(for: config), date = now()
            await MainActor.run { status.set(service.id, .ready, at: date) }
            return service
        }
        guard retiringLoads[config.engineID] == nil else {
            let error = TranscriberError.modelLoadStillStopping
            await MainActor.run { if status.isRetiring(config.engineID) { status.set(config.engineID, .failed(error.localizedDescription)) } }
            throw error
        }
        let engine = transcriber(for: config)
        await unloadAllExclusive(except: engine.id)
        try Task.checkCancellation()
        if await need == .loading ? engine.isReadyToRecord() : engine.isReady() {
            let date = now()
            await MainActor.run { status.set(engine.id, .ready, at: date) }
            return engine
        }
        if config.kind == .apple, need != .installing, !AppleSpeechTranscriber.installsWhenNeeded {
            let error = TranscriberError.modelNotDownloaded
            await MainActor.run { status.set(engine.id, .failed(error.localizedDescription)) }
            throw error
        }
        await onPreparing?()
        try Task.checkCancellation()
        await MainActor.run { status.startLoading(engine.id) }
        let preparation = Task {
            if need == .media, let whisper = engine as? WhisperKitTranscriber {
                try await whisper.prepareForMedia()
            } else {
                try await engine.prepare()
            }
        }
        do {
            try await OperationDeadline.run(seconds: modelLoadTimeout, sleep: sleep) {
                try await withTaskCancellationHandler {
                    try await preparation.value
                } onCancel: { preparation.cancel() }
            }
            try Task.checkCancellation()
            let date = now()
            await MainActor.run { status.set(engine.id, .ready, at: date) }
            return engine
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            let failure: Error
            if cancelled { failure = CancellationError() }
            else if case RefinerError.timeout = error { failure = TranscriberError.modelLoadTimedOut }
            else { failure = error }
            preparation.cancel()
            // A native compiler may ignore cancellation. Retire this instance
            // outside the lease so another model can load, but do not unload it
            // or allow its files to be deleted until preparation really returns.
            local[engine.id] = nil
            let load = UUID()
            await MainActor.run {
                status.startRetiring(engine.id, load)
                status.set(engine.id, cancelled ? .notLoaded : .failed(FailureText.speech(failure, isLocal: config.kind.isLocal)))
            }
            retiringLoads[engine.id] = Task { [weak self] in
                _ = await preparation.result
                await engine.unload()
                await self?.finishRetiringLoad(engine.id, load)
            }
            throw failure
        }
    }

    private func finishRetiringLoad(_ engineID: String, _ load: UUID) async {
        retiringLoads[engineID] = nil
        await MainActor.run { status.endRetiring(engineID, load) }
    }

    public func markUsed(_ engineID: String) async {
        let date = now()
        await MainActor.run { status.touch(engineID, at: date) }
    }

    public func unloadAll(except keep: String? = nil) async {
        _ = try? await serialize { await self.unloadAllExclusive(except: keep) }
        // Reset and quit (`stop`) still wait for owned native work. This wait must stay
        // outside the lease, so it cannot block an unrelated model selection.
        let pending = Array(retiringLoads.values)
        for task in pending { await task.value }
    }

    /// Unloads everything for good: before Reset deletes the models, and when Glyvox quits. A request
    /// that waited for a stopped load went on once that had ended, and loaded its model while the files
    /// were deleted (AD-480). So whoever only loads or waits ends here, and nothing loads again. A
    /// transcription that already runs may finish its words. `unloadAll` frees memory for a person or
    /// the queue, who can load again, so it never ends a request.
    public func stop() async {
        isStopped = true
        for cancel in loadCancellations.values { cancel() }
        await unloadAll()
    }

    /// Frees one model, before its files are deleted.
    public func unload(_ engineID: String) async {
        _ = try? await serialize { if let engine = await self.local[engineID] { await self.unload(engine) } }
    }

    /// Runs `exchange`, which replaces the files of a model, while nothing reads them. The model
    /// leaves memory first, so its next load reads the new ones. False, with nothing done, while a
    /// dictation holds the model or a stopped load still reads it (AD-402).
    public func exchangeFiles(of engineID: String, _ exchange: @escaping @Sendable () throws -> Void) async throws -> Bool {
        try await serialize { try await self.exchangeFilesExclusive(of: engineID, exchange) }
    }

    private func exchangeFilesExclusive(of engineID: String, _ exchange: @Sendable () throws -> Void) async throws -> Bool {
        guard retiringLoads[engineID] == nil, !activePinnedEngineIDs().contains(engineID) else { return false }
        if let engine = local[engineID] { await unload(engine) }
        try exchange()
        return true
    }

    private func unloadAllExclusive(except keep: String? = nil) async {
        for engine in local.values where engine.id != keep {
            await unload(engine)
        }
    }

    private func unload(_ engine: any Transcriber) async {
        guard engine.holdsModel else {
            // Even asking whether it is ready could hold up another model while the system is silent (AD-407).
            return await MainActor.run { if status.state(for: engine.id) == .ready { status.set(engine.id, .notLoaded) } }
        }
        guard await engine.isReady() else { return }
        await engine.unload()
        await MainActor.run { status.set(engine.id, .notLoaded) }
    }

    public func setIdleUnloadMinutes(_ minutes: Int) {
        idleUnloadMinutes = minutes
    }

    private func startIdleWatch() {
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                await self.unloadIdle()
            }
        }
    }

    /// One idle pass; the watch calls it every 30 seconds. Internal for tests.
    func unloadIdle() async {
        // A pass during any work would only cancel the live text being decoded (AD-323). A model
        // in use is not idle, and another pass follows in 30 seconds.
        guard idleUnloadMinutes > 0, leaseOperations == 0 else { return }
        _ = try? await serialize { await self.unloadIdleExclusive() }
    }

    fileprivate func unloadForMemoryPressureExclusive(minimumIdleSeconds: TimeInterval) async -> MemoryPressureUnload {
        var result = MemoryPressureUnload()
        let cutoff = now().addingTimeInterval(-max(0, minimumIdleSeconds))
        let pinned = activePinnedEngineIDs()
        let (lastUsed, pendingLoads) = await MainActor.run { [local] in
            (status.lastUsedAt, Set(local.values.map(\.id).filter { status.hasPendingLoad(for: $0) }))
        }
        for (key, engine) in local.sorted(by: { $0.key < $1.key }) {
            guard engine.holdsModel, retiringLoads[engine.id] == nil, !pendingLoads.contains(engine.id),
                  await engine.isReady() else { continue }
            if pinned.contains(key) || pinned.contains(engine.id) {
                result.keptPinned.append(engine.id)
            } else if let used = lastUsed[engine.id], used > cutoff {
                result.keptRecent.append(engine.id)
            } else {
                await unload(engine)
                result.unloaded.append(engine.id)
            }
        }
        return result
    }

    private func unloadIdleExclusive() async {
        guard idleUnloadMinutes > 0 else { return }
        let cutoff = now().addingTimeInterval(-Double(idleUnloadMinutes) * 60)
        let pinned = activePinnedEngineIDs()
        let stale = await MainActor.run { status.lastUsedAt.filter { $0.value < cutoff }.map(\.key) }
        // Pins name the config's engine ID, which is also the cache key.
        for (key, engine) in local where stale.contains(engine.id) && !pinned.contains(key) && !pinned.contains(engine.id) {
            await unload(engine)
        }
    }
}

extension EngineFactory {
    /// Frees resident local speech models under system memory pressure.
    /// Never waits behind the lease: an active load or inference (or one queued
    /// for it) skips the pass, so loads finish and inference keeps its model.
    /// Pinned engines, retiring loads and engines used within
    /// `minimumIdleSeconds` stay. Logs engine IDs and durations only.
    public func unloadForMemoryPressure(minimumIdleSeconds: TimeInterval) async -> MemoryPressureUnload {
        let started = ProcessInfo.processInfo.systemUptime
        guard leaseOperations == 0 else {
            Self.pressureLog.notice("memoryPressure skipped=busy")
            return MemoryPressureUnload(skippedBusy: true)
        }
        // No await separates the check above from entering the lease, so this
        // pass is first in line and nothing can start a load before it runs.
        let result = (try? await serialize { await self.unloadForMemoryPressureExclusive(minimumIdleSeconds: minimumIdleSeconds) })
            ?? MemoryPressureUnload(skippedBusy: true)
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        Self.pressureLog.notice("memoryPressure unloaded=\(result.unloaded.joined(separator: ","), privacy: .public) keptPinned=\(result.keptPinned.joined(separator: ","), privacy: .public) keptRecent=\(result.keptRecent.joined(separator: ","), privacy: .public) skippedBusy=\(result.skippedBusy, privacy: .public) durationMs=\(elapsed)")
        return result
    }

    private static let pressureLog = Logger(subsystem: AppIdentity.logSubsystem, category: "models")
}

/// Preserves the engine contracts and the pipeline's raw-text fallback while
/// reporting denied Keychain access without unauthenticated provider requests.
/// A speech engine this platform cannot run, such as sherpa-onnx on iOS.
public struct PlatformUnavailableError: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? {
        String(localized: "This speech model is not available on this device. Choose another model in Models.", bundle: .module)
    }
}

struct CredentialFailureEngine: Transcriber, Refiner {
    let id: String
    let error: Error
    func prepare() async throws { throw error }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { throw error }
    func refine(_ request: RefineRequest) async throws -> RefineResult { throw error }
}
