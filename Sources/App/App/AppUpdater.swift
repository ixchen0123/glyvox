import AppKit
import Combine
import Observation
import Sparkle
import os

/// Owns Sparkle's lifetime. Sparkle owns persistence and scheduling; these
/// observed values only keep SwiftUI in sync with its settings and dialogs.
@MainActor
@Observable
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    /// What the updater asks outside itself, so its fixture needs no network, window or waiting.
    struct Surroundings {
        /// A check or an open update window; Sparkle ignores new checks meanwhile, without calling back.
        var isChecking: @MainActor (SPUUpdater) -> Bool = { $0.sessionInProgress }
    }

    // The updater fixture compiles this file independently of GlyvoxCore.
    private static let log = Logger(subsystem: "com.ixchen.glyvox", category: "updates")

    private(set) var isStarted = false
    private(set) var startupError: String?
    private(set) var automaticallyChecksForUpdates = false
    private(set) var automaticallyDownloadsUpdates = false
    private(set) var lastCheckedAt: Date?
    private var sparkleCanCheck = false

    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var observations = Set<AnyCancellable>()
    @ObservationIgnored private var pendingRelaunch: Task<Void, Never>?
    @ObservationIgnored private var lookup: CheckedContinuation<Lookup, Never>?
    /// The version the check in progress found, whose window may still be open.
    @ObservationIgnored private var versionInSession: String?
    @ObservationIgnored private let surroundings: Surroundings
    @ObservationIgnored private let isDictating: @MainActor () -> Bool

    init(surroundings: Surroundings = Surroundings(), isDictating: @escaping @MainActor () -> Bool) {
        self.surroundings = surroundings
        self.isDictating = isDictating
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in self?.sparkleCanCheck = $0 }.store(in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] in self?.automaticallyChecksForUpdates = $0 }.store(in: &observations)
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .sink { [weak self] in self?.automaticallyDownloadsUpdates = $0 }.store(in: &observations)
        updater.publisher(for: \.lastUpdateCheckDate)
            .sink { [weak self] in self?.lastCheckedAt = $0 }.store(in: &observations)
    }

    var canCheckForUpdates: Bool { isStarted && sparkleCanCheck && !isDictating() }

    var versionLabel: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return String(localized: "Version \(info["CFBundleShortVersionString"] as? String ?? "—") (\(info["CFBundleVersion"] as? String ?? "—"))")
    }

    /// Called only on a normal app launch, never by offscreen renders or self-tests.
    func start() {
        guard Bundle.main.object(forInfoDictionaryKey: "GlyvoxDistribution") as? String != "community" else {
            startupError = String(localized: "Self-built editions update from source.")
            return
        }
        guard Bundle.main.bundleIdentifier != "com.ixchen.glyvox.debug" else {
            startupError = String(localized: "Development builds do not install public releases.")
            return
        }
        guard !isStarted else { return }
        do {
            try controller.updater.start()
            isStarted = true
            startupError = nil
            Self.log.notice("updater started")
        } catch {
            startupError = String(localized: "Updates are unavailable in this build.")
            // As LogText.code, which this file cannot use.
            let error = error as NSError
            Self.log.error("updater could not start: \(error.domain, privacy: .public) \(error.code)")
        }
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }

    enum Lookup: Sendable { case found(version: String), none, busy, failed }

    /// Looks for a newer version without showing Sparkle's window. While that window is open the
    /// answer is the version it shows.
    func lookForUpdate() async -> Lookup {
        guard isStarted, lookup == nil else { return .busy }
        if surroundings.isChecking(controller.updater) { return versionInSession.map { .found(version: $0) } ?? .busy }
        guard canCheckForUpdates else { return .busy }
        return await withCheckedContinuation { continuation in
            lookup = continuation
            controller.updater.checkForUpdateInformation()
        }
    }

    private func finishLookup(_ result: Lookup) {
        lookup?.resume(returning: result)
        lookup = nil
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        versionInSession = item.displayVersionString
        finishLookup(.found(version: item.displayVersionString))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) { finishLookup(.none) }

    /// Every cycle ends here, so a failed lookup never waits forever.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        versionInSession = nil
        finishLookup(error == nil ? .none : .failed)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        controller.updater.automaticallyDownloadsUpdates = enabled
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard !isDictating() else {
            throw NSError(domain: "com.ixchen.glyvox.updates", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Finish dictating before checking for updates.")])
        }
    }

    /// A download can finish after a new dictation starts. Defer the restart
    /// until its text has been inserted; AppDelegate still performs model cleanup.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard isDictating() else { return false }
        pendingRelaunch?.cancel()
        pendingRelaunch = Task { [weak self] in
            while let self, self.isDictating(), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, self != nil else { return }
            installHandler()
        }
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        pendingRelaunch?.cancel()
        pendingRelaunch = nil
    }
}
