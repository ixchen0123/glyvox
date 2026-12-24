#if DEBUG
import AppKit
import GlyvoxCore
import ObjectiveC

/// Lets `scripts/measure-idle.py` read what the real windows cost while nobody uses Glyvox
/// (`--e2e-local <dir> --e2e-quiet <commands>`). Every window stays transparent, click-through and
/// unfocused, and the app believes it is in front, so the measurement never disturbs the
/// person at the Mac. Recording and speech recognition are fakes and nothing is pasted.
@MainActor
enum IdleResources {
    nonisolated static var commands: String? { LocalE2E.argument("--e2e-quiet") }
    nonisolated static var isActive: Bool { LocalE2E.isActive && commands != nil }

    private static var pretendsActive = true
    private static var app: AppContainer { .shared }

    static var boundary: AppContainer.DictationBoundary {
        .init(recorder: SilentRecorder(), transcriberBuilder: { InstantSpeech(id: $0.engineID) },
              recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true },
              hotkeys: .live)
    }

    /// Before anything opens a window or activates the app.
    static func start() {
        hideWindows()
        app.pipeline.insertionEnabled = false
        let path = commands!
        Thread.detachNewThread {
            // Opening the pipe blocks until the script writes, so waiting costs nothing.
            while let file = fopen(path, "r") {
                var line: UnsafeMutablePointer<CChar>?
                var capacity = 0
                while getline(&line, &capacity, file) > 0, let text = line {
                    let command = String(cString: text).trimmingCharacters(in: .newlines)
                    let done = DispatchSemaphore(value: 0)
                    Task { @MainActor in
                        await run(command)
                        done.signal()
                    }
                    done.wait()
                }
                free(line)
                fclose(file)
            }
        }
    }

    private static func run(_ command: String) async {
        let parts = command.split(separator: "|").map(String.init)
        let window = NSApp.windows.first { isAppWindow($0) && $0.isVisible }
        switch parts.first {
        case "page":
            Page(rawValue: parts[1]).map(app.selectPage)
            app.showMainWindow()
        case "close": window?.close()
        case "active": setActive(parts[1] == "1")
        case "move": window?.setFrameOrigin(NSPoint(x: Double(parts[1])!, y: Double(parts[2])!))
        case "scroll": scroll(window, to: Double(parts[1])!)
        case "history": seedHistory(Int(parts[1])!)
        case "dictate": for _ in 0..<Int(parts[1])! { await dictate() }
        case "record": app.pipeline.startRecording()
        case "stop": app.pipeline.stopAndProcess()
        default: break
        }
        let windows = NSApp.windows.filter { !isStatusItem($0) }.map {
            "\($0.identifier?.rawValue ?? String(describing: type(of: $0))) visible=\($0.isVisible) "
                + "unoccluded=\($0.occlusionState.contains(.visible)) alpha=\($0.alphaValue) content=\($0.contentView != nil)"
        }
        print("DONE \(command) state=\(app.pipeline.state) front=\(NSRunningApplication.current.isActive) \(windows)")
        fflush(stdout)
    }

    private static func dictate() async {
        app.pipeline.startRecording()
        while app.pipeline.state != .recording, app.pipeline.isBusy { try? await Task.sleep(for: .milliseconds(5)) }
        try? await Task.sleep(for: .milliseconds(400))
        app.pipeline.stopAndProcess()
        while app.pipeline.isBusy || app.pipeline.isFinishingDelivery { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private static func seedHistory(_ count: Int) {
        for index in 0..<count {
            let text = String(repeating: "Please send the report tomorrow. ", count: index % 9 == 0 ? 30 : 1)
            _ = try? app.history?.save(DictationRecord(createdAt: Date().addingTimeInterval(-Double(index) * 1800),
                appName: "Fixture", mode: "Clean", family: "general", rawTranscript: text, refinedText: text, finalText: text,
                asrEngine: "fixture", audioSeconds: 5, asrMs: 100, llmMs: 0, inserted: false), samples: nil)
        }
        NotificationCenter.default.post(name: .historyEntriesChanged, object: nil)
    }

    private static func scroll(_ window: NSWindow?, to y: Double) {
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        guard let content = window?.contentView,
              let longest = scrollViews(content).max(by: {
                  ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
              }) else { return }
        longest.contentView.scroll(to: NSPoint(x: 0, y: y))
        longest.reflectScrolledClipView(longest.contentView)
    }

    /// What AppKit posts when a person switches to or away from Glyvox.
    private static func setActive(_ active: Bool) {
        pretendsActive = active
        let center = NotificationCenter.default
        center.post(name: active ? NSApplication.didBecomeActiveNotification : NSApplication.didResignActiveNotification, object: NSApp)
        guard let window = NSApp.windows.first(where: { isAppWindow($0) && $0.isVisible }) else { return }
        center.post(name: active ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: window)
        center.post(name: active ? NSWindow.didBecomeMainNotification : NSWindow.didResignMainNotification, object: window)
    }

    private static func isAppWindow(_ window: NSWindow) -> Bool { !(window is NSPanel) && window.styleMask.contains(.titled) }
    private static func isStatusItem(_ window: NSWindow) -> Bool { String(describing: type(of: window)).contains("StatusBar") }

    // MARK: Windows nobody sees

    private static func hideWindows() {
        let setAlpha = #selector(setter: NSWindow.alphaValue)
        typealias SetAlpha = @convention(c) (NSWindow, Selector, CGFloat) -> Void
        typealias Order = @convention(c) (NSWindow, Selector, Int, Int) -> Void
        let originalAlpha = unsafeBitCast(NSWindow.instanceMethod(for: setAlpha), to: SetAlpha.self)
        let order = #selector(NSWindow.order(_:relativeTo:))
        let originalOrder = unsafeBitCast(NSWindow.instanceMethod(for: order), to: Order.self)

        let alpha: @convention(block) (NSWindow, CGFloat) -> Void = { window, value in
            MainActor.assumeIsolated { originalAlpha(window, setAlpha, isStatusItem(window) ? value : 0) }
        }
        let orderQuietly: @convention(block) (NSWindow, Int, Int) -> Void = { window, place, other in
            MainActor.assumeIsolated {
                if !isStatusItem(window), place != NSWindow.OrderingMode.out.rawValue {
                    originalAlpha(window, setAlpha, 0)
                    window.ignoresMouseEvents = true
                    window.animationBehavior = .none
                    window.collectionBehavior.formUnion([.transient, .ignoresCycle])
                }
                originalOrder(window, order, place, other)
            }
        }
        let front: @convention(block) (NSWindow) -> Void = { window in
            MainActor.assumeIsolated { window.order(.above, relativeTo: 0) }
        }
        let frontFrom: @convention(block) (NSWindow, AnyObject?) -> Void = { window, _ in
            MainActor.assumeIsolated {
                window.order(.above, relativeTo: 0)
                if isAppWindow(window), pretendsActive { Task { setActive(true) } }
            }
        }
        let isFront: @convention(block) (NSWindow) -> Bool = { window in
            MainActor.assumeIsolated { isAppWindow(window) && window.isVisible && pretendsActive }
        }
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }
        let nothingWith: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        let policy: @convention(block) (AnyObject, Int) -> Bool = { _, _ in true }
        let active: @convention(block) (AnyObject) -> Bool = { _ in MainActor.assumeIsolated { pretendsActive } }

        replace(NSWindow.self, setAlpha, alpha)
        replace(NSWindow.self, order, orderQuietly)
        replace(NSWindow.self, #selector(NSWindow.orderFrontRegardless), front)
        replace(NSWindow.self, #selector(NSWindow.orderFront(_:)), frontFrom)
        replace(NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)), frontFrom)
        replace(NSWindow.self, #selector(getter: NSWindow.isKeyWindow), isFront)
        replace(NSWindow.self, #selector(getter: NSWindow.isMainWindow), isFront)
        // SwiftUI's `appearsActive` reads these three instead.
        for name in ["hasKeyAppearance", "hasMainAppearance", "_hasActiveAppearance"] {
            replace(NSWindow.self, NSSelectorFromString(name), isFront)
        }
        replace(NSApplication.self, #selector(NSApplication.activate as (NSApplication) -> () -> Void), nothing)
        replace(NSApplication.self, NSSelectorFromString("activateIgnoringOtherApps:"), nothingWith)
        replace(NSApplication.self, #selector(NSApplication.setActivationPolicy(_:)), policy)
        replace(NSApplication.self, #selector(getter: NSApplication.isActive), active)
    }

    private static func replace(_ type: AnyClass, _ selector: Selector, _ block: Any) {
        method_setImplementation(class_getInstanceMethod(type, selector)!, imp_implementationWithBlock(block))
    }

    // MARK: Fake dictation

    private final class SilentRecorder: AudioRecording, @unchecked Sendable {
        // Read and set on the main actor only.
        var isRecording = false
        var levelHandler: (@Sendable (Float) -> Void)?
        var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
        func start(microphone: MicrophonePreference) throws {
            isRecording = true
            levelHandler?(0.5)
        }
        func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.1, count: 16_000) }
        func cancel() { isRecording = false }
    }

    private struct InstantSpeech: Transcriber {
        let id: String
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            Transcript(text: "Please send the report tomorrow.", engine: id, latencyMs: 0)
        }
    }
}
#endif
