#if os(macOS)
// The macOS dictation pipeline (cursor insertion, shortcuts, HUD); iOS uses MobileDictation.

import Foundation

/// History persistence, saved-audio cleanup and data maintenance fences.
extension DictationPipeline {
    /// Applies audio retention and reconciles missing or orphaned files. The
    /// pass examines every asset, so the app runs it at launch, hourly and after
    /// a retention change; saving a dictation never does. Audio views refresh
    /// only when it changed something or recovered from an earlier failure.
    public func pruneSavedAudio() async {
        guard !isMaintainingData, let history else { return }
        let cutoff = settings.audioRetention.cutoff()
        do {
            let changed = try await Task.detached { try history.pruneAudio(olderThan: cutoff) }.value
            if changed > 0 || audioStorageError != nil { audioRevision += 1 }
            audioStorageError = nil
        } catch { audioStorageError = String(localized: "Saved audio could not be removed.", bundle: .module) + " " + error.localizedDescription }
    }

    /// Saves pending dictations. Calls are serialized: a caller that arrives
    /// during another save waits for it, then saves anything it left behind.
    public func retryHistorySave() async {
        while let running = historySaveTask {
            await running.value
            if unsavedHistory.isEmpty && historyStorageError == nil { return }
            // Another waiter may already have started the follow-up save.
            if historySaveTask == nil { break }
        }
        guard !isMaintainingData else { return }
        isSavingHistory = true
        let task = Task { @MainActor in await self.saveUnsavedHistory() }
        historySaveTask = task
        await task.value
    }

    func saveUnsavedHistory() async {
        defer {
            isSavingHistory = false
            historySaveTask = nil
        }
        do {
            if historyStore == nil, let historyDirectory { historyStore = try HistoryStore(directory: historyDirectory) }
            guard let historyStore else { return }
            while let pending = unsavedHistory.first {
                let audio = settings.audioRetention == .off ? nil : pending.samples
                let record = pending.record
                let saved = try await Task.detached { try historyStore.save(record, samples: audio) }.value
                lastSavedRecordID = saved.id
                pending.recordID = saved.id
                unsavedHistory.removeAll { $0 === pending }
                if let id = pending.recoveryID { recoveries.removeAll { $0.info.id == id } }
            }
            historyStorageError = nil
            saidHistoryIsUnsaved = false
        } catch {
            historyStorageError = String(localized: "History could not be saved. Your unsaved dictations remain in memory.", bundle: .module) + " " + error.localizedDescription
        }
    }

    /// A menu opened before the next recording must never copy its result, or
    /// offer an earlier success in place of a failed or cancelled dictation.
    public var copyableDictationID: UUID? {
        guard !isBusy, !isFinishingDelivery, !isSavingHistory, generation == lastOutcomeGeneration,
              let lastOutcome, !lastOutcome.final.isEmpty else { return nil }
        return generation
    }

    public func copyLastDictation(_ id: UUID) async {
        guard copyableDictationID == id else { return }
        await inserter.waitForPendingReceiver()
        guard !Task.isCancelled, copyableDictationID == id, let lastOutcome else { return }
        let result = inserter.copyOnly(lastOutcome.final, notice: TextInserter.copiedNotice, requiresAttention: false)
        if let notice = result.notice {
            set(.notice(notice, requiresAttention: result.noticeRequiresAttention))
            resetLater(after: 3)
        }
    }

    /// Deleting an individual History entry also retires its in-memory shortcut.
    public func didDeleteDictation(_ id: Int64) {
        guard lastSavedRecordID == id, unsavedHistory.isEmpty else { return }
        lastSavedRecordID = nil
        lastOutcome = nil
    }

    /// Freeze every entry point before deletion. Existing writes must finish
    /// first; setting the flag is synchronous on the same actor as those starts.
    /// `reason` replaces the generic cleanup message shown for a rejected
    /// shortcut, e.g. when another running copy holds the data lease.
    public func beginDataMaintenance(reason: String? = nil) throws {
        guard !isCapturingMeeting, !isProcessingMedia, !state.isBusy, recordingRequest == nil, !isSavingHistory,
              !isFinishingDelivery else { throw CleanupError.busy }
        isMaintainingData = true
        maintenanceReason = reason
        generation = UUID()
        discardRefinementPreparation()
        stopRequestedAt = nil
        resetTask?.cancel()
        audioRevision += 1
    }

    public func endDataMaintenance() {
        isMaintainingData = false
        maintenanceReason = nil
    }

    /// Failed writes can remain in memory after the delivery task has ended.
    public var hasUnsavedDictations: Bool { !unsavedHistory.isEmpty }

    /// The caller bounds this wait. Retry once if the first write failed.
    /// Concurrent saves share the same queue and remove only committed entries.
    public func finishDeliveryForQuit() async {
        await finishPendingDelivery(flushClipboard: true)
        if !Task.isCancelled, hasUnsavedDictations { await retryHistorySave() }
    }

    /// Delivered dictations still saving history or restoring the clipboard.
    public var hasPendingDelivery: Bool { isFinishingDelivery || isSavingHistory || inserter.hasPendingClipboardRestoration }

    /// Waits for delivered dictations to reach history. Quit passes
    /// `flushClipboard` to restore the displaced clipboard without the delay;
    /// delivery is already confirmed, so the receiver has read the transcript.
    public func finishPendingDelivery(flushClipboard: Bool = false) async {
        await inserter.finishClipboardRestoration(immediately: flushClipboard)
        while let tail = deliveryTail { await tail.value }
        if let historySaveTask { await historySaveTask.value }
    }

    public func prepareDataRemoval(_ scope: DataCleanupScope) async throws {
        guard isMaintainingData else { throw CleanupError.busy }
        if scope == .history {
            // Pending text must not reappear on Save Retry. Retain its audio as
            // a detached asset before discarding the pending transcript.
            while let pending = unsavedHistory.first {
                if let samples = pending.samples, !samples.isEmpty {
                    guard let history else { throw CleanupError.storageUnavailable }
                    let createdAt = pending.record.createdAt
                    _ = try await Task.detached {
                        try history.saveRecording(samples: samples, createdAt: createdAt)
                    }.value
                }
                unsavedHistory.removeFirst()
            }
            recoveries = recoveries.map { saved in
                var saved = saved
                saved.context = .empty; saved.target = nil
                // A retry is a new request, so its text belongs in History again. Its old
                // destination is gone, and only History's own sheet shows a review.
                saved.savesOnly = !saved.reviewOnly
                return saved
            }
        } else if scope.removesHistory {
            unsavedHistory = []
        } else {
            for pending in unsavedHistory { pending.samples = nil }
        }
        if scope.removesAudio { recoveries = []; retryingRecovery = nil }
        if scope.removesHistory {
            lastSavedRecordID = nil; lastOutcomeGeneration = nil
            lastOutcome = nil; reviewOutcome = nil; lastIssue = nil; historyStorageError = nil
        }
        audioStorageError = nil
        stopPreview()
        levelHistory = []
    }

    public func closeHistoryForReset() async throws {
        guard isMaintainingData else { throw CleanupError.busy }
        if let history { try await Task.detached { try history.close() }.value }
        historyStore = nil
    }
}

#endif
