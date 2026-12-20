import AppKit
import SwiftUI

/// What Settings > Command line and AI agents can install (AD-211). The file work runs off
/// the main actor through an injected installer, so renders and tests never touch a home folder.
@MainActor @Observable
final class CommandLineSetup {
    enum Target: String, CaseIterable, Identifiable, Sendable {
        case command, claudeCode, codex
        var id: String { rawValue }
    }

    enum Status: Equatable, Sendable {
        case notInstalled
        case installed(path: String)
        /// Installed by Glyvox, but an older version or a link to another copy.
        case outdated(path: String)
        /// Something Glyvox did not create is there; it is never replaced.
        case blocked(path: String)

        var path: String? {
            switch self {
            case .notInstalled: nil
            case .installed(let path), .outdated(let path), .blocked(let path): path
            }
        }
    }

    struct Installer: Sendable {
        var status: @Sendable (Target) -> Status
        var install: @Sendable (Target) throws -> Status
    }

    private(set) var statuses: [Target: Status] = [:]
    private(set) var failures: [Target: String] = [:]
    private(set) var installing: Target?
    @ObservationIgnored private let installer: Installer

    init(installer: Installer, statuses: [Target: Status] = [:], failures: [Target: String] = [:]) {
        self.installer = installer
        self.statuses = statuses
        self.failures = failures
    }

    func refresh() async {
        guard installing == nil else { return }
        let status = installer.status
        let found = await Task.detached {
            Dictionary(uniqueKeysWithValues: Target.allCases.map { ($0, status($0)) })
        }.value
        guard !Task.isCancelled, installing == nil else { return }
        for (target, value) in found where statuses[target] != value {
            statuses[target] = value
            failures[target] = nil
        }
    }

    func install(_ target: Target) async {
        guard installing == nil else { return }
        installing = target
        failures[target] = nil
        defer { installing = nil }
        let install = installer.install
        do { statuses[target] = try await Task.detached { try install(target) }.value }
        catch { failures[target] = error.localizedDescription }
    }
}

struct CommandLineSettings: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.revealSearchSettings) private var revealSearchSettings
    /// Nil until this copy has something to install; the rows then stay hidden.
    @State private var setup: CommandLineSetup?

    init() { _setup = State(initialValue: CommandLineSetup.initial()) }

    private var enabled: Bool { container.settings.commandLineEnabled }
    private var offReason: String? { enabled ? nil : String(localized: "Turn on Allow command-line control") }

    var body: some View {
        @Bindable var settings = container.settings
        PageSection("Command line and AI agents") {
            SettingsCard {
                SettingRow(title: "Allow command-line control",
                           subtitle: "Agents may send the text they read to their own AI service") {
                    Toggle("Allow command-line control", isOn: $settings.commandLineEnabled)
                        .labelsHidden().toggleStyle(.softSwitch)
                        .accessibilityIdentifier("settings.commandLine")
                }
                if enabled || revealSearchSettings {
                    RowDivider()
                    SettingRow(title: "Allow starting recordings",
                               detail: offReason ?? String(localized: "Commands and agents can turn on the microphone")) {
                        Toggle("Allow starting recordings", isOn: $settings.commandLineRecordingEnabled)
                            .labelsHidden().toggleStyle(.softSwitch)
                            .disabled(!enabled)
                            .accessibilityIdentifier("settings.commandLine.recording")
                    }
                    if let setup {
                        ForEach(CommandLineSetup.Target.allCases) { target in
                            RowDivider()
                            installRow(target, setup: setup)
                        }
                    }
                }
            }
        }
        .task(id: enabled) { if enabled && !RenderMode.isActive { await setup?.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The person may have removed a file that was in the way.
            if enabled && !RenderMode.isActive { Task { await setup?.refresh() } }
        }
    }

    private func installRow(_ target: CommandLineSetup.Target, setup: CommandLineSetup) -> some View {
        let status = setup.statuses[target]
        return SettingRow(title: target.title, detail: offReason ?? setup.failures[target] ?? target.detail(status)) {
            switch status {
            case .installed(let path):
                StatusDot(.ok).help(path)
            case .blocked(let path):
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
                .buttonStyle(SoftButtonStyle()).disabled(!enabled)
                .accessibilityIdentifier("settings.commandLine.reveal.\(target.rawValue)")
            case .notInstalled, .outdated, nil:
                Button(target.actionTitle(status)) { Task { await setup.install(target) } }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(!enabled || status == nil || setup.installing != nil)
                    // Two rows share the visible title, so each names its own skill.
                    .accessibilityLabel(Text(verbatim: "\(target.actionTitle(status)), \(String(localized: target.title))"))
                    .accessibilityIdentifier("settings.commandLine.install.\(target.rawValue)")
            }
        }
    }
}

private extension CommandLineSetup.Target {
    var title: LocalizedStringResource {
        switch self {
        case .command: "Terminal command"
        case .claudeCode: "Claude Code skill"
        case .codex: "Codex skill"
        }
    }

    func actionTitle(_ status: CommandLineSetup.Status?) -> String {
        var update = false
        if case .outdated = status { update = true }
        if self == .command { return update ? String(localized: "Update Command") : String(localized: "Install Command") }
        return update ? String(localized: "Update Skill") : String(localized: "Install Skill")
    }

    func detail(_ status: CommandLineSetup.Status?) -> String {
        switch status {
        case nil: String(localized: "Checking…")
        case .installed(let path): String(localized: "Installed at \(Self.display(path))")
        case .blocked(let path): String(localized: "Another file is at \(Self.display(path)). Move it, then try again.")
        case .outdated:
            self == .command ? String(localized: "Opens another copy of Glyvox") : String(localized: "An older version is installed")
        case .notInstalled:
            switch self {
            case .command: String(localized: "Adds glyvox to your terminal")
            case .claudeCode, .codex: String(localized: "Teaches the agent to use Glyvox")
            }
        }
    }

    /// Paths keep their left-to-right order in every language and shorten the home folder.
    static func display(_ path: String) -> String {
        WritingDirection.leftToRight((path as NSString).abbreviatingWithTildeInPath)
    }
}

extension CommandLineSetup {
    static func initial() -> CommandLineSetup? {
        #if DEBUG
        if let state = RenderMode.value("COMMAND_LINE") { return render(state) }
        #endif
        return nil
    }
}

#if DEBUG
extension CommandLineSetup {
    /// `GLYVOX_RENDER_COMMAND_LINE=new|installed|issues` shows one state without reading any folder.
    static func render(_ state: String) -> CommandLineSetup {
        let idle = Installer(status: { _ in .notInstalled }, install: { _ in .notInstalled })
        let home = NSHomeDirectory()
        switch state {
        case "installed":
            return CommandLineSetup(installer: idle, statuses: [
                .command: .installed(path: "/usr/local/bin/glyvox"),
                .claudeCode: .installed(path: home + "/.claude/skills/glyvox"),
                .codex: .installed(path: home + "/.codex/skills/glyvox")
            ])
        case "issues":
            return CommandLineSetup(installer: idle, statuses: [
                .command: .blocked(path: "/usr/local/bin/glyvox"),
                .claudeCode: .outdated(path: home + "/.claude/skills/glyvox"),
                .codex: .notInstalled
            ])
        default:
            return CommandLineSetup(installer: idle, statuses: Dictionary(uniqueKeysWithValues: Target.allCases.map { ($0, .notInstalled) }))
        }
    }
}
#endif
