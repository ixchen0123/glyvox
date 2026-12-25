import AppKit
import Combine
import Network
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
        /// What Glyvox works on while it is busy, as a sentence.
        var work: @MainActor () -> String? = { nil }
        var defaults = UserDefaults.standard
        var now: @MainActor () -> Date = { Date() }
        var checkInBackground: @MainActor (SPUUpdater) -> Void = { $0.checkForUpdatesInBackground() }
        /// How long Glyvox stays idle and online before it makes up for a missed check.
        var settle: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(10)) }
        /// Says whether the Mac has a network, now and after each change, until the returned closure is called.
        var watchNetwork: @MainActor (@escaping @MainActor @Sendable (Bool) -> Void) -> @MainActor () -> Void = { changed in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                let online = path.status == .satisfied
                MainActor.assumeIsolated { changed(online) }
            }
            monitor.start(queue: .main)
            return { monitor.cancel() }
        }
        /// Explains above Sparkle's window why the restart waits, until the returned closure is called.
        var explainWaiting: @MainActor (_ message: String) -> @MainActor () -> Void = { AppUpdater.explainWaiting($0) }
    }

    /// When the feed last answered. Sparkle's own date also moves when a check was refused or failed.
    static let lastCheckedKey = "updates.lastCheckedAt"

    // The updater fixture compiles this file independently of GlyvoxCore.
    private static let log = Logger(subsystem: "com.ixchen.glyvox", category: "updates")

    private(set) var isStarted = false
    private(set) var startupError: String?
    private(set) var automaticallyChecksForUpdates = false
    private(set) var automaticallyDownloadsUpdates = false
    private(set) var lastCheckedAt: Date?
    private var sparkleCanCheck = false
    /// The newer version the menu offers. A check in the background only notes it: Sparkle would open
    /// its window behind the app in use, and count that check as running until someone closes it.
    private(set) var reminder: Reminder?
    /// The version whose mark on the menu-bar icon has done its work.
    private var seenVersion: String?

    /// The person chose to install, and Glyvox restarts once its work is done.
    private(set) var isWaitingToRelaunch = false

    struct Reminder: Equatable {
        var version: String
        /// Sparkle has it ready and installs it when Glyvox quits.
        var isDownloaded = false
    }

    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var observations = Set<AnyCancellable>()
    @ObservationIgnored private var pendingRelaunch: Task<Void, Never>?
    @ObservationIgnored private var closeExplanation: (@MainActor () -> Void)?
    @ObservationIgnored private var lookup: CheckedContinuation<Lookup, Never>?
    /// The version the check in progress found, whose window may still be open.
    @ObservationIgnored private var versionInSession: String?
    @ObservationIgnored private var currentCheck = SPUUpdateCheck.updates
    /// A check that got no answer and still has to be made up for.
    @ObservationIgnored private var missedCheck = false
    @ObservationIgnored private var isCatchingUp = false
    @ObservationIgnored private var hasNetwork = false
    @ObservationIgnored private var stopWatchingNetwork: (@MainActor () -> Void)?
    @ObservationIgnored private var catchUp: Task<Void, Never>?
    @ObservationIgnored private let surroundings: Surroundings
    @ObservationIgnored private let isDictating: @MainActor () -> Bool

    init(surroundings: Surroundings = Surroundings(), isDictating: @escaping @MainActor () -> Bool) {
        self.surroundings = surroundings
        self.isDictating = isDictating
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in self?.sparkleCanCheck = $0 }.store(in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] in self?.automaticallyChecksForUpdates = $0 }.store(in: &observations)
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .sink { [weak self] in self?.automaticallyDownloadsUpdates = $0 }.store(in: &observations)
        lastCheckedAt = surroundings.defaults.object(forKey: Self.lastCheckedKey) as? Date ?? updater.lastUpdateCheckDate
    }

    /// The icon carries a mark until someone has opened the update; a later version brings it back.
    /// A downloaded one needs nobody.
    var marksMenuBarIcon: Bool { reminder.map { !$0.isDownloaded && $0.version != seenVersion } ?? false }

    var canCheckForUpdates: Bool { isStarted && sparkleCanCheck && !isDictating() }

    /// Why Check for Updates… is off while Glyvox works.
    var busyNote: String? {
        guard isStarted, isDictating(), let work = surroundings.work() else { return nil }
        return String(localized: "\(work) You can check for updates when that ends.",
                      comment: "The argument is a full sentence, such as “Glyvox is recording audio.”")
    }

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
        // The date known before Glyvox kept its own: Sparkle moves its date even when a check fails.
        if let lastCheckedAt, surroundings.defaults.object(forKey: Self.lastCheckedKey) == nil {
            surroundings.defaults.set(lastCheckedAt, forKey: Self.lastCheckedKey)
        }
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

    #if DEBUG
    /// Shows what a started updater shows, without checking anything.
    func preview(_ reminder: Reminder? = nil, isWaitingToRelaunch: Bool = false) {
        self.isWaitingToRelaunch = isWaitingToRelaunch
        isStarted = true
        sparkleCanCheck = true
        self.reminder = reminder
    }
    #endif

    /// Looks again even when a version is already known, so what installs is the newest one.
    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        seenVersion = reminder?.version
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
        let version = item.displayVersionString
        versionInSession = version
        finishLookup(.found(version: version))
        switch currentCheck {
        case .updates:
            // Its window is about to open in front.
            reminder = Reminder(version: version)
            seenVersion = version
        case .updateInformation where reminder?.isDownloaded != true:
            // `glyvox updates check` also puts off the daily check, so the person must see what it found.
            // An update that is ready installs first, so its item stays.
            reminder = Reminder(version: version)
        default: break
        }
    }

    /// Also when the only newer version was skipped. One that is ready still installs.
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        if reminder?.isDownloaded != true { reminder = nil }
        finishLookup(.none)
    }

    /// Ends a check in the background once it found a version, without a window or an error, and leaves
    /// Sparkle's daily checks running. With automatic downloads on, Sparkle goes on to fetch it.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard updateCheck == .updatesInBackground, !automaticallyDownloadsUpdates else { return }
        reminder = Reminder(version: item.displayVersionString)
        throw Self.error(Self.remindedCode, "The menu shows this version instead.")
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        choiceMade(choice)
    }

    /// Leaves the installation to quitting, as Sparkle does by itself, and says so in the menu.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        reminder = Reminder(version: item.displayVersionString, isDownloaded: true)
        return false
    }

    /// Sparkle shows an update, or leaves that to the menu when nobody asked for it.
    func updateShown(version: String, isDownloaded: Bool, userInitiated: Bool) {
        reminder = Reminder(version: version, isDownloaded: isDownloaded)
        if userInitiated { seenVersion = version }
    }

    /// Reminding later keeps the menu item, without the mark on the icon.
    func choiceMade(_ choice: SPUUserUpdateChoice) {
        if choice == .skip { reminder = nil }
    }

    private static let errorDomain = "com.ixchen.glyvox.updates"
    private static let busyCode = 1
    private static let remindedCode = 2

    /// Only Sparkle's log shows these.
    private static func error(_ code: Int, _ description: String) -> NSError {
        NSError(domain: errorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: description])
    }

    /// Every cycle ends here, so a failed lookup never waits forever.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        versionInSession = nil
        finishLookup(error == nil ? .none : .failed)
        let wasCatchingUp = isCatchingUp
        isCatchingUp = false
        if !wasCatchingUp, let error, Self.gotNoAnswer(error) { noteMissedCheck() }
        // Sparkle schedules its next check after this returns, so nothing may start here.
        workChanged()
    }

    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) { feedAnswered() }

    /// This check counts, whatever follows.
    func feedAnswered() {
        let now = surroundings.now()
        lastCheckedAt = now
        surroundings.defaults.set(now, forKey: Self.lastCheckedKey)
        forgetMissedCheck()
    }

    // MARK: Missed checks

    /// Glyvox was busy, or the feed could not be reached. Sparkle would wait a whole day.
    private static func gotNoAnswer(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == errorDomain && error.code == busyCode
            || error.domain == SUSparkleErrorDomain && error.code == Int(SUError.downloadError.rawValue)
    }

    private func noteMissedCheck() {
        guard automaticallyChecksForUpdates, !missedCheck else { return }
        missedCheck = true
        stopWatchingNetwork = surroundings.watchNetwork { [weak self] online in
            guard let self, self.missedCheck else { return }
            self.hasNetwork = online
            self.workChanged()
        }
    }

    private func forgetMissedCheck() {
        missedCheck = false
        hasNetwork = false
        stopWatchingNetwork?()
        stopWatchingNetwork = nil
        catchUp?.cancel()
        catchUp = nil
    }

    /// Work began or ended, or the network changed. A missed check is made up for once Glyvox has
    /// been idle and online for a while; when that fails too, the next daily check has to do.
    func workChanged() {
        guard missedCheck, hasNetwork, !isDictating() else {
            catchUp?.cancel()
            catchUp = nil
            return
        }
        guard catchUp == nil else { return }
        catchUp = Task { [weak self, settle = surroundings.settle] in
            do { try await settle() } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.catchUp = nil
            // Sparkle would ignore it during another check, whose end calls this again.
            guard !self.isDictating(), !self.surroundings.isChecking(self.controller.updater) else { return }
            self.forgetMissedCheck()
            self.isCatchingUp = true
            self.surroundings.checkInBackground(self.controller.updater)
        }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
        if !enabled { forgetMissedCheck() }
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        controller.updater.automaticallyDownloadsUpdates = enabled
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        currentCheck = updateCheck
        guard !isDictating() else {
            throw Self.error(Self.busyCode, "Glyvox is busy.")
        }
    }

    /// Defers the restart until the dictation, recording or transcription is done and says so, since
    /// Sparkle's own window only stops moving. AppDelegate still performs model cleanup.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard isDictating() else { return false }
        stopWaiting()
        isWaitingToRelaunch = true
        pendingRelaunch = Task { [weak self] in
            self?.explainWaiting()
            while let self, self.isDictating(), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, let self else { return }
            self.stopWaiting()
            installHandler()
        }
        return true
    }

    private func explainWaiting() {
        guard !Task.isCancelled, isDictating() else { return }
        let work = surroundings.work() ?? ""
        closeExplanation = surroundings.explainWaiting(
            String(localized: "\(work) When that ends, Glyvox installs the update and opens again.",
                   comment: "The argument is a full sentence, such as “Glyvox is recording audio.”"))
    }

    private func stopWaiting() {
        pendingRelaunch?.cancel()
        pendingRelaunch = nil
        isWaitingToRelaunch = false
        closeExplanation?()
        closeExplanation = nil
    }

    /// A sheet rather than a modal alert, which would hold up quitting. Without a window of Sparkle's
    /// the menu alone says that the update waits.
    private static func explainWaiting(_ message: String) -> @MainActor () -> Void {
        let sparkle = Bundle(for: SPUUpdater.self)
        guard let window = NSApp.windows.first(where: { window in
            window.isVisible && window.attachedSheet == nil && window.windowController.map { Bundle(for: type(of: $0)) == sparkle } == true
        }) else { return {} }
        let alert = NSAlert()
        alert.messageText = String(localized: "Glyvox will update when this finishes")
        alert.informativeText = message
        alert.window.preventsApplicationTerminationWhenModal = false
        alert.beginSheetModal(for: window)
        return { if let parent = alert.window.sheetParent { parent.endSheet(alert.window) } }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) { stopWaiting() }
}

/// Sparkle opens its window by itself for an update that has waited a week to be installed, and for one
/// it may not download alone. The menu offers those too, and opens that window when chosen.
extension AppUpdater: @MainActor SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        updateShown(version: update.displayVersionString, isDownloaded: state.stage == .installing, userInitiated: state.userInitiated)
    }
}
