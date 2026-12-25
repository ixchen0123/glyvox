import GlyvoxCore
import AppIntents
import SwiftUI

@main
struct GlyvoxMobileApp: App {
    @State private var container = MobileContainer()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(container)
                .environment(container.controller)
                .environment(container.settings)
                .environment(container.mobile)
                .environment(container.consents)
                .environment(container.profiles)
                .environment(container.dictionary)
                .environment(container.downloads)
                .environment(container.dictation)
                .environment(container.transcribe)
                .environment(container.player)
                #if DEBUG
                .defaultScrollAnchor(DebugFailure.scrollAnchor)
                #endif
                .onOpenURL { url in handle(url) }
                .task {
                    connectIntents()
                    container.transcribe.recoverInterrupted()
                    #if DEBUG
                    DebugLaunch.loadSampleData(into: container)
                    DebugFailure.show(in: container)
                    #endif
                }
        }
        .onChange(of: container.settings.audioRetention, initial: true) { Task { await container.applyAudioRetention() } }
        .onChange(of: scenePhase) { previous, phase in
            if previous == .background { Task { await container.applyAudioRetention() } }
            guard phase == .active else { return }
            container.controller.refresh()
            container.keyProtection.run()
            // Space may have been freed since the last try.
            container.transcribe.recoverInterrupted()
        }
    }

    /// `glyvox://dictate` records now; `glyvox://session` opens a keyboard session.
    private func handle(_ url: URL) {
        switch url.host() {
        case "dictate": container.controller.start(origin: .app)
        case "session": container.controller.startSession()
        default: break
        }
    }

    private func connectIntents() {
        let controller = container.controller
        DictationIntentRouter.shared.handler = { action in
            switch action {
            case .dictate: controller.start(origin: .app)
            case .startKeyboardSession: controller.startSession()
            }
        }
    }
}

struct GlyvoxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartDictationIntent(),
                    phrases: ["Dictate with \(.applicationName)", "Start \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Dictate", table: "Shared"),
                    systemImageName: "mic.fill")
        AppShortcut(intent: StartKeyboardSessionIntent(),
                    phrases: ["Start a keyboard session in \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Keyboard Session", table: "Shared"),
                    systemImageName: "keyboard")
    }
}
