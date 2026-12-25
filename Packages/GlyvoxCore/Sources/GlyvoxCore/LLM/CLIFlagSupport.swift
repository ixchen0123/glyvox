#if os(macOS)
// Subscription CLIs run as subprocesses; macOS only.

import Foundation

/// What an installed CLI version accepts (AD-227), so an older version is never
/// handed an isolation option it would reject: that option is left out and the
/// dictation still refines.
struct CLICapabilities: Equatable, Sendable {
    /// Long options the help lists; nil when the help could not be read, which
    /// passes every option as before.
    var flags: Set<String>?
    /// Codex `-c` keys this version reports as unknown configuration fields.
    var rejectedOverrides: Set<String> = []
    /// Claude Code's help lists its `auth` command. A version without it would take
    /// `auth status` as a prompt and send it.
    var hasAuthCommand = false
}

/// Reads `CLICapabilities` once per executable file (resolved path, size and
/// modification date), so an update in place is noticed. It runs while the
/// refiner is prepared during recording, about 25 to 150 ms once per version. Codex refuses an unknown
/// `-c` key outright, so its overrides are tried on `codex features list`, which
/// only loads the configuration, dropping each key it names as unknown.
actor CLIFlagSupport {
    static let shared = CLIFlagSupport()
    private var cache: [String: CLICapabilities] = [:]
    private var failedAt: [String: Date] = [:]
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = Date.init) { self.now = now }

    func capabilities(tool: CLIRefiner.Tool, executable: String, timeout: TimeInterval = 3) async -> CLICapabilities {
        guard let key = tool.installationKey(executable) else { return CLICapabilities() }
        if let cached = cache[key] { return cached }
        // A failed read is retried after 30 seconds, like the model catalogue.
        if let failed = failedAt[key], now().timeIntervalSince(failed) < 30 { return CLICapabilities() }
        guard let help = await Self.run(tool, executable, tool.helpArguments, timeout: timeout), help.status == 0 else {
            failedAt[key] = now()
            return CLICapabilities()
        }
        let flags = Self.parse(help.stdout)
        var result = CLICapabilities(flags: flags.isEmpty ? nil : flags)
        if tool == .claudeCode { result.hasAuthCommand = Self.listsAuthCommand(help.stdout) }
        if tool == .codex {
            result.rejectedOverrides = await Self.rejectedCodexOverrides(executable: executable, timeout: timeout)
        }
        cache[key] = result
        return result
    }

    /// Every long option the help text names.
    static func parse(_ help: String) -> Set<String> {
        let pattern = #/--[a-z0-9][a-z0-9-]*/#
        return Set(help.matches(of: pattern).map { String($0.output) })
    }

    static func listsAuthCommand(_ help: String) -> Bool {
        help.contains(#/^\s+auth\b/#.anchorsMatchLineEndings())
    }

    static func overrideKey(_ override: String) -> String {
        String(override.prefix { $0 != "=" })
    }

    /// The field a Codex configuration error names as unknown, if it is one.
    static func unknownField(in message: String) -> String? {
        let pattern = #/unknown configuration field `([^`]+)`/#
        return message.firstMatch(of: pattern).map { String($0.output.1) }
    }

    private static func rejectedCodexOverrides(executable: String, timeout: TimeInterval) async -> Set<String> {
        let all = CLIRefiner.codexIsolationOverrides
        var rejected: Set<String> = []
        for _ in all.indices {
            let accepted = all.filter { !rejected.contains(overrideKey($0)) }
            guard let output = await run(.codex, executable, accepted.flatMap { ["-c", $0] } + ["features", "list"], timeout: timeout),
                  output.status != 0,
                  let field = unknownField(in: output.stderr + output.stdout),
                  accepted.contains(where: { overrideKey($0) == field }) else { break }
            rejected.insert(field)
        }
        return rejected
    }

    private static func run(_ tool: CLIRefiner.Tool, _ executable: String, _ arguments: [String], timeout: TimeInterval) async -> CLIProcess.Output? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = tool.launchEnvironment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        return try? await CLIProcess.run(process, input: "", timeout: timeout, tools: .shared)
    }
}

extension CLIRefiner.Tool {
    /// Changes when the command is updated or another file answers for it; nil when there is none.
    func installationKey(_ executable: String) -> String? {
        let resolved = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path) else { return nil }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(rawValue)|\(resolved.path)|\(attributes[.size] as? Int ?? 0)|\(modified)"
    }
}

#endif
