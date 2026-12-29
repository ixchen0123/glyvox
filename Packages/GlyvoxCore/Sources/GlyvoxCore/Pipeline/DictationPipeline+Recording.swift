#if os(macOS)
// The macOS dictation pipeline (cursor insertion, shortcuts, HUD); iOS uses MobileDictation.

import Foundation
import Synchronization

/// Startup, capture and cancellation. Recording prerequisites are checked
/// before the microphone opens; every callback belongs to its session token.
extension DictationPipeline {
    // MARK: - Control

    public func toggle(_ request: RecordingRequest = RecordingRequest()) {
        if recordingRequest != nil && !isRecording { cancelStart() }
        else if isRecording { stopAndProcess() } else { startRecording(request, isHeld: false) }
    }

    /// Every way of starting a dictation comes through here: the shortcuts, the menu, setup and commands.
    /// `isHeld` tells a shortcut that `stopAndProcess` follows from one press in Toggle.
    public func startRecording(_ request: RecordingRequest = RecordingRequest(), isHeld: Bool = true) {
        // Behind the lock screen or another user nobody means to dictate or could read why not (AD-339).
        guard !hasPersonLeft() else {
            Self.log.notice("Dictation not started: the Mac is locked, asleep or shows another user")
            return
        }
        // Recording and startup are already visible in the HUD.
        guard !state.isBusy, recordingRequest == nil else {
            ignorePress(isHeld: isHeld)
            return
        }
        // Whatever this press leads to replaces the explanation of an earlier one.
        forgetIgnoredPress()
        ignoredPress = nil
        messageSubject = UUID()
        if let reason = exclusiveWorkReason {
            // Never drop a shortcut press silently while nothing else is shown.
            fail(reason)
            return
        }
        guard canKeepAnotherRecording else {
            // Never drop kept audio to make room; ask for a retry or discard instead.
            fail(String(localized: "Several recordings are waiting for retry. Open Glyvox to retry or discard one before recording again.", bundle: .module), openRecovery: true)
            return
        }
        let token = UUID()
        recordingRequestID = token
        generation = token
        activeRequest = request
        recordingBadge = nil
        noteAcceptedPress()
        // Shortcut acceptance (after any Trigger Delay) or an automation start.
        captureLatency = CaptureLatency(token: token, acceptedAt: clock.uptime())
        recordingRequest = Task {
            await beginRecording(token: token)
            // Every early return or cancellation before the recording state ends
            // the pin and any capture that had already started.
            if !(isCurrent(token) && isRecording) {
                if startingCapture == token, generation == token { abandonStartingCapture() }
                releaseSpeechSessionPin(for: token)
            }
            if recordingRequestID == token { recordingRequest = nil; settleIgnoredPress(); sayUnsaidNotices() }
            continuedModelLoads[token] = nil
        }
    }

    /// App Intents use the same startup task and only report success once capture begins.
    public func startFromAutomation(_ request: RecordingRequest = RecordingRequest()) async throws {
        // One whose release grace still runs ends by itself, so what is said next would be lost (AD-360).
        if isRecording, !stopping { return }
        guard !hasPersonLeft() else {
            throw RecordingPrerequisiteError(String(localized: "Dictation can’t start while your Mac is locked, asleep or showing another user. Unlock it, then try again.", bundle: .module), kind: .away)
        }
        guard !isBusy else {
            throw RecordingPrerequisiteError(exclusiveWorkReason
                ?? String(localized: "Glyvox is already starting or processing a recording.", bundle: .module))
        }
        guard canKeepAnotherRecording else { throw RecordingPrerequisiteError(String(localized: "Several recordings are waiting for retry. Open Glyvox to retry or discard one before recording again.", bundle: .module)) }
        try Task.checkCancellation()
        startRecording(request)
        let token = recordingRequestID
        guard let starting = recordingRequest else {
            throw RecordingPrerequisiteError(lastIssue ?? String(localized: "Recording could not start.", bundle: .module))
        }
        do {
            try await OperationDeadline.run(seconds: 15, sleep: automationStartSleep) { await starting.value }
            try Task.checkCancellation()
        } catch {
            // Loading a large model the first time takes longer. It goes on, so the next start
            // finds it ready, but this one never opens the microphone (AD-360).
            if case RefinerError.timeout = error, loadingModelFor == token, generation == token {
                continuedModelLoads[token] = starting
                recordingRequest = nil
                cancel()
                throw RecordingPrerequisiteError(String(localized: "The speech model is still loading. Try again in a moment.", bundle: .module), kind: .loading)
            }
            if recordingRequestID == token, generation == token { cancel() }
            if case RefinerError.timeout = error {
                throw RecordingPrerequisiteError(String(localized: "Recording startup timed out. Open Glyvox to check the selected model and permissions.", bundle: .module))
            }
            throw error
        }
        // The person left while it started. Speech heard until then is still processed.
        if sessionLeft == token { throw RecordingPrerequisiteError(Self.leftNotice, kind: .away) }
        guard generation == token else { throw CancellationError() }
        guard isRecording else { throw RecordingPrerequisiteError(lastFailure.flatMap { $0.token == token ? $0.message : nil } ?? String(localized: "Recording did not start.", bundle: .module)) }
    }

    @discardableResult
    public func stopFromAutomation() throws -> DictationStopResult {
        guard isRecording || recordingRequest != nil || !isBusy else {
            throw RecordingPrerequisiteError(String(localized: "Glyvox is already processing a recording.", bundle: .module))
        }
        guard isRecording || recordingRequest != nil else { return .notRecording }
        let wasRecording = isRecording
        stopAndProcess()
        return wasRecording || recordingRequest != nil ? .stopped : .cancelledBeforeRecording
    }

    /// As Escape does: while Return is pending the text is already pasted, so only the send is cancelled.
    @discardableResult
    public func cancelFromAutomation() throws -> DictationCancelResult {
        if isSendPending {
            cancelPendingSend()
            return .sendCancelled
        }
        guard !deliveryCommitted else {
            throw RecordingPrerequisiteError(String(localized: "Text delivery has started and cannot be cancelled safely.", bundle: .module))
        }
        let hadDictation = state.isBusy || recordingRequest != nil
        cancel()
        return hadDictation ? .cancelled : .nothingToCancel
    }

    /// Ends loads that outlived their start, so quitting or a cleanup never waits for one.
    func cancelContinuedModelLoads() {
        continuedModelLoads.values.forEach { $0.cancel() }
        continuedModelLoads = [:]
    }

    /// `profile`'s own destination applies over the app's Output setting (AD-104).
    func selectedOutput(profile: RefinementProfile? = nil) -> OutputSnapshot {
        OutputSnapshot(destination: settings.outputDestination, scriptPath: settings.outputScriptPath,
                       insertionMethod: settings.insertionMethod, profileOutput: profile?.output)
    }

    /// `app` is the destination's bundle ID: its app rule chooses the profile,
    /// including the profile's speech model. Practice always uses the chosen profile.
    /// A profile shortcut's profile replaces the app rule's (AD-104).
    func recordingSnapshot(output: OutputSnapshot? = nil, app: String? = nil,
                           request: RecordingRequest = RecordingRequest()) -> RecordingSnapshot {
        var chosen = settings.isOnboardingPractice ? profiles.activeProfile : profiles.selection(forApp: app).profile
        if !settings.isOnboardingPractice, let id = request.profileID,
           let requested = profiles.profiles.first(where: { $0.id == id }) {
            chosen = requested
        }
        var profile = settings.effectiveProfile(chosen)
        if request.intent == .editSelection { profile = editProfile(from: profile) }
        return RecordingSnapshot(asr: profile.speechConfig(default: settings.asr), profile: profile,
                                 llm: settings.recordingRefinement, microphone: settings.microphone,
                                 output: output ?? selectedOutput(profile: profile), baseRules: profiles.baseRules,
                                 dictionary: dictionary.entries, useAppContext: settings.useAppContext,
                                 languageNotes: profiles.languageNotes, profileApp: app,
                                 vocabularyBiasesOnDeviceSpeech: settings.vocabularyBiasesOnDeviceSpeech,
                                 request: request, speed: speedOptions(for: profile))
    }

    func beginRecording(token: UUID) async {
        guard isCurrent(token) else { return }
        // The frontmost app chooses its rule's profile before any setup check;
        // `followCapturedApp` may adopt the captured destination below.
        var profileApp = frontmostBundleID()
        let request = activeRequest
        var snapshot = recordingSnapshot(app: profileApp, request: request)
        let asr = snapshot.asr
        let llm = snapshot.llm
        let profile = snapshot.profile
        let microphone = snapshot.microphone
        let output = snapshot.output
        let needsInsertion = insertionEnabled && output.target == .cursor
        // The recording limit of the provider that will transcribe (the
        // snapshot's, which an app rule may choose), shortened when kept
        // recordings use part of the memory bound. Fixed for this session: kept
        // audio cannot grow meanwhile.
        let limit = Double(recordingLimitSeconds(settings.maxRecordingSeconds, asr.kind))
        let allowedSeconds = availableRecordingSeconds(for: asr)
        let limitNotice = limitStopReason(allowed: allowedSeconds, limit: limit, asr: asr)
        // Read earlier dictations while startup checks run, before the destination is known.
        let recentFinals = snapshot.useAppContext ? prefetchRecentFinals(appBundleId: nil) : nil
        var speechLanguage: String?
        do {
            if let reason = profile.speechModel?.unavailableReason {
                throw RecordingPrerequisiteError(reason, kind: .modelMissing)
            }
            if let id = request.profileID, !profiles.profiles.contains(where: { $0.id == id }) {
                throw RecordingPrerequisiteError(String(localized: "This shortcut's profile was deleted. Choose another profile in Settings → Keyboard shortcuts.", bundle: .module), kind: .setup)
            }
            if insertionEnabled, output.target == .script, let reason = ScriptDelivery.unavailableReason(path: output.scriptPath) {
                throw RecordingPrerequisiteError(FailureText.sentences(String(localized: "Recording did not start.", bundle: .module), reason))
            }
            if insertionEnabled, case .file(let path) = output.target,
               let reason = FileAppendDelivery.unavailableReason(template: path, app: profileApp.flatMap { applicationName($0) }) {
                throw RecordingPrerequisiteError(FailureText.sentences(String(localized: "Recording did not start.", bundle: .module), reason), kind: .setup)
            }
            if request.intent == .editSelection, llm.kind == .none {
                throw RecordingPrerequisiteError(String(localized: "The Edit shortcut needs refinement. Choose a refinement provider in Models.", bundle: .module), kind: .setup)
            }
            let language = try SpeechLanguagePolicy.resolve(asr)
            speechLanguage = language.language
            if let recordingPreflight {
                try await recordingPreflight(asr, llm, profile.usesLLM, microphone, needsInsertion)
            } else {
                try RecordingPrerequisites.check(asr: asr, llm: llm, refinementEnabled: profile.usesLLM,
                                                 microphone: microphone, insertionEnabled: needsInsertion)
            }
            guard isCurrent(token) else { return }
            guard recordingSnapshot(app: profileApp, request: request) == snapshot else {
                throw RecordingPrerequisiteError(String(localized: "Recording did not start because setup changed. Try your shortcut again.", bundle: .module), kind: .setupChanged)
            }
            if asr.kind.isLocal {
                // AD-081: a prewarm builds the decoder these captured hints need.
                SherpaTranscriber.anticipate(speechHints(for: snapshot, language: language.language))
                // Pin before checking readiness so the idle watch cannot unload
                // the model between this check and the end of processing.
                let pin = await factory.pinForSession(asr.engineID, recordingSeconds: allowedSeconds)
                guard isCurrent(token) else { await factory.releaseSessionPin(pin); return }
                releaseSpeechSessionPin()
                speechSessionPin = (token, pin)
                let engine = await factory.transcriber(for: asr)
                let ready = await engine.isReadyToRecord()
                guard isCurrent(token) else { return }
                if !ready {
                    set(.preparingModel)
                    loadingModelFor = token
                    defer { if loadingModelFor == token { loadingModelFor = nil } }
                    // Join any startup/UI load through the factory's load lease.
                    // Nothing is recorded yet, so Apple Speech may install its language. An app rule or
                    // a shortcut can choose one that nobody loaded in Models (AD-407).
                    try await factory.prepare(asr, installsLanguage: true)
                } else {
                    // Capture can begin while cancelled inference winds down.
                    // A ready model needs only its idle timestamp refreshed.
                    await factory.markUsed(engine.id)
                }
            }
            guard isCurrent(token) else { return }
            guard recordingSnapshot(app: profileApp, request: request) == snapshot else {
                throw RecordingPrerequisiteError(String(localized: "Recording did not start because setup changed. Try your shortcut again.", bundle: .module), kind: .setupChanged)
            }
        } catch {
            guard isCurrent(token) else { return }
            fail(FailureText.speech(error, isLocal: asr.kind.isLocal))
            onRecordingBlocked?()
            return
        }
        // The Edit shortcut reads the selection once, before the microphone
        // opens: with nothing selected there is nothing to edit.
        var editContext: AppContext?
        if request.intent == .editSelection {
            let selected = contextReader.readSelection()
            guard selected.hasSelection, let text = selected.selectedText else {
                fail(String(localized: "No selected text found. Select the text to edit, then try again. If it’s already selected, Glyvox may not have access to this app.", bundle: .module))
                return
            }
            guard !selected.exceedsSelectionLimit else {
                fail(Self.selectionLimitNotice)
                return
            }
            editContext = selected
            recordingBadge = Self.editBadge(characters: text.count)
        }
        let granted = await requestMicrophoneAccess()
        guard isCurrent(token) else { return }
        guard granted else {
            fail(String(localized: "Microphone access denied. Enable it in System Settings → Privacy & Security → Microphone.", bundle: .module))
            onRecordingBlocked?()
            return
        }
        guard recordingSnapshot(app: profileApp, request: request) == snapshot else {
            fail(String(localized: "Recording did not start because setup changed. Try your shortcut again.", bundle: .module))
            onRecordingBlocked?()
            return
        }
        // Every prerequisite has passed, so capture starts now and buffers the
        // speech that follows the press. The destination and app context are
        // captured while audio is recorded; any exit before the recording state
        // stops the microphone again and discards that audio.
        wireRecorder(for: token)
        startPreview(for: token, request: ModelPreviewRequest(asr: asr, hints: speechHints(for: snapshot, language: speechLanguage)),
                     profile: profile.id)
        do {
            try recorder.start(microphone: microphone)
        } catch {
            stopPreview()
            fail(String(localized: "Could not start recording: \(FailureText.reason(error))", bundle: .module))
            onRecordingBlocked?()
            return
        }
        let captureStarted = clock.uptime()
        let captureStartedAt = clock.date()
        startingCapture = token
        startingCaptureStartedAt = captureStarted
        captureLatency?.engineID = asr.engineID
        // Practice's own editor is inside Glyvox, which is never a paste target.
        let practice = needsInsertion && settings.isOnboardingPractice && practiceTarget?.acceptsDictation == true
        var insertionTarget: InsertionTarget?
        if needsInsertion && !practice {
            insertionTarget = await inserter.captureTarget { captured in
                guard isCurrent(token) else { return false }
                if request.profileID == nil, request.intent == .dictate,
                   let followed = followCapturedApp(captured, from: profileApp, snapshot: snapshot) {
                    profileApp = followed.profileApp
                    snapshot = followed
                }
                return snapshot.speed.reviewBeforePasting && request.intent == .dictate && snapshot.output.target == .cursor
            }
        }
        // A cancelled or replaced session already stopped this capture.
        guard isCurrent(token) else { return }
        var context = snapshot.useAppContext ? contextReader.read() : (editContext ?? .empty)
        if let editContext, !context.hasSelection { context.selectedText = editContext.selectedText }
        if let recentFinals, context.recentDictations.isEmpty {
            context.recentDictations = await recentFinals.finals(for: context.bundleId)
            guard isCurrent(token) else { return }
        }
        guard recordingSnapshot(app: profileApp, request: request) == snapshot else {
            abandonStartingCapture()
            fail(String(localized: "Recording did not start because setup changed. Try your shortcut again.", bundle: .module))
            onRecordingBlocked?()
            return
        }
        startingCapture = nil
        remindAboutAccess(insertsText: needsInsertion && !practice)
        recordingAtStart = snapshot
        insertionTargetAtStart = insertionTarget
        practiceDeliveryAtStart = practice
        contextAtStart = context
        // The timer and the limit count from the start of capture, so buffered
        // audio never takes a recording past its effective limit.
        recordingStartedAt = captureStartedAt
        recordingLimit = allowedSeconds
        stopRequestedAt = nil
        levelHistory = []
        set(.recording)
        startShiftMonitor(token: token, snapshot: snapshot)
        startRefinementPreparation(context: contextAtStart, snapshot: snapshot, token: token)

        let remaining = max(0, allowedSeconds - (clock.uptime() - captureStarted))
        autoStopTask?.cancel()
        autoStopTask = Task { [weak self, clock] in
            await clock.sleep(remaining)
            guard let self, self.isCurrent(token) else { return }
            // A release just before the limit already ended the speech: nothing is missing.
            if !self.stopping {
                self.limitStop = (token, limitNotice)
                self.limitNoticeCoversSpeech = allowedSeconds < limit ? nil : token
            }
            self.finishRecording()
        }
        if let pending = pendingStartupStop, pending.token == token {
            pendingStartupStop = nil
            finishReleasedStartup(releasedAt: pending.releasedAt, captureStarted: captureStarted, token: token)
        }
    }

    /// The hold was released while the destination was still being captured.
    /// Keep the release grace, then process only the audio up to it.
    private func finishReleasedStartup(releasedAt: TimeInterval, captureStarted: TimeInterval, token: UUID) {
        stopRequestedAt = releasedAt
        stopping = true
        let end = releasedAt + Self.releaseGraceSeconds
        releaseTask = Task { @MainActor in
            let wait = end - clock.uptime()
            if wait > 0 { await self.clock.sleep(wait) }
            guard self.isCurrent(token) else { return }
            self.stopping = false
            self.finishRecording(keepingSeconds: end - captureStarted)
        }
    }

    /// An app switch in flight at the press can leave the captured destination
    /// different from the app that chose the profile. Follow the destination's
    /// rule when it needs no setup that was not checked: the same speech model and
    /// no newly required refinement. Otherwise the checked profile stays.
    func followCapturedApp(_ captured: String?, from app: String?, snapshot: RecordingSnapshot) -> RecordingSnapshot? {
        guard let captured, captured != app, recordingSnapshot(app: app, request: snapshot.request) == snapshot else { return nil }
        let followed = recordingSnapshot(app: captured, request: snapshot.request)
        guard followed.asr == snapshot.asr, followed.profile.speechModel?.unavailableReason == nil,
              !followed.profile.usesLLM || snapshot.profile.usesLLM else { return nil }
        return followed
    }

    /// Stops capture that began before the recording state, discarding its audio.
    func abandonStartingCapture() {
        guard startingCapture != nil else { return }
        startingCapture = nil
        startingCaptureStartedAt = nil
        pendingStartupStop = nil
        clearRecordingNotice(for: generation)
        stopPreview()
        if recorder.isRecording { recorder.cancel() }
    }

    /// Keep capturing briefly after the key is released: people let go while
    /// the last syllable is still sounding.
    public static let releaseGraceSeconds: Double = 0.35
    /// Shorter recordings are discarded as accidental presses.
    public static let minimumRecordingSeconds: Double = 0.3
    /// A recording held this long that captured no samples at all reports that
    /// no audio arrived instead of ending silently (AD-160).
    static let noAudioNoticeSeconds: Double = 1
    /// A recording at least this long says why it gave no words (AD-266). Three
    /// seconds is about one short sentence: below that, saying it again costs less
    /// than a notice. The threshold never determines audio retention.
    static let wordlessNoticeSeconds: Double = 3
    /// A practice recording shorter than this without words ended before the person could
    /// say anything: about a second of holding, and the grace after it (AD-369).
    static let practiceTooShortSeconds: Double = 1 + releaseGraceSeconds

    public func stopAndProcess() {
        releaseIgnoredPress()
        if recordingRequest != nil && !isRecording {
            // Released while the microphone was already open but the destination
            // was still being captured (an Electron editor can take 1.5 s). Speech
            // already held is processed once the destination resolves; a release
            // before capture began, or a tap, cancels as before.
            if startingCapture == generation, let started = startingCaptureStartedAt,
               clock.uptime() - started >= Self.minimumRecordingSeconds {
                // Holding and letting go again meanwhile starts nothing, so the first
                // release still counts (AD-316).
                if pendingStartupStop?.token != generation { pendingStartupStop = (generation, clock.uptime()) }
                return
            }
            cancelStart()
            return
        }
        guard state == .recording, !stopping else { return }
        stopRequestedAt = clock.uptime()
        stopping = true
        quiesceEnginePreview()
        let token = generation
        releaseTask = Task { @MainActor in
            await self.clock.sleep(Self.releaseGraceSeconds)
            guard self.isCurrent(token) else { return }
            self.stopping = false
            self.finishRecording()
        }
    }

    /// Ends a start that has recorded nothing yet. Elsewhere that is an accidental press, but
    /// someone practising has let go too early and needs to know (AD-369).
    private func cancelStart() {
        var notice: String?
        if settings.isOnboardingPractice, practiceTarget?.acceptsDictation == true, sessionLeft != generation, !hasPersonLeft() {
            notice = state == .preparingModel
                ? String(localized: "The speech model is still loading. Try again in a moment.", bundle: .module)
                : Self.practiceTooShortNotice(settings.hotkeyBehavior)
        }
        cancel()
        if let notice { fail(notice) }
    }

    /// The Mac is locked, goes to sleep or shows another user (AD-330, AD-335). However it began, the recording
    /// ends now, without the release grace: that could still be running after the Mac wakes,
    /// with the microphone open. Its speech is processed as usual; what sleep interrupts goes
    /// on afterwards or is kept for retry. Nothing is sent for someone who has left.
    public func personLeft() {
        interruptCancelKey()
        cancelPendingSend()
        if isBusy { sessionLeft = generation }
        if recordingRequest != nil, !isRecording {
            stopAndProcess()
            // A tap, or nothing heard yet, was cancelled instead.
            if pendingStartupStop?.token == generation { limitStop = (generation, Self.leftNotice) }
            return
        }
        guard isRecording else { return }
        // Also while a release is being waited out: the shortcut lets go for the same reason,
        // before or after this.
        limitStop = (generation, Self.leftNotice)
        finishRecording()
    }

    static var leftNotice: String {
        String(localized: "Recording stopped because your Mac was locked, went to sleep or switched users.", bundle: .module)
    }

    /// `keepingSeconds` drops audio captured after a release that arrived
    /// before the recording state began.
    func finishRecording(keepingSeconds: Double? = nil) {
        guard state == .recording, let snapshot = recordingAtStart else { return }
        if stopRequestedAt == nil { stopRequestedAt = clock.uptime() }
        autoStopTask?.cancel()
        releaseTask?.cancel()
        stopping = false
        let live = takeLiveTranscript()
        stopPreview()
        stopShiftMonitor()
        hideCancelHint()
        sessionSendLock = (generation, sendLocked)
        recordingBadge = nil
        var samples = recorder.stop()
        let missed = recorder.missedSeconds
        captureGap = missed >= Self.captureGapNoticeSeconds ? (generation, Self.captureGapNotice(missed)) : nil
        if let keepingSeconds {
            let kept = max(0, Int(keepingSeconds * AudioRecorder.sampleRate))
            if samples.count > kept { samples.removeLast(samples.count - kept) }
        }
        recordingAtStart = nil
        let seconds = Double(samples.count) / AudioRecorder.sampleRate
        let heldSeconds = recordingStartedAt.map { clock.date().timeIntervalSince($0) } ?? 0
        lastRecordingDuration = seconds
        recordingStartedAt = nil
        recordingLimit = nil

        guard seconds >= Self.minimumRecordingSeconds else {
            live?.cancel()
            discardRefinementPreparation()
            releaseSpeechSessionPin()
            let fellSilent = captureGap?.token == generation
            let stoppedByItself = limitStop?.token == generation
            clearRecordingNotice(for: generation)
            if fellSilent || (samples.isEmpty && heldSeconds >= Self.noAudioNoticeSeconds) {
                // The input delivered nothing (AD-160) or stopped almost at once (AD-316):
                // say so rather than treat it like a tap too short to record.
                fail(AudioRecorderError.noAudio(snapshot.microphone.displayName).localizedDescription)
                return
            }
            if practiceDeliveryAtStart, !stoppedByItself {
                fail(Self.practiceTooShortNotice(settings.hotkeyBehavior))
                return
            }
            set(.idle)
            return
        }
        set(.transcribing)
        let ctx = contextAtStart
        let token = generation
        let target = insertionTargetAtStart
        let delivery: DeliveryPolicy = practiceDeliveryAtStart ? .practice : .normal
        processingTask = Task { await process(samples: samples, seconds: seconds, context: ctx, target: target, token: token, snapshot: snapshot, delivery: delivery, live: live) }
    }

    public func cancel() {
        // An interactive review already has a complete transcript. Close it as a
        // draft through the normal history path, without cancelling that writer.
        if keepPendingReview() != nil { forgetIgnoredPress(); return }
        // Once a write begins, finish recording its outcome before accepting a new session.
        guard !deliveryCommitted else { return }
        forgetIgnoredPress()
        forgetCancelKey()
        if let kept = keepCancelledText {
            keepCancelledText = nil
            kept.save()
        }
        deliveryAwaitingClipboard = false
        stopPreview()
        generation = UUID()
        // Kept recordings survive cancellation; only an explicit discard removes them.
        retryingRecovery = nil
        releaseTask?.cancel()
        discardRefinementPreparation()
        releaseSpeechSessionPin()
        stopRequestedAt = nil
        recordingRequestID = UUID()
        recordingRequest?.cancel()
        recordingRequest = nil
        stopping = false
        autoStopTask?.cancel()
        processingTask?.cancel()
        startingCapture = nil
        startingCaptureStartedAt = nil
        pendingStartupStop = nil
        if recorder.isRecording { recorder.cancel() }
        recordingStartedAt = nil
        recordingLimit = nil
        limitStop = nil
        captureGap = nil
        recordingAtStart = nil
        stopShiftMonitor()
        sendLocked = false
        sessionSendLock = nil
        recordingBadge = nil
        sendCancelled = true
        holdsRecordingWindow = false
        set(.idle)
    }

    // MARK: - Recorder callbacks and live preview

    func wireRecorder(for token: UUID) {
        let firstBuffer = FirstBufferClock()
        recorder.levelHandler = { [weak self] level in
            // Stamped on the audio thread, before the hop to the main actor.
            let first = firstBuffer.markFirst()
            Task { @MainActor in
                guard let self, self.isCurrent(token) else { return }
                if let first { self.noteFirstBuffer(at: first, token: token) }
                guard self.isRecording else { return }
                self.levelHistory.append(level)
                if self.levelHistory.count > Self.levelHistoryLength {
                    self.levelHistory.removeFirst(self.levelHistory.count - Self.levelHistoryLength)
                }
            }
        }
        recorder.interruptionHandler = { [weak self] reason in
            Task { @MainActor in
                guard let self, self.isCurrent(token) else { return }
                if self.startingCapture == token {
                    // Let go already: the speech is complete and waits only for its destination.
                    if self.pendingStartupStop?.token == token { return }
                    // The input failed while the destination was being captured.
                    // Less than the capture deadline was recorded; nothing is kept.
                    self.cancel()
                    self.fail(String(localized: "Could not start recording: \(FailureText.reason(reason))", bundle: .module))
                    self.onRecordingBlocked?()
                    return
                }
                guard self.isRecording else { return }
                let samples = self.recorder.stop()
                let context = self.contextAtStart
                let target = self.insertionTargetAtStart
                let output = self.recordingAtStart?.output
                let profileApp = self.recordingAtStart?.profileApp
                let request = self.recordingAtStart?.request ?? RecordingRequest()
                // Nobody chose to cancel: what a press during the release grace has to say follows the failure.
                let (press, hold) = (self.ignoredPress, self.ignoredHold)
                (self.ignoredPress, self.ignoredHold) = (nil, nil)
                self.cancel()
                (self.ignoredPress, self.ignoredHold) = (press, hold)
                let message = reason.localizedDescription + (samples.isEmpty ? "" : " " + String(localized: "Captured audio is kept for retry.", bundle: .module))
                if !samples.isEmpty { self.retain(samples, context: context, target: target, output: output, profileApp: profileApp, request: request, issue: message, isCutShort: true) }
                self.fail(message, openRecovery: !samples.isEmpty)
            }
        }
    }

    /// `request` carries the speech config and hints final transcription uses,
    /// so model preview decodes with the same loaded recognizer (AD-084).
    func startPreview(for token: UUID, request: ModelPreviewRequest, profile: UUID? = nil) {
        stopPreview()
        guard settings.livePreviewEnabled, settings.hudStyle != .none else { return }
        previewEnabledForRecording = true
        let previewID = UUID()
        previewGeneration = previewID
        // Each callback belongs to this session: a stale, quiesced or cancelled
        // session's late text or issue is rejected here, after its own gate.
        let onText: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in
                guard let self, self.isCurrent(token), self.previewGeneration == previewID,
                      self.isRecording, self.previewEnabledForRecording else { return }
                self.previewText = String(text.suffix(500))
            }
        }
        let onIssue: @Sendable (String) -> Void = { [weak self] issue in
            Task { @MainActor in
                guard let self, self.isCurrent(token), self.previewGeneration == previewID,
                      self.isRecording, self.previewEnabledForRecording else { return }
                self.previewText = ""
                self.previewIssue = issue
            }
        }
        let session: any SpeechPreviewSession
        switch settings.livePreviewSource {
        case .appleSpeech:
            // AD-123: when Apple Speech in this locale is also the recording's model,
            // its live text is the model's own output and becomes the transcript.
            if ModelSpeechPreview.appleSpeechLocale(for: request.asr) == settings.livePreviewLocale {
                session = appleTranscriptPreviewBuilder(settings.livePreviewLocale, onText, onIssue)
            } else {
                session = previewBuilder(settings.livePreviewLocale, onText, onIssue)
            }
        case .speechModel:
            if let locale = ModelSpeechPreview.appleSpeechLocale(for: request.asr) {
                // Apple Speech previews through its own analyzer, outside the factory lease.
                previewNoticeShownFor = nil
                session = appleTranscriptPreviewBuilder(locale, onText, onIssue)
                break
            }
            // An unsupported model opens no live-text window: the HUD shows the
            // reason as a brief notice while recording continues.
            if let reason = modelPreviewAvailability(request.asr) {
                previewEnabledForRecording = false
                // Said once: later recordings with the same model and profile stay quiet.
                let key = "\(profile?.uuidString ?? "")|\(request.asr.engineID)"
                if previewNoticeShownFor != key {
                    previewNoticeShownFor = key
                    previewIssue = reason
                }
                return
            }
            previewNoticeShownFor = nil
            session = modelPreviewBuilder(request, onText, onIssue)
            previewUsesSpeechEngine = request.asr.kind.isLocal
        }
        previewSession = session
        previewBecomesTranscript = (session as? any LiveTranscriptSession)?.reusesForTranscript == true
        recorder.samplesHandler = { samples in session.append(samples) }
    }

    /// AD-123: detaches the session whose live text becomes the transcript, so
    /// stopping preview does not cancel it; processing finishes or cancels it.
    func takeLiveTranscript() -> (any LiveTranscriptSession)? {
        guard previewBecomesTranscript, let live = previewSession as? any LiveTranscriptSession else { return nil }
        recorder.samplesHandler = nil
        previewSession = nil
        previewBecomesTranscript = false
        return live
    }

    /// Apply an explicit Off choice immediately without interrupting final capture.
    public func disableLivePreview() { stopPreview() }

    /// At release, stop model preview decodes so one already in flight finishes
    /// during the release grace instead of delaying final inference. The last
    /// text stays visible until the recording state ends.
    func quiesceEnginePreview() {
        // Live text that becomes the transcript keeps decoding through the grace (AD-123).
        guard previewUsesSpeechEngine, !previewBecomesTranscript else { return }
        previewGeneration = UUID()
        previewSession?.cancel()
        previewSession = nil
    }

    private func remindAboutAccess(insertsText: Bool) {
        guard insertsText, !previewEnabledForRecording, !remindedAboutAccess, accessibilityAccess() == .someApps else { return }
        remindedAboutAccess = true
        accessReminder = String(localized: "Glyvox can control only some apps. Allow all apps in System Settings.", bundle: .module)
    }

    func stopPreview() {
        accessReminder = nil
        recorder.samplesHandler = nil
        previewGeneration = UUID()
        previewSession?.cancel()
        previewSession = nil
        previewUsesSpeechEngine = false
        previewBecomesTranscript = false
        previewText = ""
        previewIssue = nil
        previewEnabledForRecording = false
    }

    // MARK: - Press-to-capture timing

    /// Records how long the session took from shortcut acceptance to its first
    /// captured audio buffer. Durations and engine identifiers only.
    func noteFirstBuffer(at uptime: TimeInterval, token: UUID) {
        guard var latency = captureLatency, latency.token == token, latency.pressToCaptureMs == nil else { return }
        latency.pressToCaptureMs = Int(max(0, uptime - latency.acceptedAt) * 1000)
        captureLatency = latency
        if let ms = latency.pressToCaptureMs { noteCaptureMetric(ms: ms, microphone: settings.microphone) }
        let engine = latency.engineID ?? "unknown"
        Self.log.notice("recording timing pressToCaptureMs=\(latency.pressToCaptureMs ?? -1) asrEngine=\(LogText.engine(engine), privacy: .public)")
    }

    /// The session's press-to-capture duration, once its first buffer arrived.
    func pressToCaptureMs(for token: UUID) -> Int? {
        captureLatency?.token == token ? captureLatency?.pressToCaptureMs : nil
    }

    /// The latest session's press-to-capture duration, read by the Debug
    /// capture-latency fixture: a silent room's recording ends without an
    /// outcome (AD-143), yet its capture timing is still measured.
    public var latestPressToCaptureMs: Int? { captureLatency?.pressToCaptureMs }
}

/// The first audio buffer's arrival time, stamped once on the audio thread.
final class FirstBufferClock: Sendable {
    private let stamped = Mutex(false)

    /// The current uptime for the first call only; nil afterwards.
    func markFirst() -> TimeInterval? {
        let now = ProcessInfo.processInfo.systemUptime
        return stamped.withLock { stamped in
            guard !stamped else { return nil }
            stamped = true
            return now
        }
    }
}

#endif
