import AppKit
import GlyvoxCore
import SwiftUI

/// Recheck the work after waiting. A newer delivery may have arrived while
/// the main actor was free, and a failed write can outlive its delivery task.
struct QuitReview {
    enum Wait { case initial, finished, timedOut }
    enum Work: Hashable {
        case review, delivery, unsavedDictations
        /// The dictation in progress: not recognized yet, on its way to History, or known while History cannot be saved.
        case speech, text, unsavableText
        case meeting, keptRecordings, unsavedChanges, unsavedWord, unsavedTranscripts, media, downloads
        /// Transcribe reads a file that Glyvox does not hold yet, or writes a summary (AD-358).
        case importing, summary
        /// Audio on its way to a file outside Glyvox, which still has the recording or no longer does (AD-406).
        case savingAudio, savingLastAudio
    }
    let work: Set<Work>
    let wait: Wait
    /// Asked again after an answer: what that answer did not cover. Empty when nothing is left to ask.
    var news: Set<Work>?
    /// The files that `savingAudio` and `savingLastAudio` are about.
    var files: (kept: [String], last: [String]) = ([], [])

    /// Quitting ends typing as leaving the field does; only a name that is taken still asks (AD-326).
    @MainActor static func finishEditing(in app: AppContainer) {
        // After a reset the stores still hold what was deleted; saving would bring it back.
        guard app.dataLease != nil, !app.cleanup.needsReopening else { return }
        app.navigation.drafts.commitName(in: app.profiles)
        app.navigation.drafts.finishServers(in: app.settings)
    }

    /// What stops in Transcribe. The queue has a runner of its own and keeps its files itself.
    @MainActor static func work(of window: MediaJobRunner?) -> Work {
        window?.isImporting == true ? .importing : window?.isSummarizing == true ? .summary : .media
    }

    @MainActor static func pending(in app: AppContainer) -> Set<Work> {
        // A blocked copy or a completed reset has no open store to save.
        guard app.dataLease != nil, !app.cleanup.needsReopening else { return [] }
        let pipeline = app.pipeline
        var pending = Set<Work>()
        if pipeline.onKeepReviewDraft != nil { pending.insert(.review) }
        if pipeline.hasPendingDelivery { pending.insert(.delivery) }
        if pipeline.hasUnsavedDictations { pending.insert(.unsavedDictations) }
        // History still has the audio of a review.
        let keepsRecordings = pipeline.latestPendingDictation != nil
        if keepsRecordings { pending.insert(.keptRecordings) }
        if let meeting = app.meeting, meeting.isBusy {
            // Nothing is recorded while it starts, and quitting cancels that.
            if meeting.state != .starting { pending.insert(.meeting) }
        } else if pipeline.isBusy && !pipeline.isMaintainingData {
            switch pipeline.dictationAtQuit {
            case .speech: pending.insert(.speech)
            case .text: pending.insert(pipeline.historyStorageError == nil ? .text : .unsavableText)
            // A retry is one of the kept recordings.
            case nil:
                if app.isInstallingMediaModels {
                    pending.insert(.downloads)
                } else if pipeline.isProcessingMedia {
                    pending.insert(work(of: app.media))
                } else if !keepsRecordings {
                    pending.insert(.media)
                }
            }
        }
        // A file that cannot be read is no change of the person's own.
        if app.dictionary.hasUnsavedChanges || app.profiles.hasUnsavedChanges ||
            app.navigation.drafts.hasUnsavedText(in: app.profiles) {
            pending.insert(.unsavedChanges)
        }
        if app.navigation.drafts.hasUnsavedWord { pending.insert(.unsavedWord) }
        if app.navigation.drafts.hasUnsavedTranscripts { pending.insert(.unsavedTranscripts) }
        if app.downloads.isBusy { pending.insert(.downloads) }
        let files = app.audioExports.unfinished(in: app.history)
        if !files.kept.isEmpty { pending.insert(.savingAudio) }
        if !files.last.isEmpty { pending.insert(.savingLastAudio) }
        return pending
    }

    var shouldWait: Bool { wait == .initial && !work.isDisjoint(with: Self.dictations) }
    var shouldConfirm: Bool { !shouldWait && !work.isEmpty && news != [] }
    var warnsAboutDictations: Bool { !shouldWait && warnsAboutDictations(in: work) }

    private static let dictations: Set<Work> = [.review, .delivery, .unsavedDictations]
    private func warnsAboutDictations(in work: Set<Work>) -> Bool {
        !work.isDisjoint(with: Self.dictations.union([.unsavableText]))
            // Saving has just taken too long, so it cannot be promised.
            || (wait == .timedOut && work.contains(.text))
    }

    var title: String {
        news == nil ? String(localized: "Quit with unfinished work?")
            : String(localized: "There is more unfinished work now. Quit anyway?")
    }

    /// Only what is really there, what would be lost first. Asked again, it opens with what is new.
    var message: String {
        guard let news else { return parts(of: work).joined(separator: "\n\n") }
        let new = parts(of: news)
        let rest = parts(of: work.subtracting(news)).filter { !new.contains($0) }
        return ([String(localized: "New since your answer:")] + new
            + (rest.isEmpty ? [] : [String(localized: "Also unfinished:")] + rest)).joined(separator: "\n\n")
    }

    private func parts(of work: Set<Work>) -> [String] {
        var parts: [String] = []
        if warnsAboutDictations(in: work) {
            parts.append(String(localized: "If you quit now, unsaved dictations will be lost. Keep Glyvox open to retry saving them in History."))
        }
        if work.contains(.speech) {
            parts.append(String(localized: "The dictation in progress is not text yet. If you quit now, it will be lost."))
        }
        if work.contains(.keptRecordings) {
            parts.append(String(localized: "Recordings kept for retry are not saved. If you quit now, they will be lost."))
        }
        if work.contains(.unsavedChanges) {
            parts.append(String(localized: "Some text or changes in Profiles or Vocabulary are not saved. If you quit now, they will be lost."))
        }
        if work.contains(.unsavedWord) {
            parts.append(String(localized: "A word from History is not added to Vocabulary yet. If you quit now, what you typed for it will be lost."))
        }
        if work.contains(.unsavedTranscripts) {
            parts.append(String(localized: "Changes to a transcript are not saved. If you quit now, they will be lost. To keep them, open the transcript marked “Unsaved changes” and save."))
        }
        if work.contains(.savingLastAudio) {
            parts.append(String(localized: "Glyvox is still saving \(files.last.formatted(.list(type: .and))). The audio was deleted from Glyvox. If you quit now, it will be lost."))
        }
        if work.contains(.text), !warnsAboutDictations {
            parts.append(String(localized: "The dictation in progress is already text. If you quit now, Glyvox saves it in History first."))
        }
        if work.contains(.meeting) {
            parts.append(String(localized: "Glyvox will stop and save the recording before quitting. If saving fails, captured audio remains available for recovery in Transcribe."))
        }
        if work.contains(.media) {
            parts.append(String(localized: "Processing of a recording or file will stop. Its audio is kept, and you can continue later."))
        }
        if work.contains(.importing) {
            parts.append(String(localized: "The file you are adding is not in Glyvox yet. If you quit now, add it again later. The original file does not change."))
        }
        if work.contains(.summary) {
            parts.append(String(localized: "The summary in progress will stop, and you can create it again later. The transcript is unchanged."))
        }
        if work.contains(.savingAudio) {
            parts.append(String(localized: "Glyvox is still saving \(files.kept.formatted(.list(type: .and))). If you quit now, saving stops and leaves no new file. The audio stays in Glyvox, and you can save it again later."))
        }
        if work.contains(.downloads) {
            parts.append(String(localized: "Model downloads will stop. What is already downloaded is kept, and you can continue later."))
        }
        return parts
    }

    var quitTitle: String {
        if warnsAboutDictations {
            return work.contains(.meeting)
                ? String(localized: "Save Recording, Discard Text and Quit")
                : String(localized: "Discard Unsaved Text and Quit")
        }
        if work.contains(.meeting) { return String(localized: "Save Recording and Quit") }
        return work.isDisjoint(with: [.speech, .keptRecordings, .unsavedChanges, .unsavedWord, .unsavedTranscripts, .savingLastAudio])
            ? String(localized: "Quit Glyvox") : String(localized: "Quit and Discard")
    }

    /// What an earlier confirmation does not authorize. A dictation goes on behind the question,
    /// though, and `isSameDictation` says that no other one has begun (AD-329).
    func news(in current: Set<Work>, isSameDictation: Bool = true, wait: Wait = .initial) -> Set<Work> {
        // Stopping these loses nothing, and the queue goes on when a dictation ends.
        var approved = work.union([.media, .importing, .summary, .downloads, .savingAudio])
        if !isSameDictation {
            approved.subtract([.speech, .unsavableText])
        } else if !work.isDisjoint(with: [.speech, .unsavableText]) {
            // Losing it was accepted, however far it got.
            approved.formUnion([.text, .review, .delivery, .unsavableText, .unsavedDictations, .keptRecordings])
        } else if work.contains(.text), !warnsAboutDictations {
            // It is being saved, as the question said. A save that fails or takes too long is news.
            if wait == .timedOut {
                approved.remove(.text)
            } else {
                approved.formUnion([.review, .delivery])
                if current.contains(.delivery) { approved.insert(.unsavedDictations) }
            }
        }
        return current.subtracting(approved)
    }

    func covers(_ current: Set<Work>, isSameDictation: Bool = true) -> Bool {
        news(in: current, isSameDictation: isSameDictation).isEmpty
    }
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
    /// Quitting was confirmed, but more would be lost by then; the next question says what.
    private var answered: (review: QuitReview, dictation: UUID)?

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
                answered = nil
                AppRelaunch.cancel()
                return .terminateCancel
            }
            // Repeated quit requests join the wait already running.
            if deliveryWait != nil || confirmingQuit { return .terminateCancel }
            // Number fields save when they lose the keyboard.
            NSApp.keyWindow?.makeFirstResponder(nil)
            QuitReview.finishEditing(in: app)
            let work = QuitReview.pending(in: app)
            let review = QuitReview(work: work, wait: wait, news: answered.map {
                $0.review.news(in: work, isSameDictation: $0.dictation == app.pipeline.recordingRequestID, wait: wait)
            }, files: app.audioExports.unfinished(in: app.history))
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
                alert.messageText = review.title
                alert.informativeText = review.message
                alert.addButton(withTitle: String(localized: "Keep Open"))
                alert.addButton(withTitle: review.quitTitle)
                let dictation = app.pipeline.recordingRequestID
                confirmingQuit = true
                defer { confirmingQuit = false }
                guard alert.runModal() == .alertSecondButtonReturn, !app.cleanup.isRunning else {
                    answered = nil
                    AppRelaunch.cancel()
                    return .terminateCancel
                }
                guard review.covers(QuitReview.pending(in: app), isSameDictation: dictation == app.pipeline.recordingRequestID) else {
                    // Something else would be lost now, so ask about that.
                    answered = (review, dictation)
                    Task { @MainActor in NSApp.terminate(nil) }
                    return .terminateCancel
                }
            }
            answered = nil
            app.media?.cancel()
            app.downloads.cancelAll()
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
        AppContainer.shared.startUpdates()
    }

    #if DEBUG
    /// Renders and self-tests. Returns true when one of them owns this launch.
    @MainActor private func runDebugEntryPoint(_ origin: LaunchOrigin) -> Bool {
        // Debug aid: `glyvox --e2e-local <dir> --render-hud /path/out.png` writes the HUD as an
        // image and exits, so the design can be checked without screen recording.
        // `DebugLaunch` has already stopped a tool that would have opened the person's own data.
        let args = CommandLine.arguments, environment = ProcessInfo.processInfo.environment
        if DebugLaunch.isPreviewHost(environment) { return true }
        if LocalE2E.isActive {
            if LocalE2E.runAction() { return true }
            if !DebugLaunch.startsTool(arguments: args, environment: environment) {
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
        // `glyvox --e2e-local <data> --render-window <page> <dir> [height]` writes <dir>/<page>-{dark,light}.png and exits.
        if let idx = args.firstIndex(of: "--render-window"), idx + 2 < args.count {
            let height = args.count > idx + 3 ? Double(args[idx + 3]) ?? 660 : 660
            DebugRender.renderWindow(pageName: args[idx + 1], toDirectory: URL(fileURLWithPath: args[idx + 2]), height: height)
            NSApp.terminate(nil)
            return true
        }
        // Self-test: GLYVOX_SELFTEST=mic records 3 s from the microphone;
        // GLYVOX_SELFTEST=<path.wav> feeds that file. Either way the HUD, the engines, the
        // dictionary and history run for real, in the `--e2e-local` folder; insertion is skipped.
        guard let mode = environment["GLYVOX_SELFTEST"] else { return false }
        if mode == "microphones" {
            MicrophoneSelfTest.run()
            return true
        }
        if let reason = DebugLaunch.selfTestsOnOwnData[mode] {
            DebugLaunch.say("GLYVOX_SELFTEST=\(mode) uses your own data: \(reason).")
            SelfTest.run(mode: mode)
            return true
        }
        if environment["GLYVOX_SELFTEST_ISOLATED"] == "1" {
            IsolatedPipelineSelfTest.run(path: mode)
            return true
        }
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
