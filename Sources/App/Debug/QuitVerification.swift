#if DEBUG
import AppKit
import GlyvoxCore
import ObjectiveC
import SwiftUI

/// Quits while the transcript editor is open with a change that is not saved (AD-363), through the
/// production sheet and app delegate. AppKit refuses to quit behind a sheet before the delegate
/// hears of it, with nothing but a beep. The windows stay off the screen, and the question is
/// answered here: Keep Open first, then Quit and Discard.
@MainActor
enum QuitVerification {
    private static var questions: [String] = []

    private struct Page: View {
        let app: AppContainer
        let document: TranscriptDocument
        var body: some View {
            Color.clear.frame(width: Theme.windowWidth, height: 660)
                .sheet(isPresented: .constant(true)) { MediaDocumentEditor(initial: document).environment(app) }
        }
    }

    static func run() {
        OffscreenWindows.start()
        answerQuestions()
        Task {
            var report: [String: Any] = ["action": "quit-with-transcript", "status": "failed"]
            do {
                let window = try await openEditor()
                try quit(behind: window, &report)
                report["status"] = "passed"
                try save(report)
                // The second answer lets it go through the normal shutdown, which ends the process with 0.
                NSApp.terminate(nil)
                try await Task.sleep(for: .seconds(20))
                throw Failure("Glyvox was still running 20 seconds after Quit and Discard. Questions: \(questions.count)")
            } catch {
                report["status"] = "failed"
                report["error"] = error.localizedDescription
                try? save(report)
                exit(1)
            }
        }
    }

    private static func openEditor() async throws -> NSWindow {
        let app = AppContainer.shared
        guard let history = app.history else { throw Failure("History is not open.") }
        try MediaPreview.seed(history)
        guard let document = try history.documents(limit: 1).first else { throw Failure("The sample transcript is missing.") }
        let window = NSWindow(contentViewController: NSHostingController(rootView: Page(app: app, document: document)))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        let deadline = ContinuousClock.now + .seconds(15)
        while window.attachedSheet?.isVisible != true {
            guard ContinuousClock.now < deadline else { throw Failure("The editor did not open.") }
            try await Task.sleep(for: .milliseconds(50))
        }
        app.navigation.drafts.changeTranscript(document) { document, _ in document.title = "Changed" }
        return window
    }

    private static func quit(behind window: NSWindow, _ report: inout [String: Any]) throws {
        let drafts = AppContainer.shared.navigation.drafts
        guard QuitReview.pending(in: AppContainer.shared) == [.unsavedTranscripts] else { throw Failure("The change is not noticed.") }
        let isHeld = window.attachedSheet?.preventsApplicationTerminationWhenModal ?? true
        report["sheetRefusesQuit"] = isHeld
        // Asking anyway shows what a person sees then, but AppKit beeps.
        if !isHeld || CommandLine.arguments.contains("--e2e-quit-anyway") { NSApp.terminate(nil) }
        report["questions"] = questions
        guard questions.count == 1 else { throw Failure("Quit did nothing: no question, and Glyvox goes on.") }
        guard drafts.hasUnsavedTranscripts, window.attachedSheet != nil else { throw Failure("Keep Open lost the change or the editor.") }
    }

    private static func answerQuestions() {
        let answer: @convention(block) (NSAlert) -> Int = { alert in
            MainActor.assumeIsolated {
                questions.append(alert.messageText + "\n" + alert.informativeText)
                let response: NSApplication.ModalResponse = questions.count == 1 ? .alertFirstButtonReturn : .alertSecondButtonReturn
                return response.rawValue
            }
        }
        method_setImplementation(class_getInstanceMethod(NSAlert.self, #selector(NSAlert.runModal))!, imp_implementationWithBlock(answer))
    }

    private static func save(_ report: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: LocalE2E.directory.appendingPathComponent("result.json"), options: .atomic)
        print(String(decoding: data, as: UTF8.self))
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }
}
#endif
