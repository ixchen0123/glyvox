// Compiled with AppUpdater.swift into an isolated app by verify-updater.py.
import AppKit
import Sparkle

@MainActor
final class Verification: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    var controller: SPUStandardUpdaterController!
    var finished = false
    var failure: Error?
    var foundVersion: String?
    var cleanupFinished = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                if CommandLine.arguments.last == "policy" {
                    try await verifyPolicy()
                } else if CommandLine.arguments.last == "newer-feed" {
                    try await verifyNewerFeed()
                } else if CommandLine.arguments.last == "installed" {
                    try require(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "2", "Relaunch used the old version")
                    let service = AppUpdater { false }
                    service.start()
                    try require(service.isStarted && service.automaticallyChecksForUpdates && service.automaticallyDownloadsUpdates,
                                "Updater settings did not survive installation")
                } else if ["install", "tampered-download"].contains(CommandLine.arguments.last!) {
                    try await verifyInstallation()
                } else {
                    try await verifyFeed()
                }
                print("PASS: \(CommandLine.arguments.last!)")
                exit(0)
            } catch {
                fputs("FAIL: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard CommandLine.arguments.last == "install", !cleanupFinished else { return .terminateNow }
        // Exercise the same cancel-then-terminate handshake as Glyvox's
        // asynchronous model cleanup, without loading real models in this fixture.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            cleanupFinished = true
            print("PASS: asynchronous cleanup before installation")
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }

    func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw failed(message) }
    }

    /// Sparkle itself, with a feed that moves on while the first version waits in the menu.
    func verifyNewerFeed() async throws {
        OffscreenWindows.start()
        var updater: SPUUpdater?
        var surroundings = AppUpdater.Surroundings()
        surroundings.isChecking = { updater = $0; return $0.sessionInProgress }
        let service = AppUpdater(surroundings: surroundings) { false }
        service.start()
        /// Sparkle ignores a check that begins during another one, or while it looks for its installer.
        func untilIdle() async throws {
            let end = ContinuousClock.now + .seconds(8)
            while updater?.sessionInProgress == true {
                try require(ContinuousClock.now < end, "Sparkle never ended the check")
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        /// A check as Sparkle's daily timer starts it.
        func checkInBackground(finds version: String) async throws {
            try await untilIdle()
            let answeredBefore = service.lastCheckedAt
            updater?.checkForUpdatesInBackground()
            let end = ContinuousClock.now + .seconds(8)
            while service.reminder?.version != version || service.lastCheckedAt == answeredBefore {
                try require(ContinuousClock.now < end, "The menu offers \(service.reminder?.version ?? "nothing") instead of \(version)")
                try await Task.sleep(for: .milliseconds(20))
            }
            try await untilIdle()
            try require(!NSApp.windows.contains(where: \.isVisible), "A check in the background opened a window")
            try require(service.canCheckForUpdates, "The person cannot check after a check in the background")
        }

        guard case .found("0.1.1") = await service.lookForUpdate() else { throw failed("The first version was not found") }
        try require(updater != nil, "The fixture never saw Sparkle's updater")
        try await checkInBackground(finds: "0.1.1")
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        try Data(contentsOf: folder.appendingPathComponent("appcast-newer.xml")).write(to: folder.appendingPathComponent("appcast.xml"))
        try await checkInBackground(finds: "0.1.2")

        // Choosing the item opens Sparkle's window with the version published last.
        func texts(_ view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
        }
        service.checkForUpdates()
        var shown: [String] = []
        let end = ContinuousClock.now + .seconds(8)
        while !shown.contains(where: { $0.contains("0.1.2") }) {
            try require(ContinuousClock.now < end, "The update window does not show the later version: \(shown)")
            try await Task.sleep(for: .milliseconds(20))
            shown = NSApp.windows.filter(\.isVisible).flatMap { $0.contentView.map(texts) ?? [] }
        }
        try require(!shown.contains { $0.contains("0.1.1") }, "The update window shows the first version")
        try require(service.reminder?.version == "0.1.2" && !service.marksMenuBarIcon, "Opening the update left the mark")
        guard case .found("0.1.2") = await service.lookForUpdate() else { throw failed("The command waits for the open window") }
    }

    func verifyPolicy() async throws {
        // Nothing is overdue, so Sparkle starts no check of its own during these.
        let sparkleDate = Date(timeIntervalSinceNow: -60)
        UserDefaults.standard.set(sparkleDate, forKey: "SULastCheckTime")
        var busy = false
        var explanations: [String] = [], events: [String] = []
        var surroundings = AppUpdater.Surroundings()
        surroundings.work = { "A fixture runs." }
        surroundings.explainWaiting = { message in
            explanations.append(message)
            return { events.append("closed") }
        }
        let service = AppUpdater(surroundings: surroundings) { busy }
        try require(!service.isStarted && !service.canCheckForUpdates, "Updater started before app launch")
        service.start()
        try require(service.isStarted && service.startupError == nil, "Sparkle did not start")
        try require(service.canCheckForUpdates, "Idle app cannot check for updates")
        // A failed check moves Sparkle's date before the next launch, not the one Glyvox kept.
        UserDefaults.standard.set(Date(), forKey: "SULastCheckTime")
        try require(service.lastCheckedAt.map { abs($0.timeIntervalSince(sparkleDate)) < 1 } == true
            && AppUpdater { false }.lastCheckedAt == service.lastCheckedAt, "The date of the last answered check was not kept")
        service.setAutomaticChecks(true)
        service.setAutomaticDownloads(true)
        try require(service.automaticallyChecksForUpdates && service.automaticallyDownloadsUpdates, "Settings did not refresh through KVO")
        try require(UserDefaults.standard.bool(forKey: "SUEnableAutomaticChecks"), "Automatic check preference was not persisted by Sparkle")
        try require(UserDefaults.standard.bool(forKey: "SUAutomaticallyUpdate"), "Automatic download preference was not persisted by Sparkle")
        service.setAutomaticChecks(false)
        service.setAutomaticDownloads(false)

        // A separate, unstarted controller supplies the delegate's updater argument.
        let dummy = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil).updater
        busy = true
        try require(!service.canCheckForUpdates, "Manual checks remain enabled during dictation")
        do {
            try service.updater(dummy, mayPerform: .updatesInBackground)
            throw NSError(domain: "UpdaterVerification", code: 2)
        } catch {
            try require((error as NSError).domain == "com.ixchen.glyvox.updates", "Background check was not deferred")
        }
        let item = SUAppcastItem.empty()
        var resumed = 0
        try require(service.updater(dummy, shouldPostponeRelaunchForUpdate: item, untilInvokingBlock: { resumed += 1; events.append("installed") }), "Busy restart was not deferred")
        try await Task.sleep(for: .milliseconds(350))
        try require(resumed == 0, "Restart interrupted dictation")
        try require(service.isWaitingToRelaunch && explanations.count == 1 && explanations[0].hasPrefix("A fixture runs. ") && events.isEmpty,
                    "Nothing says what the restart waits for")
        busy = false
        try await Task.sleep(for: .milliseconds(350))
        try require(resumed == 1, "Restart did not resume exactly once")
        try require(!service.isWaitingToRelaunch && events == ["closed", "installed"], "The explanation outlived the wait: \(events)")
        try require(!service.updater(dummy, shouldPostponeRelaunchForUpdate: item, untilInvokingBlock: { resumed += 1 }), "Idle restart was deferred")
        busy = true
        _ = service.updater(dummy, shouldPostponeRelaunchForUpdate: item, untilInvokingBlock: { resumed += 1 })
        try await Task.sleep(for: .milliseconds(50))
        service.updater(dummy, didAbortWithError: NSError(domain: "test", code: 1))
        try require(!service.isWaitingToRelaunch && events == ["closed", "installed", "closed"], "A canceled update still explains itself")
        busy = false
        try await Task.sleep(for: .milliseconds(350))
        try require(resumed == 1, "Canceled update still restarted")
        try await verifyLookupDuringCheck(dummy)
        try await verifyMissedChecks(dummy)
        try verifyReminders(dummy)
    }

    /// A check in the background notes the version for the menu instead of opening a window behind the app in use.
    func verifyReminders(_ dummy: SPUUpdater) throws {
        let service = AppUpdater { false }
        service.start()
        /// One check as Sparkle runs it; true when Sparkle went on to show or fetch the update.
        func check(_ kind: SPUUpdateCheck, finds version: String?) throws -> Bool {
            try service.updater(dummy, mayPerform: kind)
            guard let version else {
                let error = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue))
                service.updaterDidNotFindUpdate(dummy, error: error)
                service.updater(dummy, didFinishUpdateCycleFor: kind, error: error)
                return false
            }
            do { try service.updater(dummy, shouldProceedWithUpdate: item(version), updateCheck: kind) } catch {
                try require((error as NSError).domain == "com.ixchen.glyvox.updates" && (error as NSError).code == 2, "Unexpected error: \(error)")
                service.updater(dummy, didFinishUpdateCycleFor: kind, error: error)
                return false
            }
            service.updater(dummy, didFindValidUpdate: try item(version))
            service.updater(dummy, didFinishUpdateCycleFor: kind, error: nil)
            return true
        }

        try require(service.reminder == nil && !service.marksMenuBarIcon, "An update showed before any check")
        var goesOn = try check(.updatesInBackground, finds: "0.38.3")
        try require(!goesOn && service.reminder?.version == "0.38.3" && service.marksMenuBarIcon, "A new version was not offered in the menu")
        // Left alone, it must not go stale.
        goesOn = try check(.updatesInBackground, finds: "0.38.4")
        try require(!goesOn && service.reminder?.version == "0.38.4" && service.marksMenuBarIcon, "A later version did not replace the first")

        goesOn = try check(.updates, finds: "0.38.4")
        try require(goesOn && service.reminder?.version == "0.38.4" && !service.marksMenuBarIcon, "The mark outlived the update window")
        service.choiceMade(.dismiss)
        goesOn = try check(.updatesInBackground, finds: "0.38.4")
        try require(!goesOn && service.reminder != nil && !service.marksMenuBarIcon, "Reminding later removed the item or marked the same version again")
        goesOn = try check(.updatesInBackground, finds: "0.38.5")
        try require(service.marksMenuBarIcon, "A later version did not bring the mark back")
        service.choiceMade(.skip)
        try require(service.reminder == nil && !service.marksMenuBarIcon, "A skipped version stayed in the menu")

        _ = try check(.updatesInBackground, finds: "0.38.6")
        _ = try check(.updatesInBackground, finds: nil)
        try require(service.reminder == nil, "A version that is gone stayed in the menu")

        // `glyvox updates check` puts off the daily check, so what it finds shows as well.
        goesOn = try check(.updateInformation, finds: "0.38.6")
        try require(goesOn && service.reminder?.version == "0.38.6" && service.marksMenuBarIcon, "A version the command found was not offered")
        _ = try check(.updateInformation, finds: nil)
        try require(service.reminder == nil, "A version the command no longer finds stayed in the menu")

        // Sparkle downloads by itself only while it also checks by itself.
        service.setAutomaticChecks(true)
        service.setAutomaticDownloads(true)
        try require(service.automaticallyDownloadsUpdates, "Automatic downloads did not turn on")
        goesOn = try check(.updatesInBackground, finds: "0.38.6")
        try require(goesOn && service.reminder == nil, "The reminder kept an automatic download from starting")
        let installsNow = service.updater(dummy, willInstallUpdateOnQuit: try item("0.38.6"), immediateInstallationBlock: {})
        try require(!installsNow && service.reminder == .init(version: "0.38.6", isDownloaded: true) && !service.marksMenuBarIcon,
                    "A downloaded update was not announced")
        _ = try check(.updatesInBackground, finds: nil)
        _ = try check(.updateInformation, finds: "0.38.7")
        try require(service.reminder == .init(version: "0.38.6", isDownloaded: true), "The menu no longer names the update that installs on quit")
        service.setAutomaticDownloads(false)
        service.setAutomaticChecks(false)

        // Sparkle leaves an update nobody asked for to the menu.
        let opensWindow = service.standardUserDriverShouldHandleShowingScheduledUpdate(try item("0.38.7"), andInImmediateFocus: true)
        try require(service.supportsGentleScheduledUpdateReminders && !opensWindow, "Sparkle would open its window")
        service.updateShown(version: "0.38.7", isDownloaded: false, userInitiated: false)
        try require(service.reminder == .init(version: "0.38.7") && service.marksMenuBarIcon, "A waiting update was not offered")
        service.updateShown(version: "0.38.7", isDownloaded: true, userInitiated: true)
        try require(service.reminder?.isDownloaded == true && !service.marksMenuBarIcon, "The open window's state was not taken over")
    }

    /// A check that Glyvox was too busy for, or that found no network, is made up for once.
    func verifyMissedChecks(_ dummy: SPUUpdater) async throws {
        var busy = true, checks = 0, watching = false
        var network: (@MainActor @Sendable (Bool) -> Void)?
        var time = Date(timeIntervalSince1970: 1_000_000)
        var surroundings = AppUpdater.Surroundings()
        surroundings.isChecking = { _ in false }
        surroundings.now = { time }
        surroundings.settle = {}
        surroundings.checkInBackground = { _ in checks += 1 }
        surroundings.watchNetwork = { changed in
            network = changed
            watching = true
            changed(true)
            return { watching = false }
        }
        let service = AppUpdater(surroundings: surroundings) { busy }
        service.start()
        service.setAutomaticChecks(true)
        func settle() async { for _ in 0..<200 { await Task.yield() } }
        func refuse() throws {
            do { try service.updater(dummy, mayPerform: .updatesInBackground) } catch {
                service.updater(dummy, didFinishUpdateCycleFor: .updatesInBackground, error: error)
                return
            }
            throw failed("A check ran while Glyvox was busy")
        }
        let offline = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.downloadError.rawValue))

        let before = service.lastCheckedAt
        try refuse()
        await settle()
        try require(checks == 0 && service.lastCheckedAt == before, "A refused check ran or counted as checked")
        busy = false
        service.workChanged()
        await settle()
        try require(checks == 1 && !watching, "A missed check was not made up for once Glyvox was idle")
        service.workChanged()
        await settle()
        try require(checks == 1, "A missed check was made up for twice")

        // The second try fails as well, so the next daily check has to do.
        service.updater(dummy, didFinishUpdateCycleFor: .updatesInBackground, error: offline)
        await settle()
        try require(checks == 1 && !watching && service.lastCheckedAt == before, "A failed second try was repeated or counted")

        service.updater(dummy, didFinishUpdateCycleFor: .updatesInBackground, error: offline)
        network?(false)
        await settle()
        try require(checks == 1 && watching, "A missed check ran without a network")
        network?(true)
        await settle()
        try require(checks == 2 && !watching, "A missed check was not made up for once the network was back")

        time += 60
        service.feedAnswered()
        service.updater(dummy, didFinishUpdateCycleFor: .updatesInBackground, error: nil)
        try require(service.lastCheckedAt == time, "An answered check was not remembered")
        try require(AppUpdater { false }.lastCheckedAt == time, "The last check did not survive a relaunch")

        service.updater(dummy, didFinishUpdateCycleFor: .updatesInBackground, error: NSError(domain: "test", code: 1))
        await settle()
        try require(checks == 2 && !watching, "Another failure was taken for a missed check")

        service.setAutomaticChecks(false)
        service.updater(dummy, didFinishUpdateCycleFor: .updates, error: offline)
        await settle()
        try require(checks == 2 && !watching, "A check was made up for with automatic checks off")
    }

    /// An update as a feed describes it.
    func item(_ version: String) throws -> SUAppcastItem {
        let values: [String: Any] = ["title": version, "sparkle:version": version, "sparkle:shortVersionString": version,
                                     "enclosure": ["url": "https://example.invalid/update.zip", "length": "1"]]
        guard let item = SUAppcastItem(dictionary: values) else { throw failed("No fixture update") }
        return item
    }

    /// Sparkle ignores a check while another runs or its window is open, and never calls back.
    func verifyLookupDuringCheck(_ dummy: SPUUpdater) async throws {
        var surroundings = AppUpdater.Surroundings()
        surroundings.isChecking = { _ in true }
        let service = AppUpdater(surroundings: surroundings) { false }
        service.start()
        guard case .busy = await service.lookForUpdate() else { throw failed("A running check without a version is not busy") }
        service.updater(dummy, didFindValidUpdate: try item("0.38.3"))
        guard case .found("0.38.3") = await service.lookForUpdate() else { throw failed("The open window's version was not reported") }
        service.updater(dummy, didFinishUpdateCycleFor: .updates, error: nil)
        guard case .busy = await service.lookForUpdate() else { throw failed("A finished check still answers a new one") }
    }

    func failed(_ message: String) -> NSError {
        NSError(domain: "UpdaterVerification", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func verifyFeed() async throws {
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        try controller.updater.start()
        controller.updater.checkForUpdateInformation()
        let deadline = Date().addingTimeInterval(15)
        while !finished && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try require(finished, "Feed check timed out")
        if CommandLine.arguments.last == "valid-feed" {
            try require(failure == nil && foundVersion == "2", "Signed update feed was not accepted: \(String(describing: failure))")
        } else {
            try require(failure != nil && foundVersion == nil, "Tampered update feed was accepted")
        }
    }

    func verifyInstallation() async throws {
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        try controller.updater.start()
        controller.updater.automaticallyChecksForUpdates = true
        controller.updater.automaticallyDownloadsUpdates = true
        controller.updater.checkForUpdatesInBackground()
        let deadline = Date().addingTimeInterval(30)
        // A completed cycle can mean "ready to install on quit". In that case
        // keep the process alive until the delegate's normal termination finishes.
        while (CommandLine.arguments.last == "install" ? failure == nil : !finished) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        if CommandLine.arguments.last == "tampered-download" {
            try require(finished && containsValidationError(failure as NSError?), "Tampered archive was not rejected by signature validation: \(String(describing: failure))")
        } else {
            throw NSError(domain: "UpdaterVerification", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Update did not install on quit: \(String(describing: failure))"])
        }
    }

    func containsValidationError(_ error: NSError?) -> Bool {
        guard let error else { return false }
        if error.domain == SUSparkleErrorDomain && error.code == Int(SUError.validationError.rawValue) { return true }
        return containsValidationError(error.userInfo[NSUnderlyingErrorKey] as? NSError)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        if CommandLine.arguments.last == "install" {
            print("PASS: downloaded and verified update; installing on quit")
            Task { @MainActor in NSApp.terminate(nil) }
        }
        return false
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) { foundVersion = item.versionString }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        failure = error
        finished = true
    }
}

@main
enum UpdaterVerification {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Verification()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
