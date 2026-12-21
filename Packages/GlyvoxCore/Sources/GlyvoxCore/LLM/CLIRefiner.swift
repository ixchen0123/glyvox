#if os(macOS)
// Subscription CLIs run as subprocesses; macOS only.

import Foundation
import os

/// Refinement through a coding-agent CLI already installed and logged in on this
/// Mac (Claude Code, Codex). The user's own subscription pays for it, so there
/// is no API key and no per-token bill. Each call is a one-shot, non-interactive
/// run in a temporary directory: no session files, no project context, no tools.
public struct CLIRefiner: Refiner {
    public let id: String
    public let tool: Tool
    public let executable: String
    /// Empty means the CLI's own default model.
    public let model: String
    public let effort: ThinkingEffort
    public let supportedEfforts: [ThinkingEffort]?
    /// Fast mode, already checked against the CLI's catalogue (AD-168). Claude Code
    /// bills it to usage credits, never the plan; Codex uses more of the plan.
    public let fastMode: Bool
    public let timeout: TimeInterval
    /// What the installed CLI version accepts (AD-227); unknown passes every
    /// isolation option as before.
    let capabilities: CLICapabilities
    private var warmOwner: UUID?

    public func prepare(_ request: RefineRequest, backend: RefinementPreparationBackend, owner: UUID) async throws -> any Refiner {
        try Task.checkCancellation()
        var bound = self
        bound.warmSystemPrompt = PromptBuilder.systemPrompt(for: request)
        bound = await bound.prewarm(owner: owner)
        try Task.checkCancellation()
        return bound
    }

    public init(tool: Tool, executable: String, model: String, effort: ThinkingEffort = .off, timeout: TimeInterval = 60,
                supportedEfforts: [ThinkingEffort]? = nil, fastMode: Bool = false) {
        self.init(tool: tool, executable: executable, model: model, effort: effort, timeout: timeout,
                  supportedEfforts: supportedEfforts, fastMode: fastMode, capabilities: CLICapabilities())
    }

    init(tool: Tool, executable: String, model: String, effort: ThinkingEffort = .off, timeout: TimeInterval = 60,
         supportedEfforts: [ThinkingEffort]? = nil, fastMode: Bool = false, capabilities: CLICapabilities) {
        self.tool = tool
        self.executable = executable
        self.model = model
        self.effort = effort
        self.supportedEfforts = supportedEfforts
        self.fastMode = fastMode
        self.timeout = timeout
        self.capabilities = capabilities
        self.id = "\(tool.rawValue):\(model.isEmpty ? "default" : model)"
    }

    /// `off` means the least thinking the selected model permits. In particular,
    /// current Codex models reject `none`; an unavailable catalogue uses Low.
    var effectiveEffort: ThinkingEffort? {
        if let supportedEfforts { return effort.supported(in: supportedEfforts.filter { $0 != .ultra }) }
        if effort == .off { return .low }
        return effort.supported(in: tool.effortSuggestions)
    }

    /// Identifies a warm session: anything that changes these has to be a new process.
    func warmKey(systemPrompt: String) -> String {
        "\(tool.rawValue)|\(executable)|\(model)|\(effectiveEffort?.rawValue ?? "default")|\(fastMode ? "fast" : "standard")|\(systemPrompt.hashValue)"
    }

    /// Claude Code can wait on stdin, so the process can be started while the user
    /// is still speaking. Codex `exec` has no such mode and always runs cold.
    public var supportsWarmStart: Bool { tool == .claudeCode }

    /// Arguments for a session that receives its prompt on stdin later.
    func warmArguments(systemPrompt: String) -> [String] {
        var args = arguments(outputFile: URL(fileURLWithPath: "/dev/null"), systemPrompt: systemPrompt)
        args += ["--input-format", "stream-json", "--verbose"]
        // Streaming input needs streaming output.
        if let index = args.firstIndex(of: "--output-format") { args[index + 1] = "stream-json" }
        return args
    }

    /// Starts a session now so the next dictation only pays for inference.
    public func prewarm() async {
        await startPrewarm(owner: nil)
    }

    /// Only this recording may consume the process. Return the bound value so
    /// preparation and inference keep the same process ownership.
    public func prewarm(owner: UUID) async -> CLIRefiner {
        var bound = self
        bound.warmOwner = owner
        await bound.startPrewarm(owner: owner)
        return bound
    }

    /// A stale recording must not discard the next recording's warm process.
    public static func discardPrewarm(owner: UUID) async {
        await CLIWarmPool.shared.discard(owner: owner)
    }

    private func startPrewarm(owner: UUID?) async {
        guard supportsWarmStart else { return }
        let systemPrompt = warmSystemPrompt
        let arguments = warmArguments(systemPrompt: systemPrompt)
        let key = warmKey(systemPrompt: systemPrompt)
        let environment = self.environment
        let executable = self.executable
        await CLIWarmPool.shared.prewarm(key: key, owner: owner) {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("glyvox-cli-warm")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return try CLISession(key: key, executable: executable, arguments: arguments, environment: environment, workDir: dir)
        }
    }

    /// System prompt the warm session is started with; refine falls back to a cold
    /// run when the real request produces a different one.
    public var warmSystemPrompt: String = ""

    func supports(_ flag: String) -> Bool { capabilities.flags?.contains(flag) ?? true }

    /// Arguments for one non-interactive run. `outputFile` is only used by Codex,
    /// which writes its final message there instead of to stdout.
    func arguments(outputFile: URL, systemPrompt: String) -> [String] {
        switch tool {
        case .claudeCode:
            var args = [
                "-p",
                "--output-format", "json",
                // Replaces Claude Code's coding-agent prompt with the dictation rules.
                "--system-prompt", systemPrompt,
            ] + Tool.claudeIsolationFlagGroups.filter { supports($0[0]) }.flatMap { $0 }
            if !model.isEmpty { args += ["--model", model] }
            if let effectiveEffort { args += ["--effort", effectiveEffort.levelName] }
            // Fast mode is a setting, not a flag; the SDK opt-in leaves it off unless set.
            if fastMode { args += ["--settings", #"{"fastMode":true}"#] }
            return args
        case .codex:
            var args = [
                "exec",
                "--sandbox", "read-only",
                "--skip-git-repo-check",
                "-o", outputFile.path,
            ]
            // Skip session files, the user's own config (their hooks and default
            // model must not fire on every dictation) and execution rules.
            args += Tool.codexIsolationFlags.filter(supports)
            if let effectiveEffort {
                args += ["-c", "model_reasoning_effort=\"\(effectiveEffort == .off ? "none" : effectiveEffort.rawValue)\""]
            }
            if fastMode { args += ["-c", #"service_tier="fast""#] }
            args += codexIsolationArguments(outputFile: outputFile)
            args += ["--model", codexModel]
            args.append("-")  // prompt on stdin
            return args
        }
    }

    /// Both CLIs receive only the transcript as input. Their coding-agent
    /// instructions are replaced separately with the refinement system prompt.
    func input(for request: RefineRequest) -> String {
        PromptBuilder.userMessage(for: request)
    }

    public func refine(_ request: RefineRequest) async throws -> RefineResult {
        let started = Date()
        let systemPrompt = PromptBuilder.systemPrompt(for: request)
        try Task.checkCancellation()
        if supportsWarmStart, let session = await CLIWarmPool.shared.take(key: warmKey(systemPrompt: systemPrompt), owner: warmOwner) {
            let message = PromptBuilder.userMessage(for: request)
            let timeout = self.timeout
            let raw = try await withTaskCancellationHandler {
                try await CLIProcess.blocking { try session.send(message, timeout: timeout) }
            } onCancel: { session.stop() }
            let text = PromptBuilder.sanitize(raw)
            guard !text.isEmpty else { throw RefinerError.emptyOutput }
            return RefineResult(
                text: text, engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000),
                promptVersion: PromptBuilder.version, servedBy: model.isEmpty ? tool.executableName : model
            )
        }
        let workDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("glyvox-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let outputFile = workDir.appendingPathComponent("last-message.txt")
        if tool == .codex { try prepareCodexFiles(outputFile: outputFile, systemPrompt: systemPrompt) }

        let output = try await run(
            arguments: arguments(outputFile: outputFile, systemPrompt: PromptBuilder.systemPrompt(for: request)),
            input: input(for: request),
            workDir: workDir
        )

        let raw: String
        switch tool {
        case .claudeCode:
            struct Reply: Decodable { let result: String?; let is_error: Bool? }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(output.utf8)), reply.is_error != true,
                  let result = reply.result else {
                throw RefinerError.http(status: 0, body: Self.claudeFailureMessage(Data(output.utf8), fallback: output))
            }
            raw = result
        case .codex:
            raw = (try? String(contentsOf: outputFile, encoding: .utf8)) ?? ""
        }

        let text = PromptBuilder.sanitize(raw)
        guard !text.isEmpty else { throw RefinerError.emptyOutput }
        return RefineResult(
            text: text, engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000),
            promptVersion: PromptBuilder.version, servedBy: model.isEmpty ? tool.executableName : model
        )
    }

    /// A GUI app's environment has no usable PATH; the CLIs need one plus HOME for their login.
    /// HOME and the CLIs' config directories stay the user's own: the login lives there.
    var environment: [String: String] {
        var env = Tool.environment
        if tool == .claudeCode {
            // Inherited Claude variables would override the app's effort and fast
            // mode, describe another session to the model or break the login.
            env = env.filter { !Tool.removesFromClaudeEnvironment($0.key) }
            env.merge(Tool.claudeIsolationEnvironment) { _, new in new }
        }
        return env
    }

    private func run(arguments: [String], input: String, workDir: URL) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workDir
        process.environment = environment
        let output = try await CLIProcess.run(process, input: input, timeout: timeout)
        guard output.status == 0 else {
            let fallback = output.stderr + output.stdout
            let details = tool == .claudeCode
                ? Self.claudeFailureMessage(Data(output.stdout.utf8), fallback: fallback)
                : String(fallback.prefix(400))
            throw RefinerError.http(status: Int(output.status), body: details)
        }
        guard !output.stdoutTruncated else { throw RefinerError.invalidResponse }
        return output.stdout
    }

    /// Structured errors can put hundreds of characters of usage metadata before
    /// the actual diagnostic. Preserve the same message in warm and cold runs.
    static func claudeFailureMessage(_ data: Data, fallback: String) -> String {
        struct FailureReply: Decodable { let result: String?; let errors: [String]? }
        if let reply = try? JSONDecoder().decode(FailureReply.self, from: data) {
            let message = reply.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !message.isEmpty { return String(message.prefix(400)) }
            let errors = (reply.errors ?? []).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !errors.isEmpty { return String(errors.prefix(400)) }
        }
        return String(fallback.prefix(400))
    }
}

#endif
