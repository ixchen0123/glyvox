#if DEBUG
import GlyvoxCore
import AppKit
import SwiftUI

/// `--render-window a11y-audit <dir>`: walks the actual accessibility tree of every
/// page, overlay and onboarding step in its own windows, at the
/// Default and Larger text sizes. Every interactive element must expose a role and a
/// non-empty name; unnamed images must be hidden; custom controls must expose state.
/// It writes one tree dump per surface for manual review and exits nonzero on a
/// violation. It reads only its own windows and never enables VoiceOver.
@MainActor
enum AccessibilityAudit {
    private final class SilentWindow: NSWindow {
        override func noResponder(for eventSelector: Selector) {}
    }

    struct Node {
        let role: String
        let subrole: String
        let label: String
        let title: String
        let value: String
        let help: String
        let placeholder: String
        let identifier: String
        let enabled: Bool
        let selected: Bool
        let depth: Int
        let frame: CGRect

        var name: String { [label, title].first { !$0.isEmpty } ?? "" }
        var line: String {
            let parts = [role + (subrole.isEmpty ? "" : "/\(subrole)"), "name=\(name.debugDescription)",
                         !label.isEmpty && !title.isEmpty && label != title ? "title=\(title.debugDescription)" : nil,
                         value.isEmpty ? nil : "value=\(value.debugDescription)",
                         help.isEmpty ? nil : "help=\(help.debugDescription)",
                         placeholder.isEmpty ? nil : "placeholder=\(placeholder.debugDescription)",
                         identifier.isEmpty ? nil : "id=\(identifier)",
                         enabled ? nil : "disabled", selected ? "selected" : nil,
                         frame.isNull || frame.isInfinite ? nil
                            : "@\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"]
            return String(repeating: "  ", count: depth) + parts.compactMap { $0 }.joined(separator: " ")
        }
    }

    /// Roles that VoiceOver users operate; each needs a spoken name.
    static let interactiveRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXSlider", "AXPopUpButton", "AXMenuButton",
        "AXTextField", "AXTextArea", "AXIncrementor", "AXLink", "AXDisclosureTriangle", "AXComboBox",
        "AXSegmentedControl", "AXSwitch", "AXToggle",
    ]

    static func run(to directory: URL) {
        setbuf(stdout, nil)
        precondition(LocalE2E.isActive && RenderMode.isActive, "Use --e2e-local with --render-window a11y-audit")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        LegacyAccessibility.enableEnhancedUserInterface()
        let container = PreviewData.container
        container.navigation.sidebarCollapsed = false
        var violations: [String] = []
        var surfaces = 0
        let savedTextSize = container.settings.textSize
        defer { container.settings.textSize = savedTextSize }
        for size in [TextSizePreference.standard, .larger] {
            // The main window applies the saved preference itself, which would
            // override an outer environment; set the preview suite's value.
            container.settings.textSize = size
            func audit<V: View>(_ name: String, _ root: V, height: CGFloat = 720,
                                expect: ([Node]) -> [String] = { _ in [] }) {
                let window = show(root.environment(container).textSize(size), height: height)
                let nodes = tree(window)
                surfaces += 1
                let file = directory.appendingPathComponent("\(name)-\(size.rawValue).txt")
                try? nodes.map(\.line).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
                violations += (check(nodes) + expect(nodes)).map { "\(name) [\(size.rawValue)]: \($0)" }
                window.orderOut(nil)
                window.contentView = nil
                pump()
            }
            for page in Page.allCases {
                container.navigation.page = page
                audit("page-\(page.rawValue)", MainWindowView(), expect: { expectations(for: page, $0) })
            }
            // Profile by app (AD-080) rows exist only while the switch is on.
            container.navigation.page = .profiles
            container.profiles.setChoosesProfileByApp(true)
            let rules = [container.profiles.addAppRule(.family(.terminal), profileID: RefinementProfile.verbatimID),
                         container.profiles.addAppRule(.app(bundleID: "com.apple.TextEdit"), profileID: RefinementProfile.conciseID,
                                                       appName: "TextEdit")].compactMap { $0 }
            audit("page-profiles-by-app", MainWindowView(), height: 1100, expect: profileRuleExpectations)
            for rule in rules { container.profiles.removeAppRule(id: rule.id) }
            container.profiles.setChoosesProfileByApp(false)
            container.navigation.page = .home
            audit("overlay-microphone", MainWindowView(previewOverlay: .microphone, microphoneRenderLevel: 0.4))
            container.navigation.sidebarCollapsed = true
            audit("sidebar-collapsed", MainWindowView())
            container.navigation.sidebarCollapsed = false
            for step in OnboardingProgress.Step.allCases {
                container.settings.onboarding.present()
                container.settings.onboarding.move(to: step)
                audit("onboarding-\(step.rawValue)", SetupWindowView())
            }
            for permission in PermissionGuide.Permission.allCases {
                audit("permission-guide-\(permission.rawValue)", PermissionGuideView(guide: .preview(permission)), height: 480)
                if permission == .accessibility {
                    audit("permission-guide-partial", PermissionGuideView(guide: .preview(permission, partial: true)), height: 480)
                }
            }
            container.settings.onboarding.dismiss()
            // Review before pasting (AD-190): each row's answers, the typed answer and the footer actions.
            for state in [ReviewSamples.State.three, .misheard] {
                let review = ReviewSamples.review(state)
                audit("review-before-pasting-\(state.rawValue)", ReviewRender(review: review),
                      height: 420, expect: { nodes in
                    let play = review.items.first?.isApproximate == true
                        ? String(localized: "Play Nearby Audio") : String(localized: "Play Clip")
                    var named: [(String, String)] = [
                        ("dictationReview.paste", String(localized: "Paste")),
                        ("dictationReview.keepDraft", String(localized: "Keep Draft")),
                        ("dictationReview.row0.play", play),
                    ]
                    if state == .three {
                        named.append(("dictationReview.row0.option2", ReviewSession.originalLabel))
                        named.append(("dictationReview.row0.edit", String(localized: "Edit")))
                    } else {
                        // The sample sentence follows the interface language.
                        named.append(("dictationReview.row0.field", review.items.first?.proposed ?? "Mara"))
                    }
                    return named.filter { id, label in !nodes.contains { $0.identifier == id && $0.line.contains(label) } }
                        .map { "missing \($0.1) (\($0.0))" }
                        + (nodes.contains { $0.identifier == "dictationReview.row0" } ? [] : ["missing the first row"])
                })
            }
            // Words from another app, some to add and some left out (AD-458).
            let words = PreviewData.importList(on: "vocabulary-import", in: container)
            audit("vocabulary-import", VocabularyImportSheet(onAdd: { _ in }, checked: words), expect: { nodes in
                [String(localized: "Words to import"), String(localized: "Add \(words?.plan.added.count ?? 0) Words"), String(localized: "\(words?.plan.skipped.count ?? 0) skipped")]
                    .filter { label in !nodes.contains { $0.line.contains(label) } }
                    .map { "missing \($0)" }
            })
            container.navigation.drafts.discardList()
            // A word picked in a dictation (AD-461).
            let correction = container.navigation.drafts.beginCorrection(in: "audit", picked: "gly vox")
            audit("history-vocabulary", HistoryVocabularyForm(draft: correction, close: {}, onAdd: {}), height: 200, expect: { nodes in
                [String(localized: "Word or misheard phrase"), String(localized: "Replace with"), String(localized: "Cancel"), String(localized: "Add")]
                    .filter { label in !nodes.contains { $0.name == label } }
                    .map { "missing \($0)" }
            })
            container.navigation.drafts.discardCorrection()
            // The transcript editor with its Recent names and Summarize menus (AD-086).
            let llm = container.settings.llm
            container.settings.llm = LLMConfig(kind: .openAICompatible, model: "audit-fixture")
            try? container.history?.rememberSpeakerNames(["Morgan Lee", "林語晴"])
            audit("media-editor", MediaDocumentEditor(initial: MediaPreview.document), height: 580, expect: { nodes in
                // Expected names come from the catalogs so the audit passes in every shipped language.
                [String(localized: "Recent names for Speaker \(1)"), String(localized: "Summarize")]
                    .filter { label in !nodes.contains { $0.line.contains(label) } }
                    .map { "missing \($0)" }
            })
            container.settings.llm = llm
        }
        let report = directory.appendingPathComponent("violations.txt")
        try? violations.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
        for violation in violations { print("A11Y_VIOLATION \(violation)") }
        precondition(violations.isEmpty, "\(violations.count) accessibility violation(s); see \(report.path)")
        print("A11Y_AUDIT_PASS surfaces=\(surfaces) sizes=default,larger dumps=\(directory.path)")
    }

    /// The rule switch, each rule's profile picker and removal, and the Add Rule menu.
    static func profileRuleExpectations(_ nodes: [Node]) -> [String] {
        var problems: [String] = []
        if !nodes.contains(where: { $0.role == "AXHeading" && $0.name == String(localized: "Profile by app") }) {
            problems.append("Profile by app must be a heading")
        }
        if !nodes.contains(where: { $0.identifier == "profiles.byApp" && $0.name == String(localized: "Choose profile by app") }) {
            problems.append("the Choose profile by app switch must be named")
        }
        if !nodes.contains(where: { $0.role == "AXMenuButton" && $0.name == String(localized: "Add Rule") }) {
            problems.append("Add Rule must be a named menu button")
        }
        let terminals = AppFamily.terminal.ruleTitle
        for name in [String(localized: "Profile for \(terminals)"), String(localized: "Remove rule for \(terminals)")]
            where !nodes.contains(where: { $0.name == name }) {
            problems.append("missing control named \(name)")
        }
        return problems
    }

    /// Specific labels and states this audit introduced, checked on the real tree.
    static func expectations(for page: Page, _ nodes: [Node]) -> [String] {
        var problems: [String] = []
        let headings = nodes.filter { $0.role == "AXHeading" }
        if !headings.contains(where: { $0.name == page.title }) { problems.append("page title is not a heading") }
        switch page {
        case .home:
            let period = String(localized: "Statistics period")
            if !nodes.contains(where: { $0.role == "AXPopUpButton" && $0.name == period && !$0.value.isEmpty }) {
                problems.append("the period filter must be a pop-up button named \(period) with its choice as value")
            }
        case .profiles:
            if !nodes.contains(where: { $0.identifier == "profiles.picker" && $0.name == String(localized: "Profile")
                && !$0.value.isEmpty && interactiveRoles.contains($0.role) }) {
                problems.append("The profile menu must expose its name and selected profile")
            }
            if !nodes.contains(where: { $0.identifier == "profiles.rename" && $0.name == String(localized: "Rename Profile") })
                || nodes.contains(where: { $0.identifier == "profiles.name" }) {
                problems.append("Show a named rename button and keep the name field hidden until editing")
            }
        case .configuration:
            if !nodes.contains(where: { $0.identifier == "settings.guided-setup" && $0.role == "AXButton" }) {
                problems.append("Settings must expose the guided setup button")
            }
            if headings.count < 6 { problems.append("Settings sections must be headings (found \(headings.count))") }
            // SoftPicker draws its own label above the default size; the native
            // picker must stay in the tree with its name and current value.
            let pickers = nodes.filter { $0.role == "AXPopUpButton" && !$0.name.isEmpty && !$0.value.isEmpty }
            if pickers.count < 4 { problems.append("Settings menu pickers must expose name and value (found \(pickers.count))") }
            guard let picker = nodes.firstIndex(where: { $0.identifier == "settings.textSize" }) else {
                problems.append("missing Text size picker"); break
            }
            let options = nodes[(picker + 1)...].prefix { $0.depth > nodes[picker].depth }.filter { $0.role == "AXButton" }
            let selected = String(localized: "Selected")
            if options.count != TextSizePreference.allCases.count || options.filter({ $0.value == selected }).count != 1 {
                problems.append("Text size options must expose exactly one Selected value: \(options.map(\.line))")
            }
        case .history:
            // AX frames are in screen coordinates, with positive y pointing up.
            if let filter = nodes.first(where: { $0.identifier == "history.filter" }),
               let timeline = nodes.first(where: { $0.identifier == "history.timeline" }) {
                if abs(filter.frame.minY - timeline.frame.maxY - Theme.controlSpacing) > 0.5 {
                    problems.append("History needs a fixed gap between the filter and scrolling timeline")
                }
            } else {
                problems.append("History must expose both the filter and the timeline")
            }
            let entries = nodes.filter { $0.role == "AXGroup" && $0.identifier.hasPrefix("history.entry.") }
            if entries.isEmpty || entries.contains(where: { $0.name.isEmpty }) {
                problems.append("History cards must be named groups so their actions have context")
            }
        default: break
        }
        return problems
    }

    /// Rules applied to one surface's tree.
    static func check(_ nodes: [Node]) -> [String] {
        var problems: [String] = []
        for node in nodes {
            let describe = node.line.trimmingCharacters(in: .whitespaces)
            // Native scroll bar parts are named by AppKit's scroll bar itself.
            let scrollerPart = ["AXIncrementArrow", "AXDecrementArrow", "AXIncrementPage", "AXDecrementPage"].contains(node.subrole)
            if interactiveRoles.contains(node.role), !scrollerPart {
                // A placeholder disappears once text is entered; fields need their own name.
                let spoken = node.name
                if spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    problems.append("unnamed control: \(describe)")
                }
                // SwiftUI falls back to an SF Symbol's description when a label holds only an image.
                if ["Chevron", "Up and down", "Ellipsis"].contains(where: { node.label.contains($0) || node.title.contains($0) }) {
                    problems.append("symbol name used as a control name: \(describe)")
                }
            }
            if node.role == "AXImage", node.name.isEmpty {
                problems.append("unnamed image is not hidden: \(describe)")
            }
            if ["AXSlider", "AXCheckBox", "AXSwitch", "AXToggle"].contains(node.role), node.value.isEmpty {
                problems.append("control without a value: \(describe)")
            }
            if node.role == "AXUnknown" || node.role.isEmpty {
                problems.append("element without a role: \(describe)")
            }
        }
        return problems
    }

    static func tree(_ window: NSWindow) -> [Node] {
        var nodes: [Node] = []
        /// Modern NSAccessibility properties, or the legacy attribute API that some
        /// AppKit elements (outline rows) still implement instead.
        let legacy: [String: String] = [
            "accessibilityRole": "AXRole", "accessibilitySubrole": "AXSubrole", "accessibilityLabel": "AXDescription",
            "accessibilityTitle": "AXTitle", "accessibilityValue": "AXValue", "accessibilityHelp": "AXHelp",
            "accessibilityPlaceholderValue": "AXPlaceholderValue", "accessibilityIdentifier": "AXIdentifier",
            "isAccessibilityEnabled": "AXEnabled", "isAccessibilitySelected": "AXSelected",
            "accessibilityChildren": "AXChildren", "accessibilityRows": "AXRows",
        ]
        func attribute(_ object: NSObject, _ key: String) -> Any? {
            if object.responds(to: NSSelectorFromString(key)) { return object.value(forKey: key) }
            guard let name = legacy[key] else { return nil }
            return LegacyAccessibility.value(of: object, attribute: name)
        }
        func string(_ object: NSObject, _ key: String) -> String {
            let raw = attribute(object, key)
            if let text = raw as? String { return text }
            if let attributed = raw as? NSAttributedString { return attributed.string }
            if let number = raw as? NSNumber { return number.stringValue }
            return ""
        }
        func bool(_ object: NSObject, _ key: String, default fallback: Bool) -> Bool {
            attribute(object, key) as? Bool ?? fallback
        }
        func walk(_ object: Any, depth: Int) {
            guard let item = object as? NSObject else { return }
            let role = string(item, "accessibilityRole")
            if !(item is NSWindow), !role.isEmpty {
                let frame = (item.responds(to: NSSelectorFromString("accessibilityFrame"))
                    ? (item.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue : nil) ?? .zero
                nodes.append(Node(role: role, subrole: string(item, "accessibilitySubrole"),
                                  label: string(item, "accessibilityLabel"), title: string(item, "accessibilityTitle"),
                                  value: string(item, "accessibilityValue"), help: string(item, "accessibilityHelp"),
                                  placeholder: string(item, "accessibilityPlaceholderValue"),
                                  identifier: string(item, "accessibilityIdentifier"),
                                  enabled: bool(item, "isAccessibilityEnabled", default: true),
                                  selected: bool(item, "isAccessibilitySelected", default: false),
                                  depth: depth, frame: frame))
            }
            var children = attribute(item, "accessibilityChildren") as? [Any] ?? []
            // Native tables and outlines may expose their rows only through AXRows.
            if children.isEmpty { children = attribute(item, "accessibilityRows") as? [Any] ?? [] }
            for child in children { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return nodes
    }

    private static func show<V: View>(_ root: V, height: CGFloat) -> NSWindow {
        let window = SilentWindow(contentRect: NSRect(x: 150, y: 70, width: Theme.windowWidth, height: height),
                                  styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Glyvox accessibility audit"
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: root.frame(width: Theme.windowWidth, height: height)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.makeKeyAndOrderFront(nil)
        pump()
        return window
    }

    private static func pump() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
}
#endif
