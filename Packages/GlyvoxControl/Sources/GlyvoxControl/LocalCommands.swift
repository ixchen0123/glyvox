import Foundation

/// Commands that run inside the tool: they work with the switch off and without the app.
public struct LocalCommands: Sendable {
    public var app: AppLocation
    public var installer: CommandInstaller
    public var skill: SkillInstaller
    /// Where the person's shell finds the command, when it is on PATH.
    public var currentDirectory: URL

    public init(app: AppLocation, installer: CommandInstaller? = nil, skill: SkillInstaller? = nil, currentDirectory: URL) {
        self.app = app
        self.installer = installer ?? CommandInstaller(tool: app.tool)
        self.skill = skill ?? SkillInstaller(source: app.skill, version: app.version)
        self.currentDirectory = currentDirectory
    }

    public func run(_ command: ParsedCommand) throws(ControlError) -> ControlResult {
        switch command.spec.id {
        case "version":
            return ControlResult(["version": .string(app.version), "build": .string(app.build),
                                  "protocol": .int(ControlProtocol.version), "app": .string(app.bundle.path),
                                  "bundleID": .string(app.bundleID)], text: "glyvox \(app.version) (\(app.build))")
        case "commands":
            let path = command.strings("command").flatMap { $0.split(separator: " ").map(String.init) }
            let commands = CommandCatalog.commands(under: path)
            guard !commands.isEmpty else { throw .notFound("command", path.joined(separator: " "), next: "glyvox commands") }
            return ControlResult(["commands": .array(commands.map(CommandCatalog.json))], text: HelpText.text(for: path))
        case "install":
            let folder = command.values["directory"]?.stringValue.map { InputExpansion.resolve($0, in: currentDirectory) }
            let outcome = try command.flag("remove") ? installer.remove(from: folder) : installer.install(in: folder)
            return ControlResult(["path": .string(outcome.path.path), "target": .string(outcome.target.path),
                                  "state": .string(outcome.state.rawValue), "onPath": .bool(outcome.isOnPath)],
                                 text: describe(outcome))
        case "skill install":
            let folder = command.values["directory"]?.stringValue.map { InputExpansion.resolve($0, in: currentDirectory) }
            let outcomes = try skill.install(agents: command.strings("agent"), directory: folder)
            return ControlResult(["installed": .array(outcomes.map {
                ["agent": .string($0.agent), "path": .string($0.path.path), "state": .string($0.state)]
            })])
        case "skill path":
            return ControlResult(["path": .string(app.skill.path)], text: app.skill.path)
        case "skill print":
            let reference = command.values["reference"]?.stringValue
            let text = try skill.text(reference)
            return ControlResult(["name": .string(reference ?? "SKILL"), "text": .string(text),
                                  "references": .strings(skill.references())], text: text)
        default:
            throw ControlError(.unsupported, "“\(command.spec.id)” is not available yet.")
        }
    }

    private func describe(_ outcome: CommandInstaller.Outcome) -> String {
        let folder = outcome.path.deletingLastPathComponent().path
        switch outcome.state {
        case .installed, .unchanged:
            let state = outcome.state == .installed ? "Installed" : "Already installed:"
            return "\(state) \(outcome.path.path)"
                + (outcome.isOnPath ? "" : "\nAdd \(folder) to your PATH to run it as “glyvox”.")
        case .removed: return "Removed \(outcome.path.path)"
        case .notInstalled: return "No glyvox link from this app was found."
        }
    }

    /// `client` in `doctor`.
    public func describeClient() -> JSONValue {
        ["version": .string(app.version), "tool": .string(app.tool.path), "app": .string(app.bundle.path),
         "link": .optional(installer.installedLink()?.path)]
    }
}
