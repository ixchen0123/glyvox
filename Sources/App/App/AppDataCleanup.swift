import AppKit
import GlyvoxCore

extension AppContainer {
    var cleanupRecoveryKeyReferences: [String] {
        guard cleanup.pendingScope != nil, cleanup.error != nil, !cleanup.isRunning,
              history != nil else { return [] }
        return media?.cleanupKeyReferences ?? []
    }

    func cleanupPreview(allowUnavailable: Bool = false) async throws -> CleanupPreview {
        guard let history else {
            guard allowUnavailable else { throw CleanupError.storageUnavailable }
            let directory = dataDirectory
            return try await Task.detached {
                CleanupPreview(historyCount: 0, recordingCount: 0,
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
                    switch scope {
                    case .history: try history.deleteHistoryKeepingAudio()
                    case .audio: try history.deleteAllAudio()
                    case .historyAndAudio, .reset: try history.deleteAll()
                    }
                }.value
                // AD-104 counts name the apps dictated into; they go with History.
                if scope != .audio { await self.pipeline.metrics?.clear() }
            },
            // After History, whose audio and transcripts waiting files point to.
            .init("transcriptionQueue", title: String(localized: "Clearing recovery data")) {
                try self.mediaQueue?.removeContent(history: scope.removesHistory, audio: scope.removesAudio)
            }
        ]
        if scope != .history {
            steps.append(.init("meetingDrafts", title: String(localized: "Removing interrupted recording audio")) {
                try await Task.detached { try MeetingAudioStore.removeDrafts(in: directory) }.value
                self.meeting?.refreshDrafts()
            })
        }
        if scope == .reset {
            steps += [
                // The last chance: the next steps remove this list and the keys it needs.
                .init("cloudCopies", title: String(localized: "Clearing recovery data")) {
                    self.cloudCopiesLeft = await self.cloudCopies.finishForReset()
                },
                .init("models", title: String(localized: "Unloading models")) {
                    try await self.models.prepareForDataReset()
                },
                .init("files", title: String(localized: "Removing app files")) {
                    try await self.pipeline.closeHistoryForReset()
                    try await Task.detached { try ManagedDataFiles.resetContents(in: directory) }.value
                },
                .init("caches", title: String(localized: "Removing app caches")) {
                    guard !self.isolatedData else { return }
                    try await Task.detached { try AppResetAdapters.removeAppCaches() }.value
                },
                .init("keys", title: String(localized: "Removing provider keys")) {
                    guard !self.isolatedData else { return }
                    try await Task.detached { try AppResetAdapters.removeProviderCredentials() }.value
                },
                .init("settings", title: String(localized: "Resetting preferences")) {
                    guard !self.isolatedData else { return }
                    AppResetAdapters.resetPreferences(in: .standard, domains: AppResetAdapters.preferenceDomains)
                },
                .init("loginItem", title: String(localized: "Removing login item")) {
                    try self.loginItem.remove()
                },
                .init("permissions", title: String(localized: "Resetting app permissions")) {
                    guard !self.isolatedData else { return }
                    try await AppResetAdapters.resetPermissions(bundleID: Bundle.main.bundleIdentifier ?? "")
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
            if !self.isolatedData {
                let siblings = NSWorkspace.shared.runningApplications.filter {
                    $0.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
                    AppResetAdapters.preferenceDomains.contains($0.bundleIdentifier ?? "")
                }
                guard siblings.isEmpty else { throw CleanupError.otherInstance }
            }
            guard self.dataLease?.holdsLease == true else { throw CleanupError.otherInstance }
            // Repeat this idempotent preparation on resume: older journals did
            // not prepare remote resources. Retained IDs must be cleaned before
            // any remaining deletion. A closed reset store has no IDs to read.
            if self.history != nil { try await self.media?.prepareCleanup(resuming: self.cleanup.pendingScope != nil) }
            try self.pipeline.beginDataMaintenance()
            self.hotkeys.suspended = true
        }, steps: steps, finish: { succeeded in
            NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
            if !self.cleanup.blocksWork && self.cleanup.finishedScope != .reset {
                if self.dataLease?.holdsLease == true {
                    self.pipeline.endDataMaintenance()
                    self.hotkeys.suspended = false
                    self.refreshModelBusyState()
                    self.models.start()
                    self.mediaQueue?.endDataMaintenance()
                }
            }
        })
    }
}
