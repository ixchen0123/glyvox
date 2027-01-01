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
    private var kind: LLMProviderKind { tool == .codex ? .codex : .claudeCode }
    var network = NetworkPath.system
    var tools = CLIToolProcesses.shared

    public func prepare(_ request: RefineRequest, backend: RefinementPreparationBackend, owner: UUID) async throws -> any Refiner {
        try Task.checkCancellation()
        // Beyond the limit the words are chosen by the speech, and a process started without it would go unused.
        guard PromptVocabulary.exceededLimit(request.dictionary, for: kind) == nil else { return self }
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

    /// What the log says about a warm session. The key itself holds the path of the tool.
    var warmLabel: String { "\(tool.rawValue) \(model.isEmpty ? "default" : model) \(fastMode ? "fast" : "standard")" }

    /// Claude Code can wait on stdin, so the process can be started while the user
    /// is still speaking. Codex `exec` has no such mode and always runs cold.
    public var supportsWarmStart: Bool { tool == .claudeCode }

    /// Arguments for a session that receives its prompt on stdin later.
    func warmArguments(systemPrompt: String) -> [String] {
        var args = arguments(outputFile: URL(fileURLWithPath: "/dev/null"), systemPrompt: systemPrompt)
        // Cold runs already stream their output (`--verbose` included).
        args += ["--input-format", "stream-json"]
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
        let label = warmLabel
        let environment = self.environment
        let executable = self.executable
        let tools = self.tools
        await CLIWarmPool.shared.prewarm(key: key, owner: owner) {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("glyvox-cli-warm")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return try CLISession(key: key, label: label, executable: executable, arguments: arguments, environment: environment, workDir: dir, tools: tools)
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
                // Streamed events show a refused request as it is retried
                // (`limitFailure`); stream-json output requires --verbose.
                "--output-format", "stream-json", "--verbose",
                // Replaces Claude Code's coding-agent prompt with the dictation rules.
                "--system-prompt", cliSystemPrompt(systemPrompt),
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
            args += ["--model", model]
            args.append("-")  // prompt on stdin
            return args
        }
    }

    /// Both CLIs receive only the transcript as input. Their coding-agent
    /// instructions are replaced separately with the refinement system prompt.
    func input(for request: RefineRequest) -> String {
        PromptBuilder.userMessage(for: request)
    }

    /// AD-264: without a network the CLIs keep retrying (Claude Code past the 60-second
    /// deadline). Their output cannot tell: Claude Code prints nothing while a service
    /// does not answer, and Codex reports waiting for a network while the Mac has one.
    public func refine(_ request: RefineRequest) async throws -> RefineResult {
        do {
            guard Self.needsNetwork(tool, environment: environment) else { return try await answer(request) }
            return try await network.run { try await answer(request) }
        } catch RefinerError.http(let status, let body) {
            throw RefinerError.refused(status: status, body: body, model: model)
        } catch RefinerError.toolFailed(_, let message) where MissingModelReply.matches(status: 1, body: message, model: model) {
            throw RefinerError.modelUnavailable(model)
        }
    }

    /// Claude Code can be pointed at a server on this Mac, which works offline.
    static func needsNetwork(_ tool: Tool, environment: [String: String]) -> Bool {
        guard tool == .claudeCode, let server = environment["ANTHROPIC_BASE_URL"] else { return true }
        return !ProviderLocation.isLoopback(server)
    }

    private func answer(_ request: RefineRequest) async throws -> RefineResult {
        // Only the catalogue for one named model keeps Codex's own tools and instructions out (AD-227).
        guard tool != .codex || !model.isEmpty else { throw RefinerError.codexDefaultUnknown }
        let started = Date()
        let request = try await PromptVocabulary.chosen(for: request, by: kind)
        let systemPrompt = PromptBuilder.systemPrompt(for: request)
        try Task.checkCancellation()
        if supportsWarmStart, let session = await CLIWarmPool.shared.take(key: warmKey(systemPrompt: systemPrompt), label: warmLabel, owner: warmOwner) {
            let message = PromptBuilder.userMessage(for: request)
            let timeout = self.timeout
            let raw = try await withTaskCancellationHandler {
                try await CLIProcess.blocking { try session.send(message, timeout: timeout) }
            } onCancel: { session.stop() }
            let text = ModelReply.finalText(raw)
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
            arguments: arguments(outputFile: outputFile, systemPrompt: systemPrompt),
            input: input(for: request),
            workDir: workDir
        )

        let raw: String
        switch tool {
        case .claudeCode:
            raw = try Self.claudeResult(fromOutput: output)
        case .codex:
            raw = (try? String(contentsOf: outputFile, encoding: .utf8)) ?? ""
        }

        let text = ModelReply.finalText(raw)
        guard !text.isEmpty else { throw RefinerError.emptyOutput }
        return RefineResult(
            text: text, engine: id, latencyMs: Int(Date().timeIntervalSince(started) * 1000),
            promptVersion: PromptBuilder.version, servedBy: model.isEmpty ? tool.executableName : model
        )
    }

    /// A GUI app's environment has no usable PATH; the CLIs need one plus HOME for their login.
    /// HOME and `CLAUDE_CONFIG_DIR` stay the user's own: the login lives there. Codex
    /// gets a home of Glyvox's own that links to the user's login (`CodexPrivateHome`).
    var environment: [String: String] {
        var env = Tool.environment
        switch tool {
        case .claudeCode:
            // Inherited Claude variables would override the app's effort and fast
            // mode, describe another session to the model or break the login.
            env = env.filter { !Tool.removesFromClaudeEnvironment($0.key) }
            env.merge(Tool.claudeIsolationEnvironment) { _, new in new }
        case .codex:
            if let home = CodexPrivateHome.prepare(source: CodexPrivateHome.sourceHome(environment: env)) {
                env["CODEX_HOME"] = home.path
            }
        }
        return env
    }

    /// Whether Codex runs with the user's own home, and so may read its global
    /// `AGENTS.md`: only when the login is not a file Glyvox can link to.
    var codexUsesUserHome: Bool {
        guard tool == .codex, let home = environment["CODEX_HOME"] else { return tool == .codex }
        return !URL(fileURLWithPath: home).lastPathComponent.hasPrefix("glyvox-codex-home-")
    }

    /// Stops every tool Glyvox is running and waits until it is gone. Quitting needs this: the
    /// deadline that ends a stuck tool ends with the app, and nobody is left to read the answer
    /// (AD-279). `quitting` also keeps new ones from starting. The caller bounds the wait.
    public static func stopRunning(quitting: Bool) async {
        await CLIToolProcesses.shared.stopAll(closing: quitting)
    }

    private func run(arguments: [String], input: String, workDir: URL) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workDir
        process.environment = environment
        let tool = self.tool
        let output = try await CLIProcess.run(process, input: input, timeout: timeout, tools: tools) { line, fromStderr in
            if let failure = Self.limitFailure(in: line, fromStderr: fromStderr, tool: tool) { throw failure }
        }
        guard output.status == 0 else {
            // Claude Code's own error result says more than its exit status.
            if tool == .claudeCode, let event = Self.claudeResultEvent(in: output.stdout) {
                throw Self.claudeFailure(event.object, Self.claudeFailureMessage(event.line, fallback: Self.lastLine(of: output.stdout)))
            }
            // Codex prints its settings and the prompt before the reason.
            let errors = tool == .codex ? output.stderr.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("ERROR") } : []
            guard errors.isEmpty else {
                throw RefinerError.toolFailed(name: tool.title, message: String(errors.joined(separator: "\n").prefix(400)))
            }
            let fallback = tool == .claudeCode && output.stderr.isEmpty
                ? Self.lastLine(of: output.stdout) : output.stderr + output.stdout
            throw RefinerError.toolFailed(name: tool.title, message: String(fallback.prefix(400)))
        }
        guard !output.stdoutTruncated else { throw RefinerError.invalidResponse }
        return output.stdout
    }

    /// The answer in Claude Code's output: the `result` event of a stream (the last
    /// line that has one), or a single JSON reply.
    static func claudeResult(fromOutput output: String) throws -> String {
        guard let event = claudeResultEvent(in: output) else {
            throw RefinerError.toolFailed(name: Tool.claudeCode.title, message: String(lastLine(of: output).prefix(400)))
        }
        return try claudeResult(from: event.object, line: event.line)
    }

    static func claudeResultEvent(in output: String) -> (object: [String: Any], line: Data)? {
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            let data = Data(line.utf8)
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["type"] as? String == "result" || (object["type"] == nil && object["result"] != nil) {
                return (object, data)
            }
        }
        return nil
    }

    private static func lastLine(of output: String) -> String {
        output.split(whereSeparator: \.isNewline).last.map(String.init) ?? output
    }

    /// One `result` event: its text, or the failure it reports (with the HTTP
    /// status Claude Code got, such as 429, when it names one).
    static func claudeResult(from object: [String: Any], line: Data) throws -> String {
        guard object["is_error"] as? Bool != true, let text = object["result"] as? String else {
            throw claudeFailure(object, claudeFailureMessage(line, fallback: String(decoding: line, as: UTF8.self)))
        }
        return text
    }

    /// The HTTP status Claude Code got, when its result names one. Its exit code is
    /// not one: showing it read as "HTTP 1".
    private static func claudeFailure(_ object: [String: Any], _ message: String) -> RefinerError {
        guard let status = object["api_error_status"] as? Int else {
            return .toolFailed(name: Tool.claudeCode.title, message: message)
        }
        return .http(status: status, body: message)
    }

    /// AD-227: a CLI whose request is refused for a used-up rate or usage limit
    /// retries on its own for minutes (Claude Code: 11 attempts over 178 seconds;
    /// Codex: until Glyvox's deadline). Refinement is best effort, so the first sign
    /// ends the run and the raw transcript is delivered. A used-up subscription plan
    /// already ends Claude Code's run at once with an error result.
    /// - Claude Code: a stream-json `api_retry` event for HTTP 429.
    /// - Codex: an `ERROR` or `Reconnecting...` line on stderr naming 429, a usage
    ///   limit or a rate limit (only those lines count: Codex also echoes the prompt
    ///   on stderr), or the same message as a JSON `error` event on stdout.
    static func limitFailure(in line: Data, fromStderr: Bool, tool: Tool) -> RefinerError? {
        switch tool {
        case .claudeCode:
            guard !fromStderr, line.first == UInt8(ascii: "{"),
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "system", object["subtype"] as? String == "api_retry",
                  object["error_status"] as? Int == 429 else { return nil }
            let reason = (object["error"] as? String).map { " (\($0))" } ?? ""
            return .http(status: 429, body: "Claude Code was refused with HTTP 429\(reason) and is retrying.")
        case .codex:
            guard line.count < 4_096 else { return nil }
            let text: String
            if fromStderr {
                text = String(decoding: line, as: UTF8.self)
                    .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                // `ERROR: …` messages, `<timestamp> ERROR <target>: …` log lines and the
                // stream's `Reconnecting... 1/5 (…)` notices.
                guard text.hasPrefix("ERROR:") || text.hasPrefix("Reconnecting...")
                        || text.range(of: #"^\S+Z\s+ERROR\s"#, options: .regularExpression) != nil
                else { return nil }
            } else {
                // `--json` puts the same messages on stdout as `error` and `turn.failed` events.
                guard line.first == UInt8(ascii: "{"),
                      let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      ["error", "turn.failed"].contains(object["type"] as? String ?? ""),
                      let message = object["message"] as? String
                        ?? (object["error"] as? [String: Any])?["message"] as? String
                else { return nil }
                text = message
            }
            let lower = text.lowercased()
            guard ["429", "too many requests", "usage limit", "rate limit", "insufficient_quota", "quota exceeded"]
                .contains(where: lower.contains) else { return nil }
            return .http(status: 429, body: String(text.prefix(400)))
        }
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
