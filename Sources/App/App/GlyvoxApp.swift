import AppKit
import GlyvoxCore
import SwiftUI

/// Recheck the work after waiting. A newer delivery may have arrived while
/// the main actor was free, and a failed write can outlive its delivery task.
struct QuitReview {
    enum Wait { case initial, finished, timedOut }
    enum Work: Hashable { case review, delivery, unsavedDictations, meeting, activePipeline, other }
    let work: Set<Work>
    let wait: Wait

    /// Quitting ends typing as leaving the field does; only a name that is taken still asks (AD-326).
    @MainActor static func finishEditing(in app: AppContainer) {
        // After a reset the stores still hold what was deleted; saving would bring it back.
        guard app.dataLease != nil, app.cleanup.finishedScope != .reset else { return }
        app.navigation.drafts.commitName(in: app.profiles)
    }

    @MainActor static func pending(in app: AppContainer) -> Set<Work> {
        // A blocked copy or a completed reset has no open store to save.
        guard app.dataLease != nil, app.cleanup.finishedScope != .reset else { return [] }
        let pipeline = app.pipeline
        var pending = Set<Work>()
        if pipeline.onKeepReviewDraft != nil { pending.insert(.review) }
        if pipeline.hasPendingDelivery { pending.insert(.delivery) }
        if pipeline.hasUnsavedDictations { pending.insert(.unsavedDictations) }
        if app.meeting?.isBusy == true {
            pending.insert(.meeting)
        } else if pipeline.isBusy && !pipeline.isMaintainingData {
            pending.insert(.activePipeline)
        }
        if pipeline.hasRecoverableRecording || pipeline.historyStorageError != nil ||
            app.dictionary.persistenceError != nil || app.profiles.persistenceError != nil || app.downloads.isBusy ||
            app.navigation.drafts.hasUnsavedText(in: app.profiles) {
            pending.insert(.other)
        }
        return pending
    }

    private var pendingText: Bool { !work.isDisjoint(with: [.review, .delivery, .unsavedDictations]) }
    var shouldWait: Bool { wait == .initial && pendingText }
    var shouldConfirm: Bool { !shouldWait && !work.isEmpty }
    var warnsAboutDictations: Bool { shouldConfirm && (pendingText || wait == .timedOut) }

    var message: String {
        let details = work.contains(.meeting)
            ? String(localized: "Glyvox will stop and save the recording before quitting. If saving fails, captured audio remains available for recovery in Transcribe.")
            : String(localized: "Saved media jobs can resume from Transcribe. Unsaved changes and captured audio kept for retry will be lost. Active dictation and downloads will stop. Keep Glyvox open to finish or save your work.")
        guard warnsAboutDictations else { return details }
        let warning = String(localized: "If you quit now, unsaved dictations will be lost. Keep Glyvox open to retry saving them in History.")
        return warning + "\n\n" + details
    }

    var quitTitle: String {
        if warnsAboutDictations {
            return work.contains(.meeting)
                ? String(localized: "Save Recording, Discard Text and Quit")
                : String(localized: "Discard Unsaved Text and Quit")
        }
        return work.contains(.meeting) ? String(localized: "Save Recording and Quit") : String(localized: "Quit and Discard")
    }

    /// The previous confirmation cannot authorize discarding new work.
    func covers(_ current: Set<Work>) -> Bool { current.isSubset(of: work) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var shutdownStarted = false
    private var shutdownFinished = false
    private var confirmingQuit = false
    /// The bounded delivery wait that a quit request started, if any.
    private var deliveryWait: Task<Void, Never>?
    /// Set only by that wait's own terminate request and consumed by the next
    /// `applicationShouldTerminate`, so no cancel path can leave it behind.
    private var deliveryWaitResult: QuitReview.Wait = .initial

    /// `.terminateLater` spins a nested run loop that cannot run main-actor work
    /// queued behind the caller, so quitting deadlocked. Instead: cancel, free the
    /// models, then terminate again.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if DEBUG
        // Offscreen renders own disposable containers. Do not instantiate the
        // user's shared container or enter normal model cleanup while exiting.
        if RenderMode.isActive { return .terminateNow }
        #endif
        if shutdownFinished { return .terminateNow }
        // Every quit request after a finished wait waits again for newer deliveries.
        let wait = deliveryWaitResult
        deliveryWaitResult = .initial
        if !shutdownStarted {
            let app = AppContainer.shared
            if app.cleanup.isRunning {
                AppRelaunch.cancel()
                return .terminateCancel
            }
            // Repeated quit requests join the wait already running.
            if deliveryWait != nil || confirmingQuit { return .terminateCancel }
            // Number fields save when they lose the keyboard.
            NSApp.keyWindow?.makeFirstResponder(nil)
            QuitReview.finishEditing(in: app)
            let review = QuitReview(work: QuitReview.pending(in: app), wait: wait)
            if review.shouldWait {
                let draft = app.pipeline.keepPendingReview()
                deliveryWait = Task { @MainActor [weak self] in
                    let pipeline = AppContainer.shared.pipeline
                    do {
                        try await OperationDeadline.run(seconds: 5) { @MainActor in
                            // Resolve the review before checking the history tail it creates.
                            await draft?.value
                            try Task.checkCancellation()
                            await pipeline.finishDeliveryForQuit()
                        }
                        self?.deliveryWaitResult = .finished
                    } catch {
                        self?.deliveryWaitResult = .timedOut
                    }
                    self?.deliveryWait = nil
                    NSApp.terminate(nil)
                    // A cancelled termination must not skip the next request's retry.
                    self?.deliveryWaitResult = .initial
                }
                return .terminateCancel
            }
            if review.shouldConfirm {
                let alert = NSAlert()
                alert.messageText = String(localized: "Quit with unfinished work?")
                alert.informativeText = review.message
                alert.addButton(withTitle: String(localized: "Keep Open"))
                alert.addButton(withTitle: review.quitTitle)
                confirmingQuit = true
                defer { confirmingQuit = false }
                guard alert.runModal() == .alertSecondButtonReturn, !app.cleanup.isRunning,
                      review.covers(QuitReview.pending(in: app)) else {
                    AppRelaunch.cancel()
                    return .terminateCancel
                }
                app.media?.cancel()
                app.downloads.cancelAll()
            }
            shutdownStarted = true
            app.beginShutdown()
            Task { @MainActor [weak self] in
                await AppContainer.shared.finishShutdown()
                self?.shutdownFinished = true
                NSApp.terminate(nil)
            }
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppRelaunch.launchHelperIfRequested()
    }

    /// Opening the app again (Finder, Spotlight, `open`) while it runs shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppContainer.shared.showMainWindow()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let origin = LaunchOrigin.detect()
        #if DEBUG
        if runDebugEntryPoint(origin) { return }
        #endif
        AppContainer.shared.start(origin)
        AppContainer.shared.updates.start()
    }

    #if DEBUG
    /// Renders and self-tests. Returns true when one of them owns this launch.
    @MainActor private func runDebugEntryPoint(_ origin: LaunchOrigin) -> Bool {
        // Debug aid: `glyvox --render-hud /path/out.png` writes the HUD as an
        // image and exits, so the design can be checked without screen recording.
        let args = CommandLine.arguments
        if LocalE2E.isActive {
            if LocalE2E.runAction() { return true }
            if !args.contains("--render-window"), !args.contains("--render-hud") {
                AppContainer.shared.start(origin)
                // `--e2e-first-run` leaves the launch to guided setup, as in production.
                if !RenderMode.e2eFirstRun, origin.opensWindow { AppContainer.shared.showMainWindow() }
                if args.contains("--e2e-menu") {
                    Task { @MainActor in
                        await Task.yield()
                        AppContainer.shared.openWindowAction?(id: "e2e-menu")
                    }
                }
                return true
            }
        }
        if let idx = args.firstIndex(of: "--preview-profiles"), idx + 1 < args.count {
            ProfilePreview.open(directory: URL(fileURLWithPath: args[idx + 1]))
            return true
        }
        if let idx = args.firstIndex(of: "--render-profile-states"), idx + 1 < args.count {
            ProfilePreview.render(to: URL(fileURLWithPath: args[idx + 1]))
            NSApp.terminate(nil)
            return true
        }
        if let idx = args.firstIndex(of: "--render-hud"), idx + 1 < args.count {
            DebugRender.renderHUD(to: URL(fileURLWithPath: args[idx + 1]))
            NSApp.terminate(nil)
            return true
        }
        // `glyvox --render-window <page> <dir> [height]` writes <dir>/<page>-{dark,light}.png and exits.
        if let idx = args.firstIndex(of: "--render-window"), idx + 2 < args.count {
            let height = args.count > idx + 3 ? Double(args[idx + 3]) ?? 660 : 660
            DebugRender.renderWindow(pageName: args[idx + 1], toDirectory: URL(fileURLWithPath: args[idx + 2]), height: height)
            NSApp.terminate(nil)
            return true
        }
        if ProcessInfo.processInfo.environment["GLYVOX_SELFTEST"] == "microphones" {
            MicrophoneSelfTest.run()
            return true
        }
        if ProcessInfo.processInfo.environment["GLYVOX_SELFTEST"] == "connections" {
            SelfTest.run(mode: "connections")
            return true
        }
        if ProcessInfo.processInfo.environment["GLYVOX_SELFTEST_ISOLATED"] == "1",
           let path = ProcessInfo.processInfo.environment["GLYVOX_SELFTEST"] {
            IsolatedPipelineSelfTest.run(path: path)
            return true
        }
        // Self-test: GLYVOX_SELFTEST=mic records 3 s from the microphone;
        // GLYVOX_SELFTEST=<path.wav> feeds that file. Either way the HUD, the
        // engines, the dictionary and history run for real; insertion is skipped.
        guard let mode = ProcessInfo.processInfo.environment["GLYVOX_SELFTEST"] else { return false }
        AppContainer.shared.start()
        SelfTest.run(mode: mode)
        return true
    }
    #endif
}

@main
struct GlyvoxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let container = AppContainer.shared

    init() {
        Self.registerInterfaceDirection()
    }

    /// AppKit keeps a left-to-right interface for an app shown in Arabic when the
    /// system language is not right to left (for example a per-app language choice).
    /// Add the direction of the language the bundle actually resolved to this launch's
    /// volatile argument domain, unless a launch argument already chose one; nothing
    /// is persisted, so switching back to a left-to-right language needs no cleanup.
    static func registerInterfaceDirection(bundle: Bundle = .main, defaults: UserDefaults = .standard) {
        guard let language = bundle.preferredLocalizations.first,
              Locale.Language(identifier: language).characterDirection == .rightToLeft else { return }
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        guard arguments["AppleTextDirection"] == nil else { return }
        arguments["AppleTextDirection"] = true
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environment(container)
        } label: {
            MenuBarLabel(container: container)
        }
        .menuBarExtraStyle(.menu)

        #if DEBUG
        Window("Glyvox E2E Menu", id: "e2e-menu") {
            if LocalE2E.isActive {
                VStack(alignment: .leading, spacing: 12) {
                    MenuView().environment(container)
                }
                .padding(20)
                .frame(width: 420)
            }
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()
        #endif

        // Guided setup comes before the app: at first launch this window opens alone.
        Window(String(localized: "Set Up Glyvox"), id: WindowID.setup) {
            SetupWindowView()
                .environment(container)
                .onAppear { container.setupWindowIsOpen = true }
                .onDisappear { container.setupWindowIsOpen = false }
                .focusEffectDisabled()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: Theme.windowWidth, height: 660)
        .defaultPosition(.center)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("Glyvox", id: WindowID.main) {
            MainWindowView()
                .environment(container)
                // With keyboard navigation on, macOS outlines the focused control in blue
                // around the soft surfaces. Sheets and popovers inherit this from the root.
                .focusEffectDisabled()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: Theme.windowWidth, height: 660)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(String(localized: "Check for Updates…")) { container.updates.checkForUpdates() }
                    .disabled(!container.updates.canCheckForUpdates)
            }
            // ⌘, opens Settings.
            CommandGroup(replacing: .appSettings) {
                Button(String(localized: "Settings…")) { show(.configuration) }
                    .keyboardShortcut(",")
            }
            CommandMenu(String(localized: "Go")) {
                ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, page in
                    Button(page.title) { show(page) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
            }
        }
    }

    private func show(_ page: Page) {
        container.selectPage(page)
        container.showMainWindow()
    }
}

/// The menu-bar icon. Always rendered at launch, so it is where AppKit code gets
/// SwiftUI's `openWindow` action from.
private struct MenuBarLabel: View {
    let container: AppContainer
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Image(nsImage: container.menuBarImage)
            .onAppear {
                container.openWindowAction = openWindow
                container.dismissWindowAction = dismissWindow
                container.presentLaunchWindow()
            }
    }
}
