#if DEBUG
import AppKit
import GlyvoxCore
import SwiftUI

/// Exercises the production SwiftUI menu as NSMenu, with disposable E2E data.
/// Captures only this fixture process's native menu windows.
@MainActor
enum MenuVerification {
    static func run(to directory: URL) {
        precondition(LocalE2E.isActive, "Menu verification requires --e2e-local")
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = AppContainer.shared
        let settings = app.settings
        settings.hotkey = Hotkey(keyCode: 61, isModifierOnly: true)
        // Reserve an unused combination, without posting events or opening audio.
        app.hotkeys.apply(Hotkey(keyCode: 80, modifiers: Hotkey.maskCommand | Hotkey.maskAlternate
            | Hotkey.maskControl | Hotkey.maskShift))
        defer { app.hotkeys.suspended = true }
        precondition(app.hotkeys.isActive, "Fixture shortcut could not register")
        settings.asr.select(.whisperKit)
        settings.llm = LLMConfig(kind: .openAICompatible, model: "menu-fixture")
        var profile = app.profiles.activeProfile
        profile.speechModel = ProfileSpeechModel(config: ASRConfig(kind: .cohere))
        app.profiles.update(profile)
        app.engineStatus.setPreviewState(app.speechConfig.engineID, .ready)
        app.models.llmStatus.set(.loaded(instance: "menu-fixture"))

        var report: [String: Any] = [:]
        // Expected titles come from the same catalogs, so the fixture passes in
        // every shipped language and fails when a title stays untranslated.
        // Right-to-left formatting wraps arguments in Unicode isolates and French uses
        // non-breaking spaces; compare titles without them so every language matches.
        func plain(_ title: String) -> String {
            String(String.UnicodeScalarView(title.unicodeScalars.compactMap { scalar in
                switch scalar.value {
                case 0x2066...0x2069: return nil
                case 0x00A0, 0x202F: return " "
                default: return scalar
                }
            }))
        }
        func L(_ key: String.LocalizationValue) -> String { plain(String(localized: key)) }
        let profileName = app.profiles.activeProfile.displayName
        let storedProfileName = app.profiles.activeProfile.name
        // An unrenamed built-in shows its catalog name; its stored name stays English.
        if app.profiles.activeProfile.id == RefinementProfile.cleanID, storedProfileName == "Clean" {
            let english = (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("en")
            precondition(english == (profileName == "Clean"), "Built-in profile names must be localized in the menu: \(profileName)")
        }
        // Runtime text passed as `.verbatim` is never looked up as a catalog key,
        // even when it matches one ("Settings…" is translated in zh-Hans and zh-Hant).
        precondition(String(localized: LocalizedStringResource.verbatim("Settings…")) == "Settings…",
                     "Verbatim text must not be translated")
        let language = Bundle.main.preferredLocalizations.first ?? "unknown"
        report["language"] = language
        // A requested shipped language must resolve to itself, never fall back to
        // another Chinese script or English, and its catalog must name the app commands.
        if let requested = UserDefaults.standard.stringArray(forKey: "AppleLanguages")?.first,
           Bundle.main.localizations.contains(requested) {
            precondition(language == requested, "Requested \(requested) but the menu resolved \(language)")
        }
        let quitTitles = ["en": "Quit Glyvox", "es": "Salir de Glyvox", "ja": "Glyvox を終了",
                          "zh-Hans": "退出 Glyvox", "zh-Hant": "結束 Glyvox"]
        // Every shipped language needs an entry, so a new one cannot silently skip this check.
        for shipped in Bundle.main.localizations where shipped != "Base" {
            precondition(quitTitles[shipped] != nil, "Add \(shipped) to the menu fixture's Quit titles")
        }
        let expected = quitTitles[language] ?? "Quit Glyvox"
        precondition(L("Quit Glyvox") == expected, "Unexpected \(language) title: \(L("Quit Glyvox"))")
        func makeMenu() -> NSMenu {
            let menu = NSHostingMenu(rootView: MenuView().environment(app))
            menu.update()
            return menu
        }
        func titles(_ menu: NSMenu) -> [String] { menu.items.filter { !$0.isSeparatorItem }.map { plain($0.title) } }
        func submenu(_ menu: NSMenu, _ title: String) -> NSMenu {
            guard let child = menu.items.first(where: { plain($0.title) == plain(title) })?.submenu else {
                preconditionFailure("Missing submenu: \(title). Actual: \(titles(menu))")
            }
            child.update()
            return child
        }
        func record(_ name: String, _ menu: NSMenu, capture: Bool = true) {
            report[name] = titles(menu)
            if capture && RenderMode.value("MENU_NO_CAPTURE") != "1" {
                for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    NSApp.appearance = NSAppearance(named: appearance)
                    captureMenu(menu, to: directory.appendingPathComponent("\(name)-\(suffix).png"))
                }
            }
        }
        let normal = makeMenu()
        precondition(normal.items.filter(\.isSeparatorItem).count == 2, "Exactly three root groups")
        // Recording group: dictation, the meeting recorder's entry point, then History and Settings.
        let firstGroup = normal.items.prefix { !$0.isSeparatorItem }.map(\.title)
        let expectedGroup = [L("Start Dictation"), L("Record Audio…"), L("History…"), L("Glyvox Settings…")]
        precondition(firstGroup == expectedGroup, "Unexpected recording group: \(firstGroup), expected \(expectedGroup)")
        let lastGroup = Array(normal.items.reversed().prefix { !$0.isSeparatorItem }.map(\.title).reversed())
        precondition(lastGroup == [L("Check for Updates…"), L("Quit Glyvox")], "Unexpected app commands: \(lastGroup)")
        let localRefinement = L("Refinement: \(LLMProviderKind.openAICompatible.shortTitle)")
        precondition(titles(normal).contains(L("Profile: \(profileName)")) && titles(normal).contains(localRefinement),
                     "Current choices belong in root submenu titles. Actual: \(titles(normal))")
        precondition(!titles(normal).contains(where: { $0.contains(L("Loaded")) || $0.contains(settings.hotkey.localizedDisplayString) }))
        precondition(normal.items.first?.keyEquivalent == "", "The menu must not register a second dictation shortcut")
        precondition(normal.items.first?.badge != nil, "The shortcut hint must stay on the recording row")
        let models = submenu(normal, L("Models"))
        precondition(titles(models).contains(L("Speech: \("Cohere") · \(L("Loaded"))")), "Status must use the profile's speech model. Actual: \(titles(models))")
        precondition(titles(models).contains(L("Unload Models")) && titles(models).contains(L("Manage Models…")))
        let microphoneTitle = titles(normal).first { $0.hasPrefix(L("Microphone: \("")")) } ?? ""
        let microphones = submenu(normal, microphoneTitle)
        precondition(titles(microphones).first == L("System Default"), "Unexpected microphone choices: \(titles(microphones))")
        record("normal", normal)
        record("models", models)

        app.models.llmStatus.set(.unreachable)
        let offline = makeMenu()
        let refinement = submenu(offline, L("Refinement: \(L("Unavailable"))"))
        precondition(titles(refinement).contains(L("Dictation will use raw text")) && titles(refinement).contains(L("Refinement Settings…")),
                     "Unexpected refinement details: \(titles(refinement))")
        precondition(offline.items.first?.isEnabled == true, "Unavailable refinement must not block dictation")
        record("refinement-offline", offline)
        record("refinement-details", refinement)

        settings.llm.select(.groq)
        settings.llm.model = "groq-fixture"
        precondition(titles(makeMenu()).contains(L("Refinement: \("Groq")")), "A stale local failure must not label a cloud provider unavailable")
        settings.llm.select(.openAICompatible)

        profile.usesLLM = false
        app.profiles.update(profile)
        let verbatim = makeMenu()
        let refinementOff = L("Refinement: \(L("Off"))")
        precondition(titles(verbatim).contains(refinementOff), "The profile's opt-out overrides provider health")
        precondition(titles(submenu(verbatim, L("Models"))).contains(refinementOff))
        precondition(titles(submenu(verbatim, refinementOff)).contains(L("Off for this profile")))
        record("profile-refinement-off", verbatim, capture: false)
        profile.usesLLM = true
        profile.name = String(repeating: "Long profile name ", count: 12)
        app.profiles.update(profile)
        settings.microphone = MicrophonePreference(uid: "missing-menu-fixture", name: String(repeating: "Studio microphone ", count: 12))
        let long = makeMenu()
        precondition(titles(long).contains(L("Microphone: \(L("Unavailable"))")))
        precondition(titles(long).first(where: { $0.hasPrefix(L("Profile: \("")")) })?.hasSuffix("…") == true)
        record("long-and-missing", long)
        profile.name = storedProfileName
        app.profiles.update(profile)
        settings.microphone = .systemDefault

        // Choose profile by app (AD-080): the frontmost app's rule names the
        // profile and the app it followed; long names shorten within the width.
        let summary = app.profiles.profiles.first { $0.id == RefinementProfile.summaryID }!
        app.profiles.setChoosesProfileByApp(true)
        let rule = app.profiles.addAppRule(.app(bundleID: "fixture.menu.editor"), profileID: summary.id, appName: "Fixture Editor")!
        app.frontmostApp.override(.init(bundleID: "fixture.menu.editor", name: "Warp"))
        let automatic = makeMenu()
        let automaticTitle = L("Profile: \(summary.displayName) (auto: \("Warp"))")
        precondition(titles(automatic).contains(automaticTitle), "Missing automatic profile title \(automaticTitle). Actual: \(titles(automatic))")
        precondition(titles(submenu(automatic, automaticTitle)).contains(profileName), "The chosen profile stays selectable")
        record("profile-by-app", automatic)
        // A longer app name shortens before the profile name does.
        app.frontmostApp.override(.init(bundleID: "fixture.menu.editor", name: "Fixture Editor With Long Name"))
        guard let mediumTitle = titles(makeMenu()).first(where: { $0.hasPrefix(L("Profile: \(summary.displayName)")) }) else {
            preconditionFailure("The profile name must stay whole when shortening the app suffices")
        }
        precondition(MenuTitle.fits(mediumTitle) && mediumTitle.contains("Fix") && mediumTitle.contains("…"),
                     "Unexpected shortened app title: \(mediumTitle)")
        report["profileByAppMediumTitle"] = mediumTitle
        app.frontmostApp.override(.init(bundleID: "fixture.menu.editor", name: String(repeating: "Remarkably Long Editor ", count: 6)))
        var longSummary = summary
        longSummary.name = String(repeating: "Long automatic profile ", count: 6)
        app.profiles.update(longSummary)
        let longAutomatic = makeMenu()
        guard let longTitle = titles(longAutomatic).first(where: { $0.hasPrefix(L("Profile: \("")")) }) else {
            preconditionFailure("Missing Profile title. Actual: \(titles(longAutomatic))")
        }
        precondition(MenuTitle.fits(longTitle), "Automatic profile title exceeds the menu width: \(longTitle)")
        precondition(longTitle.contains("Long") && longTitle.contains("Rem") && longTitle.contains("…"),
                     "Both names must stay recognizable: \(longTitle)")
        record("profile-by-app-long", longAutomatic, capture: false)
        report["profileByAppLongTitle"] = longTitle
        app.profiles.update(summary)
        app.frontmostApp.override(.init(bundleID: "com.example.unruled", name: "Unruled"))
        precondition(titles(makeMenu()).contains(L("Profile: \(profileName)")), "Apps without a rule use the chosen profile")
        app.profiles.setChoosesProfileByApp(false)
        app.frontmostApp.override(.init(bundleID: "fixture.menu.editor", name: "Fixture Editor"))
        precondition(titles(makeMenu()).contains(L("Profile: \(profileName)")), "Off keeps the chosen profile everywhere")
        app.profiles.removeAppRule(id: rule.id)
        app.frontmostApp.override(nil)

        // AD-276: a reason dictation cannot start leads the menu and leaves when solved.
        for attention in DictationAttention.allCases {
            precondition(MenuTitle.fits(attention.title), "Too wide for the menu: \(attention.title)")
        }
        app.attention.update(.microphonePermission)
        let shows = Date().addingTimeInterval(10)
        while app.attention.shown == nil && Date() < shows { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let attention = makeMenu()
        precondition(titles(attention).first == L("Microphone access is off"), "Unexpected first item: \(titles(attention))")
        precondition(attention.items.first?.isEnabled == true && attention.items.filter(\.isSeparatorItem).count == 3)
        record("attention", attention)
        app.attention.update(nil)
        precondition(titles(makeMenu()).first == L("Start Dictation"), "A solved problem must leave the menu")

        // AD-362: a newer version leads the menu, after a problem.
        app.updates.preview(.init(version: "0.38.10"))
        let update = makeMenu()
        let updateTitle = L("Update to \("0.38.10")…")
        precondition(titles(update).first == updateTitle && update.items.first?.isEnabled == true, "Unexpected first item: \(titles(update))")
        precondition(MenuTitle.fits(updateTitle) && update.items.filter(\.isSeparatorItem).count == 3)
        record("update", update)
        app.updates.preview(.init(version: "0.38.10", isDownloaded: true))
        let downloaded = makeMenu()
        let downloadedTitle = L("\("0.38.10") Installs on Quit…")
        precondition(titles(downloaded).first == downloadedTitle && MenuTitle.fits(downloadedTitle), "Unexpected first item: \(titles(downloaded))")
        precondition(downloaded.items.first?.toolTip?.isEmpty == false, "The tooltip says that the update is ready")
        record("update-downloaded", downloaded)
        app.updates.preview(.init(version: "0.38.10"), isWaitingToRelaunch: true)
        let waiting = makeMenu()
        let waitingTitle = L("Updates When This Finishes")
        precondition(Array(titles(waiting).prefix(2)) == [L("Start Dictation"), waitingTitle] && waiting.items[1].isEnabled == false
            && MenuTitle.fits(waitingTitle), "The waiting update belongs below the work: \(titles(waiting))")
        record("update-waiting", waiting)
        app.updates.preview()

        // AD-295: a recording that ended by itself stays in the recording group until Transcribe is open.
        app.meeting?.previewStop("Fixture reason")
        let stopped = makeMenu()
        let stoppedTitle = L("Recording Stopped…")
        precondition(Array(titles(stopped).prefix(3)) == [L("Start Dictation"), stoppedTitle, L("Record Audio…")],
                     "Unexpected recording group: \(titles(stopped))")
        precondition(MenuTitle.fits(stoppedTitle) && stopped.items.filter(\.isSeparatorItem).count == 2)
        precondition(stopped.items[1].toolTip == "Fixture reason", "The reason belongs in the tooltip")
        record("recording-stopped", stopped)
        app.meeting?.noteStopSeen()
        precondition(!titles(makeMenu()).contains(stoppedTitle), "Opening Transcribe must clear the item")

        // AD-409: only work that Resume continues is paused. Nothing here exists, so each ends by itself.
        if let media = app.media {
            let work: [(String, String, () -> Void)] = [
                ("importing", L("Cancel Import"), {
                    media.importFile(URL(fileURLWithPath: "/nonexistent.wav"), configuration: MediaConfiguration())
                }),
                ("transcribing", L("Pause Transcription"), { media.resume(id: "none") }),
                ("summarizing", L("Cancel Summary"), { media.summarize(id: "none", configuration: LLMConfig()) }),
            ]
            for (name, title, begin) in work {
                begin()
                let menu = makeMenu()
                precondition(menu.items.count > 1 && menu.items[1].title == title && MenuTitle.fits(title),
                             "Unexpected \(name) menu: \(titles(menu))")
                record(name, menu, capture: false)
                let deadline = Date().addingTimeInterval(20)
                while media.isBusy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                precondition(!media.isBusy, "The \(name) fixture must end")
                media.clearIssue()
            }
        }

        app.models.llmStatus.set(.remote)
        app.engineStatus.setPreviewState(app.speechConfig.engineID, .notLoaded)
        precondition(!titles(submenu(makeMenu(), L("Models"))).contains(L("Unload Models")))
        app.hotkeys.suspended = true
        let shortcut = makeMenu()
        precondition(titles(shortcut).contains(L("Set Up Shortcut…")))
        record("shortcut-unavailable", shortcut, capture: false)

        // Missing local model files produce a real retained recording without
        // microphone, credential, model-download or text-insertion access.
        settings.llm.select(.none)
        app.pipeline.insertionEnabled = false
        // One second clears the silence gate, so the missing model reaches recovery.
        app.pipeline.processSamples([Float](repeating: 0.01, count: 16_000))
        let busy = makeMenu()
        precondition(busy.items.first?.isEnabled == false)
        precondition(busy.items.first { $0.title == L("Glyvox Settings…") }?.isEnabled == true)
        precondition(titles(busy).contains(L("Cancel Dictation")))
        record("processing", busy, capture: false)
        let deadline = Date().addingTimeInterval(5)
        while app.pipeline.isBusy && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        precondition(app.pipeline.hasRecoverableRecording && app.pipeline.lastIssue != nil,
                     "Missing local files must retain a recovery recording")
        let recovery = makeMenu()
        let actions = submenu(recovery, L("Recover Last Dictation"))
        precondition(titles(actions) == [L("Review Last Dictation…"), L("Retry Transcription"), L("Discard Recording")],
                     "Unexpected recovery actions: \(titles(actions))")
        record("recovery", recovery)
        record("recovery-actions", actions)
        guard let discard = actions.items.firstIndex(where: { $0.title == L("Discard Recording") }) else {
            preconditionFailure("Missing discard action")
        }
        actions.performActionForItem(at: discard)
        precondition(!app.pipeline.hasRecoverableRecording, "Native discard must reach the real pipeline")
        precondition(!titles(makeMenu()).contains(L("Recover Last Dictation")))

        let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try! data.write(to: directory.appendingPathComponent("menu-verification.json"))
        print("PASS (\(report["language"] ?? "")): native menu groups, localized titles, shortcut badge, provider/profile states, long names, missing device, busy/recovery and discard")
    }

    private static func captureMenu(_ menu: NSMenu, to url: URL) {
        let request = CaptureRequest(menu: menu, url: url)
        // A busy Mac can show the menu's window later, or close the menu.
        for attempt in 1...4 where !request.captured {
            let timer = Timer(timeInterval: 0.25 * Double(attempt), repeats: false) { _ in
                MainActor.assumeIsolated { request.capture() }
            }
            RunLoop.main.add(timer, forMode: .eventTracking)
            menu.popUp(positioning: nil, at: NSPoint(x: 350, y: 650), in: nil)
            timer.invalidate()
        }
        precondition(request.captured, "Could not capture the fixture's native menu: \(url.lastPathComponent)")
    }

    @MainActor private final class CaptureRequest {
        let menu: NSMenu
        let url: URL
        var captured = false

        init(menu: NSMenu, url: URL) { self.menu = menu; self.url = url }

        func capture() {
            defer { menu.cancelTracking() }
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            guard let info = windows.first(where: {
                ($0[kCGWindowOwnerPID as String] as? Int32) == ProcessInfo.processInfo.processIdentifier
                    && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0
            }), let number = info[kCGWindowNumber as String] as? UInt32 else { return }
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else { return }
            let capture = unsafeBitCast(symbol, to: Capture.self)
            guard let image = capture(.null, 1 << 3, number, 1 << 0)?.takeRetainedValue(),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
            try! png.write(to: url)
            captured = true
        }
    }
}
#endif
