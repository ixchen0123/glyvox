import Foundation

/// Copies the bundled agent skill into an agent's skill folder, replacing only a copy it made.
public struct SkillInstaller: Sendable {
    public struct Outcome: Sendable, Equatable {
        public var agent: String
        public var path: URL
        /// installed, updated or unchanged.
        public var state: String
    }

    static let marker = ".glyvox-skill"
    public static let name = "glyvox"

    public var source: URL
    public var version: String
    public var home: URL
    public var environment: [String: String]

    public init(source: URL, version: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.source = source
        self.version = version
        self.home = home
        self.environment = environment
    }

    /// The agent's own folder, such as `~/.claude`.
    func root(_ agent: String) -> URL {
        let (variable, folder) = agent == "codex" ? ("CODEX_HOME", ".codex") : ("CLAUDE_CONFIG_DIR", ".claude")
        if let custom = environment[variable], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        return home.appendingPathComponent(folder)
    }

    public func install(agents: [String], directory: URL?) throws(ControlError) -> [Outcome] {
        guard FileManager.default.fileExists(atPath: source.appendingPathComponent("SKILL.md").path) else {
            throw ControlError(.unsupported, "This copy of Glyvox does not include the agent skill.")
        }
        if let directory { return [try install(agent: "custom", in: directory)] }
        var chosen = agents
        if chosen.isEmpty {
            chosen = ["claude", "codex"].filter { FileManager.default.fileExists(atPath: root($0).path) }
        }
        guard !chosen.isEmpty else {
            throw ControlError(.notFound, "Neither Claude Code nor Codex has a folder here. Choose one with --agent or --directory.")
        }
        var outcomes: [Outcome] = []
        for agent in chosen { outcomes.append(try install(agent: agent, in: root(agent).appendingPathComponent("skills"))) }
        return outcomes
    }

    /// What `install` would find in this agent's folder, without changing anything.
    public func status(agent: String) -> InstallStatus {
        status(at: root(agent).appendingPathComponent("skills/\(Self.name)", isDirectory: true))
    }

    private func status(at target: URL) -> InstallStatus {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: target.path) else { return .notInstalled }
        // A link or a folder without our marker is the person's own.
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              FileManager.default.fileExists(atPath: target.appendingPathComponent(Self.marker).path) else { return .blocked(target) }
        return contents(source) == contents(target) ? .installed(target) : .outdated(target)
    }

    private func install(agent: String, in folder: URL) throws(ControlError) -> Outcome {
        let files = FileManager.default
        let target = folder.appendingPathComponent(Self.name, isDirectory: true)
        let found = status(at: target)
        switch found {
        case .blocked:
            throw ControlError(.invalidArgument, "Another skill named glyvox is already there. Move it away or choose a folder with --directory.",
                               details: ["path": .string(target.path)])
        case .installed: return Outcome(agent: agent, path: target, state: "unchanged")
        case .notInstalled, .outdated: break
        }
        let staged = folder.appendingPathComponent(".glyvox-\(UUID().uuidString)", isDirectory: true)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.copyItem(at: source, to: staged)
            try Data(version.utf8).write(to: staged.appendingPathComponent(Self.marker))
            if found != .notInstalled {
                _ = try files.replaceItemAt(target, withItemAt: staged)
            } else {
                try files.moveItem(at: staged, to: target)
            }
        } catch {
            try? files.removeItem(at: staged)
            throw ControlError(.internal, "The skill could not be copied.", details: ["path": .string(target.path)])
        }
        return Outcome(agent: agent, path: target, state: found == .notInstalled ? "installed" : "updated")
    }

    /// Hidden files are not part of the skill: our marker, and what Finder leaves in a folder it opened.
    private func contents(_ folder: URL) -> [String: Data] {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return [:] }
        let root = folder.resolvingSymlinksInPath().pathComponents.count
        var found: [String: Data] = [:]
        for case let file as URL in files {
            guard let data = try? Data(contentsOf: file) else { continue }
            found[file.resolvingSymlinksInPath().pathComponents.dropFirst(root).joined(separator: "/")] = data
        }
        return found
    }

    /// Reference names `skill print` accepts.
    public func references() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: source.appendingPathComponent("references").path)) ?? []
        return files.filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }.sorted()
    }

    public func text(_ reference: String?) throws(ControlError) -> String {
        if let reference, !references().contains(reference) {
            throw .notFound("reference", reference, next: "glyvox skill print")
        }
        let file = reference.map { source.appendingPathComponent("references/\($0).md") }
            ?? source.appendingPathComponent("SKILL.md")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw ControlError(.unsupported, "This copy of Glyvox does not include the agent skill.")
        }
        return text
    }
}
