#if os(macOS)
// The macOS dictation pipeline (cursor insertion, shortcuts, HUD); iOS uses MobileDictation.

import Foundation

/// Kept recordings: failed audio waits in memory for an explicit retry or
/// discard, and History's review sheet retranscribes without delivery.
extension DictationPipeline {
    /// New dictation stays available while failed recordings wait. Bound their
    /// memory: at most three kept dictations and 15 minutes of 16 kHz audio
    /// (~58 MB) including the recording in progress. Kept audio is never dropped
    /// to make room. Instead a new recording may capture only the budget that
    /// remains, `availableRecordingSeconds`, so its own failure can always be
    /// kept; it stops there with a notice saying why. Recording is refused (ask
    /// for a retry or discard) only when the count is full or less than
    /// `minimumBudgetedRecordingSeconds` remain.
    public static let maximumPendingRecordings = 3
    public static let maximumPendingRecordingSeconds: Double = 900
    /// The shortest recording worth starting: Settings' lowest recording limit.
    public static let minimumBudgetedRecordingSeconds = Double(SpeechInputLimits.recordingSecondsRange.lowerBound)

    /// Seconds of kept dictation audio waiting for retry or discard.
    var keptDictationSeconds: Double {
        recoveries.filter { !$0.info.isReview }.reduce(0) { $0 + $1.info.seconds }
    }

    /// Seconds of the kept-audio memory bound not used by kept recordings.
    var remainingKeptAudioBudgetSeconds: Double { max(0, keptAudioBudgetSeconds - keptDictationSeconds) }

    /// How long a recording transcribed by `asr` may capture: that provider's
    /// effective limit, shortened so kept audio plus this recording stays within
    /// the memory bound. A recording passes its snapshot's speech config, which
    /// an app rule may choose instead of the chosen profile's.
    func availableRecordingSeconds(for asr: ASRConfig) -> Double {
        min(Double(recordingLimitSeconds(settings.maxRecordingSeconds, asr.kind)),
            remainingKeptAudioBudgetSeconds)
    }

    /// How long the next recording may capture, with the speech config the
    /// frontmost app's profile chooses (the same resolution recording uses).
    public var availableRecordingSeconds: Double {
        availableRecordingSeconds(for: recordingSnapshot(app: frontmostBundleID()).asr)
    }

    /// True when kept audio, not the recording limit, will end the next recording.
    public var keptAudioShortensNextRecording: Bool {
        let asr = recordingSnapshot(app: frontmostBundleID()).asr
        return availableRecordingSeconds(for: asr) < Double(recordingLimitSeconds(settings.maxRecordingSeconds, asr.kind))
    }

    /// Whether another dictation fits beside the kept ones. Only the memory
    /// bound decides: every provider allows at least the shortest recording.
    public var canKeepAnotherRecording: Bool {
        recoveries.filter { !$0.info.isReview }.count < Self.maximumPendingRecordings
            && remainingKeptAudioBudgetSeconds >= minimumRecordingWithinBudget
    }

    /// Why a recording that reaches `allowed` seconds stops: kept recordings, the speech
    /// service's own `limit`, or Maximum recording in Settings (AD-265).
    func limitStopReason(allowed: Double, limit: Double, asr: ASRConfig) -> String {
        if allowed < limit { return keptBudgetStopNotice(seconds: allowed) }
        if limit < Double(SpeechInputLimits.clampedRecordingSeconds(settings.maxRecordingSeconds)) {
            return RecordingLimitStop.service(name: asr.kind.preset?.name ?? asr.displayName, seconds: allowed).notice
        }
        return RecordingLimitStop.setting(seconds: allowed).notice
    }

    /// Shown when a recording stopped at the kept-audio budget instead of its limit.
    func keptBudgetStopNotice(seconds: Double) -> String {
        let duration = Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
        return String(localized: "Recording stopped after \(duration) because recordings waiting for retry use the rest of the memory limit. Retry or discard them in Glyvox for longer recordings.", bundle: .module)
    }

    /// Review old audio without insertion, clipboard changes, or duplicate history.
    /// This delivery policy survives speech failures and explicit retries.
    public func retranscribe(_ record: DictationRecord) {
        guard let history else { return }
        retranscribe { try history.audioSamples(for: record) }
    }

    public func retranscribe(_ asset: RecordingAsset) {
        guard let history else { return }
        retranscribe { try history.audioSamples(for: asset) }
    }

    func retranscribe(loadSamples: @escaping @Sendable () throws -> [Float]) {
        guard !isBusy else { return }
        // One review at a time: its recovery belongs to the sheet that started it.
        recoveries.removeAll { $0.info.isReview }
        generation = UUID()
        discardRefinementPreparation()
        stopRequestedAt = nil
        let token = generation
        reviewGeneration = token
        reviewOutcome = nil
        lastIssue = nil
        let snapshot = recordingSnapshot()
        set(.transcribing)
        processingTask = Task {
            do {
                let samples = try await Task.detached(operation: loadSamples).value
                guard isCurrent(token) else { return }
                await process(samples: samples, seconds: Double(samples.count) / AudioRecorder.sampleRate,
                              context: .empty, target: nil, token: token, snapshot: snapshot, reviewOnly: true)
            } catch {
                guard isCurrent(token) else { return }
                fail(FailureText.sentences(String(localized: "Recording could not be opened.", bundle: .module), FailureText.reason(error)))
            }
        }
    }

    public func dismissReview() {
        // The reviewed audio stays in History; closing the sheet ends its recovery.
        recoveries.removeAll { $0.info.isReview }
        if reviewGeneration == generation {
            cancel()
            reviewOutcome = nil
            reviewGeneration = nil
            lastIssue = nil
        }
    }

    /// Discards `id`, or the newest kept recording when `id` is nil.
    public func discardRecording(_ id: UUID? = nil) {
        guard !isBusy, let index = recoveryIndex(id) else { return }
        let removed = recoveries.remove(at: index)
        if lastIssue == removed.info.issue || recoveries.isEmpty { lastIssue = nil }
        set(.idle)
    }

    /// Retries `id`, or the newest kept recording when `id` is nil. Current
    /// processing settings apply; the original delivery target and policy stay.
    /// A caretless target is copied instead of pasted, and a retry during
    /// onboarding practice only copies: practice never runs a saved script. After
    /// Remove History the text only goes to History.
    public func retryRecording(_ id: UUID? = nil) {
        guard !isBusy, let index = recoveryIndex(id) else { return }
        let recovery = recoveries[index]
        // Its text is being saved right now, which ends this recording (AD-316).
        guard !isSavingHistory || !unsavedHistory.contains(where: { $0.recoveryID == recovery.info.id }) else { return }
        let snapshot = recordingSnapshot(output: recovery.output, app: recovery.profileApp, request: recovery.request)
        generation = UUID()
        discardRefinementPreparation()
        stopRequestedAt = nil
        let token = generation
        retryingRecovery = (token, recovery.info.id)
        if recovery.reviewOnly { reviewGeneration = token }
        set(.transcribing)
        let delivery: DeliveryPolicy = recovery.savesOnly ? .historyOnly : settings.isOnboardingPractice ? .copyOnly : .retry
        processingTask = Task {
            await process(samples: recovery.samples, seconds: recovery.info.seconds,
                          context: recovery.context, target: recovery.target, token: token, snapshot: snapshot,
                          reviewOnly: recovery.reviewOnly, delivery: delivery, isCutShort: recovery.isCutShort)
        }
    }

    func recoveryIndex(_ id: UUID?) -> Int? {
        guard let id else { return recoveries.indices.last }
        return recoveries.firstIndex { $0.info.id == id }
    }

    /// Keeps failed audio. A failed retry replaces its own entry and becomes the newest.
    func retain(_ samples: [Float], context: AppContext, target: InsertionTarget?, reviewOnly: Bool = false,
                        output: OutputSnapshot? = nil, profileApp: String? = nil, request: RecordingRequest? = nil,
                        issue: String, isCutShort: Bool = false, replacing id: UUID? = nil) {
        var isReview = reviewOnly && reviewGeneration == generation
        var profileApp = profileApp
        var request = request
        var isCutShort = isCutShort
        var savesOnly = false
        if let id, let index = recoveries.firstIndex(where: { $0.info.id == id }) {
            isReview = recoveries[index].info.isReview
            profileApp = profileApp ?? recoveries[index].profileApp
            request = request ?? recoveries[index].request
            isCutShort = isCutShort || recoveries[index].isCutShort
            savesOnly = recoveries[index].savesOnly
            recoveries.remove(at: index)
        }
        if isReview { recoveries.removeAll { $0.info.isReview } }
        let info = PendingRecording(id: id ?? UUID(), createdAt: Date(), seconds: Double(samples.count) / AudioRecorder.sampleRate,
                                    issue: issue, isReview: isReview)
        recoveries.append(Recovery(info: info, samples: samples, context: context, target: target, reviewOnly: reviewOnly, savesOnly: savesOnly,
                                   output: output ?? recordingAtStart?.output ?? selectedOutput(),
                                   profileApp: profileApp, request: request ?? recordingAtStart?.request ?? RecordingRequest(),
                                   isCutShort: isCutShort))
    }

    /// Successful processing resolves the recovery a retry was processing, once
    /// its result is held by History's pending saves or the review outcome.
    /// Cancellation before that point, or a result without words, keeps the audio.
    func resolveRecovery(for token: UUID) {
        guard let retrying = retryingRecovery, retrying.token == token else { return }
        retryingRecovery = nil
        recoveries.removeAll { $0.info.id == retrying.id }
    }
}

#endif
