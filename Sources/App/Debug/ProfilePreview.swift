#if DEBUG
// Offscreen renders and self-tests use the app's permissions, so they never ship in Release.
import AppKit
import GlyvoxCore
import SwiftUI

/// Exercise profile editing with isolated data and no hotkeys, model loading or updater.
@MainActor
enum ProfilePreview {
    private static var window: NSWindow?

    private static func container(directory: URL) -> AppContainer {
        let suite = "glyvox.profile-preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = AppSettings(defaults: defaults)
        settings.asr = ASRConfig(kind: .apple, appleLocale: "en-US", language: "en")
        defaults.removePersistentDomain(forName: suite)
        let container = AppContainer(settings: settings, dataDirectory: directory)
        container.navigation.page = .profiles
        return container
    }

    static func open(directory: URL) {
        let container = container(directory: directory)
        container.startAppearanceUpdates()
        let host = NSHostingView(rootView: MainWindowView().environment(container))
        let frame = NSRect(x: 0, y: 0, width: Theme.windowWidth, height: 660)
        let preview = NSWindow(contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        preview.title = "Glyvox · Profile preview"
        preview.titlebarAppearsTransparent = true
        preview.titleVisibility = .hidden
        preview.contentView = host
        preview.minSize = NSSize(width: Theme.windowWidth, height: Theme.windowMinHeight)
        preview.maxSize = NSSize(width: Theme.windowWidth, height: .greatestFiniteMagnitude)
        window = preview
        NSApp.setActivationPolicy(.regular)
        preview.center()
        preview.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func render(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-profile-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: data) }
        let container = container(directory: data)
        let custom = container.profiles.add(RefinementProfile(
            name: "A longer custom profile name for meeting notes",
            symbol: "doc.text", task: "Turn the transcript into meeting notes.",
            instructions: "Keep the decisions, names, dates, and next steps. Use short paragraphs."
        ))
        let bound = container.profiles.add(RefinementProfile(
            name: "Local notes", instructions: "Keep decisions and next steps.",
            speechModel: ProfileSpeechModel(config: ASRConfig(kind: .qwen3))
        ))
        var cloudConfig = ASRConfig()
        cloudConfig.select(.groq)
        cloudConfig.selectModel("whisper-large-v3-turbo")
        let cloud = container.profiles.add(RefinementProfile(
            name: "Cloud notes", instructions: "Keep decisions and next steps.",
            speechModel: ProfileSpeechModel(config: cloudConfig)
        ))
        let width = Theme.windowWidth
        // Rules shown by the by-app cases (AD-080). TextEdit is on every Mac; the
        // missing app keeps the name it was added with.
        container.profiles.addAppRule(.family(.terminal), profileID: RefinementProfile.verbatimID)
        container.profiles.addAppRule(.family(.code), profileID: RefinementProfile.cleanID)
        container.profiles.addAppRule(.app(bundleID: "com.apple.TextEdit"), profileID: custom.id, appName: "TextEdit")
        container.profiles.addAppRule(.app(bundleID: "com.example.removed-editor"), profileID: RefinementProfile.conciseID,
                                      appName: "Removed Editor")
        let cases: [(String, UUID, CGFloat, CGFloat)] = [
            ("clean", RefinementProfile.cleanID, width, 660),
            ("compact", RefinementProfile.cleanID, width, 600),
            ("tall", RefinementProfile.cleanID, width, 1000),
            ("summary", RefinementProfile.summaryID, width, 660),
            ("verbatim", RefinementProfile.verbatimID, width, 600),
            ("custom", custom.id, width, 600),
            ("bound-local", bound.id, width, 1000),
            ("bound-cloud", cloud.id, width, 660),
            ("by-app", RefinementProfile.verbatimID, width, 1100),
            ("by-app-off", RefinementProfile.verbatimID, width, 900)
        ]
        for (name, id, width, height) in cases {
            container.profiles.setChoosesProfileByApp(name == "by-app")
            for (suffix, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                let root = MainWindowView(profileSelection: id).environment(container)
                let host = NSHostingView(rootView: root)
                let frame = NSRect(x: 0, y: 0, width: width, height: height)
                host.frame = frame
                let preview = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                preview.titlebarAppearsTransparent = true
                preview.appearance = NSAppearance(named: appearance)
                preview.contentView = host
                preview.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
            }
        }
    }
}
#endif
