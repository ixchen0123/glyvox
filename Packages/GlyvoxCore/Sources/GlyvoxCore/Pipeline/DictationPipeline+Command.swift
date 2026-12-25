#if os(macOS)
import Foundation
import Observation

/// Why a command could not return a dictation. Each has its own exit code, so
/// the command words them; failures the pipeline explained keep its message.
public enum DictationCommandError: Error, Equatable {
    case notRecording
    /// `kept` when the audio waits for a retry.
    case noSpeech(kept: Bool)
    /// Other work has the engine, or a dictation started meanwhile.
    case busy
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

    /// Transcribes saved audio with `options`' profile, model and language. It
    /// stops for a dictation like a queued file, but has no checkpoint to keep.
    public func transcribeSaved(options: TranscriptionJobOptions,
                                loadSamples: @escaping @Sendable () throws -> [Float]) async throws -> SavedTranscription {
        guard allowsQueuedMedia else { throw DictationCommandError.busy }
        let work = Task { () throws -> SavedTranscription in
            guard let dictation = try await mediaRequest(for: options).dictation else { throw DictationCommandError.busy }
            let samples = try await Task.detached(operation: loadSamples).value
            try Task.checkCancellation()
            let result = try await dictation.process(samples) {}
            // This result is one text without places to mark.
            guard result.gaps.isEmpty else { throw LocalASRRecovery.incomplete }
            return SavedTranscription(rawText: result.raw, text: result.final, profileID: dictation.selection.profileID,
                                      speechModel: dictation.selection.model, refinement: dictation.selection.refinement,
                                      notice: result.notice)
        }
        let watch = Task {
            while allowsQueuedMedia, !Task.isCancelled { await nextChange { _ = $0.allowsQueuedMedia } }
            if !Task.isCancelled { work.cancel() }
        }
        defer { watch.cancel() }
        do {
            return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        } catch is CancellationError {
            try Task.checkCancellation()
            throw DictationCommandError.busy
        }
    }

    private func nextChange(_ read: @MainActor (DictationPipeline) -> Void) async {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
        withObservationTracking { read(self) } onChange: { continuation.finish() }
        for await _ in changes {}
    }
}
#endif
