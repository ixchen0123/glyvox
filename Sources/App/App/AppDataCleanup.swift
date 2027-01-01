import AppKit
import GlyvoxControl
import GlyvoxCore
import Observation

/// What Reset changes outside the data folder. Isolated containers do nothing here, and tests pass
/// their own, so neither ever reaches this Mac's caches, Keychain, preferences or permissions.
struct ResetActions: Sendable {
    var removeCaches: @Sendable () throws -> Void
    var removeKeys: @Sendable () throws -> Void
    var resetPreferences: @MainActor @Sendable () async throws -> Void
    var resetPermissions: @Sendable () async throws -> Void
    /// Another build of the app that shares the data and may not take the lease.
    var otherCopyIsRunning: @MainActor @Sendable () -> Bool

    static let none = ResetActions(removeCaches: {}, removeKeys: {}, resetPreferences: {}, resetPermissions: {}, otherCopyIsRunning: { false })
    static let system = ResetActions(
        removeCaches: { try AppResetAdapters.removeAppCaches() },
        removeKeys: { try AppResetAdapters.removeProviderCredentials() },
        resetPreferences: { try await PreferenceReset().run(AppResetAdapters.preferenceDomains) },
        resetPermissions: { try await AppResetAdapters.resetPermissions(bundleID: Bundle.main.bundleIdentifier ?? "") },
        otherCopyIsRunning: {
            NSWorkspace.shared.runningApplications.contains {
                $0.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
                AppResetAdapters.preferenceDomains.contains($0.bundleIdentifier ?? "")
            }
        })
}

extension DataCleanupScope {
    /// The steps of `performCleanup`, in order.
    var stepIDs: [String] {
        ["pending", "history", "transcriptionQueue"] + (removesAudio ? ["meetingDrafts"] : [])
            + (self == .reset ? ["cloudCopies", "models", "files", "caches", "keys", "settings", "loginItem", "permissions"] : [])
    }
}

/// From choosing a cleanup in Settings to the answer: counts first, asks, and deletes only what was
/// confirmed. It outlives the page, so Retry still knows what failed (AD-331).
@MainActor @Observable
final class DataCleanupRequest {
    private(set) var scope: DataCleanupScope?
    private(set) var preview: CleanupPreview?
    private(set) var isLoading = false
    private(set) var error: String?
    var isConfirming = false
    /// Counting, or waiting for the answer. Unlike `isConfirming`, true until the answer has arrived.
    var isAsking: Bool { isLoading || preview != nil }
    /// Tests make counting fail.
    @ObservationIgnored var loadPreview: @MainActor (AppContainer, DataCleanupScope) async throws -> CleanupPreview = {
        try await $0.cleanupPreview(allowUnavailable: $1 == .reset)
    }

    func ask(_ scope: DataCleanupScope, in app: AppContainer) async {
        guard !isLoading, app.canStartCleanup else { return }
        self.scope = scope; preview = nil; isLoading = true; error = nil
        app.navigation.isConfirmingCleanup = true
        defer { isLoading = false }
        do {
            let preview = try await loadPreview(app, scope)
            // The page was left meanwhile.
            guard self.scope == scope else { return }
            self.preview = preview
            isConfirming = true
        } catch {
            guard self.scope == scope else { return }
            self.error = error.localizedDescription
            app.navigation.isConfirmingCleanup = false
        }
    }

    func cancel(in app: AppContainer) {
        if error == nil { scope = nil }
        preview = nil
        isConfirming = false
        app.navigation.isConfirmingCleanup = false
    }

    /// The alert has already closed itself, so `isConfirming` says nothing here.
    func confirm(in app: AppContainer) async {
        guard let scope, preview != nil else { return }
        cancel(in: app)
        await app.performCleanup(scope)
    }

    /// What Retry asks for again: the count that failed, or the cleanup that could not begin.
    func retryScope(in app: AppContainer) -> DataCleanupScope? { error == nil ? app.cleanup.refusedScope : scope }
}

private struct HistoryNotOpen: LocalizedError {
    var errorDescription: String? { String(localized: "History could not be opened. Check available disk space, then retry.") }
}

extension AppContainer {
    var cleanupRecoveryKeyReferences: [String] {
        guard cleanup.pendingScope != nil, cleanup.error != nil, !cleanup.isRunning,
              history != nil else { return [] }
        return media?.cleanupKeyReferences ?? []
    }

    func cleanupPreview(allowUnavailable: Bool = false) async throws -> CleanupPreview {
        // Dictations may still wait for History in memory, so Retry opens it instead of asking to
        // reopen Glyvox, which would lose them (AD-345).
        if history == nil { await pipeline.retryHistorySave() }
        guard let history else {
            guard allowUnavailable else { throw HistoryNotOpen() }
            let directory = dataDirectory
            return try await Task.detached {
                CleanupPreview(dictationCount: 0, transcriptCount: 0, recordingCount: 0,
                               audioBytes: try ManagedDataFiles.audioBytes(in: directory),
                               managedBytes: try ManagedDataFiles.bytes(in: directory), countsAvailable: false)
            }.value
        }
        return try await Task.detached { try history.cleanupPreview() }.value
    }

    /// The coordinator holds the UI/pipeline fence until cleanup succeeds.
    /// The app retains its exclusive data lease for its entire lifetime.
    func performCleanup(_ scope: DataCleanupScope) async {
        let directory = dataDirectory
        let actions = resetActions
        /// Reset deletes the whole folder in a later step, which fails if anything stays. What only
        /// empties the same files first must not hold it up, or a damaged database could never go.
        @Sendable func unlessReset(_ work: () throws -> Void) throws {
            do { try work() } catch {
                guard scope == .reset else { throw error }
                AppContainer.log.error("left to the removal of the data folder: \(String(reflecting: type(of: error)), privacy: .public)")
            }
        }
        var steps: [DataCleanupCoordinator.Step] = [
            .init("pending", title: String(localized: "Clearing recovery data")) {
                try await self.pipeline.prepareDataRemoval(scope)
                // Not waited for: what cannot be deleted now stays listed and is tried again.
                if scope != .reset { Task { [cloudCopies = self.cloudCopies] in await cloudCopies.deleteNow() } }
            },
            .init("history", title: scope.title) {
                guard let history = self.history else {
                    if scope == .reset { return } // Reset can remove an unreadable database after closing.
                    throw CleanupError.storageUnavailable
                }
                try await Task.detached {
                    try unlessReset {
                        switch scope {
                        case .history: try history.deleteHistoryKeepingAudio()
                        case .audio: try history.deleteAllAudio()
                        case .historyAndAudio, .reset: try history.deleteAll()
                        }
                    }
                }.value
                if scope.removesHistory { self.navigation.drafts.forgetTranscripts() }
                // AD-104 counts name the apps dictated into; they go with History.
                if scope != .audio, let metrics = self.pipeline.metrics {
                    do { try await metrics.clear() } catch { try unlessReset { throw error } }
                }
            },
            // After History, whose audio and transcripts waiting files point to.
            .init("transcriptionQueue", title: String(localized: "Clearing recovery data")) {
                try unlessReset { try self.mediaQueue?.removeContent(history: scope.removesHistory, audio: scope.removesAudio) }
            }
        ]
        if scope != .history {
            steps.append(.init("meetingDrafts", title: String(localized: "Removing interrupted recording audio")) {
                try await Task.detached {
                    try unlessReset {
                        // A command that ended early leaves its copy of a recording here.
                        try ControlStaging(directory: ControlPaths(dataDirectory: directory).staging).removeAll()
                        try MeetingAudioStore.removeDrafts(in: directory)
                    }
                }.value
                self.meeting?.refreshDrafts()
            })
        }
        if scope == .reset {
            steps += [
                // The last chance: the next steps remove this list and the keys it needs.
                .init("cloudCopies", title: String(localized: "Clearing recovery data")) {
                    // A cancelled request may still be letting go of its copy, and after this list is
                    // closed only that request could delete it (AD-423).
                    try? await OperationDeadline.run(seconds: 5) { [factory = self.factory] in await factory.endOnlineRequests() }
                    self.cleanup.notes.copiesLeft = await self.cloudCopies.finishForReset()
                },
                .init("models", title: String(localized: "Unloading models")) {
                    try await self.models.prepareForDataReset()
                },
                .init("files", title: String(localized: "Removing app files")) {
                    try await self.pipeline.closeHistoryForReset()
                    try await Task.detached { try ManagedDataFiles.resetContents(in: directory) }.value
                },
                .init("caches", title: String(localized: "Removing app caches")) {
                    try await Task.detached { try actions.removeCaches() }.value
                },
                .init("keys", title: String(localized: "Removing provider keys")) {
                    try await Task.detached { try actions.removeKeys() }.value
                },
                .init("settings", title: String(localized: "Resetting preferences")) {
                    try await actions.resetPreferences()
                },
                .init("loginItem", title: String(localized: "Removing login item")) {
                    try self.loginItem.remove()
                },
                .init("permissions", title: String(localized: "Resetting app permissions")) {
                    try await actions.resetPermissions()
                }
            ]
        }
        await cleanup.execute(scope, prepare: {
            // Let a delivered dictation finish saving before checking for work.
            await self.pipeline.finishPendingDelivery()
            // A batch never blocks a cleanup: it stops at its last checkpoint
            // before anything looks for work in progress or removes staging files.
            await self.mediaQueue?.beginDataMaintenance()
            let isDownloading = await self.modelDownloader.isBusy
            guard !isDownloading, !self.downloads.isBusy, (!self.pipeline.isBusy || self.pipeline.isMaintainingData), !self.pipeline.isSavingHistory, !self.pipeline.isFinishingDelivery else { throw CleanupError.busy }
            // The recording would be gone if the copy then failed.
            guard !scope.removesAudio || self.audioExports.items.isEmpty else { throw CleanupError.savingAudio }
            guard !actions.otherCopyIsRunning() else { throw CleanupError.otherInstance }
            guard self.dataLease?.holdsLease == true else { throw CleanupError.otherInstance }
            // Repeat this idempotent preparation on resume: older journals did
            // not prepare remote resources. Retained IDs must be cleaned before
            // any remaining deletion. A closed reset store has no IDs to read.
            if self.history != nil {
                // Without these two, the provider's copies and the queue's files would stay unsaid (AD-345).
                guard let media = self.media, self.mediaQueue != nil else { throw CleanupError.storageUnavailable }
                // Only now: until the checks above, it may wait for a job of the window's that takes hours.
                await self.finishedTranscriptsTask?.value
                try await media.prepareCleanup(resuming: self.cleanup.pendingScope != nil, removesDatabase: scope == .reset)
                if media.remoteCopyMayRemain { self.cleanup.notes.sonioxMayKeepAudio = true }
            } else if scope == .reset, HistoryStore.mayNameRemoteCopies(in: directory) { self.cleanup.notes.sonioxMayKeepAudio = true }
            try self.pipeline.beginDataMaintenance()
            self.hotkeys.suspended = true
        }, steps: steps, finish: { _ in self.resumeAfterCleanup() })
    }

    /// Gives up a cleanup that cannot be finished: what is still there stays, and Glyvox works again.
    func stopCleanup() {
        cleanup.stop()
        resumeAfterCleanup()
    }

    private func resumeAfterCleanup() {
        NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
        guard !cleanup.blocksWork, dataLease?.holdsLease == true else { return }
        pipeline.endDataMaintenance()
        hotkeys.suspended = false
        refreshModelBusyState()
        models.start()
        mediaQueue?.endDataMaintenance()
        // Held back at launch by an interrupted cleanup.
        if hasStarted { startDataUpkeep() }
    }
}
