#if DEBUG
import GlyvoxCore
import AppKit
import SwiftUI

/// Runs production Configuration controls in a live window with disposable settings.
/// No hotkeys, microphone capture, credential reads, updater or cleanup actions start.
@MainActor
enum SettingsSearchVerification {
    static func run(to directory: URL, discoOnly: Bool = false) {
        setbuf(stdout, nil)
        let offscreen = RenderMode.value("SEARCH_OFFSCREEN") == "1"
        let failureTag = offscreen ? "SETTINGS_SEARCH_OFFSCREEN_FAIL" : "SETTINGS_SEARCH_FAIL"
        guard LocalE2E.isActive, !offscreen || !discoOnly else {
            print("\(failureTag) requires --e2e-local and settings-search for offscreen checks")
            return
        }
        LegacyAccessibility.enableEnhancedUserInterface()
        if !offscreen {
            do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
            catch { print("SETTINGS_SEARCH_FAIL output directory: \(error)"); return }
        }
        let suite = "glyvox.settings-search.\(UUID().uuidString)"
        let defaults = DebugScratch.defaults(suite)
        defer { DebugScratch.removeDefaults(suite) }
        let container = AppContainer(settings: AppSettings(defaults: defaults), dataDirectory: LocalE2E.directory.appendingPathComponent("settings-search"))
        container.microphones.useRenderDevices([
            Microphone(id: 100, uid: "search-fixture", name: "Fixture Microphone")
        ], systemDefaultID: 100)
        container.navigation.page = .configuration
        if discoOnly {
            // Start with explicit preferences so returning to the initial
            // choice restores the exact same persistent domain.
            container.settings.interfaceStyle = .standard
            container.settings.hudStyle = .classic
            container.settings.hudDiscoEnabled = false
        }
        let originalSettings = defaults.persistentDomain(forName: DebugScratch.domain(suite)) ?? [:]

        for (name, appearance, height, reduced) in [
            ("light-minimum", NSAppearance.Name.aqua, CGFloat(600), false),
            ("dark-tall-no-motion", NSAppearance.Name.darkAqua, CGFloat(900), true)
        ] {
            let search = SettingsSearchState()
            // The page gets precisely the same width as the expanded main window.
            let root = ConfigurationPage(search: search)
                .environment(container)
                .transaction { $0.disablesAnimations = reduced }
                .contentIsland()
                .background(Theme.chromeBackground)
                .windowAppearance(from: container.settings)
            let host = NSHostingView(rootView: root)
            let frame = NSRect(x: 200, y: 100, width: Theme.windowWidth - Theme.sidebarWidth, height: height)
            if offscreen {
                host.sizingOptions = []
                if let failure = checkOffscreen(name, search: search, experiments: container.experiments, host: host, frame: frame, appearance: appearance) {
                    print("SETTINGS_SEARCH_OFFSCREEN_FAIL \(name) \(failure)")
                    return
                }
                continue
            }
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Settings Search Verification"
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            settle()
            let scroll = scrollViews(host).first!
            precondition(search.matches.isEmpty && search.selectedID == nil)
            capture(window, to: directory.appendingPathComponent("\(name)-empty.png"))
            func query(_ text: String, title: String, file: String) {
                search.query = text
                settle()
                precondition(search.matches.first?.title == title, "\(text) must find \(title): \(search.matches)")
                capture(window, to: directory.appendingPathComponent("\(name)-\(file).png"))
                verifyVisible(search, in: host, scroll: scroll)
            }

            if discoOnly {
                func toggle() -> NSObject {
                    guard let toggle = descendants(window).first(where: {
                        value($0, "accessibilityIdentifier") as? String == "settings.hudDisco"
                    }) else { preconditionFailure("Disco must expose its actual toggle") }
                    return toggle
                }
                func press(_ control: NSObject? = nil) {
                    precondition(performPress(control ?? toggle()))
                    settle()
                }
                // The recording-window picker opens with one row of three.
                func styleTiles() -> Int {
                    let titles = Set(HUDStyle.allCases.map(\.title))
                    return Set(descendants(window).filter { value($0, "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue }
                        .compactMap { value($0, "accessibilityLabel") as? String }).intersection(titles).count
                }
                func showAll() -> NSObject {
                    guard let button = descendants(window).first(where: {
                        value($0, "accessibilityIdentifier") as? String == "settings.hudStyle.show-all"
                    }) else { preconditionFailure("The style picker must expose Show All") }
                    return button
                }
                if RenderMode.value("INTERFACE_STYLE") == nil {
                    let theme = container.settings.appearance
                    query("interface style", title: "Interface style", file: "interface-style")
                    for style in [InterfaceStyle.neumorphism, .flat] {
                        let id = "settings.interfaceStyle.\(style.rawValue)"
                        guard let button = descendants(window).first(where: {
                            value($0, "accessibilityIdentifier") as? String == id
                        }) else { preconditionFailure("Missing style picker: \(id)") }
                        press(button)
                        precondition(container.settings.interfaceStyle == style &&
                                     AppSettings(defaults: defaults).interfaceStyle == style &&
                                     container.settings.appearance == theme)
                        capture(window, to: directory.appendingPathComponent("\(name)-\(style.rawValue).png"))
                    }
                    print("PASS: both interface choices persist independently of theme")
                }
                // The lazy grid lists its tiles only while they are on screen.
                query("recording window", title: "Recording window", file: "styles-collapsed")
                precondition(styleTiles() == CollapsedChoices.count, "Collapsed styles: \(styleTiles())")
                press(showAll())
                precondition(styleTiles() == HUDStyle.allCases.count, "Show All must list every style: \(styleTiles())")
                capture(window, to: directory.appendingPathComponent("\(name)-styles-expanded.png"))
                press(showAll())
                precondition(styleTiles() == CollapsedChoices.count, "Show Less must return to one row: \(styleTiles())")
                query("disco", title: "Disco", file: "disco-found")
                precondition(!container.settings.hudDiscoEnabled, "Search must not enable Disco")
                press()
                precondition(container.settings.hudDiscoEnabled && AppSettings(defaults: defaults).hudDiscoEnabled,
                             "The native Disco switch must enable and persist its preference")
                capture(window, to: directory.appendingPathComponent("\(name)-disco-on.png"))
                search.clear(); settle()
                container.settings.hudStyle = .none; settle()
                precondition(!descendants(window).contains {
                    value($0, "accessibilityIdentifier") as? String == "settings.hudDisco"
                }, "None must hide the switch")
                query("disco", title: "Disco", file: "disco-none")
                precondition(value(toggle(), "isAccessibilityEnabled") as? Bool == false)
                precondition(container.settings.hudDiscoEnabled, "None and searching must preserve the preference")
                container.settings.hudStyle = .classic; settle()
                press()
                precondition(!container.settings.hudDiscoEnabled && !AppSettings(defaults: defaults).hudDiscoEnabled)
                search.clear(); settle()
                window.orderOut(nil)
                print("HUD_DISCO_SETTINGS_PASS \(name) native-toggle persistence search None-hidden-disabled-preserved")
                continue
            }
            let find = key("f", code: 3, modifiers: .command, window: window)
            precondition(window.performKeyEquivalent(with: find), "Command-F must focus settings search")
            settle()
            guard let editor = window.firstResponder as? NSTextView else {
                preconditionFailure("Search must keep native text editing focus")
            }
            editor.insertText("trigger delay", replacementRange: editor.selectedRange())
            settle()
            precondition(search.query == "trigger delay" && search.matches.first?.title == "Trigger Delay")
            window.sendEvent(key(String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125, window: window))
            settle()
            precondition(search.matches[search.selectedIndex!].title == String(localized: AccessibilityPage.current.title), "Down must navigate results")
            window.sendEvent(key("\r", code: 36, window: window))
            settle()
            precondition(search.matches[search.selectedIndex!].title == "Trigger Delay", "Return must wrap results")
            window.sendEvent(key("\u{1b}", code: 53, window: window))
            settle()
            precondition(search.query.isEmpty && search.matches.isEmpty, "Escape must clear search")

            query("guided setup", title: "Guided setup", file: "guided-setup")
            query("when you quit", title: "Download updates automatically", file: "description")
            let bottom = scroll.contentView.bounds.origin.y
            precondition(bottom > 500, "A lower setting must actually scroll into view")
            query("appearance", title: "Language", file: "section")
            precondition(search.matches.count >= 2, "Section search must include its settings")
            precondition(scroll.contentView.bounds.origin.y < bottom, "An earlier result must scroll upward")
            let first = search.selectedID
            search.move(by: -1)
            settle()
            precondition(search.selectedID == search.matches.last?.id)
            search.move(by: 1)
            settle()
            precondition(search.selectedID == first, "Navigation must wrap in both directions")
            query("trigger delay", title: "Trigger Delay", file: "exact-title")
            precondition(search.matches.count == 2, "Title and description matches must both be navigable")
            search.move(by: 1)
            settle()
            verifyVisible(search, in: host, scroll: scroll)
            precondition(search.matches[search.selectedIndex!].title == String(localized: AccessibilityPage.current.title))

            query("stdin", title: "Executable script", file: "conditional-script")
            precondition(container.settings.outputDestination != .script)
            query("preview language", title: "Preview language", file: "conditional-preview")
            precondition(!container.settings.livePreviewEnabled)
            query("timer position", title: "Timer position", file: "conditional-timer")
            precondition(!container.settings.hudTimer.isEnabled)
            // Esc cannot cancel while ⇧⌘E is held to talk, so the row is hidden until someone looks for it.
            let shortcut = container.settings.hotkey
            let savedShortcut = defaults.data(forKey: "settings.hotkey")
            container.settings.hotkey = Hotkey(keyCode: 14, modifiers: Hotkey.maskCommand | Hotkey.maskShift)
            query("cancel recording", title: "Cancel recording", file: "conditional-cancel")
            precondition(!container.escapeCancelsDictation && search.matches.first?.detail == "Choose Toggle")
            container.settings.hotkey = shortcut
            // Putting it back saves it; what was saved before, or nothing, is what searching must leave.
            defaults.set(savedShortcut, forKey: "settings.hotkey")
            query("light app icon", title: "Light app icon", file: "app-icon")
            query("disco", title: "Disco", file: "disco")
            precondition(!container.settings.hudDiscoEnabled, "Finding Disco must not enable it")
            query("disco intensity", title: "Disco intensity", file: "conditional-disco-intensity")
            precondition(!container.settings.hudDiscoEnabled && container.settings.hudDiscoIntensity == AppSettings.defaultDiscoIntensity,
                         "Finding Disco intensity must neither enable Disco nor change its intensity")
            query("speech languages", title: "Language", file: "interface-language")
            precondition(container.interfaceLanguage.selection == nil, "Finding Language must not choose one")
            query("physical inputs", title: "Input channel", file: "conditional-channel")

            search.query = "not-a-setting-🎙️"
            settle()
            precondition(search.matches.isEmpty && search.matchedIDs.isEmpty && search.selectedID == nil)
            capture(window, to: directory.appendingPathComponent("\(name)-no-results.png"))

            // Rapid typing must apply only the final value after the debounce.
            let passes = search.queryPasses
            search.query = "history"
            pump(0.03)
            search.query = "permissions"
            pump(0.03)
            search.query = "maximum recording"
            settle()
            precondition(search.queryPasses == passes + 1, "Rapid typing must cancel stale searches")
            precondition(search.matches.first?.title == "Maximum recording")

            let builds = search.indexBuilds, searches = search.queryPasses
            for step in 0..<30 {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step * 20)))
                scroll.reflectScrolledClipView(scroll.contentView)
                host.layoutSubtreeIfNeeded()
                pump(0.01)
            }
            precondition(search.indexBuilds == builds && search.queryPasses == searches,
                         "Scrolling must not rebuild the index or rerun search")
            search.clear()
            settle()
            precondition(search.matches.isEmpty && search.selectedID == nil)
            window.orderOut(nil)
            print("SETTINGS_SEARCH_PASS \(name) title-section-description conditional-settings navigation debounce scroll-no-index-work")
        }
        let finalSettings = defaults.persistentDomain(forName: DebugScratch.domain(suite)) ?? [:]
        let changedKeys = Set(originalSettings.keys).union(finalSettings.keys).filter {
            !NSDictionary(dictionary: [$0: originalSettings[$0] ?? NSNull()])
                .isEqual(to: [$0: finalSettings[$0] ?? NSNull()])
        }
        if offscreen {
            guard changedKeys.isEmpty else {
                print("SETTINGS_SEARCH_OFFSCREEN_FAIL changed-keys=\(changedKeys.sorted())")
                return
            }
            print("SETTINGS_SEARCH_OFFSCREEN_PASS cases=2 queries=8 focus-unchanged settings-unchanged")
            return
        }
        precondition(changedKeys.isEmpty,
                     "Searching must not mutate settings: \(changedKeys.sorted())")
        print("SETTINGS_SEARCH_PASS settings-unchanged")
    }

    private final class SearchPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func noResponder(for eventSelector: Selector) {}
    }

    /// Exercises the real index, debounce and scroll view without keyboard input or screen capture.
    /// A missing accessibility hierarchy is a failed check, never evidence of a stable scroll.
    private static func checkOffscreen(_ name: String, search: SettingsSearchState, experiments: ExperimentalFeatures,
                                       host: NSView, frame: NSRect, appearance: NSAppearance.Name) -> String? {
        let key = NSApp.keyWindow
        let main = NSApp.mainWindow
        let active = NSApp.isActive
        let panel = SearchPanel(contentRect: frame, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.animationBehavior = .none
        panel.alphaValue = 0
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: appearance)
        panel.contentView = host
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }

        func focusUnchanged() -> Bool {
            !panel.isKeyWindow && !panel.isMainWindow && NSApp.keyWindow === key &&
                NSApp.mainWindow === main && NSApp.isActive == active
        }
        func layout() {
            host.layoutSubtreeIfNeeded()
            settle()
            host.layoutSubtreeIfNeeded()
        }
        func rowFrame(_ row: NSObject) -> NSRect {
            (value(row, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
        }
        layout()
        // Some systems only publish SwiftUI rows after the window is ordered.
        if search.indexBuilds == 0 || !descendants(panel).contains(where: {
            (value($0, "accessibilityIdentifier") as? String)?.hasPrefix("settings.row.") == true &&
                !rowFrame($0).isEmpty
        }) {
            panel.orderBack(nil)
            layout()
        }
        guard focusUnchanged() else { return "focus changed during setup" }
        guard search.indexBuilds > 0, let scroll = scrollViews(host).first,
              abs(host.bounds.height - frame.height) < 1, abs(host.bounds.width - frame.width) < 1 else {
            return "invalid layout host=\(host.bounds.size) index-builds=\(search.indexBuilds)"
        }
        print("SETTINGS_SEARCH_OFFSCREEN_BEGIN \(name) size=\(host.bounds.size) ordered=\(panel.isVisible)")
        var previous = scroll.contentView.bounds.origin.y
        for (step, query, title) in [
            ("shift", String(localized: "Shift to send"), String(localized: "Shift to send")),
            ("updates", String(localized: "Installs when you quit"), String(localized: "Download updates automatically")),
            ("appearance", String(localized: "Appearance"), String(localized: "Language")),
            ("experiments", String(localized: "Experimental features"), String(localized: "Identify speakers"))
        ] {
            search.query = query
            layout()
            guard focusUnchanged() else { return "\(step) focus changed while searching" }
            guard search.appliedQuery == query, let id = search.selectedID, id.title == title else {
                return "\(step) expected=\(title) actual=\(search.selectedID?.title ?? "none")"
            }
            let settled = scroll.contentView.bounds.origin
            let moved = step == "appearance" ? settled.y < previous : settled.y > previous
            guard moved else {
                return "\(step) unexpected scroll \(previous) -> \(settled.y)"
            }
            previous = settled.y
            let identifier = "settings.row.\(id.section).\(id.title)"
            var initialFrame: NSRect?
            for phase in ["immediate", "delayed"] {
                if phase == "delayed" { layout() }
                let before = scroll.contentView.bounds.origin
                let tree = descendants(panel)
                guard let row = tree.first(where: { value($0, "accessibilityIdentifier") as? String == identifier }) else {
                    return "\(step) \(phase) missing=\(identifier) ax-count=\(tree.count)"
                }
                let rect = rowFrame(row)
                let viewport = scroll.accessibilityFrame()
                let after = scroll.contentView.bounds.origin
                let state = "\(step) \(phase) y=\(settled.y)/\(before.y)/\(after.y) row=\(rect) viewport=\(viewport)"
                guard focusUnchanged() else { return "focus changed: \(state)" }
                guard search.selectedID == id else { return "selection changed: \(state)" }
                guard before == settled, after == settled else { return "offset changed: \(state)" }
                let visible = viewport.intersection(rect)
                guard !rect.isEmpty, !rect.isInfinite, !viewport.isEmpty, !viewport.isInfinite,
                      visible.height >= rect.height - 1, visible.width > 0 else { return "invalid or clipped row: \(state)" }
                if let initialFrame, abs(initialFrame.minY - rect.minY) > 1 {
                    return "row moved from \(initialFrame.minY): \(state)"
                }
                initialFrame = rect
                print("SETTINGS_SEARCH_OFFSCREEN_CHECK \(name) \(state)")
            }
        }
        // Exercise the actual SwiftUI binding on the disposable in-process panel.
        let feature = ExperimentalFeature.speakerIdentification
        guard !experiments[feature] else { return "search changed experiment" }
        for expected in [true, false] {
            guard let toggle = descendants(panel).first(where: {
                value($0, "accessibilityIdentifier") as? String == "settings.experiment." + feature.id
            }), performPress(toggle) else { return "experiment switch unavailable" }
            layout()
            guard focusUnchanged(), experiments[feature] == expected else { return "experiment switch did not apply" }
        }
        print("EXPERIMENT_SWITCH_PASS \(name) off-on-off")
        return nil
    }

    private static func performPress(_ object: NSObject) -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        let action = unsafeBitCast(object.method(for: selector),
            to: (@convention(c) (NSObject, Selector) -> Bool).self)
        return action(object, selector)
    }

    private static func verifyVisible(_ search: SettingsSearchState, in host: NSView, scroll: NSScrollView) {
        guard let id = search.selectedID else { preconditionFailure("No selected result") }
        let identifier = "settings.row.\(id.section).\(id.title)"
        // Reading the accessibility tree runs a SwiftUI focus update that
        // reapplies the scroll view's stored offset, as VoiceOver does. A settled
        // result must stay where the user sees it.
        let settled = scroll.contentView.bounds.origin
        let elements = descendants(host.window!)
        precondition(scroll.contentView.bounds.origin == settled,
                     "An accessibility update moved the settled result: \(settled.y) -> \(scroll.contentView.bounds.origin.y)")
        guard let row = elements.first(where: { value($0, "accessibilityIdentifier") as? String == identifier }) else {
            print("AX_ROWS", elements.map { "\(type(of: $0)): \(value($0, "accessibilityIdentifier") ?? "nil") \(value($0, "accessibilityLabel") ?? "")" })
            preconditionFailure("Result must be accessible: \(identifier)")
        }
        let viewport = scroll.accessibilityFrame()
        let frame = (value(row, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
        precondition(frame.height > 0 && viewport.intersection(frame).height >= min(frame.height, viewport.height) - 1,
                     "Selected row must be visible below the header: \(frame) within \(viewport)")
    }

    private static func value(_ element: NSObject, _ key: String) -> Any? {
        element.responds(to: NSSelectorFromString(key)) ? element.value(forKey: key) : nil
    }

    private static func descendants(_ element: Any) -> [NSObject] {
        guard let accessible = element as? NSObject else { return [] }
        return [accessible] + ((value(accessible, "accessibilityChildren") as? [Any]) ?? []).flatMap(descendants)
    }

    private static func scrollViews(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }

    private static func settle() { pump(0.55) }
    private static func pump(_ duration: Double) { RunLoop.main.run(until: Date().addingTimeInterval(duration)) }

    private static func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private static func capture(_ window: NSWindow, to path: URL) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage"),
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            preconditionFailure("Own-window compositor capture failed")
        }
        try! data.write(to: path)
    }
}
#endif
