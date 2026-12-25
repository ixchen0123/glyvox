import GlyvoxCore
import Foundation
import Observation

@MainActor @Observable
final class MeetingSourceSelection {
    var selectedID: Int32?
    private(set) var selectedBundleID: String?
    private(set) var selectedName = String(localized: "All Apps")
    private(set) var sources: [MeetingAudioSource] = []
    private(set) var loading = false
    private(set) var issue: String?
    private(set) var loaded = false
    @ObservationIgnored var provider: @Sendable () async throws -> [MeetingAudioSource] = { try await MeetingCaptureSession.sources() }
    @ObservationIgnored private var generation = UUID()
    var unavailable: Bool { loaded && selectedID != nil && !sources.contains { $0.id == selectedID } }

    func select(_ source: MeetingAudioSource?) {
        selectedID = source?.id
        selectedBundleID = source?.bundleID
        selectedName = source?.name ?? String(localized: "All Apps")
    }
    /// FaceTime or Phone that quits while chosen is unavailable at once, not only when the list is read again.
    func update(runningCallApps: Set<String>) {
        guard loaded, let id = selectedBundleID, CallApp.matches(id), !runningCallApps.contains(id) else { return }
        sources.removeAll { $0.id == selectedID }
    }
    func load() async {
        let token = UUID(); generation = token
        loading = true; issue = nil
        defer { if generation == token { loading = false } }
        do {
            let found = try await provider()
            try Task.checkCancellation()
            guard generation == token else { return }
            sources = found; loaded = true
        } catch {
            guard generation == token, !(error is CancellationError) else { return }
            issue = MeetingError.notListed(error)
        }
    }
}
