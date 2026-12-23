#if os(macOS)
// Subscription CLIs run as subprocesses; macOS only.

import Foundation

/// AD-244: whether a CLI says nobody is signed in. Setup asks once, after a sample
/// request the user started has failed, to name the reason. The tool checks its own
/// login; Glyvox reads only the exit code, because the output can name the account.
extension CLIRefiner.Tool {
    var loginStatusArguments: [String] {
        switch self {
        case .claudeCode: return ["auth", "status"]
        case .codex: return ["login", "status"]
        }
    }

    /// Both exit 0 when a login is stored and 1 when none is (measured 2026-12-23 with
    /// Claude Code 2.1.348 and Codex 0.178.0). Zero does not prove the login works.
    static let signedOutStatus: Int32 = 1
}

extension CLIRefiner {
    /// False when signed in, and whenever the tool gives no clear answer in time.
    static func isSignedOut(tool: Tool, executable: String, timeout: TimeInterval = 3,
                            support: CLIFlagSupport = .shared) async -> Bool {
        if tool == .claudeCode {
            guard await support.capabilities(tool: tool, executable: executable).hasAuthCommand else { return false }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = tool.loginStatusArguments
        // The same login a refinement request uses.
        process.environment = CLIRefiner(tool: tool, executable: executable, model: "").environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        return (try? await CLIProcess.run(process, input: "", timeout: timeout, tools: .shared).status) == Tool.signedOutStatus
    }
}

#endif
