#if os(macOS)
import Foundation
import Observation

/// Why a command could not return a dictation. Each has its own exit code, so
/// the command words them; failures the pipeline explained keep its message.
public enum DictationCommandError: Error, Equatable {
    case notRecording
    /// `kept` when the audio waits for a retry.
    case noSpeech(kept: Bool)
    /// Other work has the engine.
    case busy
    /// A dictation, a recording or other work came first, and this did not go on after it. There is no text.
    case stopped
    /// The same, but an online service may have the audio, and may charge for it when it is sent again.
    case stoppedAfterSending
}

public struct FinishedDictation: Sendable, Equatable {
    public let outcome: DictationOutcome
    /// Nil when History is off, or could not save or read it.
    public let record: DictationRecord?
}

/// Text from saved audio. Nothing is inserted, copied, sent or added to History.
public struct SavedTranscription: Sendable, Equatable {
    public let rawText: String
    public let text: String
    public let profileID: UUID
    public let speechModel: String
    public let refinement: String?
    public let notice: String?
    /// The words are as recognized because other work came before their refinement.
    public let isUnrefined: Bool
}

/// What the `glyvox` command needs beyond the shortcuts and App Intents.
extension DictationPipeline {
    /// The current session must stay visible whatever the recording window setting.
    public var requiresRecordingWindow: Bool { activeRequest.showsWindow && state.isBusy }

    /// Between the shortcut or command and the first audio.
    public var isStartingDictation: Bool { recordingRequest != nil }

    /// The profile the current recording uses, whatever chose it: the request, an app rule or
    /// the active profile. Nil when nothing records.
    public var recordingProfile: RefinementProfile? { recordingAtStart?.profile }

    /// A new dictation whose recording has ended and whose text is not done yet. Imports,
    /// Transcribe recordings, retries and History's review keep the app busy too, but are not one.
    public var isProcessingDictation: Bool {
        !isRecording && recordingRequest == nil && retryingRecovery == nil && reviewGeneration != generation
            && (state.isBusy || isFinishingDelivery)
    }

    /// Stops the current recording, then waits for its delivery and History save. One that
    /// has already ended, at its limit or by the shortcut, is waited for (AD-359).
    public func finishFromAutomation() async throws -> FinishedDictation {
        guard isRecording || recordingRequest != nil else {
            guard isProcessingDictation else { throw DictationCommandError.notRecording }
            return try await finished(generation)
        }
        let token = generation
        try stopFromAutomation()
        return try await finished(token)
    }

    /// Cancels as Escape does. `keepsText` when words already recognized stay in History.
    public func cancelFromCommand() throws -> (result: DictationCancelResult, keepsText: Bool) {
        let keepsText = history != nil && dictationAtQuit == .text
        return (try cancelFromAutomation(), keepsText)
    }

    /// Retries a kept recording as Home does, then waits for its text. A failure
    /// keeps the audio; its original destination and delivery rules stay.
    public func retryFromAutomation(_ id: UUID) async throws -> FinishedDictation {
        guard !isBusy else { throw DictationCommandError.busy }
        retryRecording(id)
        guard isBusy else {
            // A kept recording that cannot be retried now is having its text saved.
            throw recoveries.contains { $0.info.id == id } ? DictationCommandError.busy : .notRecording
        }
        return try await finished(generation)
    }

    private func finished(_ token: UUID) async throws -> FinishedDictation {
        // A delivered session can finish saving after the next recording began.
        while lastOutcomeGeneration != token, isFinishingDelivery || (generation == token && isBusy) {
            await nextChange { _ = ($0.lastOutcomeGeneration, $0.isFinishingDelivery, $0.generation, $0.isBusy) }
            try Task.checkCancellation()
        }
        guard lastOutcomeGeneration == token, let outcome = lastOutcome else {
            guard generation == token else { throw CancellationError() }
            if let wordlessSession, wordlessSession.token == token { throw DictationCommandError.noSpeech(kept: wordlessSession.kept) }
            if let lastFailure, lastFailure.token == token { throw RecordingPrerequisiteError(lastFailure.message) }
            throw DictationCommandError.noSpeech(kept: false)
        }
        let id = lastOutcomeRecordID
        // The text is delivered. Failing here would make a caller dictate and paste it again.
        return FinishedDictation(outcome: outcome, record: id.flatMap { try? history?.dictation(id: $0) })
    }

    /// Transcribes saved audio with `options`' profile, model and language. Like a queued file it makes
    /// way for a dictation or a recording and goes on after it, so that whoever asked does not have to
    /// start over (AD-423). Audio that a service may already charge for is never sent again by itself.
    /// `onWaiting` says that it now waits for one.
    public func transcribeSaved(options: TranscriptionJobOptions, onWaiting: @MainActor () -> Void = {},
                                loadSamples: @escaping @Sendable () throws -> [Float]) async throws -> SavedTranscription {
        guard allowsQueuedMedia else { throw DictationCommandError.busy }
        do {
            guard let dictation = try await mediaRequest(for: options).dictation else { throw DictationCommandError.busy }
            let samples = try await Task.detached(operation: loadSamples).value
            try Task.checkCancellation()
            let speech = try await recognizeSaved(samples, dictation, onWaiting: onWaiting)
            // This result is one text without places to mark.
            guard speech.gaps.isEmpty else { speech.refinement?.discard(); throw LocalASRRecovery.incomplete }
            let refined = try await refineSaved(speech, dictation, onWaiting: onWaiting)
            let isUnrefined = speech.refinement != nil && refined == nil
            return SavedTranscription(rawText: speech.raw, text: refined?.text ?? speech.text, profileID: dictation.selection.profileID,
                                      speechModel: dictation.selection.model,
                                      refinement: isUnrefined ? nil : dictation.selection.refinement,
                                      notice: refined?.outcome.notice, isUnrefined: isUnrefined)
        } catch is CancellationError {
            try Task.checkCancellation()
            throw DictationCommandError.busy
        }
    }

    private func recognizeSaved(_ samples: [Float], _ dictation: MediaDictationRequest,
                                onWaiting: @MainActor () -> Void) async throws -> MediaDictationRequest.Speech {
        var restarts = 0
        while true {
            let uploads = SpeechUploads()
            let speech = try await givingWay(uploads) {
                try await SpeechUploads.$current.withValue(uploads) { try await dictation.recognize(samples) }
            }
            if let speech { return speech }
            guard !uploads.hasSent, !dictation.hidesUploads else { throw DictationCommandError.stoppedAfterSending }
            guard restarts < Self.savedTranscriptionRestarts else { throw DictationCommandError.stopped }
            restarts += 1
            onWaiting()
            guard try await isFreeAgain() else { throw DictationCommandError.stopped }
        }
    }

    /// Nil when nothing is refined, also because what came first took too long or came too often: then
    /// the recognized words are returned, since recognizing them again may be paid for again.
    private func refineSaved(_ speech: MediaDictationRequest.Speech, _ dictation: MediaDictationRequest,
                             onWaiting: @MainActor () -> Void) async throws -> MediaDictationRequest.Refined? {
        guard let refinement = speech.refinement else { return nil }
        var run: @MainActor @Sendable () async throws -> MediaDictationRequest.Refined = {
            try await dictation.refined(speech.raw, whole: refinement.run)
        }
        for _ in 0...Self.savedTranscriptionRestarts {
            if !allowsQueuedMedia {
                refinement.discard()
                onWaiting()
                guard try await isFreeAgain() else { return nil }
            }
            if let refined = try await givingWay(nil, run) { return refined }
            run = { try await dictation.refined(speech.raw) }
        }
        return nil
    }

    /// Nil when a dictation, a recording or other work came first. An online service that already has
    /// all of the audio may finish beside the first two.
    private func givingWay<Value: Sendable>(_ uploads: SpeechUploads?,
                                            _ operation: @escaping @MainActor @Sendable () async throws -> Value) async throws -> Value? {
        let work = Task { try await operation() }
        let watch = Task { () -> Bool in
            while !Task.isCancelled {
                guard allowsQueuedMedia || (mayGoOnLater && uploads?.hold() == true) else {
                    work.cancel()
                    return true
                }
                await nextChange { _ = ($0.allowsQueuedMedia, $0.mayGoOnLater) }
            }
            return false
        }
        defer { watch.cancel() }
        do {
            return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        } catch is CancellationError {
            try Task.checkCancellation()
            watch.cancel()
            let gaveWay = await watch.value
            guard gaveWay || uploads?.hasRefused == true else { throw CancellationError() }
            return nil
        }
    }

    /// Waits for a dictation or a recording to end. False when something else came first or when it
    /// takes longer than `savedTranscriptionWait`: a command that waits for hours is stopped by its caller.
    private func isFreeAgain() async throws -> Bool {
        do {
            return try await OperationDeadline.run(seconds: Self.savedTranscriptionWait, sleep: savedTranscriptionSleep) { @MainActor in
                while !self.allowsQueuedMedia {
                    guard self.mayGoOnLater else { return false }
                    await self.nextChange { _ = ($0.allowsQueuedMedia, $0.mayGoOnLater) }
                    try Task.checkCancellation()
                }
                return self.mayGoOnLater
            }
        } catch RefinerError.timeout { return false }
    }

    static let savedTranscriptionWait: TimeInterval = 60
    /// How often each step starts over: one short dictation after another must not keep a command forever.
    static let savedTranscriptionRestarts = 3
    private var mayGoOnLater: Bool { !isProcessingMedia && !isMaintainingData && !isQuitting }

    private func nextChange(_ read: @MainActor (DictationPipeline) -> Void) async {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
        withObservationTracking { read(self) } onChange: { continuation.finish() }
        for await _ in changes {}
    }
}
#endif
