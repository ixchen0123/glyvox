import Foundation

#if !os(macOS)
/// iOS has no subprocesses and so no CLI refiner; the namespace keeps saved
/// refinement configs that name a CLI tool readable.
public enum CLIRefiner {}
#endif

extension CLIRefiner {
    public enum Tool: String, Codable, Sendable, CaseIterable {
        case claudeCode
        case codex

        public var executableName: String {
            switch self {
            case .claudeCode: return "claude"
            case .codex: return "codex"
            }
        }

        /// A product name, the same in every language.
        public var title: String {
            switch self {
            case .claudeCode: return "Claude Code"
            case .codex: return "Codex"
            }
        }

        /// Shown until the CLI has listed its models. Claude Code's are aliases it resolves itself;
        /// Codex has none, and naming a model that may be retired helps nobody.
        public var modelSuggestions: [String] {
            switch self {
            case .claudeCode: return ["default", "best", "fable", "sonnet", "opus", "haiku", "sonnet[1m]", "opus[1m]", "opusplan"]
            case .codex: return []
            }
        }

        public var effortSuggestions: [ThinkingEffort] {
            switch self {
            case .claudeCode: return [.low, .medium, .high, .xhigh, .max]
            case .codex: return [.low, .medium, .high, .xhigh, .max]
            }
        }

        /// One option and its value per group (AD-227): no tools, MCP servers, skills,
        /// slash commands, user settings or session files. Without them the CLI
        /// ships its tool schemas, skills and settings on every call (15k tokens of
        /// subscription usage per dictation instead of under 700). An option the
        /// installed version does not list is left out rather than failing the run.
        static let claudeIsolationFlagGroups: [[String]] = [
            ["--tools", ""], ["--restricted"], ["--strict-mcp-config"],
            ["--disable-slash-commands"], ["--no-session-persistence"], ["--safe-mode"],
        ]

        static var claudeIsolationArguments: [String] { claudeIsolationFlagGroups.flatMap { $0 } }

        /// Set wherever Glyvox starts Claude Code (AD-361): no usage statistics or error
        /// reports about runs the person did not start. Both are documented switches; fast
        /// mode, effort and the model list stay (`verify-cli-refiner-context.py`).
        static let claudeQuietEnvironment = ["DISABLE_TELEMETRY": "1", "DISABLE_ERROR_REPORTING": "1"]

        /// Set for every Claude Code request (AD-227). The attribution header is a system
        /// block with the CLI version and a prompt fingerprint; the experimental betas
        /// add context management and a one-hour cache write that a one-off request
        /// never reads. The Artifact tool, which publishes a web page, is off with `-p` and
        /// `--tools ""` already; its own switch keeps it off if either changes (AD-465).
        /// All are documented switches that keep the subscription login.
        static let claudeIsolationEnvironment = [
            "CLAUDE_CODE_ATTRIBUTION_HEADER": "0",
            "CLAUDE_CODE_DISABLE_ARTIFACT": "1",
            "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS": "1",
        ].merging(claudeQuietEnvironment) { _, quiet in quiet }

        /// Inherited variables are removed when their name starts with one of these
        /// (AD-227). A Glyvox started from a Claude Code or Claude desktop session, or
        /// from a shell that exports such variables, would otherwise pass dozens of
        /// them on: the host's session, scratchpad and entry point (which add to the
        /// environment message and, for an SDK entry point, a session-title request
        /// per call), effort and fast-mode overrides, and `CLAUDE_CODE_SIMPLE`, which
        /// is `--bare` and refuses the subscription login.
        static let claudeRemovedEnvironmentPrefixes = ["CLAUDE"]

        /// Removed by exact name as well.
        static let claudeRemovedEnvironment = ["MAX_THINKING_TOKENS", "ANTHROPIC_BETAS", "ANTHROPIC_CUSTOM_HEADERS"]

        /// Kept from those prefixes: where the login lives, how the user signs in, and
        /// their own choice to turn off traffic Claude Code does not need.
        static let claudeKeptEnvironment: Set<String> = [
            "CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_OAUTH_REFRESH_TOKEN",
            "CLAUDE_CODE_OAUTH_SCOPES", "CLAUDE_CODE_CLIENT_CERT", "CLAUDE_CODE_CLIENT_KEY",
            "CLAUDE_CODE_CLIENT_KEY_PASSPHRASE", "CLAUDE_CODE_API_KEY_HELPER_TTL_MS",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC",
        ]
        static let claudeKeptEnvironmentPrefixes = ["CLAUDE_CODE_USE_", "CLAUDE_CODE_SKIP_"]

        static func removesFromClaudeEnvironment(_ key: String) -> Bool {
            if claudeRemovedEnvironment.contains(key) { return true }
            guard claudeRemovedEnvironmentPrefixes.contains(where: key.hasPrefix) else { return false }
            return !claudeKeptEnvironment.contains(key) && !claudeKeptEnvironmentPrefixes.contains(where: key.hasPrefix)
        }

        /// Codex `exec` options with the same purpose: no session file, user config
        /// (hooks, MCP servers, default model) or execution rules.
        static let codexIsolationFlags = ["--ephemeral", "--ignore-user-config", "--ignore-rules"]

        /// Arguments that list the options a version accepts.
        var helpArguments: [String] {
            switch self {
            case .claudeCode: return ["--help"]
            case .codex: return ["exec", "--help"]
            }
        }

        static var environment: [String: String] {
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = (searchPaths + ["/bin", "/usr/sbin"]).joined(separator: ":")
            env["HOME"] = NSHomeDirectory()
            return env
        }

        /// For runs that send no request: the options a version accepts and its model list.
        var launchEnvironment: [String: String] {
            guard self == .claudeCode else { return Self.environment }
            return Self.environment.merging(Self.claudeQuietEnvironment) { _, quiet in quiet }
        }

        /// Directories a GUI app has to look in itself: it does not inherit the shell's PATH.
        static let searchPaths = [
            "\(NSHomeDirectory())/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(NSHomeDirectory())/.bun/bin",
            "\(NSHomeDirectory())/.npm-global/bin",
            "/usr/bin",
        ]

        /// Absolute path of the installed CLI, or nil when it is not on this Mac.
        public func locate() -> String? {
            for dir in Self.searchPaths {
                let path = dir + "/" + executableName
                if FileManager.default.isExecutableFile(atPath: path) { return path }
            }
            return nil
        }
    }
}
