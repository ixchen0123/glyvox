#!/usr/bin/env python3
"""Exercise modal quit with the production window policy and app delegate.

All app services are disposable doubles. No user data, keys, models, microphone,
clipboard or system preferences are accessed. The fixture stays offscreen and
checks the modal policy before requesting quit, so regressions cannot beep.
"""

import argparse
from pathlib import Path
import subprocess
import tempfile

from standalone_sources import compile_fixture


REPO = Path(__file__).resolve().parents[1]

FIXTURE = r'''
import AppKit
import SwiftUI

// The test must never relaunch another process or display an alert.
enum AppRelaunch {
    static func cancel() {}
    static func launchHelperIfRequested() {}
}
@MainActor final class UnexpectedQuitAlert {
    var messageText = ""
    var informativeText = ""
    func addButton(withTitle title: String) {}
    // One scenario answers: the first answer meets text typed meanwhile, the second one quits.
    static var questions: [String] = []
    func runModal() -> NSApplication.ModalResponse {
        if CommandLine.arguments.contains("again") {
            Self.questions.append(messageText + "|" + informativeText)
            let app = AppContainer.shared
            app.pipeline.dictationAtQuit = .text
            app.navigation.drafts.isUnsaved = true
            return .alertSecondButtonReturn
        }
        print("FAIL: unexpected quit alert")
        exit(1)
    }
}
@MainActor final class CleanupFixture {
    var isRunning = false
    var needsReopening = false
}
@MainActor final class PipelineFixture {
    var latestPendingDictation: Int?
    var isProcessingMedia = false
    var recordingRequestID = UUID()
    var historyStorageError: String?
    var isBusy = false
    var isMaintainingData = false
    var onKeepReviewDraft: (@MainActor () -> Void)?
    var hasUnsavedDictations = false
    var isSavingHistory = false
    var saveAttempts = 0
    var hasPendingDelivery = false
    var isFinishingDelivery = false
    enum DictationAtQuit { case speech, text }
    var dictationAtQuit: DictationAtQuit?
    var hasWordsToSave: Bool { hasUnsavedDictations }
    func keepPendingReview() -> Task<Void, Never>? { nil }
    func finishDeliveryForQuit() async {
        saveAttempts += 1
        await Task.yield()
        hasUnsavedDictations = false
        historyStorageError = nil
    }
}
// Core's bounded wait for the delivery tail; no tail is pending in these scenarios.
enum OperationDeadline {
    static func run<Value: Sendable>(seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> Value) async throws -> Value { try await operation() }
}
@MainActor final class StoreFixture { var hasUnsavedChanges = false }
// Text typed on Profiles, Vocabulary, Transcribe and Models.
@MainActor final class DraftsFixture {
    var commits = 0
    var servers = 0
    var isUnsaved = false
    var hasUnsavedTranscripts = false
    let hasUnsavedWord = false
    func commitName(in store: StoreFixture) { commits += 1 }
    func finishServers(in settings: StoreFixture) { servers += 1 }
    func hasUnsavedText(in store: StoreFixture) -> Bool { isUnsaved }
}
@MainActor final class NavigationFixture { let drafts = DraftsFixture() }
@MainActor final class DownloadsFixture {
    var isBusy = false
    func cancelAll() {}
}
@MainActor final class MediaFixture {
    var isImporting = false
    var isSummarizing = false
    func cancel() {}
    func finished() async {}
}
typealias MediaJobRunner = MediaFixture
@MainActor final class MediaQueueFixture {
    var suspensions = 0
    func suspendWork() async { suspensions += 1; await Task.yield() }
}
@MainActor enum ScriptDelivery {
    static var stops = 0
    static func stopForQuit() async { stops += 1; await Task.yield() }
}
@MainActor enum FileAppendDelivery {
    static var stops = 0
    static func stopForQuit() { stops += 1 }
}
struct LogFixture { func error(_ message: String) {} }
enum LaunchOrigin {
    case person
    static func detect() -> Self { .person }
}
@MainActor final class MeetingFixture {
    enum State { case idle, starting }
    var state = State.idle
    var isBusy = false
    var shutdownCalls = 0
    func prepareForQuit() async { shutdownCalls += 1; await Task.yield() }
}
// No audio is being saved in these scenarios (AD-406); quitting still waits for copies to end.
@MainActor final class AudioExportsFixture {
    var waits = 0
    func unfinished(in history: Int?) -> (kept: [String], last: [String]) { ([], []) }
    func finishStopping(seconds: TimeInterval) async { waits += 1; await Task.yield() }
}
// Nothing is muted here (AD-457); quitting still waits for the sound to be back.
@MainActor final class OutputsFixture {
    var waits = 0
    func finish() async { waits += 1; await Task.yield() }
}
@MainActor final class ModelsFixture {
    var shutdownCalls = 0
    func shutdown() async { shutdownCalls += 1; await Task.yield() }
}
@MainActor final class AppContainer {
    static let shared = AppContainer()
    static let log = LogFixture()
    let quitSaveSeconds: (first: TimeInterval, last: TimeInterval) = (5, 2)
    let quitExportSeconds: TimeInterval = 3
    let quitSoundSeconds: TimeInterval = 1
    var dataLease: Int? = 1
    var history: Int?
    let audioExports = AudioExportsFixture()
    let outputs = OutputsFixture()
    let cleanup = CleanupFixture()
    let pipeline = PipelineFixture()
    let dictionary = StoreFixture()
    let profiles = StoreFixture()
    let navigation = NavigationFixture()
    let settings = StoreFixture()
    let downloads = DownloadsFixture()
    let models = ModelsFixture()
    var media: MediaFixture? = nil
    var mediaQueue: MediaQueueFixture? = MediaQueueFixture()
    var meeting: MeetingFixture? = MeetingFixture()
    var isInstallingMediaModels = false
    var shutdownCalls = 0
    func beginShutdown() { shutdownCalls += 1 }
    // FINISH_SHUTDOWN
    func start(_ origin: LaunchOrigin) {}
    func startUpdates() {}
    func showMainWindow() {}
}

@MainActor final class QuitFixtureDelegate: NSObject, NSApplicationDelegate {
    private let production = AppDelegate()
    private var parent: NSWindow!
    private var sheet: NSWindow!
    private var host: NSHostingView<AnyView>!

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        production.applicationShouldTerminate(sender)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let app = AppContainer.shared
        if CommandLine.arguments.contains("unavailable") {
            app.dataLease = nil
            app.pipeline.historyStorageError = "Database was never opened"
            app.pipeline.isMaintainingData = true
            app.pipeline.isBusy = true
            app.navigation.drafts.isUnsaved = true
        } else if CommandLine.arguments.contains("again") {
            app.pipeline.isBusy = true
            app.pipeline.dictationAtQuit = .speech
        } else if CommandLine.arguments.contains("draft") {
            app.pipeline.hasUnsavedDictations = true
            app.pipeline.historyStorageError = "Pending draft"
        } else if CommandLine.arguments.contains("reset") {
            app.cleanup.needsReopening = true
            app.pipeline.historyStorageError = "Database intentionally closed"
            app.navigation.drafts.isUnsaved = true
        }
        let frame = NSRect(x: -10_000, y: -10_000, width: 320, height: 160)
        parent = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(DataCleanupSheetWindow(isRunning: false)))
        sheet.contentView = host
        for window in [parent!, sheet!] {
            window.alphaValue = 0
            window.animationBehavior = .none
            window.ignoresMouseEvents = true
        }
        parent.orderBack(nil)
        parent.beginSheet(sheet)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            guard !sheet.preventsApplicationTerminationWhenModal else {
                print("FAIL: idle recovery sheet blocks Quit before the app delegate")
                exit(1)
            }
            app.cleanup.isRunning = true
            host.rootView = AnyView(DataCleanupSheetWindow(isRunning: true))
            try? await Task.sleep(for: .milliseconds(100))
            guard sheet.preventsApplicationTerminationWhenModal,
                  applicationShouldTerminate(NSApp) == .terminateCancel,
                  app.shutdownCalls == 0 else {
                print("FAIL: active data removal must prevent shutdown")
                exit(1)
            }
            app.cleanup.isRunning = false
            host.rootView = AnyView(DataCleanupSheetWindow(isRunning: false))
            try? await Task.sleep(for: .milliseconds(100))
            guard !sheet.preventsApplicationTerminationWhenModal else {
                print("FAIL: a finished or failed cleanup must allow Quit again")
                exit(1)
            }
            NSApp.terminate(nil)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            print("FAIL: modal Quit did not finish through the production delegate")
            exit(1)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        let app = AppContainer.shared
        // Every shutdown saves what is left; a draft is also saved before asking.
        let expectedAttempts = CommandLine.arguments.contains("draft") ? 2 : 1
        guard app.pipeline.saveAttempts == expectedAttempts, !app.pipeline.hasUnsavedDictations,
              app.shutdownCalls == 1, app.models.shutdownCalls == 1, ScriptDelivery.stops == 1, FileAppendDelivery.stops == 1,
              app.mediaQueue?.suspensions == 1, app.meeting?.shutdownCalls == 1,
              app.audioExports.waits == 1, app.outputs.waits == 1 else {
            print("FAIL: Quit must suspend the transcription queue, finish model and meeting shutdown and wait for saved audio and restored sound exactly once")
            exit(1)
        }
        // Saving after a reset or without the data lease would write what is not this app's to write.
        let keepsNames = app.dataLease != nil && !app.cleanup.needsReopening
        guard (app.navigation.drafts.commits > 0) == keepsNames, (app.navigation.drafts.servers > 0) == keepsNames else {
            print("FAIL: Quit must finish a name or an address being typed, but never write after a reset or without the data lease")
            exit(1)
        }
        let questions = UnexpectedQuitAlert.questions
        guard questions.count == (CommandLine.arguments.contains("again") ? 2 : 0) else {
            print("FAIL: Quit asked \(questions.count) times")
            exit(1)
        }
        if questions.count == 2 {
            guard questions[0].hasPrefix("Quit with unfinished work?|The dictation in progress is not text yet."),
                  questions[1].hasPrefix("There is more unfinished work now. Quit anyway?|New since your answer:\n\nSome text or changes") else {
                print("FAIL: The second question must open with what is new: \(questions)")
                exit(1)
            }
        }
        print("PASS: \(CommandLine.arguments.last!) modal Quit; active cleanup fenced; shutdown completed")
    }
}

@main struct QuitCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = QuitFixtureDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--legacy", action="store_true", help="Require the former modal policy to fail without requesting Quit")
    args = parser.parse_args()
    delegate = (REPO / "Sources/App/App/GlyvoxApp.swift").read_text().split("@main\nstruct GlyvoxApp", 1)[0]
    delegate = delegate.replace("import GlyvoxCore\n", "").replace(".reset", '"reset"')
    delegate = delegate.replace("NSAlert()", "UnexpectedQuitAlert()")
    if "NSAlert" in delegate:
        raise SystemExit("Unstubbed alert in quit delegate")
    # The production steps, run against the doubles.
    container = (REPO / "Sources/App/App/AppContainer.swift").read_text()
    start = container.index("    @discardableResult func finishShutdown() async -> Bool {")
    shutdown = container[start:container.index("\n    }\n", start) + len("\n    }\n")]
    policy = (REPO / "Sources/App/Views/DataCleanupSheetWindow.swift").read_text()
    if args.legacy:
        policy = policy.replace("window?.preventsApplicationTerminationWhenModal = isRunning", "// Former default modal policy")
    with tempfile.TemporaryDirectory(prefix="glyvox-quit-check-") as temporary:
        root = Path(temporary)
        source = root / "QuitCheck.swift"
        binary = root / "QuitCheck"
        source.write_text(policy + "\n" + delegate + "\n" + FIXTURE.replace("    // FINISH_SHUTDOWN\n", shutdown))
        if not compile_fixture(source, binary=binary):
            return
        for scenario in ("unavailable", "interrupted", "reset", "draft", "again"):
            result = subprocess.run([str(binary), scenario], text=True, capture_output=True, timeout=10)
            print(result.stdout.strip())
            if args.legacy:
                if result.returncode != 1 or "idle recovery sheet blocks Quit" not in result.stdout:
                    raise SystemExit("Legacy negative check did not fail at the expected modal boundary")
            elif result.returncode != 0 or "PASS:" not in result.stdout:
                print(result.stderr)
                raise SystemExit(result.returncode or 1)
        if args.legacy:
            print("PASS: all five former modal-policy cases fail before requesting Quit or making sound")


if __name__ == "__main__":
    main()
